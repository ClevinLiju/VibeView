import Foundation
import MolSIMD
import MolCore
import MolIO

// Relaxed scan / IRC energy profiles (ReactionProfile). ORCA fixtures are real ORCA runs: water_scan (6.1.1) and
// hcn_irc (7.0.0, GFN2-xTB OptTS + IRC for HCN ⇌ HNC, with its _IRC_Full_trj.xyz).

extension Checks {
    static let ioProfile: [Check] = [
        Check("io.profile.orca.scan") {
            let r = try OrcaOutput.parse(try readText(testDataURL("io/orca/water_scan.out"))).result
            guard let p = r.extras?.profile else { throw CheckFailure(description: "no profile") }
            try expect(p.kind == .scan && p.points.count == 3, "points \(p.points.count)")
            try expect(p.coordinateLabel == "O1–H2 (Å)", "label \(p.coordinateLabel)")
            try expect(p.points.map(\.coordinate) == [0.9, 0.95, 1.0])
            try expectClose(p.points[2].energy, -74.96577405, tol: 1e-8)
            // Each point carries the converged geometry of its scan step: the scanned bond has the scanned length.
            for q in p.points {
                guard let g = q.geometry else { throw CheckFailure(description: "missing geometry") }
                try expectClose(simd_length(g.atoms[0].position - g.atoms[1].position), q.coordinate, tol: 2e-3)
            }
            try expect(p.peakIndex == 0, "highest point is the shortest bond")
        },
        Check("io.profile.orca.irc") {
            let o = try OrcaOutput.parse(try readText(testDataURL("io/orca/hcn_irc.out")))
            try expect(o.ircPath.count == 26 && o.ircPath.filter(\.isTS).count == 1, "rows \(o.ircPath.count)")
            guard let p = o.result.extras?.profile else { throw CheckFailure(description: "no profile") }
            try expect(p.kind == .irc && p.points.count == 26)
            try expect(p.peakIndex == 12 && p.points[12].coordinate == 0, "TS at s = 0 (row 13)")
            try expectClose(p.points[12].energy, -5.387374, tol: 1e-9)
            try expect(p.points.first!.coordinate < 0 && p.points.last!.coordinate > 0, "reverse end negative")
            // Barriers: TS − first (HCN, the lower end) and TS − last (HNC), kcal/mol, as ORCA's dE column states.
            let b = p.barriers!
            try expectClose(b.forward, 73.225610, tol: 0.05)
            try expectClose(b.reverse, 53.204101, tol: 0.05)
            try expect(p.geometries.isEmpty, "geometries come from the companion")
            // With the companion: 26 path geometries; the TS frame has H bridging C and N.
            let f = try MolecularFileLoader.loadWithCompanions(url: testDataURL("io/orca/hcn_irc.out"))
            try expect(f.companions.contains { $0.fileName == "hcn_irc_IRC_Full_trj.xyz" && $0.used }, "\(f.companions.map { "\($0.fileName) \($0.used) \($0.note)" })")
            guard let q = f.file.result?.extras?.profile else { throw CheckFailure(description: "no merged profile") }
            try expect(q.geometries.count == 26, "geometries \(q.geometries.count)")
            let ts = q.points[12].geometry!
            let dCH = simd_length(ts.atoms[0].position - ts.atoms[2].position), dNH = simd_length(ts.atoms[1].position - ts.atoms[2].position)
            try expect(dCH > 1.0 && dCH < 1.5 && dNH > 1.0 && dNH < 1.5, "bridging H at the TS: C–H \(dCH) N–H \(dNH)")
            let r0 = q.points[0].geometry!, r1 = q.points[25].geometry!
            let ends = [simd_length(r0.atoms[0].position - r0.atoms[2].position), simd_length(r1.atoms[1].position - r1.atoms[2].position)]
            try expect(ends.allSatisfy { $0 < 1.15 }, "ends are HCN (C–H) and HNC (N–H): \(ends)")
            // Codable (sessions keep it).
            let back = try JSONDecoder().decode(ReactionProfile.self, from: try JSONEncoder().encode(q))
            try expect(back == q, "round trip")
        },
        Check("io.profile.gaussian") {
            var log = GaussianLog()
            log.ircPoints = try JSONDecoder().decode([GaussianLog.IRCPoint].self, from: Data("""
            [{"path":1,"point":0,"reactionCoordinate":0.0,"energy":-100.0},
             {"path":1,"point":1,"reactionCoordinate":0.1,"energy":-100.01},
             {"path":2,"point":1,"reactionCoordinate":0.1,"energy":-100.02}]
            """.utf8))
            let p = GaussianLog.reactionProfile(log)!
            try expect(p.kind == .irc && p.points.map(\.coordinate) == [-0.1, 0.0, 0.1] && p.peakIndex == 1)
            var s = GaussianLog()
            s.scanSummary = try JSONDecoder().decode([GaussianLog.ScanSummaryRow].self, from:
                Data(#"[{"index":1,"coordinates":[1.0],"energy":-10.0},{"index":2,"coordinates":[1.2],"energy":-10.05}]"#.utf8))
            let q = GaussianLog.reactionProfile(s)!
            try expect(q.kind == .scan && q.points.map(\.coordinate) == [1.0, 1.2])
            try expect(GaussianLog.reactionProfile(GaussianLog()) == nil)
            // Outputs without a scan or IRC have no profile.
            try expect(OrcaOutput.parse(try readText(testDataURL("io/orca/h2co_optfreq.out"))).result.extras?.profile == nil)
        },
    ]
}
