import Foundation
import simd
import MolCore
import MolAnalysis

// Protein residue focus and symmetry elements for the OpenGL renderer. The logic (neighbours, contacts, element
// shapes) is shared with the SceneKit renderer: ResidueFocusModel.swift and SymmetryOverlayModel.swift.

extension MoleculeRenderer {
    // MARK: Residues and focus

    /// Residue lookup over the current molecule, records and perceived protein.
    var residueContext: ResidueContext {
        ResidueContext(molecule: molecule, records: proteinRecords, protein: protein)
    }

    /// Residue identity of atom `i` (PDB/mmCIF records, else the perceived protein residues).
    public func residueTag(of i: Int) -> ResidueTag? { residueContext.residueTag(of: i) }

    /// Compute the focus around the residue containing atom `i` (see `ResidueContext.makeFocus`).
    public func makeFocus(atom i: Int, radius: Double = 4.0) -> ResidueFocus? {
        if options.style == .cartoon { proteinStructure() }
        return residueContext.makeFocus(atom: i, radius: radius)
    }

    /// Focus on the residue containing atom `i`: show it and its neighbours explicitly, draw contacts, and fly the
    /// camera in. Returns the focus (nil if nothing to focus).
    @discardableResult
    public func focus(onAtom i: Int, animated: Bool = true) -> ResidueFocus? {
        guard let f = makeFocus(atom: i) else { return nil }
        focus = f
        let fr = ResidueFocusMath.framing(f, molecule: molecule)
        camera.fit(center: fr.center, radius: fr.radius, animated: animated)
        return f
    }

    public func clearFocus() { if focus != nil { focus = nil } }

    /// CA atom of the cartoon residue drawn under a view point (within 22 points of its CA, front-most first).
    public func ribbonResidue(at p: CGPoint) -> Int? {
        guard options.style == .cartoon, let prot = protein, prot.atomCount == molecule.atoms.count else { return nil }
        return ResidueFocusMath.ribbonResidue(protein: prot, molecule: molecule, at: p) { [self] q in
            self.project(q).map { ($0.point, $0.depth) }
        }
    }

    /// The cartoon atom mask with water spheres and the focus applied.
    func cartoonMask(_ p: ProteinStructure) -> AtomVisibilityMask {
        let base = CartoonLayerBuilder.mask(p, atomCount: molecule.atoms.count, hideWater: options.cartoonHidesWater,
                                            atomicNumbers: molecule.atoms.map(\.atomicNumber))
        return ResidueFocusMath.applyFocus(focus, to: base, molecule: molecule, protein: p, showHydrogens: options.showHydrogens)
    }

    /// Hover tooltip with the residue named (proteins).
    func residueNamedTooltip(_ t: HoverTooltip) -> HoverTooltip {
        guard case .atom(let i) = hovered, i < molecule.atoms.count, let tag = residueTag(of: i) else { return t }
        var t = t
        ResidueFocusMath.nameResidue(&t, tag: tag, atomicNumber: molecule.atoms[i].atomicNumber)
        return t
    }

    // MARK: Scene data

    /// Unlit cylinders: dashed focus contacts, symmetry axes and plane rims.
    func focusSymmetryLines() -> [Float] {
        var out: [Float] = []
        if let f = focus {
            let c = linearRGBA(ResidueFocus.contactColor)
            for s in ResidueFocusMath.contactSegments(f, molecule: molecule, options: options) {
                SceneData.appendCylinder(&out, s.start, s.end, s.radius, c)
            }
        }
        for shape in symmetryOverlay?.shapes() ?? [] {
            switch shape {
            case let .rod(start, end, radius, color, _):
                SceneData.appendCylinder(&out, start, end, radius, linearRGBA(color))
            case let .ring(center, normal, radius, pipe, color, _):
                let n = simd_normalize(normal)
                let u = RenderMath.perpendicular(to: n), v = simd_cross(n, u)
                let segs = 96
                let col = linearRGBA(color)
                for k in 0..<segs {
                    let a0 = Double(k) / Double(segs) * 2 * .pi, a1 = Double(k + 1) / Double(segs) * 2 * .pi
                    SceneData.appendCylinder(&out, center + (u * cos(a0) + v * sin(a0)) * radius,
                                             center + (u * cos(a1) + v * sin(a1)) * radius, pipe, col)
                }
            case .sphere, .disc: break
            }
        }
        return out
    }

    /// Unlit meshes (position, normal, colour): symmetry plane discs (translucent) and sphere markers.
    func focusSymmetryPlanes() -> (vertices: [Float], indices: [UInt32]) {
        var v: [Float] = [], idx: [UInt32] = []
        func vertex(_ p: Vec3, _ n: Vec3, _ c: SIMD4<Float>) {
            v += [Float(p.x), Float(p.y), Float(p.z), Float(n.x), Float(n.y), Float(n.z), c.x, c.y, c.z, c.w]
        }
        for shape in symmetryOverlay?.shapes() ?? [] {
            switch shape {
            case let .disc(center, normal, radius, _, color, alpha):
                let n = simd_normalize(normal)
                let u = RenderMath.perpendicular(to: n), w = simd_cross(n, u)
                var c = linearRGBA(color); c.w = Float(alpha)
                let segs = radius > 1 ? 96 : 32
                let base = UInt32(v.count / 10)
                vertex(center, n, c)
                for k in 0...segs {
                    let a = Double(k) / Double(segs) * 2 * .pi
                    vertex(center + (u * cos(a) + w * sin(a)) * radius, n, c)
                }
                for k in 0..<UInt32(segs) { idx += [base, base + 1 + k, base + 2 + k] }
            case let .sphere(center, radius, color, alpha):
                var c = linearRGBA(color); c.w = Float(alpha)
                let rings = 10, sectors = 16
                let base = UInt32(v.count / 10)
                for i in 0...rings {
                    let th = Double(i) / Double(rings) * .pi
                    for j in 0...sectors {
                        let ph = Double(j) / Double(sectors) * 2 * .pi
                        let n = Vec3(sin(th) * cos(ph), cos(th), sin(th) * sin(ph))
                        vertex(center + n * radius, n, c)
                    }
                }
                let row = UInt32(sectors + 1)
                for i in 0..<UInt32(rings) {
                    for j in 0..<UInt32(sectors) {
                        let a = base + i * row + j, b = a + row
                        idx += [a, b, a + 1, a + 1, b, b + 1]
                    }
                }
            case .rod, .ring: break
            }
        }
        return (v, idx)
    }
}
