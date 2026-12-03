import Foundation
import MolCore
import MolSIMD
import MolCommand

// analysis.symmetryElements: the detected point group's elements with their geometry, for drawing in 3D
// (windows/renderer/src/symmetry-layer.js). Axes and planes are refined to the atoms (Symmetry.displayElements).

extension Engine {
    func analysisSymmetryElements(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let tol = p.optDouble("tolerance") ?? 0.1
        guard tol > 0, tol.isFinite else { throw RPCError.badRequest("tolerance must be > 0") }
        let m = d.molecule
        let maxAtoms = p.optInt("maxAtoms") ?? 400
        if m.atoms.count > maxAtoms {
            return obj(["pointGroup": JSON.null, "tooLarge": true, "atomCount": m.atoms.count, "elements": JSON.array([])])
        }
        // Built off the request task, and the JSON is made inside the worker: SymmetryDisplay holds inline SIMD
        // values, which must not cross an async boundary (Offload.swift).
        return try await Offload.run(AsyncCapture((m, tol))) { input, _ -> JSON? in
            let (m, tol) = input.value
            let s = Symmetry.displayElements(m, tolerance: tol)
            let els: [JSON] = s.elements.enumerated().map { k, e in
                obj(["index": k, "kind": e.kind, "symbol": e.symbol, "label": e.title,
                     "order": e.order.map { JSON.number(Double($0)) } ?? JSON.null,
                     "direction": e.direction.map { JSONShapes.vec3($0) } ?? JSON.null,
                     "position": JSONShapes.vec3(s.center)])
            }
            return obj(["pointGroup": s.pointGroup, "order": s.order, "tolerance": tol,
                        "center": JSONShapes.vec3(s.center), "radius": s.radius,
                        "principalAxis": s.principalAxis.map { JSONShapes.vec3($0) } ?? JSON.null,
                        "elements": JSON.array(els)])
        }
    }
}

extension EngineCommandContext {
    /// `symmetry show|hide`: the front end draws the elements (view change `symmetry`:
    /// `{action: "show"|"hide", elements: [0-based]|null (all), tolerance}`).
    func showSymmetry(_ request: SymmetryDisplayRequest, tolerance: Double) {
        switch request {
        case .none: return
        case .showAll: symmetry = obj(["action": "show", "elements": JSON.null, "tolerance": tolerance])
        case .show(let ns): symmetry = obj(["action": "show", "elements": ns.map { $0 - 1 }, "tolerance": tolerance])
        case .hide: symmetry = obj(["action": "hide", "tolerance": tolerance])
        }
    }
}
