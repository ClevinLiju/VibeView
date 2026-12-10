import Foundation
import MolIO

// Quick Look reads files through PreviewText: a size cap (Finder previews any .log or .out, however large),
// Latin-1 when the bytes aren't UTF-8, and a flag for binary files (no text fallback for those).
extension Checks {
    static let ioPreview: [Check] = [
        Check("io.previewText.capAndEncoding") {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-preview-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            func file(_ name: String, _ bytes: [UInt8]) throws -> URL {
                let u = dir.appendingPathComponent(name); try Data(bytes).write(to: u); return u
            }
            // Small UTF-8 file: all of it.
            let small = try PreviewText.read(try file("a.xyz", Array("1\nwater\nO 0 0 0\n".utf8)), maxBytes: 1000)
            try expect(small.text == "1\nwater\nO 0 0 0\n" && !small.truncated && !small.isBinary, "\(small)")
            // Latin-1 (0xC5 = Å): decoded as Latin-1, not dropped.
            let latin = try PreviewText.read(try file("b.out", Array("Bond 1.0 ".utf8) + [0xC5] + Array("\n".utf8)), maxBytes: 1000)
            try expect(latin.text == "Bond 1.0 Å\n", latin.text)
            // A cut through a multi-byte UTF-8 character must not turn the whole file into Latin-1: the text stops at
            // the last complete line before the cap.
            let utf8 = Array("first line\n".utf8) + Array("Å".utf8) + Array("ngström\n".utf8)
            let cut = try PreviewText.read(try file("c.log", utf8), maxBytes: 12)   // 12 bytes end inside "Å" (2 bytes)
            try expect(cut.truncated && cut.text == "first line\n", "\(cut)")
            // NUL bytes: binary.
            let bin = try PreviewText.read(try file("d.out", [0x01, 0x00, 0x02, 0x41]), maxBytes: 1000)
            try expect(bin.isBinary, "\(bin)")
        },
    ]
}
