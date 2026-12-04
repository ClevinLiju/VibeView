import Foundation

// NMR properties read from a quantum-chemistry output (additive, optional storage on `CalculationResult.nmr`, so
// results and sessions written before it existed still decode). Program-neutral: Gaussian GIAO shieldings and
// spin-spin couplings, ORCA "CHEMICAL SHIELDING SUMMARY" and SSCC summaries fill the same fields.

/// One nucleus' computed magnetic shielding (ppm).
public struct NMRNucleusShielding: Sendable, Codable, Equatable {
    /// 0-based atom index in the result's final geometry.
    public var atomIndex: Int
    /// Atomic number.
    public var element: Int
    /// Isotropic shielding σ_iso (ppm).
    public var isotropic: Double
    /// Shielding anisotropy Δσ (ppm), when the program prints it.
    public var anisotropy: Double?

    public init(atomIndex: Int, element: Int, isotropic: Double, anisotropy: Double? = nil) {
        self.atomIndex = atomIndex; self.element = element; self.isotropic = isotropic; self.anisotropy = anisotropy
    }
}

/// One indirect spin-spin coupling constant J (Hz) between two nuclei.
public struct NMRCoupling: Sendable, Codable, Equatable {
    /// 0-based atom indices, `a < b`.
    public var a: Int
    public var b: Int
    /// Total isotropic J in Hz.
    public var j: Double

    public init(a: Int, b: Int, j: Double) {
        self.a = min(a, b); self.b = max(a, b); self.j = j
    }
}

/// NMR data of a calculation: shieldings per nucleus and, when computed, J couplings.
public struct NMRData: Sendable, Codable, Equatable {
    public var shieldings: [NMRNucleusShielding] = []
    public var couplings: [NMRCoupling] = []
    /// Level of theory the shieldings were computed at, e.g. "B3LYP/def2-SVP" (nil when unknown). Reference
    /// shieldings must come from the same level for δ = σ_ref − σ to be meaningful.
    public var levelOfTheory: String?
    /// "GIAO", "CSGT", ... when stated.
    public var method: String?

    public init(shieldings: [NMRNucleusShielding] = [], couplings: [NMRCoupling] = [], levelOfTheory: String? = nil, method: String? = nil) {
        self.shieldings = shieldings; self.couplings = couplings; self.levelOfTheory = levelOfTheory; self.method = method
    }

    public var isEmpty: Bool { shieldings.isEmpty && couplings.isEmpty }
    /// Atomic numbers present, ascending.
    public var elements: [Int] { Array(Set(shieldings.map(\.element))).sorted() }

    /// J (Hz) between two atoms, nil when not computed.
    public func coupling(_ a: Int, _ b: Int) -> Double? {
        let (x, y) = (min(a, b), max(a, b))
        return couplings.first { $0.a == x && $0.b == y }?.j
    }
}
