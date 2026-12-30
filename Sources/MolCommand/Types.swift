import Foundation
import MolCore
import MolIO

/// Error raised by command handlers; the executor turns it into an error message.
public struct CommandError: Error, Equatable, CustomStringConvertible, LocalizedError, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var errorDescription: String? { message }
}

public enum MessageLevel: String, Sendable, Equatable { case info, warning, error }

public struct CommandMessage: Sendable, Equatable {
    public var level: MessageLevel
    public var text: String
    public init(_ level: MessageLevel, _ text: String) { self.level = level; self.text = text }
}

/// Machine-readable result of a command. Atom sets are 0-BASED internally.
public enum CommandValue: Sendable, Equatable {
    case number(Double, unit: String)
    case text(String)
    /// 0-based atom indices.
    case atoms(Set<Int>)
}

public struct CommandResult: Sendable, Equatable {
    public var command: String
    public var success: Bool
    public var messages: [CommandMessage]
    public var value: CommandValue?
    public init(command: String, success: Bool, messages: [CommandMessage] = [], value: CommandValue? = nil) {
        self.command = command; self.success = success; self.messages = messages; self.value = value
    }
    /// All message texts joined by newlines.
    public var text: String { messages.map(\.text).joined(separator: "\n") }
}

public enum DisplayStyleName: String, Sendable, CaseIterable { case ball, stick, spacefill, wire, cartoon }
public enum LabelKind: String, Sendable, CaseIterable { case atoms, charges }
public enum Axis: String, Sendable, CaseIterable { case x, y, z }

/// Orbital choice: `.homo(offset)` / `.lumo(offset)` are relative (`homo-2` = `.homo(-2)`, `lumo+1` = `.lumo(1)`),
/// `.index(n)` is a 1-based orbital number, `.off` hides the orbital.
public enum OrbitalSelector: Sendable, Equatable {
    case homo(Int), lumo(Int), index(Int), off

    /// Parses `homo`, `lumo`, `homo-2`, `lumo+1`, `7`, or `off` / `hide` / `none`.
    public static func parse(_ s: String) -> OrbitalSelector? {
        let t = s.lowercased().replacingOccurrences(of: " ", with: "")
        if ["off", "hide", "none"].contains(t) { return .off }
        if let n = Int(t), n >= 1 { return .index(n) }
        for (prefix, make) in [("homo", { OrbitalSelector.homo($0) }), ("lumo", { OrbitalSelector.lumo($0) })] as [(String, (Int) -> OrbitalSelector)] {
            guard t.hasPrefix(prefix) else { continue }
            let rest = t.dropFirst(prefix.count)
            if rest.isEmpty { return make(0) }
            if let n = Int(rest), rest.first == "+" || rest.first == "-" { return make(n) }
        }
        return nil
    }
}

/// How orbital surfaces are cut: a fixed |ψ| (`orbital iso 0.03`) or the share of the orbital's electron the lobes
/// enclose (`orbital iso 80%`).
public enum OrbitalIsoSetting: Sendable, Equatable {
    case value(Double), enclosed(Double)

    public static func parse(_ s: String) -> OrbitalIsoSetting? {
        let t = s.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ",", with: ".")
        if t.hasSuffix("%") {
            guard let v = Double(t.dropLast()), v >= 30, v <= 98 else { return nil }
            return .enclosed(v / 100)
        }
        guard let v = Double(t), v.isFinite, v >= 0.0005, v <= 0.5 else { return nil }
        return .value(v)
    }
}

/// Orbital display modes accepted by `orbital look`.
public enum OrbitalLookMode {
    public static let names = ["solid", "transparent", "glass", "wireframe", "points"]
}

/// RGBA colour with components in 0...1.
public struct CommandColor: Sendable, Equatable {
    public var r: Double, g: Double, b: Double, a: Double
    public init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }

    static let named: [String: (Int, Int, Int)] = [
        "red": (230, 25, 25), "green": (30, 170, 60), "blue": (40, 80, 230), "yellow": (250, 220, 40),
        "orange": (255, 140, 0), "purple": (150, 60, 190), "magenta": (230, 40, 200), "cyan": (30, 200, 220),
        "white": (255, 255, 255), "black": (0, 0, 0), "gray": (128, 128, 128), "grey": (128, 128, 128),
        "pink": (255, 150, 190), "brown": (140, 90, 40), "teal": (0, 128, 128), "gold": (212, 175, 55),
    ]
    public static var namedColors: [String] { named.keys.sorted() }

    /// Parses a colour name (`red`) or hex literal (`#rgb`, `#rrggbb`, `#rrggbbaa`; `#` optional).
    public static func parse(_ s: String) -> CommandColor? {
        var t = s.lowercased()
        if let n = named[t] { return CommandColor(r: Double(n.0) / 255, g: Double(n.1) / 255, b: Double(n.2) / 255) }
        if t.hasPrefix("#") { t.removeFirst() }
        guard t.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }   // (full-width digits count as hex digits, but not for Int(_:radix:))
        let h = Array(t)
        func v(_ a: Character, _ b: Character) -> Double { Double(Int(String([a, b]), radix: 16)!) / 255 }
        switch h.count {
        case 3: return CommandColor(r: v(h[0], h[0]), g: v(h[1], h[1]), b: v(h[2], h[2]))
        case 6: return CommandColor(r: v(h[0], h[1]), g: v(h[2], h[3]), b: v(h[4], h[5]))
        case 8: return CommandColor(r: v(h[0], h[1]), g: v(h[2], h[3]), b: v(h[4], h[5]), a: v(h[6], h[7]))
        default: return nil
        }
    }
}
