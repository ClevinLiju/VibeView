import Foundation
import MolCore
import MolIO
import MolAnalysis

/// GridProgress through the orbital evaluators and the surface service (progress bar + Cancel, 0.6.3).
extension Checks {
    static let analysisProgress: [Check] = [
        Check("analysis.progress.orbitalGrid") {
            guard let wf = try MoldenFile.read(url: testDataURL("io/orca/h2co_tddft.molden.input")).wavefunction else {
                throw CheckFailure(description: "no wavefunction")
            }
            let p = GridProgress()
            try expect(p.fraction == nil, "no fraction before the work says how much there is")
            let spec = GridSpec.adaptive(wf, quality: .draft)
            let ev = OrbitalEvaluator(wavefunction: wf)
            let coeffs = Array(wf.alpha.orbital(wf.homoIndex!))
            let g = ev.evaluateOrbitalFast(coeffs, on: spec, progress: p)
            try expect(g != nil && p.fraction == 1, "fast evaluator ends at 100 % (got \(String(describing: p.fraction)))")
            // Same values with and without progress.
            let g0 = ev.evaluateOrbitalFast(coeffs, on: spec)
            try expect(g?.values == g0?.values, "progress does not change the grid")
            // The BLAS path reports too.
            let p2 = GridProgress()
            _ = ev.evaluate(.orbital(coeffs), on: spec, progress: p2)
            try expect(p2.fraction == 1, "evaluate ends at 100 %")
            // Stages map into parts of the bar.
            let s = GridProgress()
            s.stage(from: 0.5, to: 1, units: 4); s.step(2)
            try expect(abs((s.fraction ?? 0) - 0.75) < 1e-12, "stage fraction")
        },
        Check("analysis.progress.serviceCancel") {
            guard let wf = try MoldenFile.read(url: testDataURL("io/orca/h2co_tddft.molden.input")).wavefunction else {
                throw CheckFailure(description: "no wavefunction")
            }
            let svc = OrbitalSurfaceService(wavefunction: wf)
            // Cancelled before it starts: the service throws and caches nothing.
            let p = GridProgress(); p.cancel()
            var threw = false
            do { _ = try computeRunAsync { try await svc.surfaces(OrbitalSurfaceRequest(orbital: wf.homoIndex!, quality: .normal), progress: p) } } catch { threw = true }
            try expect(threw, "a cancelled progress cancels the surface")
            let cached = try computeRunAsync { await svc.cachedBytes }
            try expect(cached == 0, "nothing cached after a cancel")
            // A normal run reports 100 %.
            let q = GridProgress()
            let r = try computeRunAsync { try await svc.surfaces(OrbitalSurfaceRequest(orbital: wf.homoIndex!, quality: .draft), progress: q) }
            try expect(!r.meshes[0].isEmpty && q.fraction == 1, "surface with progress")
        },
    ]
}
