import Foundation
import MolSIMD
import MolCore

/// Molecular-dynamics trajectory files: GROMACS XTC (compressed) and TRR, CHARMM/NAMD/OpenMM DCD, AMBER ASCII
/// mdcrd and GROMACS GRO (which carries its own topology). XTC, TRR, DCD and mdcrd hold coordinates only; the atoms
/// come from a topology structure (PDB, GRO…) with the same atom count.
public enum MDTrajectoryFormat: String, CaseIterable, Sendable {
    case xtc, trr, dcd, mdcrd

    public static func forExtension(_ e: String) -> MDTrajectoryFormat? {
        switch e.lowercased() {
        case "xtc": .xtc
        case "trr": .trr
        case "dcd": .dcd
        case "mdcrd", "crd", "trj": .mdcrd
        default: nil
        }
    }
    public static func isTrajectory(_ url: URL) -> Bool { forExtension(url.pathExtension) != nil }

    public var title: String {
        switch self { case .xtc: "GROMACS XTC"; case .trr: "GROMACS TRR"; case .dcd: "DCD"; case .mdcrd: "AMBER trajectory" }
    }
}

public enum MDFormatError: Error, LocalizedError, Equatable {
    case bad(String)
    case endOfFile
    case atomCount(file: Int, topology: Int)
    case noTopology(String)
    public var errorDescription: String? {
        switch self {
        case .bad(let s): s
        case .endOfFile: "unexpected end of file"
        case .atomCount(let f, let t): "The trajectory has \(f) atoms but the structure has \(t)."
        case .noTopology(let s): s
        }
    }
}

// MARK: - Byte reading

/// Sequential reader over raw bytes, big- or little-endian.
struct ByteReader {
    let data: Data
    var pos = 0
    var bigEndian = true
    init(_ d: Data, bigEndian: Bool = true) { data = d; self.bigEndian = bigEndian }
    var remaining: Int { data.count - pos }
    var atEnd: Bool { pos >= data.count }

    mutating func u32() throws -> UInt32 {
        guard remaining >= 4 else { throw MDFormatError.endOfFile }
        let v = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: pos, as: UInt32.self) }
        pos += 4
        return bigEndian ? UInt32(bigEndian: v) : UInt32(littleEndian: v)
    }
    mutating func i32() throws -> Int { Int(Int32(bitPattern: try u32())) }
    mutating func f32() throws -> Float { Float(bitPattern: try u32()) }
    mutating func f64() throws -> Double {
        guard remaining >= 8 else { throw MDFormatError.endOfFile }
        let v = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: pos, as: UInt64.self) }
        pos += 8
        return Double(bitPattern: bigEndian ? UInt64(bigEndian: v) : UInt64(littleEndian: v))
    }
    mutating func bytes(_ n: Int) throws -> Data {
        guard n >= 0 else { throw MDFormatError.bad("damaged file: a block of \(n) bytes") }
        guard remaining >= n else { throw MDFormatError.endOfFile }
        defer { pos += n }
        return data.subdata(in: (data.startIndex + pos)..<(data.startIndex + pos + n))
    }
    mutating func skip(_ n: Int) throws {
        guard n >= 0 else { throw MDFormatError.bad("damaged file: a block of \(n) bytes") }
        guard remaining >= n else { throw MDFormatError.endOfFile }
        pos += n
    }
}

/// Big-endian byte writer (XDR) or little-endian (DCD), for the test writers.
struct ByteWriter {
    var data = Data()
    var bigEndian = true
    mutating func u32(_ v: UInt32) { var x = bigEndian ? v.bigEndian : v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
    mutating func i32(_ v: Int) { u32(UInt32(bitPattern: Int32(truncatingIfNeeded: v))) }
    mutating func f32(_ v: Float) { u32(v.bitPattern) }
    mutating func f64(_ v: Double) { var x = bigEndian ? v.bitPattern.bigEndian : v.bitPattern.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
}

/// Box from three GROMACS box vectors (nm) → Å.
func gmxBox(_ v: [Float]) -> UnitCell? {
    guard v.count == 9 else { return nil }
    let a = Vec3(Double(v[0]), Double(v[1]), Double(v[2])) * 10
    let b = Vec3(Double(v[3]), Double(v[4]), Double(v[5])) * 10
    let c = Vec3(Double(v[6]), Double(v[7]), Double(v[8])) * 10
    let cell = UnitCell(a: a, b: b, c: c)
    return cell.volume > 1e-6 ? cell : nil
}

// MARK: - XTC

/// GROMACS XTC: XDR frames with lossy integer compression of the coordinates (precision typically 1000/nm).
public enum XTCFormat {
    static let magic = 1995
    static let firstIdx = 9
    static let magicInts: [Int] = [
        0, 0, 0, 0, 0, 0, 0, 0, 0,
        8, 10, 12, 16, 20, 25, 32, 40, 50, 64,
        80, 101, 128, 161, 203, 256, 322, 406, 512, 645,
        812, 1024, 1290, 1625, 2048, 2580, 3250, 4096, 5060, 6501,
        8192, 10321, 13003, 16384, 20642, 26007, 32768, 41285, 52015, 65536,
        82570, 104031, 131072, 165140, 208063, 262144, 330280, 416127, 524287, 660561,
        832255, 1048576, 1321122, 1664510, 2097152, 2642245, 3329021, 4194304, 5284491, 6658042,
        8388607, 10568983, 13316085, 16777216,
    ]

    /// Reads every `every`-th frame (up to `maxFrames`). Coordinates in Å, times in ps. A file that stops in the middle
    /// of a frame gives the frames before it.
    public static func read(_ data: Data, every: Int = 1, maxFrames: Int = .max) throws -> MDTrajectory {
        var r = ByteReader(data)
        var traj: MDTrajectory?
        var k = 0
        while r.remaining >= 4 && (traj?.frameCount ?? 0) < maxFrames {
            do {
                guard try r.i32() == magic else { throw MDFormatError.bad("not an XTC file (bad magic number in frame \(k + 1))") }
                let natoms = try r.i32()
                _ = try r.i32()                                  // step
                let time = try r.f32()
                var box: [Float] = []
                for _ in 0..<9 { box.append(try r.f32()) }
                guard natoms > 0 else { throw MDFormatError.bad("XTC frame with no atoms") }
                if traj == nil { traj = MDTrajectory(atomCount: natoms, stride: every) }
                guard natoms == traj!.atomCount else { throw MDFormatError.bad("atom count changes in frame \(k + 1)") }
                let keep = k % max(1, every) == 0
                let xyz = try coordinates(&r, natoms: natoms, decode: keep)
                if keep, let xyz { traj!.append(xyz.map { $0 * 10 }, time: Double(time), box: gmxBox(box)) }
                k += 1
            } catch MDFormatError.endOfFile where (traj?.frameCount ?? 0) > 0 {
                traj!.cut = true
                break
            }
        }
        guard let t = traj else { throw MDFormatError.bad("empty XTC file") }
        return t
    }

    /// Atom count of the first frame (cheap).
    public static func atomCount(_ data: Data) -> Int? {
        var r = ByteReader(data)
        guard (try? r.i32()) == magic, let n = try? r.i32(), n > 0 else { return nil }
        return n
    }

    // Bit reader state over the compressed block.
    struct Bits {
        let bytes: [UInt8]
        var cnt = 0
        var lastBits = 0
        var lastByte: UInt32 = 0
        mutating func receive(_ nbitsIn: Int) throws -> Int {
            var nbits = nbitsIn
            let mask: UInt32 = nbits >= 32 ? .max : (UInt32(1) << UInt32(nbits)) &- 1
            var num: UInt32 = 0
            while nbits >= 8 {
                guard cnt < bytes.count else { throw MDFormatError.bad("XTC data truncated") }
                lastByte = (lastByte &<< 8) | UInt32(bytes[cnt]); cnt += 1
                num |= (lastByte >> UInt32(lastBits)) &<< UInt32(nbits - 8)
                nbits -= 8
            }
            if nbits > 0 {
                if lastBits < nbits {
                    guard cnt < bytes.count else { throw MDFormatError.bad("XTC data truncated") }
                    lastBits += 8
                    lastByte = (lastByte &<< 8) | UInt32(bytes[cnt]); cnt += 1
                }
                lastBits -= nbits
                num |= (lastByte >> UInt32(lastBits)) & ((UInt32(1) << UInt32(nbits)) &- 1)
            }
            return Int(num & mask)
        }
        /// Three integers packed together in `nbits` bits with ranges `sizes`.
        mutating func receiveInts(_ nbitsIn: Int, _ sizes: [Int], into nums: inout [Int]) throws {
            var bytesBuf = [Int](repeating: 0, count: 32)
            var nbits = nbitsIn, nbytes = 0
            while nbits > 8 { bytesBuf[nbytes] = try receive(8); nbytes += 1; nbits -= 8 }
            if nbits > 0 { bytesBuf[nbytes] = try receive(nbits); nbytes += 1 }
            for i in stride(from: 2, to: 0, by: -1) {
                var num = 0
                for j in stride(from: nbytes - 1, through: 0, by: -1) {
                    num = (num << 8) | bytesBuf[j]
                    let p = num / sizes[i]
                    bytesBuf[j] = p
                    num -= p * sizes[i]
                }
                nums[i] = num
            }
            nums[0] = bytesBuf[0] | (bytesBuf[1] << 8) | (bytesBuf[2] << 16) | (bytesBuf[3] << 24)
        }
    }

    static func sizeOfInt(_ size: Int) -> Int {
        var num = 1, bits = 0
        while size >= num && bits < 32 { bits += 1; num <<= 1 }
        return bits
    }

    static func sizeOfInts(_ sizes: [Int]) -> Int {
        var bytes = [Int](repeating: 0, count: 32)
        bytes[0] = 1
        var nbytes = 1
        for s in sizes {
            var tmp = 0, bc = 0
            while bc < nbytes { tmp = bytes[bc] * s + tmp; bytes[bc] = tmp & 0xff; tmp >>= 8; bc += 1 }
            while tmp != 0 { bytes[bc] = tmp & 0xff; bc += 1; tmp >>= 8 }
            nbytes = bc
        }
        var num = 1, bits = 0
        nbytes -= 1
        while bytes[nbytes] >= num { bits += 1; num *= 2 }
        return bits + nbytes * 8
    }

    /// One frame's coordinates (nm), or nil when skipped (the block is still consumed).
    static func coordinates(_ r: inout ByteReader, natoms: Int, decode: Bool) throws -> [Float]? {
        let lsize = try r.i32()
        guard lsize == natoms else { throw MDFormatError.bad("XTC atom counts disagree") }
        if natoms <= 9 {
            var out: [Float] = []
            for _ in 0..<(3 * natoms) { out.append(try r.f32()) }
            return out
        }
        let precision = try r.f32()
        var minInt = [0, 0, 0], maxInt = [0, 0, 0]
        for i in 0..<3 { minInt[i] = try r.i32() }
        for i in 0..<3 { maxInt[i] = try r.i32() }
        var smallIdx = try r.i32()
        let nbytes = try r.i32()
        let block = try r.bytes(nbytes)
        try r.skip((4 - nbytes % 4) % 4)
        guard decode else { return nil }
        guard precision > 0, precision.isFinite, smallIdx >= firstIdx, smallIdx < magicInts.count else { throw MDFormatError.bad("bad XTC compression header") }
        // Each compressed atom takes several bits: an atom count far beyond the block is a damaged header (it would
        // only size a huge buffer).
        guard natoms <= nbytes * 8 + 10 else { throw MDFormatError.bad("XTC atom count \(natoms) does not fit the \(nbytes)-byte frame") }

        let sizeInt = (0..<3).map { maxInt[$0] - minInt[$0] + 1 }
        // Coordinate ranges must be positive (a zero or negative range breaks the integer unpacking).
        guard sizeInt.allSatisfy({ $0 > 0 }) else { throw MDFormatError.bad("bad XTC coordinate range") }
        var bitSizeInt = [0, 0, 0]
        var bitSize = 0
        if sizeInt.contains(where: { $0 > 0xffffff }) {
            for i in 0..<3 { bitSizeInt[i] = sizeOfInt(sizeInt[i]) }
        } else {
            bitSize = sizeOfInts(sizeInt)
        }
        var smaller = magicInts[max(firstIdx, smallIdx - 1)] / 2
        var smallNum = magicInts[smallIdx] / 2
        var sizeSmall = [magicInts[smallIdx], magicInts[smallIdx], magicInts[smallIdx]]
        var bits = Bits(bytes: [UInt8](block))
        let inv = 1 / precision
        var out = [Float](); out.reserveCapacity(3 * natoms)
        var this = [0, 0, 0], prev = [0, 0, 0]
        var run = 0, i = 0
        while i < lsize {
            if bitSize == 0 {
                for d in 0..<3 { this[d] = try bits.receive(bitSizeInt[d]) }
            } else {
                try bits.receiveInts(bitSize, sizeInt, into: &this)
            }
            i += 1
            for d in 0..<3 { this[d] += minInt[d] }
            prev = this
            let flag = try bits.receive(1)
            var isSmaller = 0
            if flag == 1 {
                run = try bits.receive(5)
                isSmaller = run % 3
                run -= isSmaller
                isSmaller -= 1
            }
            if run > 0 {
                var k = 0
                while k < run {
                    try bits.receiveInts(smallIdx, sizeSmall, into: &this)
                    i += 1
                    for d in 0..<3 { this[d] += prev[d] - smallNum }
                    if k == 0 {
                        // The writer swaps the first two atoms of a run (better compression of water): swap back.
                        swap(&this, &prev)
                        out.append(Float(prev[0]) * inv); out.append(Float(prev[1]) * inv); out.append(Float(prev[2]) * inv)
                    } else {
                        prev = this
                    }
                    out.append(Float(this[0]) * inv); out.append(Float(this[1]) * inv); out.append(Float(this[2]) * inv)
                    k += 3
                }
            } else {
                out.append(Float(this[0]) * inv); out.append(Float(this[1]) * inv); out.append(Float(this[2]) * inv)
            }
            smallIdx += isSmaller
            guard smallIdx >= firstIdx, smallIdx < magicInts.count else { throw MDFormatError.bad("corrupt XTC data") }
            if isSmaller < 0 {
                smallNum = smaller
                smaller = smallIdx > firstIdx ? magicInts[smallIdx - 1] / 2 : 0
            } else if isSmaller > 0 {
                smaller = smallNum
                smallNum = magicInts[smallIdx] / 2
            }
            sizeSmall = [magicInts[smallIdx], magicInts[smallIdx], magicInts[smallIdx]]
        }
        guard out.count == 3 * natoms else { throw MDFormatError.bad("XTC frame decoded to \(out.count / 3) atoms, expected \(natoms)") }
        return out
    }

    // MARK: writing (used by the checks; follows the same bit layout)

    struct BitWriter {
        var bytes: [UInt8] = []
        var lastBits = 0
        var lastByte: UInt32 = 0
        mutating func send(_ nbitsIn: Int, _ num: Int) {
            var nbits = nbitsIn
            let n = UInt32(truncatingIfNeeded: num)
            while nbits >= 8 {
                lastByte = (lastByte &<< 8) | ((n >> UInt32(nbits - 8)) & 0xff)
                bytes.append(UInt8(truncatingIfNeeded: lastByte >> UInt32(lastBits)))
                nbits -= 8
            }
            if nbits > 0 {
                lastByte = (lastByte &<< UInt32(nbits)) | (n & ((UInt32(1) << UInt32(nbits)) &- 1))
                lastBits += nbits
                if lastBits >= 8 {
                    lastBits -= 8
                    bytes.append(UInt8(truncatingIfNeeded: lastByte >> UInt32(lastBits)))
                }
            }
        }
        mutating func flush() { if lastBits > 0 { bytes.append(UInt8(truncatingIfNeeded: lastByte &<< UInt32(8 - lastBits))) } }
        mutating func sendInts(_ nbitsIn: Int, _ sizes: [Int], _ nums: [Int]) {
            var bytesBuf = [Int](repeating: 0, count: 32)
            var nbytes = 0
            var tmp = nums[0]
            repeat { bytesBuf[nbytes] = tmp & 0xff; nbytes += 1; tmp >>= 8 } while tmp != 0
            for i in 1..<3 {
                tmp = nums[i]
                var bc = 0
                while bc < nbytes { tmp = bytesBuf[bc] * sizes[i] + tmp; bytesBuf[bc] = tmp & 0xff; tmp >>= 8; bc += 1 }
                while tmp != 0 { bytesBuf[bc] = tmp & 0xff; bc += 1; tmp >>= 8 }
                nbytes = bc
            }
            var nbits = nbitsIn
            if nbits >= nbytes * 8 {
                for b in 0..<nbytes { send(8, bytesBuf[b]) }
                send(nbits - nbytes * 8, 0)
            } else {
                var b = 0
                while nbits >= 8 { send(8, bytesBuf[b]); b += 1; nbits -= 8 }
                if nbits > 0 { send(nbits, bytesBuf[b]) }
            }
        }
    }

    /// Writes frames (Å) with runs of small differences, the way the format is designed (each run starts with an
    /// atom at full precision, then up to 8 neighbours as small offsets, the first two swapped).
    static func write(_ t: MDTrajectory, precision: Float = 1000) -> Data {
        var w = ByteWriter()
        for f in 0..<t.frameCount {
            let p = t.positions(f)
            w.i32(magic); w.i32(t.atomCount); w.i32(f); w.f32(Float(t.time(f) ?? Double(f)))
            let box = t.box(f)
            for v in [box?.a, box?.b, box?.c] { for d in 0..<3 { w.f32(Float((v?[d] ?? 0) / 10)) } }
            w.i32(t.atomCount)
            if t.atomCount <= 9 {
                for q in p { w.f32(Float(q.x / 10)); w.f32(Float(q.y / 10)); w.f32(Float(q.z / 10)) }
                continue
            }
            let ints = p.map { q in [Int((Float(q.x / 10) * precision).rounded()), Int((Float(q.y / 10) * precision).rounded()), Int((Float(q.z / 10) * precision).rounded())] }
            var minInt = [Int.max, Int.max, Int.max], maxInt = [Int.min, Int.min, Int.min]
            for c in ints { for d in 0..<3 { minInt[d] = min(minInt[d], c[d]); maxInt[d] = max(maxInt[d], c[d]) } }
            let sizeInt = (0..<3).map { maxInt[$0] - minInt[$0] + 1 }
            let bitSize = sizeOfInts(sizeInt)
            let smallIdx = 14                                  // magicInts[14] = 25: offsets within ±12 units
            let smallNum = magicInts[smallIdx] / 2
            w.f32(precision)
            for d in 0..<3 { w.i32(minInt[d]) }
            for d in 0..<3 { w.i32(maxInt[d]) }
            w.i32(smallIdx)
            var bw = BitWriter()
            var i = 0
            var run = 0
            while i < ints.count {
                // A run: atom i+1 in full, then atom i relative to it (the swap), then i+2, i+3… each relative to the
                // atom sent before it, while the offsets stay small.
                func close(_ a: [Int], _ b: [Int]) -> Bool { (0..<3).allSatisfy { abs(b[$0] - a[$0]) < smallNum } }
                var order: [[Int]] = []
                if i + 1 < ints.count, close(ints[i], ints[i + 1]) {
                    order = [ints[i]]
                    var prev = ints[i], j = i + 2
                    while order.count < 8, j < ints.count, close(prev, ints[j]) { order.append(ints[j]); prev = ints[j]; j += 1 }
                }
                let n = order.count
                let big = n > 0 ? ints[i + 1] : ints[i]
                bw.sendInts(bitSize, sizeInt, (0..<3).map { big[$0] - minInt[$0] })
                let newRun = 3 * n
                if newRun != run { bw.send(1, 1); bw.send(5, newRun + 1); run = newRun } else { bw.send(1, 0) }
                var prev = big
                for c in order {
                    bw.sendInts(smallIdx, [magicInts[smallIdx], magicInts[smallIdx], magicInts[smallIdx]], (0..<3).map { c[$0] - prev[$0] + smallNum })
                    prev = c
                }
                i += n > 0 ? n + 1 : 1
            }
            bw.flush()
            w.i32(bw.bytes.count)
            w.data.append(contentsOf: bw.bytes)
            for _ in 0..<((4 - bw.bytes.count % 4) % 4) { w.data.append(0) }
        }
        return w.data
    }
}

// MARK: - TRR

/// GROMACS TRR: full-precision XDR frames (box, coordinates, optional velocities and forces).
public enum TRRFormat {
    public static func read(_ data: Data, every: Int = 1, maxFrames: Int = .max) throws -> MDTrajectory {
        var r = ByteReader(data)
        var traj: MDTrajectory?
        var k = 0
        while r.remaining >= 4 && (traj?.frameCount ?? 0) < maxFrames {
            do {
                guard try r.i32() == 1993 else { throw MDFormatError.bad("not a TRR file (bad magic number in frame \(k + 1))") }
                _ = try r.i32()                                  // version string length incl. terminator
                let slen = try r.i32()
                try r.skip((slen + 3) / 4 * 4)
                var sz: [Int] = []
                for _ in 0..<13 { sz.append(try r.i32()) }      // ir e box vir pres top sym x v f natoms step nre
                let (boxSize, virSize, presSize, xSize, vSize, fSize, natoms) = (sz[2], sz[3], sz[4], sz[7], sz[8], sz[9], sz[10])
                try r.skip(sz[0] + sz[1] + sz[5] + sz[6])
                guard natoms > 0, natoms < 500_000_000 else { throw MDFormatError.bad("TRR frame with no atoms") }
                let dbl = boxSize == 72 || (xSize > 0 && xSize == natoms * 24) || (vSize > 0 && vSize == natoms * 24)
                let time = dbl ? try r.f64() : Double(try r.f32())
                _ = dbl ? try r.f64() : Double(try r.f32())     // lambda
                func vec(_ n: Int) throws -> [Float] { try (0..<n).map { _ in dbl ? Float(try r.f64()) : try r.f32() } }
                let box = boxSize > 0 ? try vec(9) : []
                try r.skip(virSize + presSize)
                if traj == nil { traj = MDTrajectory(atomCount: natoms, stride: every) }
                guard natoms == traj!.atomCount else { throw MDFormatError.bad("atom count changes in frame \(k + 1)") }
                if xSize > 0 {
                    guard xSize == natoms * (dbl ? 24 : 12) else { throw MDFormatError.bad("TRR coordinate block doesn't match \(natoms) atoms in frame \(k + 1)") }
                    guard xSize <= r.remaining else { throw MDFormatError.endOfFile }
                    let keep = k % max(1, every) == 0
                    if keep { traj!.append(try vec(3 * natoms).map { $0 * 10 }, time: time, box: gmxBox(box)) } else { try r.skip(xSize) }
                    k += 1
                }
                try r.skip(vSize + fSize)
            } catch MDFormatError.endOfFile where (traj?.frameCount ?? 0) > 0 {
                traj!.cut = true
                break
            }
        }
        guard let t = traj, t.frameCount > 0 else { throw MDFormatError.bad("the TRR file has no coordinates") }
        return t
    }

    public static func atomCount(_ data: Data) -> Int? {
        var r = ByteReader(data)
        guard (try? r.i32()) == 1993, (try? r.i32()) != nil, let slen = try? r.i32(), (try? r.skip((slen + 3) / 4 * 4)) != nil else { return nil }
        var sz: [Int] = []
        for _ in 0..<11 { guard let v = try? r.i32() else { return nil }; sz.append(v) }
        return sz[10] > 0 ? sz[10] : nil
    }

    static func write(_ t: MDTrajectory) -> Data {
        var w = ByteWriter()
        for f in 0..<t.frameCount {
            let n = t.atomCount
            w.i32(1993); w.i32(13); w.i32(12); w.data.append(contentsOf: Array("GMX_trn_file".utf8))
            for v in [0, 0, 36, 0, 0, 0, 0, n * 12, 0, 0, n, f, 0] { w.i32(v) }
            w.f32(Float(t.time(f) ?? Double(f))); w.f32(0)
            let b = t.box(f)
            for v in [b?.a, b?.b, b?.c] { for d in 0..<3 { w.f32(Float((v?[d] ?? 0) / 10)) } }
            for q in t.positions(f) { w.f32(Float(q.x / 10)); w.f32(Float(q.y / 10)); w.f32(Float(q.z / 10)) }
        }
        return w.data
    }
}

// MARK: - DCD

/// CHARMM / NAMD / OpenMM / X-PLOR DCD: Fortran unformatted records, either byte order.
public enum DCDFormat {
    struct Header { var natoms: Int; var frames: Int; var hasCell: Bool; var has4D: Bool; var charmm: Bool; var start: Int; var interval: Int; var delta: Double; var bigEndian: Bool; var dataStart: Int; var fixed: Int }

    /// `fileSize`: of the whole file, when `data` is only its beginning.
    static func header(_ data: Data, fileSize: Int? = nil) throws -> Header {
        var r = ByteReader(data, bigEndian: false)
        var first = try r.i32()
        if first != 84 { r = ByteReader(data, bigEndian: true); first = try r.i32() }
        guard first == 84, try r.bytes(4) == Data("CORD".utf8) else { throw MDFormatError.bad("not a DCD file") }
        var ic: [Int] = []
        for _ in 0..<20 { ic.append(try r.i32()) }
        guard try r.i32() == 84 else { throw MDFormatError.bad("bad DCD header") }
        let charmm = ic[19] != 0
        // DELTA (icntrl[9]) is a float in CHARMM files.
        var delta = 0.0
        data.withUnsafeBytes { raw in
            let v = raw.loadUnaligned(fromByteOffset: 8 + 9 * 4, as: UInt32.self)
            delta = Double(Float(bitPattern: r.bigEndian ? UInt32(bigEndian: v) : UInt32(littleEndian: v)))
        }
        let tl = try r.i32()
        try r.skip(tl)
        guard try r.i32() == tl else { throw MDFormatError.bad("bad DCD title block") }
        guard try r.i32() == 4 else { throw MDFormatError.bad("bad DCD atom-count block") }
        let natoms = try r.i32()
        _ = try r.i32()
        // A frame holds 12 bytes per atom: an atom count that can't fit is a damaged header.
        guard natoms > 0, natoms <= (fileSize ?? data.count) / 12 else { throw MDFormatError.bad("bad DCD atom count \(natoms)") }
        let fixed = ic[8]
        if fixed > 0 {
            let len = try r.i32(); try r.skip(len); _ = try r.i32()
        }
        return Header(natoms: natoms, frames: ic[0], hasCell: charmm && ic[10] != 0, has4D: charmm && ic[11] != 0, charmm: charmm,
                      start: ic[1], interval: max(1, ic[2]), delta: delta, bigEndian: r.bigEndian, dataStart: r.pos, fixed: fixed)
    }

    public static func atomCount(_ data: Data, fileSize: Int? = nil) -> Int? { (try? header(data, fileSize: fileSize))?.natoms }

    public static func read(_ data: Data, every: Int = 1, maxFrames: Int = .max) throws -> MDTrajectory {
        let h = try header(data)
        guard h.fixed == 0 else { throw MDFormatError.bad("DCD files with fixed atoms aren't supported") }
        var r = ByteReader(data, bigEndian: h.bigEndian)
        r.pos = h.dataStart
        var t = MDTrajectory(atomCount: h.natoms, stride: every)
        let n = h.natoms
        var k = 0
        func record(_ expect: Int) throws { guard try r.i32() == expect else { throw MDFormatError.bad("bad DCD frame record in frame \(k + 1)") } }
        while r.remaining >= 4 && t.frameCount < maxFrames {
            do {
                var cell: UnitCell?
                var centreCell = false
                if h.hasCell {
                    try record(48)
                    let v = try (0..<6).map { _ in try r.f64() }    // A, γ, B, β, α, C
                    try record(48)
                    var (ga, be, al) = (v[1], v[3], v[4])
                    if [ga, be, al].allSatisfy({ abs($0) <= 1 }) { ga = acos(ga) * 180 / .pi; be = acos(be) * 180 / .pi; al = acos(al) * 180 / .pi }
                    if v[0] > 0 && v[2] > 0 && v[5] > 0 {
                        let c = UnitCell(a: v[0], b: v[2], c: v[5], alpha: al, beta: be, gamma: ga)
                        cell = c.volume > 1e-6 ? c : nil
                    }
                    centreCell = true
                }
                let keep = k % max(1, every) == 0
                if keep {
                    var xyz = [Float](repeating: 0, count: 3 * n)
                    for d in 0..<3 {
                        try record(4 * n)
                        for i in 0..<n { xyz[3 * i + d] = try r.f32() }
                        try record(4 * n)
                    }
                    let time = h.delta * Double(h.start + k * h.interval) * 0.0488882129   // AKMA time units → ps
                    // CHARMM and NAMD centre the cell on the origin, OpenMM and others start it there: put the box
                    // where the atoms are (whichever of the two the coordinates' centre is closer to).
                    if centreCell, var c = cell {
                        var mid = Vec3.zero
                        for i in 0..<n { mid += Vec3(Double(xyz[3 * i]), Double(xyz[3 * i + 1]), Double(xyz[3 * i + 2])) }
                        mid /= Double(max(1, n))
                        let half = (c.a + c.b + c.c) / 2
                        if simd_length(mid) < simd_length(mid - half) { c.origin = -half }
                        cell = c
                    }
                    t.append(xyz, time: time, box: cell)
                } else {
                    try r.skip(3 * (4 * n + 8))
                }
                if h.has4D { let len = try r.i32(); try r.skip(len + 4) }
                k += 1
            } catch MDFormatError.endOfFile where t.frameCount > 0 {
                t.cut = true
                break
            }
        }
        guard t.frameCount > 0 else { throw MDFormatError.bad("the DCD file has no frames") }
        // Many writers leave DELTA unset or in other units: times closer than 1 fs apart are not real times.
        if t.times.count > 1, t.times[1] - t.times[0] < 1e-3 { t.times = [] }
        return t
    }

    static func write(_ t: MDTrajectory) -> Data {
        var w = ByteWriter(); w.bigEndian = false
        let hasCell = t.boxes.contains { $0 != nil }
        w.i32(84); w.data.append(contentsOf: Array("CORD".utf8))
        var ic = [Int](repeating: 0, count: 20)
        ic[0] = t.frameCount; ic[1] = 0; ic[2] = 1; ic[10] = hasCell ? 1 : 0; ic[19] = 24
        for (k, v) in ic.enumerated() { if k == 9 { w.f32(Float(1 / 0.0488882129)) } else { w.i32(v) } }
        w.i32(84)
        let title = "Written by VibeView checks".padding(toLength: 80, withPad: " ", startingAt: 0)
        w.i32(84); w.i32(1); w.data.append(contentsOf: Array(title.utf8)); w.i32(84)
        w.i32(4); w.i32(t.atomCount); w.i32(4)
        for f in 0..<t.frameCount {
            if hasCell {
                let c = t.box(f) ?? UnitCell(a: Vec3(1, 0, 0), b: Vec3(0, 1, 0), c: Vec3(0, 0, 1))
                let l = c.lengths, g = c.angles
                w.i32(48); for v in [l.x, cos(g.z * .pi / 180), l.y, cos(g.y * .pi / 180), cos(g.x * .pi / 180), l.z] { w.f64(v) }; w.i32(48)
            }
            let p = t.positions(f)
            for d in 0..<3 { w.i32(4 * t.atomCount); for q in p { w.f32(Float(q[d])) }; w.i32(4 * t.atomCount) }
        }
        return w.data
    }
}

// MARK: - AMBER ASCII trajectory

/// AMBER ASCII trajectory (mdcrd / .crd / .trj): a title line, then 10F8.3 numbers per line, frame after frame,
/// each optionally followed by a box line of three numbers. Needs the atom count from the topology.
public enum AmberMdcrdFormat {
    public static func read(_ text: String, atomCount n: Int, every: Int = 1, maxFrames: Int = .max) throws -> MDTrajectory {
        guard n > 0 else { throw MDFormatError.bad("unknown atom count") }
        var t = MDTrajectory(atomCount: n, stride: every)
        let lines = splitLines(text)
        let perFrame = (3 * n + 9) / 10
        // Box lines: present if the line after the coordinates of frame 1 holds exactly 3 numbers (and 3n isn't
        // a multiple of 10 that could make it ambiguous with a full line, which wouldn't have 3 numbers anyway).
        func nums(_ s: Substring) -> [Float] {
            var out: [Float] = []
            let b = Array(s.utf8)
            var i = 0
            while i < b.count {
                let end = min(b.count, i + 8)
                let field = String(decoding: b[i..<end], as: UTF8.self).trimmingCharacters(in: .whitespaces)
                // A number narrower than its 8 columns was cut with the file.
                if !field.isEmpty { guard end - i == 8, let v = Float(field) else { return [] }; out.append(v) }
                i = end
            }
            return out
        }
        var li = 1, k = 0
        var hasBox: Bool?
        while li + perFrame <= lines.count && t.frameCount < maxFrames {
            var xyz: [Float] = []
            xyz.reserveCapacity(3 * n)
            for j in 0..<perFrame { xyz += nums(lines[li + j]) }
            if xyz.count < 3 * n {
                if xyz.isEmpty && lines[li...].allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { break }
                if t.frameCount > 0, li + perFrame == lines.count { break }   // the file stops in this frame's last line
                throw MDFormatError.bad("AMBER trajectory frame \(k + 1) is short: \(xyz.count / 3) of \(n) atoms (wrong topology?)")
            }
            li += perFrame
            var box: UnitCell?
            if hasBox == nil { hasBox = li < lines.count && nums(lines[li]).count == 3 }
            if hasBox == true, li < lines.count {
                let b = nums(lines[li]); li += 1
                if b.count == 3 { let c = UnitCell(a: Vec3(Double(b[0]), 0, 0), b: Vec3(0, Double(b[1]), 0), c: Vec3(0, 0, Double(b[2]))); box = c.volume > 0 ? c : nil }
            }
            if k % max(1, every) == 0 { t.append(Array(xyz.prefix(3 * n)), box: box) }
            k += 1
        }
        guard t.frameCount > 0 else { throw MDFormatError.bad("no frames in the AMBER trajectory") }
        t.cut = t.frameCount < maxFrames && lines[li...].contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return t
    }
}

// MARK: - GRO

/// GROMACS GRO: a structure with residue and atom names, positions in nm, and the box; several frames in a row
/// make a trajectory.
public enum GROFormat {
    public struct Result: Sendable {
        public var molecule: Molecule
        /// Residue name and number per atom.
        public var residues: [(name: String, number: Int)]
        public var trajectory: MDTrajectory?
    }

    public static func looksLikeGRO(_ text: String) -> Bool {
        let lines = splitLines(String(text.prefix(4096)))
        guard lines.count >= 3, let n = Int(lines[1].trimmingCharacters(in: .whitespaces)), n > 0 else { return false }
        let l = Array(lines[2].utf8)
        guard l.count >= 44 else { return false }
        return Int(String(decoding: l[0..<5], as: UTF8.self).trimmingCharacters(in: .whitespaces)) != nil
            && Double(String(decoding: l[20..<28], as: UTF8.self).trimmingCharacters(in: .whitespaces)) != nil
    }

    /// Element from a GROMACS atom name and residue name ("OW" → O, "CA" in a protein → C, "NA" in residue NA → Na).
    static func element(atom: String, residue: String) -> Int {
        let name = atom.trimmingCharacters(in: .whitespaces).uppercased()
        let res = residue.trimmingCharacters(in: .whitespaces).uppercased()
        // Single-atom ion residues (CHARMM and AMBER names too).
        let ions: [String: Int] = ["NA": 11, "SOD": 11, "NA+": 11, "K": 19, "POT": 19, "K+": 19, "CL": 17, "CLA": 17, "CL-": 17,
                                   "MG": 12, "MG2+": 12, "CA": 20, "CAL": 20, "ZN": 30, "ZN2+": 30, "LI": 3, "RB": 37, "CS": 55,
                                   "F": 9, "BR": 35, "I": 53]
        if let z = ions[res], name == res || name.hasPrefix(String(res.prefix(2))) || res.hasPrefix(name) { return z }
        let letters = String(name.drop { $0.isNumber }.prefix { $0.isLetter })
        guard let c = letters.first else { return 0 }
        // Halogens and metals spelled out in ligand atom names (CL1, BR2, FE); CA/CD/NE… stay carbon/nitrogen.
        for two in ["CL", "BR", "FE", "ZN", "MG", "MN", "CU", "SE"] where letters.hasPrefix(two) {
            return IOElements.atomicNumber(exact: two) ?? 0
        }
        return IOElements.atomicNumber(exact: String(c)) ?? 0
    }

    public static func parse(_ text: String, maxFrames: Int = .max) throws -> Result {
        let lines = splitLines(text)
        var li = 0
        var first: Molecule?
        var residues: [(String, Int)] = []
        var traj: MDTrajectory?
        while li + 2 < lines.count && (traj?.frameCount ?? 0) < maxFrames {
            let title = lines[li].trimmingCharacters(in: .whitespaces)
            if title.isEmpty && lines[li...].allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { break }
            guard let n = Int(lines[li + 1].trimmingCharacters(in: .whitespaces)), n > 0 else { throw MDFormatError.bad("GRO line \(li + 2): expected the atom count") }
            // (n < lines.count first: a huge count would overflow the sum)
            guard n < lines.count, li + 2 + n < lines.count else {
                guard traj != nil else { throw MDFormatError.bad("GRO file is truncated") }
                traj!.cut = true
                break
            }
            // Field width from the distance between the decimal points of x and y (variable precision files).
            let firstLine = Array(lines[li + 2].utf8)
            var width = 8
            if firstLine.count > 21, let d1 = firstLine[20...].firstIndex(of: UInt8(ascii: ".")),
               let d2 = firstLine[(d1 + 1)...].firstIndex(of: UInt8(ascii: ".")) { width = d2 - d1 }
            var xyz = [Float](); xyz.reserveCapacity(3 * n)
            var atoms: [Atom] = []
            for j in 0..<n {
                let b = Array(lines[li + 2 + j].utf8)
                guard b.count >= 20 + 3 * width else { throw MDFormatError.bad("GRO line \(li + 3 + j) is too short") }
                func f(_ k: Int) -> Float? { Float(String(decoding: b[(20 + k * width)..<(20 + (k + 1) * width)], as: UTF8.self).trimmingCharacters(in: .whitespaces)) }
                guard let x = f(0), let y = f(1), let z = f(2) else { throw MDFormatError.bad("GRO line \(li + 3 + j): bad coordinates") }
                xyz += [x * 10, y * 10, z * 10]
                if first == nil {
                    let resNr = Int(String(decoding: b[0..<5], as: UTF8.self).trimmingCharacters(in: .whitespaces)) ?? 0
                    let resName = String(decoding: b[5..<10], as: UTF8.self).trimmingCharacters(in: .whitespaces)
                    let atomName = String(decoding: b[10..<15], as: UTF8.self).trimmingCharacters(in: .whitespaces)
                    var a = Atom(id: j, atomicNumber: element(atom: atomName, residue: resName), position: Vec3(Double(x * 10), Double(y * 10), Double(z * 10)))
                    a.label = atomName
                    atoms.append(a)
                    residues.append((resName, resNr))
                }
            }
            let boxNums = tokens(lines[li + 2 + n]).compactMap { Double($0) }
            var box: UnitCell?
            if boxNums.count >= 3 {
                let v = boxNums.count >= 9 ? boxNums : boxNums.prefix(3) + [0, 0, 0, 0, 0, 0]
                // v1(x) v2(y) v3(z) v1(y) v1(z) v2(x) v2(z) v3(x) v3(y)
                let c = UnitCell(a: Vec3(v[0], v[3], v[4]) * 10, b: Vec3(v[5], v[1], v[6]) * 10, c: Vec3(v[7], v[8], v[2]) * 10)
                box = c.volume > 1e-6 ? c : nil
            }
            var time: Double?
            if let r = title.range(of: "t=") { time = Double(title[r.upperBound...].split(separator: " ").first ?? "") }
            if first == nil {
                var m = Molecule(atoms: atoms, title: title.replacingOccurrences(of: #"\s*t=.*$"#, with: "", options: .regularExpression))
                m.cell = box
                first = m
                traj = MDTrajectory(atomCount: n)
            }
            guard n == traj!.atomCount else { throw MDFormatError.bad("atom count changes in GRO frame \(traj!.frameCount + 1)") }
            traj!.append(xyz, time: time, box: box)
            li += n + 3
        }
        guard let m = first else { throw MDFormatError.bad("empty GRO file") }
        let t = traj.flatMap { ($0.frameCount > 1) ? $0 : nil }
        return Result(molecule: m, residues: residues, trajectory: t)
    }

    /// One frame as GRO text (positions in nm, 3 decimals).
    public static func write(_ m: Molecule, residues: [(name: String, number: Int)]? = nil) -> String {
        var s = (m.title.isEmpty ? "Written by VibeView" : m.title) + "\n" + String(format: "%5d\n", m.atoms.count)
        for (i, a) in m.atoms.enumerated() {
            let r = residues.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? ("MOL", 1)
            let name = a.label ?? (IOElements.symbol(a.atomicNumber) + "\(i + 1)")
            let resName = String(r.0.prefix(5)).padding(toLength: 5, withPad: " ", startingAt: 0)
            let atomName = String(repeating: " ", count: max(0, 5 - min(5, name.count))) + String(name.prefix(5))
            s += String(format: "%5d", r.1 % 100000) + resName + atomName
                + String(format: "%5d%8.3f%8.3f%8.3f\n", (i + 1) % 100000, a.position.x / 10, a.position.y / 10, a.position.z / 10)
        }
        if let c = m.cell {
            s += String(format: "%10.5f%10.5f%10.5f%10.5f%10.5f%10.5f%10.5f%10.5f%10.5f\n",
                        c.a.x / 10, c.b.y / 10, c.c.z / 10, c.a.y / 10, c.a.z / 10, c.b.x / 10, c.b.z / 10, c.c.x / 10, c.c.y / 10)
        } else {
            s += "   0.00000   0.00000   0.00000\n"
        }
        return s
    }
}

// MARK: - Loading a trajectory

public enum MDTrajectoryLoader {
    /// Atom count stated by the trajectory file, when it has one (mdcrd doesn't).
    public static func atomCount(url: URL) -> Int? {
        guard let f = MDTrajectoryFormat.forExtension(url.pathExtension),
              let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let head = (try? h.read(upToCount: 4096)) ?? Data()
        switch f {
        case .xtc: return XTCFormat.atomCount(head)
        case .trr: return TRRFormat.atomCount(head)
        case .dcd: return DCDFormat.atomCount(head, fileSize: (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize)
        case .mdcrd: return nil
        }
    }

    /// Reads a trajectory for a topology of `atoms` atoms, keeping every `every`-th frame.
    public static func read(url: URL, atoms: Int, every: Int = 1, maxFrames: Int = .max) throws -> MDTrajectory {
        guard let f = MDTrajectoryFormat.forExtension(url.pathExtension) else { throw MDFormatError.bad("not a trajectory file") }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var t: MDTrajectory
        switch f {
        case .xtc: t = try XTCFormat.read(data, every: every, maxFrames: maxFrames)
        case .trr: t = try TRRFormat.read(data, every: every, maxFrames: maxFrames)
        case .dcd: t = try DCDFormat.read(data, every: every, maxFrames: maxFrames)
        case .mdcrd: t = try AmberMdcrdFormat.read(String(decoding: data, as: UTF8.self), atomCount: atoms, every: every, maxFrames: maxFrames)
        }
        guard t.atomCount == atoms else { throw MDFormatError.atomCount(file: t.atomCount, topology: atoms) }
        t.sourcePath = url.path
        return t
    }

    /// A stride that keeps the coordinates under `budget` bytes, estimated from the file size.
    public static func suggestedStride(url: URL, atoms: Int, budget: Int = 1 << 30) -> Int {
        guard atoms > 0, let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return 1 }
        let f = MDTrajectoryFormat.forExtension(url.pathExtension)
        // Bytes per frame on disk: XTC compresses roughly 3–4×, mdcrd text is ~2.7 bytes per value.
        let onDisk: Double = switch f { case .xtc?: Double(atoms) * 4; case .mdcrd?: Double(atoms) * 24; default: Double(atoms) * 12 }
        let frames = Double(size) / max(1, onDisk)
        let bytes = frames * Double(atoms) * 12
        return max(1, Int((bytes / Double(budget)).rounded(.up)))
    }

    /// The structure file that describes the atoms of `trajectory`: a same-named PDB/GRO/mmCIF next to it, else
    /// any structure in that folder with the same atom count (GRO and PDB first).
    public static func findTopology(for trajectory: URL) -> URL? {
        let dir = trajectory.deletingLastPathComponent()
        let stem = trajectory.deletingPathExtension().lastPathComponent
        let exts = ["gro", "pdb", "cif", "mmcif", "ent"]
        let fm = FileManager.default
        for e in exts {
            let u = dir.appendingPathComponent(stem).appendingPathExtension(e)
            if fm.fileExists(atPath: u.path) { return u }
        }
        let want = atomCount(url: trajectory)
        let candidates = (FolderListing.items(in: dir) ?? []).filter { !$0.isFolder }.map(\.url).filter { exts.contains($0.pathExtension.lowercased()) }
            .sorted { (exts.firstIndex(of: $0.pathExtension.lowercased()) ?? 9, $0.lastPathComponent) < (exts.firstIndex(of: $1.pathExtension.lowercased()) ?? 9, $1.lastPathComponent) }
        guard let want else { return candidates.count == 1 ? candidates[0] : nil }
        for u in candidates where structureAtomCount(u) == want { return u }
        return nil
    }

    /// Atom count of a structure file: GRO header, ATOM/HETATM records of the first PDB model, or the first model of an mmCIF
    /// file; nil for other formats.
    public static func structureAtomCount(_ url: URL) -> Int? {
        switch url.pathExtension.lowercased() {
        case "gro":
            guard let h = try? FileHandle(forReadingFrom: url), let d = try? h.read(upToCount: 512) else { return nil }
            try? h.close()
            let lines = splitLines(String(decoding: d, as: UTF8.self))   // CRLF files too
            return lines.count > 1 ? Int(lines[1].trimmingCharacters(in: .whitespaces)) : nil
        case "pdb", "ent":
            guard let text = try? readText(url) else { return nil }
            var n = 0
            for line in splitLines(text) {   // "\r\n" is one Character: split(separator: "\n") would miss CRLF lines
                if line.hasPrefix("ENDMDL") { break }
                if line.hasPrefix("ATOM  ") || line.hasPrefix("HETATM") { n += 1 }
            }
            return n
        case "cif", "mmcif":
            guard let text = try? readText(url), MMCIFFormat.looksLikeMMCIF(text) else { return nil }
            return (try? MMCIFFormat.parse(text))?.pdb.models.first?.atoms.count
        default:
            return nil
        }
    }
}
