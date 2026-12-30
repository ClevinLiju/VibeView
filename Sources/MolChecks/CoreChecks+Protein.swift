import Foundation
import MolSIMD
import MolCore

// Superposition by sequence (MolCore/ProteinSuperposition.swift).

/// A made-up trace: steps of about 3.8 Å that wander about.
private func trace(_ n: Int) -> [Vec3] {
    var p = Vec3.zero
    return (0..<n).map { i in
        let a = Double(i) * 1.7, b = Double(i) * 0.31
        p += 3.8 * simd_normalize(Vec3(cos(a), sin(a) + 0.4 * cos(b), 0.6 + sin(b)))
        return p
    }
}
private func moved(_ p: [Vec3]) -> [Vec3] { p.map { VecMath.rotate($0, about: Vec3(1, 2, 3), axis: Vec3(1, -1, 0.5), degrees: 73) + Vec3(5, -9, 14) } }

/// The best score by trying every alignment; a gap that begins or ends the alignment is free, any other costs 10 + 0.5 per further residue.
private func bestByHand(_ a: [Character], _ b: [Character]) -> Double {
    var best = -Double.infinity
    func go(_ i: Int, _ j: Int, _ path: [Int]) {
        if i == a.count && j == b.count {
            var s = 0.0, x = 0, y = 0, k = 0
            while k < path.count {
                if path[k] == 0 { s += Double(ProteinSuperposition.score(a[x], b[y])); x += 1; y += 1; k += 1; continue }
                var e = k
                while e < path.count && path[e] == path[k] { e += 1 }
                if k > 0 && e < path.count { s -= 10 + 0.5 * Double(e - k - 1) }
                if path[k] == 1 { x += e - k } else { y += e - k }
                k = e
            }
            best = max(best, s)
            return
        }
        if i < a.count && j < b.count { go(i + 1, j + 1, path + [0]) }
        if i < a.count { go(i + 1, j, path + [1]) }
        if j < b.count { go(i, j + 1, path + [2]) }
    }
    go(0, 0, [])
    return best
}

extension Checks {
    static let proteinSuperposition: [Check] = [
        Check("core.protein.blosum62") {
            let aa = Array("ARNDCQEGHILKMFPSTWYV")
            for a in aa { for b in aa { try expect(ProteinSuperposition.score(a, b) == ProteinSuperposition.score(b, a), "\(a)\(b)") } }
            // Values of the published table, and the property that ties all of it together: with the background frequencies of Robinson &
            // Robinson (1991) the ungapped λ of BLOSUM62 is 0.3176 (Altschul et al. 1997), that is Σ pᵢpⱼ exp(λ sᵢⱼ) = 1.
            for (p, s) in ["WW": 11, "CC": 9, "HH": 8, "PP": 7, "YY": 7, "GG": 6, "AA": 4, "LL": 4, "IV": 3, "FY": 3, "KR": 2, "DE": 2, "WC": -2, "GI": -4, "WD": -4, "AS": 1, "NH": 1, "PF": -4] {
                try expect(ProteinSuperposition.score(p.first!, p.last!) == s, "\(p)")
            }
            let f: [Character: Double] = ["A": 0.07805, "C": 0.01925, "D": 0.05364, "E": 0.06295, "F": 0.03856, "G": 0.07377, "H": 0.02199, "I": 0.05142, "K": 0.05744, "L": 0.09019,
                                          "M": 0.02243, "N": 0.04487, "P": 0.05203, "Q": 0.04264, "R": 0.05129, "S": 0.07120, "T": 0.05841, "V": 0.06441, "W": 0.01330, "Y": 0.03216]
            let sum = aa.reduce(0.0) { s, a in s + aa.reduce(0.0) { $0 + f[a]! * f[$1]! * exp(0.3176 * Double(ProteinSuperposition.score(a, $1))) } }
            try expectClose(sum, 1, tol: 0.001)
        },
        Check("core.protein.alignment") {
            var seed: UInt64 = 5
            func letter() -> Character { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Array("ACDEGHIKLPWY")[Int(seed >> 33) % 12] }
            for k in 0..<60 {
                let a = (0..<(1 + k % 5)).map { _ in letter() }, b = (0..<(1 + (k / 5) % 6)).map { _ in letter() }
                let r = ProteinSuperposition.align(a, b)!
                try expect(abs(r.score - bestByHand(a, b)) < 1e-9, "\(String(a)) \(String(b)): \(r.score), not \(bestByHand(a, b))")
                try expect(zip(r.pairs, r.pairs.dropFirst()).allSatisfy { $0.0 < $1.0 && $0.1 < $1.1 })
            }
            // A deletion is found where it is.
            let whole = Array("MKTAYIAKQRQISFVKSHFSRQLEERLGLIEVQ"), cut = Array("MKTAYIAKQRQHFSRQLEERLGLIEVQ")   // without ISFVKS
            let p = ProteinSuperposition.align(whole, cut)!.pairs
            try expect(p.count == cut.count && p.allSatisfy { whole[$0.0] == cut[$0.1] }, "\(p)")
            try expect(ProteinSuperposition.align([], cut)!.pairs.isEmpty)
        },
        Check("core.protein.fit") {
            let s = Array("MKTAYIAKQRQISFVKSHFSRQLEERLGLIEVQAPILSRVGDGTQDNLSG"), ca = trace(s.count)
            let target = [ProteinChain(id: "A", letters: s, ca: ca)]
            // The same chain without its ends, mutated in two places, turned and moved: found again exactly.
            var part = Array(s[5..<45]); part[3] = "W"; part[20] = "G"
            let k = try ProteinSuperposition.fit([ProteinChain(id: "X", letters: part, ca: moved(Array(ca[5..<45])))], onto: target)
            try expect(k.matched == 40 && k.aligned == 40 && k.rmsd < 1e-6, "\(k)")
            try expectClose(k.identity, 95, tol: 1e-9)
            for (a, b) in zip(moved(Array(ca[5..<45])), ca[5..<45]) { try expect(simd_distance(k.apply(a), b) < 1e-6) }
            // The last fifteen residues somewhere else: the other 35 decide the fit.
            var bent = ca
            for i in 35..<50 { bent[i] = VecMath.rotate(ca[i], about: ca[34], axis: Vec3(0, 1, 0), degrees: 80) }
            let d = try ProteinSuperposition.fit([ProteinChain(id: "X", letters: s, ca: moved(bent))], onto: target)
            try expect(d.aligned == 50 && d.matched >= 33 && d.matched <= 37 && d.rmsd < 0.6 && d.alignedRMSD > 3, "\(d)")
            try expect(simd_distance(d.apply(moved(bent)[3]), ca[3]) < 0.6)
            // Of several chains the one alike is taken, unless one is named.
            let other = ProteinChain(id: "B", letters: Array(s.reversed()), ca: trace(50).reversed())
            let c = try ProteinSuperposition.fit([other, ProteinChain(id: "C", letters: s, ca: moved(ca))], onto: target + [other])
            try expect((c.movingChain == "C" && c.targetChain == "A" && c.rmsd < 1e-6) || (c.movingChain == "B" && c.targetChain == "B"), "\(c)")
            let n = try ProteinSuperposition.fit([other, ProteinChain(id: "C", letters: s, ca: moved(ca))], onto: target, movingChain: "C", targetChain: "A")
            try expect(n.movingChain == "C" && n.rmsd < 1e-6)
            func message(_ f: () throws -> ProteinFit) -> String { do { _ = try f(); return "" } catch { return "\(error)" } }
            try expect(message { try ProteinSuperposition.fit([], onto: target) }.contains("the layer has no protein chain"))
            try expect(message { try ProteinSuperposition.fit(target, onto: target, movingChain: "Z") }.contains("no protein chain Z"))
            let unnamed = ProteinChain(id: "A", letters: Array(repeating: "X", count: 50), ca: ca)
            try expect(message { try ProteinSuperposition.fit([unnamed], onto: target) }.contains("no names"), message { try ProteinSuperposition.fit([unnamed], onto: target) })
        },
    ]
}
