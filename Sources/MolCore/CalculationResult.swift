import Foundation

// SHARED CONTRACT — produced by MolIO parsers, consumed by MolAnalysis / MolRender / app.

public struct NormalMode: Sendable, Codable, Equatable {
    public var frequency: Double          // cm^-1 (negative = imaginary)
    public var irIntensity: Double        // km/mol
    public var ramanActivity: Double?
    public var symmetry: String?
    public var displacements: [Vec3]      // one per atom, Cartesian
    /// Round 2 (additive, optional): reduced mass (amu) and force constant (mDyne/Å) when printed.
    public var reducedMass: Double? = nil
    public var forceConstant: Double? = nil
    /// Rotational strength (VCD), 1e-44 esu²·cm², when printed.
    public var rotationalStrength: Double? = nil

    public init(frequency: Double, irIntensity: Double, ramanActivity: Double? = nil, symmetry: String? = nil, displacements: [Vec3]) {
        self.frequency = frequency
        self.irIntensity = irIntensity
        self.ramanActivity = ramanActivity
        self.symmetry = symmetry
        self.displacements = displacements
    }
}

public struct OrbitalInfo: Sendable, Codable, Equatable {
    public var index: Int                 // 1-based, as Gaussian prints
    public var energy: Double             // Hartree
    public var occupied: Bool
    public var spin: Spin
    /// Electrons in the orbital when the file prints a fractional value (natural orbitals); nil otherwise.
    public var occupation: Double? = nil

    public enum Spin: String, Sendable, Codable { case alpha, beta, restricted }

    public init(index: Int, energy: Double, occupied: Bool, spin: Spin = .restricted) {
        self.index = index
        self.energy = energy
        self.occupied = occupied
        self.spin = spin
    }
}

public struct ExcitedState: Sendable, Codable, Equatable {
    public var energyEV: Double
    public var wavelengthNM: Double
    public var oscillatorStrength: Double
    /// Round 2 (additive, optional): multiplicity (1 singlet, 3 triplet) and symmetry label when printed.
    public var multiplicity: Int? = nil
    public var symmetry: String? = nil
    /// Main orbital-pair amplitudes (occupied → virtual) as printed by the program, when present. Programs only
    /// print the larger ones (Gaussian |c| > 0.1, ORCA weight > 0.01), which is enough for hole/electron pictures.
    public var amplitudes: [ExcitationAmplitude]? = nil
    /// Rotatory strengths (ECD), 1e-40 erg·esu·cm/G (cgs), in the length and the velocity gauge, when printed.
    public var rotatoryLength: Double? = nil
    public var rotatoryVelocity: Double? = nil

    public init(energyEV: Double, wavelengthNM: Double, oscillatorStrength: Double) {
        self.energyEV = energyEV
        self.wavelengthNM = wavelengthNM
        self.oscillatorStrength = oscillatorStrength
    }
}

/// One occupied → virtual orbital pair of an excited state.
public struct ExcitationAmplitude: Sendable, Codable, Equatable {
    public enum Spin: String, Sendable, Codable { case alpha, beta }
    /// 1-based MO numbers (the orbital list's numbering).
    public var from: Int
    public var to: Int
    public var coefficient: Double
    /// nil for restricted calculations.
    public var spin: Spin?
    public init(from: Int, to: Int, coefficient: Double, spin: Spin? = nil) {
        self.from = from; self.to = to; self.coefficient = coefficient; self.spin = spin
    }
}

/// Volumetric data on a regular grid (cube files, computed orbitals/densities).
public struct VolumeGrid: Sendable, Codable, Equatable {
    public var origin: Vec3               // Ångström
    public var axes: [Vec3]               // 3 step vectors, Ångström
    public var counts: [Int]              // nx, ny, nz
    public var values: [Float]            // x-slowest, z-fastest (cube-file order)

    public init(origin: Vec3, axes: [Vec3], counts: [Int], values: [Float]) {
        self.origin = origin
        self.axes = axes
        self.counts = counts
        self.values = values
    }
}

public struct CalculationResult: Sendable, Codable, Equatable {
    public var steps: [Molecule] = []     // geometry per opt/scan/IRC step; last = final
    public var energies: [Double] = []    // SCF energy per step, Hartree
    public var normalModes: [NormalMode] = []
    public var orbitals: [OrbitalInfo] = []
    public var excitedStates: [ExcitedState] = []
    public var mullikenCharges: [Double] = []
    public var dipole: Vec3? = nil        // Debye
    public var routeSection: String = ""
    public var normalTermination: Bool = false
    public var volumes: [String: VolumeGrid] = [:]
    /// Round 2 (additive, optional so old JSON decodes): charges by scheme, thermochemistry,
    /// gradients, program name. See CalculationResultExtras.swift.
    public var extras: CalculationExtras? = nil
    /// NMR shieldings / spin-spin couplings when the output has them (additive, optional so old JSON decodes).
    /// See NMRData.swift.
    public var nmr: NMRData? = nil

    public init() {}

    public var finalMolecule: Molecule? { steps.last }
}
