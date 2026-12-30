import Foundation
import MolSIMD
import MolCore
import MolIO
import MolAnalysis

// Extrema of the potential on the density surface, partial density of states, measured against computed NMR shifts, and cube
// files written, read back and combined.

private func wave(_ path: String) throws -> Wavefunction {
    let url = testDataURL(path)
    guard let wf = try path.hasSuffix(".fchk") ? FormattedCheckpoint.read(url: url).wavefunction : MoldenFile.read(url: url).wavefunction else {
        throw CheckFailure(description: "no wavefunction in \(path)") }
    return wf
}

/// Density at one point from its definition, Σ n φ², rather than through the fields the search uses.
private func density(_ wf: Wavefunction, _ p: Vec3) -> Double {
    let x = OrbitalEvaluator(wavefunction: wf).basisValues(atBohr: [p * PhysConst.angstromToBohr])[0]
    func sum(_ set: MOCoefficients, _ n: Int) -> Double {
        (0..<n).reduce(0) { s, k in let v = zip(set.orbital(k), x).reduce(0) { $0 + $1.0 * $1.1 }; return s + v * v }
    }
    return sum(wf.alpha, wf.alphaElectrons) + sum(wf.beta ?? wf.alpha, wf.betaElectrons)
}

/// ∫ y dx by the trapezium rule.
private func area(_ y: [Double], _ x: [Double]) -> Double {
    (1..<x.count).reduce(0) { $0 + (x[$1] - x[$1 - 1]) * (y[$1] + y[$1 - 1]) / 2 }
}

private func shifts(_ sigma: [Double], reference: Double) -> NMRShiftTable {
    NMRShiftTable(shieldings: sigma.enumerated().map { NMRNucleusShielding(atomIndex: $0.offset, element: 6, isotropic: $0.element) },
                  molecule: nil, reference: [6: reference], equivalence: .none)
}

private func expectProblem(_ part: String, _ body: () throws -> Void) throws {
    do { try body() } catch let e as NMRComparison.Problem {
        try expect(e.description.contains(part), "'\(e.description)' should say '\(part)'")
        return
    }
    throw CheckFailure(description: "accepted; expected '\(part)'")
}

extension Checks {
    static let analysisFeatures: [Check] = [
        Check("analysis.extrema.water") {
            let wf = try wave("io/wfn/w3.fchk"), iso = 0.001
            guard let found = SurfaceExtrema.find(wf, isovalue: iso) else { throw CheckFailure(description: "cancelled") }
            let atoms = WavefunctionSurfaces.atomPositions(wf)
            for p in found { print(String(format: "    %@ %+.2f kcal/mol at %.3f %.3f %.3f", p.isMaximum ? "max" : "min", p.value * 627.5095, p.position.x, p.position.y, p.position.z)) }
            // Every point: on the surface, and the potential there is the one listed.
            for p in found {
                try expect(abs(density(wf, p.position) / iso - 1) < 0.01, "density \(density(wf, p.position)) at an extremum")
                try expectClose(ElectrostaticPotential.evaluate(wf, atAngstrom: [SIMD3<Float>(p.position)])[0], p.value, tol: 2e-5)
            }
            // The two hydrogens are the maxima, alike by symmetry and beyond the end of each O–H bond.
            let maxima = found.filter(\.isMaximum), minima = found.filter { !$0.isMaximum }
            for h in 1...2 {
                let u = simd_normalize(atoms[h] - atoms[0])
                try expect(maxima.contains { simd_dot(simd_normalize($0.position - atoms[h]), u) > 0.9 }, "no maximum beyond H\(h + 1)")
            }
            let top = maxima.map(\.value).sorted(by: >)
            try expect(top.count >= 2 && abs(top[0] - top[1]) < 1e-4, "the hydrogens differ: \(top)")
            // One or two minima at the oxygen, away from the hydrogens, in the mirror plane between them.
            let away = simd_normalize(atoms[0] - (atoms[1] + atoms[2]) / 2), hh = simd_normalize(atoms[2] - atoms[1])
            let low = minima.filter { $0.value < 0 }
            try expect((1...2).contains(low.count), "\(low.count) negative minima")
            for p in low {
                try expect(simd_dot(p.position - atoms[0], away) > 0, "a minimum on the side of the hydrogens")
                try expect(abs(simd_dot(p.position - atoms[0], hh)) < 0.02, "a minimum off the mirror plane")
            }
            if low.count == 2 { try expectClose(low[0].value, low[1].value, tol: 1e-4) }
            // No point of a separately meshed surface lies beyond them.
            let mesh = WavefunctionSurfaces.espMappedDensity(wf, isovalue: iso)
            let lo = Double(mesh.vertexScalars?.min() ?? 0), hi = Double(mesh.vertexScalars?.max() ?? 0)
            try expect(abs(lo - low.map(\.value).min()!) < 1e-3 && abs(hi - top[0]) < 1e-3, "mesh \(lo) … \(hi), found \(low.map(\.value)) … \(top)")
        },
        Check("analysis.extrema.sigmaHole") {
            // CF3Cl: the σ-hole is a maximum on the C–Cl axis beyond Cl, ringed by lower potential (Clark et al., J. Mol. Model. 2007, 13, 291).
            let wf = try wave("analysis/cf3cl_xtb.molden")
            guard let found = SurfaceExtrema.find(wf, isovalue: 0.001) else { throw CheckFailure(description: "cancelled") }
            let atoms = WavefunctionSurfaces.atomPositions(wf), axis = simd_normalize(atoms[1] - atoms[0])
            func offAxis(_ p: Vec3) -> Double { let d = p - atoms[1]; return simd_length(d - simd_dot(d, axis) * axis) }
            guard let hole = found.first(where: { $0.isMaximum && simd_dot($0.position - atoms[1], axis) > 1.2 && offAxis($0.position) < 0.05 }) else {
                throw CheckFailure(description: "no maximum beyond Cl: \(found)") }
            print(String(format: "    σ-hole %+.2f kcal/mol, %.2f Å beyond Cl", hole.value * 627.5095, simd_dot(hole.position - atoms[1], axis)))
            try expect(abs(density(wf, hole.position) / 0.001 - 1) < 0.01, "not on the surface")
            // The potential on the belt of the chlorine is lower.
            let side = simd_normalize(simd_cross(axis, Vec3(0.3, 0.9, 0.1)))
            var a = 1.0, b = 4.0
            for _ in 0..<40 { let m = (a + b) / 2; if density(wf, atoms[1] + m * side) > 0.001 { a = m } else { b = m } }
            let belt = ElectrostaticPotential.evaluate(wf, atAngstrom: [SIMD3<Float>(atoms[1] + a * side)])[0]
            try expect(hole.value > belt + 0.005, "σ-hole \(hole.value), belt \(belt)")
        },
        Check("analysis.dos.partial") {
            // Over the occupied levels alone the oxygen's part holds its Mulliken population, 8 + 0.361465 (io/wfn/w1.log), and
            // the hydrogens' 2 − 0.361465.
            let wf = try wave("io/wfn/w1.fchk"), table = DensityOfStates.orbitalTable(wf)
            try expect(table.count == 7 && table.filter(\.occupied).count == 5 && table.allSatisfy { $0.spin == .restricted })
            let occupied = DensityOfStates.channels(table, fwhmEV: 0.3, rangeEV: -570...0, pointCount: 20_000)
            try expect(occupied.count == 1)
            let x = occupied[0].total.points.map(\.x)
            let parts = DensityOfStates.partial(wf, channel: occupied[0], groups: [[0], [1, 2]], fwhmEV: 0.3)
            try expectClose(area(parts[0], x), 8.361465, tol: 1e-3)
            try expectClose(area(parts[1], x), 1.638535, tol: 1e-3)
            // All levels: 2 × 7 states, and the parts add up to the total everywhere.
            for (shape, tol) in [(LineShape.gaussian, 1e-3), (.lorentzian, 0.12)] {
                let c = DensityOfStates.channels(table, fwhmEV: 0.3, shape: shape, rangeEV: -700...200, pointCount: 40_000)[0]
                let e = c.total.points.map(\.x), total = c.total.points.map(\.y)
                try expectClose(area(total, e), 14, tol: tol)   // a Lorentzian keeps some of its area in the far tails
                let p = DensityOfStates.partial(wf, channel: c, groups: [[0], [1], [2]], fwhmEV: 0.3, shape: shape)
                let worst = total.indices.map { abs(p[0][$0] + p[1][$0] + p[2][$0] - total[$0]) }.max() ?? 1
                try expect(worst < 1e-6 * (total.max() ?? 1), "parts differ from the total by \(worst)")
            }
        },
        Check("analysis.dos.spin") {
            // OH: 5 α and 4 β electrons; each spin channel counts one state per orbital.
            let wf = try wave("io/wfn/w4.fchk"), n = wf.alpha.energies.count
            let c = DensityOfStates.channels(DensityOfStates.orbitalTable(wf), rangeEV: -700...200, pointCount: 40_000)
            try expect(c.map(\.spin) == [.alpha, .beta])
            for (channel, electrons) in zip(c, [5.0, 4.0]) {
                let x = channel.total.points.map(\.x)
                try expectClose(area(channel.total.points.map(\.y), x), Double(n), tol: 1e-2)
                try expectClose(area(channel.occupied.points.map(\.y), x), electrons, tol: 1e-2)
            }
        },
        Check("analysis.nmrCompare.statistics") {
            // By hand: δ = 180 − σ = 80, 120, 140 against 78, 124, 137. Deviations 2, −4, 3. Fit of computed on measured about the
            // means 113 and 113.3333: Sxx 1922, Sxy 1880, Syy 1866.6667.
            let t = shifts([100, 60, 40], reference: 180)
            let m = try NMRComparison.parse("C1 78\nC3 137.0 (1C, s)\n2 124.0", elements: [6, 6, 6])
            let c = try NMRComparison(measured: m, table: t, element: 6)
            try expect(c.pairs.map(\.atoms) == [[2], [1], [0]] && c.pairs.allSatisfy(\.assigned))
            try expectClose(c.raw.mae, 3); try expectClose(c.raw.rmsd, 3.109126, tol: 1e-5); try expectClose(c.raw.maximum, 4)
            try expectClose(c.slope ?? 0, 0.978148, tol: 1e-6); try expectClose(c.intercept ?? 0, 2.802636, tol: 1e-5)
            try expectClose(c.r2 ?? 0, 0.985135, tol: 1e-5)
            try expectClose(c.pairs[2].scaled ?? 0, (80 - 2.802636) / 0.978148, tol: 1e-4)
            // Without atoms: largest with largest, and marked so.
            let free = try NMRComparison(measured: NMRComparison.parse("124, 78, 137", elements: [6, 6, 6]), table: t, element: 6)
            try expect(free.pairs.map(\.measured) == [137, 124, 78] && free.pairs.map(\.atoms) == [[2], [1], [0]] && !free.pairs.contains(where: \.assigned))
            // Two pairs give no line, and none is made up.
            let two = try NMRComparison(measured: NMRComparison.parse("C1 78; C2 124", elements: [6, 6, 6]), table: t, element: 6)
            try expect(two.slope == nil && two.scaled == nil && two.pairs.count == 2)
        },
        Check("analysis.nmrCompare.input") {
            let z = [6, 6, 1], t = shifts([100, 60], reference: 180)
            try expect(NMRComparison.parse("H3 −0.5", elements: z) == [.init(atoms: [2], shift: -0.5)])
            try expect(NMRComparison.parse("C1,C2 128.4", elements: z) == [.init(atoms: [0, 1], shift: 128.4)])
            try expect(NMRComparison.parse("\n \n", elements: z).isEmpty)
            try expectProblem("no atom 9") { _ = try NMRComparison.parse("C9 10", elements: z) }
            try expectProblem("atom 3 is H, not C") { _ = try NMRComparison.parse("C3 10", elements: z) }
            try expectProblem("with a point") { _ = try NMRComparison.parse("128,4", elements: z) }
            try expectProblem("can't read") { _ = try NMRComparison.parse("C1 ten", elements: z) }
            try expectProblem("has no shift") { _ = try NMRComparison.parse("C1", elements: z) }
            try expectProblem("one shift for each") { _ = try NMRComparison.parse("C1 10 20", elements: z) }
            try expectProblem("without an atom") { _ = try NMRComparison(measured: [.init(atoms: [], shift: 1)], table: t, element: 6) }
            try expectProblem("no measured") { _ = try NMRComparison(measured: [], table: t, element: 6) }
            try expectProblem("reference") { _ = try NMRComparison(measured: [.init(atoms: [0], shift: 1)], table: NMRShiftTable(shieldings: [NMRNucleusShielding(atomIndex: 0, element: 6, isotropic: 1)], molecule: nil, reference: [:], equivalence: .none), element: 6) }
        },
        Check("analysis.cube.roundTrip") {
            let wf = try wave("io/wfn/w3.fchk"), eval = OrbitalEvaluator(wavefunction: wf), spec = GridSpec.adaptive(wf, quality: .normal)
            let homo = wf.alphaElectrons - 1, c = Array(wf.alpha.orbital(homo))
            guard let g = eval.evaluateOrbitalFast(c, on: spec) else { throw CheckFailure(description: "cancelled") }
            let atoms = WavefunctionSurfaces.atomPositions(wf).enumerated().map { Atom(id: $0.offset, atomicNumber: wf.atomicNumbers[$0.offset], position: $0.element) }
            let text = CubeFile(title: "water", comment: "MO", molecule: Molecule(atoms: atoms), grids: [g], orbitalIndices: [homo + 1]).write()
            // An orbital cube: a negative number of atoms, and after the atoms the number of orbitals and which.
            let lines = text.split(separator: "\n", maxSplits: 10, omittingEmptySubsequences: false).map(String.init)
            try expect(lines[2].split(separator: " ").first == "-3", "atom line '\(lines[2])'")
            try expect(lines[9].split(separator: " ") == ["1", "\(homo + 1)"], "orbital line '\(lines[9])'")
            try expect(lines[6].split(separator: " ").first == "8", "first atom '\(lines[6])'")
            let back = try CubeFile.parse(text)
            guard let r = back.grids.first, back.orbitalIndices == [homo + 1], back.molecule.atoms.count == 3 else { throw CheckFailure(description: "read back: \(back.orbitalIndices)") }
            for (a, b) in zip(atoms, back.molecule.atoms) { try expect(simd_distance(a.position, b.position) < 1e-5, "atom moved") }
            // The orbital at single points of the grid that was read, straight from the basis functions: units and order of the axes.
            let (nx, ny, nz) = (r.counts[0], r.counts[1], r.counts[2]), top = r.values.map(abs).max() ?? 0
            for (i, j, k) in [(nx / 2, ny / 3, nz / 2), (nx / 3, ny / 2, nz / 4), (nx / 2 + 3, ny / 2 + 5, nz / 2 - 4)] {
                let p = r.origin + Double(i) * r.axes[0] + Double(j) * r.axes[1] + Double(k) * r.axes[2]
                let want = zip(c, eval.basisValues(atBohr: [p * PhysConst.angstromToBohr])[0]).reduce(0) { $0 + $1.0 * $1.1 }
                try expect(abs(Double(r.values[(i * ny + j) * nz + k]) - want) < 1e-3 * Double(top), "value at \(i) \(j) \(k)")
            }
            let voxel = abs(simd_dot(r.axes[0], simd_cross(r.axes[1], r.axes[2]))) * pow(PhysConst.angstromToBohr, 3)
            try expectClose(r.values.reduce(0) { $0 + Double($1) * Double($1) } * voxel, 1, tol: 0.01)
        },
        Check("analysis.cube.numbers") {
            // The writer's own number format against the C library's.
            var rng = SystemRandomNumberGenerator()
            var v: [Float] = [0, 1, -1, 9.999995, 9.999994, 0.1, 1e-30, -1e30, 99999.95, 123456, 5e-10]
            for _ in 0..<5000 { v.append(Float.random(in: -1...1, using: &rng) * Float(pow(10, Double.random(in: -20...6, using: &rng)))) }
            let cube = CubeFile(title: "t", comment: "c", molecule: Molecule(atoms: [Atom(id: 0, atomicNumber: 1, position: .zero)]),
                                grids: [VolumeGrid(origin: .zero, axes: [Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1)], counts: [1, 1, v.count], values: v)])
            let words = cube.write().split(separator: "\n").dropFirst(7).flatMap { $0.split(separator: " ") }.map(String.init)
            try expect(words.count == v.count, "\(words.count) numbers for \(v.count)")
            for (w, x) in zip(words, v) {
                let want = String(format: "%.5E", Double(x))
                try expect(w == want || abs((Double(w) ?? .nan) - Double(want)!) <= 1.01e-5 * abs(Double(x)) && abs((Double(w) ?? .nan) - Double(x)) <= 5.1e-6 * abs(Double(x)) * 10, "\(w) for \(want)")
            }
        },
        Check("analysis.cube.arithmetic") {
            func grid(_ v: [Float], origin: Double = 0, step: Double = 0.2, counts: [Int] = [1, 2, 2]) -> VolumeGrid {
                VolumeGrid(origin: Vec3(origin, 0, 0), axes: [Vec3(step, 0, 0), Vec3(0, step, 0), Vec3(0, 0, step)], counts: counts, values: v)
            }
            let a = grid([1, 2, 3, 4]), b = grid([0.5, 1, -1, 4])
            try expect(CubeArithmetic.combine(a, 1, b, -1).values == [0.5, 1, 4, 0])
            try expect(CubeArithmetic.combine(a, 2, b, 0.5).values == [2.25, 4.5, 5.5, 10])
            try expect(CubeArithmetic.scale(a, -2).values == [-2, -4, -6, -8])
            for (other, why) in [(grid([1, 2, 3, 4], origin: 0.1), "apart"), (grid([1, 2, 3, 4], step: 0.25), "steps"), (grid([1, 2, 3, 4], counts: [2, 2, 1]), "points")] {
                do { _ = try CubeArithmetic.combine(a, 1, other, 1) } catch let e as CubeArithmetic.Mismatch {
                    try expect(e.description.contains(why), "'\(e.description)'"); continue
                }
                throw CheckFailure(description: "combined different grids (\(why))")
            }
            // Rounding of a cube file is no difference.
            try expect(CubeArithmetic.difference(a, grid([1, 2, 3, 4], origin: 0.0000005)) == nil)
        },
    ]
}
