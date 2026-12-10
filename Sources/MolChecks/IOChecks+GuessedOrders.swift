import Foundation
import MolCore
@testable import MolIO

// Bond orders for readers that join atoms by distance (ORCA outputs, inputs, Hessians): GuessedBondOrders.swift.

extension Checks {
    static let ioGuessedOrders: [Check] = [
        Check("io.orders.orcaFilesGetDoubleBonds") {
            // Formaldehyde: C=O must come out double from the output, the Hessian and the input.
            for name in ["h2co_optfreq.out", "h2co_optfreq.hess", "h2co_optfreq.inp"] {
                let f = try MolecularFileLoader.load(url: testDataURL("io/orca/" + name))
                let m = try unwrap(f.molecules.last, name)
                let co = m.bonds.first { b in Set([m.atoms[b.a].atomicNumber, m.atoms[b.b].atomicNumber]) == [6, 8] }
                try expect(f.format.guessesConnectivity && co?.order == .double, "\(name): C–O \(String(describing: co?.order))")
            }
        },
        Check("io.orders.orcaStepsShareOrders") {
            let f = try MolecularFileLoader.load(url: testDataURL("io/orca/h2co_optfreq.out"))
            let steps = try unwrap(f.result?.steps, "steps")
            try expect(steps.count > 1, "\(steps.count) steps")
            try expect(steps.allSatisfy { $0.bonds.contains { $0.order == .double } }, "every step has its C=O")
        },
        Check("io.orders.statedOrdersKept") {
            // A molfile states its orders: an all-single structure stays single, a stated double is not touched.
            var m = try unwrap(try MDLMolFormat.parse(String(contentsOf: testDataURL("io/mol_ethanol.mol"), encoding: .utf8)).first?.molecule, "ethanol")
            let before = m.bonds.map(\.order)
            GuessedBondOrders.perceive(&m)
            try expect(m.bonds.map(\.order) == before, "ethanol unchanged")
            try expect(!MoleculeFileFormat.mol.guessesConnectivity && !MoleculeFileFormat.xyz.guessesConnectivity)
        },
    ]
}

fileprivate func unwrap<T>(_ v: T?, _ what: String) throws -> T {
    guard let v else { throw CheckFailure(description: "missing \(what)") }
    return v
}
