import Foundation

/// How occupied orbitals are localised (Orbitals panel ▸ Localised).
public enum LocalizationMethod: String, Codable, CaseIterable, Sendable {
    /// Intrinsic bond orbitals (Knizia 2013): IAO populations to the 4th power. The default.
    case ibo
    /// Pipek–Mezey (1989): Mulliken populations squared.
    case pipekMezey

    var title: String { switch self { case .ibo: "IBO"; case .pipekMezey: "Pipek–Mezey" } }
    var detail: String {
        switch self {
        case .ibo: "Intrinsic bond orbitals (G. Knizia, J. Chem. Theory Comput. 9, 4834 (2013)): localised on intrinsic atomic orbitals built from a minimal basis, so they barely depend on the basis set."
        case .pipekMezey: "Pipek–Mezey (J. Chem. Phys. 90, 4916 (1989)): localised on Mulliken populations; can drift with diffuse basis sets."
        }
    }

    static let key = "vibeview.orbital.localization"
    static func load() -> LocalizationMethod {
        UserDefaults.standard.string(forKey: key).flatMap(LocalizationMethod.init(rawValue:)) ?? .ibo
    }
    func save() { UserDefaults.standard.set(rawValue, forKey: Self.key) }
}
