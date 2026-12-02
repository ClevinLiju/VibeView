import SwiftUI
import MolCore

/// Self-contained element display data (symbols, colours, grid layout) for the app shell.
enum ElementInfo {
    static func symbol(_ z: Int) -> String { Elements.symbol(z) }
    static func name(_ z: Int) -> String { Elements.element(z).name }
    static func rgb(_ z: Int) -> (r: Double, g: Double, b: Double) {
        let c = Elements.element(z).color
        return (c.x, c.y, c.z)
    }
    static func color(_ z: Int) -> Color { let c = rgb(z); return Color(red: c.r, green: c.g, blue: c.b) }

    /// Periodic-table category, used to tint the table (same groups and colours as the Windows port).
    enum Category: CaseIterable {
        case nonmetal, halogen, noble, alkali, alkaline, metalloid, transition, post, lanthanide, actinide
        /// Soft pastel tile colour.
        var color: Color {
            func hex(_ v: Int) -> Color { Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255) }
            switch self {
            case .nonmetal: return hex(0x6fdc5a)
            case .halogen: return hex(0xffd83d)
            case .noble: return hex(0xb79bff)
            case .alkali: return hex(0xff7b6e)
            case .alkaline: return hex(0xffad4d)
            case .metalloid: return hex(0x4fd6c8)
            case .transition: return hex(0x79a7ff)
            case .post: return hex(0xb5bdc9)
            case .lanthanide: return hex(0xff8fd2)
            case .actinide: return hex(0xe08ae8)
            }
        }
    }

    static func category(_ z: Int) -> Category {
        switch z {
        case 1, 6, 7, 8, 15, 16, 34: return .nonmetal
        case 9, 17, 35, 53, 85, 117: return .halogen
        case 2, 10, 18, 36, 54, 86, 118: return .noble
        case 3, 11, 19, 37, 55, 87: return .alkali
        case 4, 12, 20, 38, 56, 88: return .alkaline
        case 5, 14, 32, 33, 51, 52: return .metalloid
        case 57...71: return .lanthanide
        case 89...103: return .actinide
        case 21...30, 39...48, 72...80, 104...112: return .transition
        default: return .post
        }
    }

    /// (row, column) in the standard 18-column table, rows 0...6 main body; lanthanides row 8, actinides row 9.
    static func gridPosition(_ z: Int) -> (row: Int, col: Int)? {
        switch z {
        case 1: return (0, 0)
        case 2: return (0, 17)
        case 3...4: return (1, z - 3)
        case 5...10: return (1, z - 5 + 12)
        case 11...12: return (2, z - 11)
        case 13...18: return (2, z - 13 + 12)
        case 19...36: return (3, z - 19)
        case 37...54: return (4, z - 37)
        case 55...56: return (5, z - 55)
        case 57...70: return (8, z - 57 + 2)
        case 71...86: return (5, z - 71 + 2)
        case 87...88: return (6, z - 87)
        case 89...102: return (9, z - 89 + 2)
        case 103...118: return (6, z - 103 + 2)
        default: return nil
        }
    }
}

func hillFormula(_ m: Molecule) -> String { m.atoms.isEmpty ? "—" : m.formula }

/// Replacement for @State (the SwiftUI macro plugin is unavailable in this toolchain).
final class StateBox<T>: ObservableObject {
    @Published var value: T
    init(_ v: T) { value = v }
}
