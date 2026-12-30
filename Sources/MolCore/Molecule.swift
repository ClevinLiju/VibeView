import Foundation
import MolSIMD

// SHARED CONTRACT — owned by Lead 1 (Core). Other teams may ADD extensions in their own
// modules but must not change these signatures without coordinating via docs/CONTRACTS.md.

public typealias Vec3 = SIMD3<Double>

public struct Atom: Identifiable, Hashable, Sendable, Codable {
    public var id: Int                 // stable index within its Molecule
    /// Changing the element drops a `pseudoLabel` and an `isotope`.
    public var atomicNumber: Int { didSet { if atomicNumber != oldValue { pseudoLabel = nil; isotope = nil } } }
    public var position: Vec3          // Ångström, Cartesian
    public var charge: Double = 0      // partial charge (e.g. Mulliken), if known
    public var label: String? = nil    // e.g. Gaussian fragment / PDB atom name
    /// Display colour chosen by the user (sRGB 0...1), overriding the element colour; nil = element colour.
    /// Kept on the atom so it follows edits (deletions renumber atoms); not written to chemistry file formats.
    public var customColor: SIMD3<Double>? = nil
    /// Free text drawn in 2D instead of the element symbol ("R1", "Ar"), normally on a generic atom (atomicNumber 0).
    /// Separate from `label`, which program inputs and PDB files write. PseudoLabel.swift.
    public var pseudoLabel: String? = nil
    /// The residue of an atom built here (ResidueTag.swift); nil for structures from files, small molecules and added atoms.
    public var residue: ResidueTag? = nil

    /// Mass number of a stated isotope (2 for deuterium, 13 for carbon-13); nil = the natural mixture. Isotopes.swift.
    public var isotope: Int? = nil
    /// Share of the unit cells in which this site is occupied (crystal structures); nil: all, or not stated.
    public var occupancy: Double? = nil
    /// The alternative it belongs to in a disordered crystal structure (Disorder.swift).
    public var disorder: DisorderTag? = nil
    /// Thermal motion from a crystal structure, Å² in Cartesian axes: [Uiso] or [U11, U22, U33, U12, U13, U23] (Displacement.swift).
    public var displacement: [Double]? = nil

    public init(id: Int, atomicNumber: Int, position: Vec3) {
        self.id = id
        self.atomicNumber = atomicNumber
        self.position = position
    }
}

public enum BondOrder: Double, Codable, Sendable, CaseIterable {
    case single = 1, aromatic = 1.5, double = 2, triple = 3
}

public struct Bond: Hashable, Sendable, Codable {
    public var a: Int
    public var b: Int
    public var order: BondOrder

    public init(_ a: Int, _ b: Int, order: BondOrder = .single) {
        self.a = min(a, b)
        self.b = max(a, b)
        self.order = order
    }
}

public struct Molecule: Sendable, Codable, Equatable {
    public var atoms: [Atom] = []
    public var bonds: [Bond] = []
    public var charge: Int = 0
    public var multiplicity: Int = 1
    public var title: String = ""
    /// Periodic cell (crystals, POSCAR, extended XYZ); nil for molecules. UnitCell.swift.
    public var cell: UnitCell? = nil
    /// Biological assembly of the source file these atoms were built from (MolIO AssemblyBuilder); nil: the file's own atoms.
    public var assembly: String? = nil
    /// The alternatives of a disordered crystal structure and the atoms of those not shown (Disorder.swift).
    public var disorder: Disorder? = nil
    /// Factor applied to the coordinates of the file, which were in other units than Å (LengthUnits.swift).
    public var lengthScale: Double? = nil

    public init(atoms: [Atom] = [], bonds: [Bond] = [], charge: Int = 0, multiplicity: Int = 1, title: String = "", cell: UnitCell? = nil) {
        self.atoms = atoms
        self.bonds = bonds
        self.charge = charge
        self.multiplicity = multiplicity
        self.title = title
        self.cell = cell
    }
}

extension Molecule {
    /// Å. Grid keys, 2D drawings and file columns all work far beyond any real structure, but not at 1e300.
    public static let coordinateLimit = 1e6

    /// The first atom at an undefined position or beyond ±`coordinateLimit` (a damaged file, an edit gone wrong).
    public var firstMisplacedAtom: Int? {
        let limit = Self.coordinateLimit
        return atoms.firstIndex { a in
            let p = a.position
            return !(abs(p.x) <= limit && abs(p.y) <= limit && abs(p.z) <= limit)
        }
    }
}
