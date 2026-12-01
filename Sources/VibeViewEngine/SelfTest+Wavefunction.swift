import Foundation

// `--selftest` checks for orbitals from AIM wavefunction files and printed MO coefficients (agent "wavefunction"):
// .wfn documents, a Gaussian log with pop=full + gfinput, partial (pop=regular) coefficients, and the
// `noSurfacesReason` that explains missing orbitals. Inline data: Gaussian 09 HF/STO-3G water
// (TestData/io/wfn/w1.wfn and an excerpt of w1.log). With --data, the TestData fixtures are opened too.

extension SelfTest {
    static let waterWFN = #"""
 water HF/STO-3G                                         
GAUSSIAN              5 MOL ORBITALS     21 PRIMITIVES        3 NUCLEI
  O    1    (CENTRE  1)   0.00000000  0.00000000  0.22166488  CHARGE =  8.0
  H    2    (CENTRE  2)   0.00000000  1.43090063 -0.88665950  CHARGE =  1.0
  H    3    (CENTRE  3)   0.00000000 -1.43090063 -0.88665950  CHARGE =  1.0
CENTRE ASSIGNMENTS    1  1  1  1  1  1  1  1  1  1  1  1  1  1  1  2  2  2  3  3
CENTRE ASSIGNMENTS    3
TYPE ASSIGNMENTS      1  1  1  1  1  1  2  2  2  3  3  3  4  4  4  1  1  1  1  1
TYPE ASSIGNMENTS      1
EXPONENTS  0.1307093D+03 0.2380887D+02 0.6443608D+01 0.5033151D+01 0.1169596D+01
EXPONENTS  0.3803890D+00 0.5033151D+01 0.1169596D+01 0.3803890D+00 0.5033151D+01
EXPONENTS  0.1169596D+01 0.3803890D+00 0.5033151D+01 0.1169596D+01 0.3803890D+00
EXPONENTS  0.3425251D+01 0.6239137D+00 0.1688554D+00 0.3425251D+01 0.6239137D+00
EXPONENTS  0.1688554D+00
MO    1     MO 0.0        OCC NO =    2.0000000  ORB. ENERGY =  -20.241863
  0.42269884D+01  0.40881591D+01  0.12741006D+01 -0.63563211D-02  0.85020929D-02
  0.64166564D-02  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00  0.00000000D+00 -0.72748825D-02 -0.45746413D-02 -0.72470005D-03
 -0.16519978D-02 -0.15977403D-02 -0.49794587D-03 -0.16519978D-02 -0.15977403D-02
 -0.49794587D-03
MO    2     MO 0.0        OCC NO =    2.0000000  ORB. ENERGY =   -1.268162
 -0.98987318D+00 -0.95736225D+00 -0.29836800D+00 -0.19959716D+00  0.26697733D+00
  0.20149177D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00  0.00000000D+00 -0.21687273D+00 -0.13637539D+00 -0.21604153D-01
  0.43942687D-01  0.42499454D-01  0.13245223D-01  0.43942687D-01  0.42499454D-01
  0.13245223D-01
MO    3     MO 0.0        OCC NO =    2.0000000  ORB. ENERGY =   -0.617565
  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.10161241D+01
  0.63896608D+00  0.10122296D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.12325322D+00  0.11920515D+00  0.37151038D-01 -0.12325322D+00 -0.11920515D+00
 -0.37151038D-01
MO    4     MO 0.0        OCC NO =    2.0000000  ORB. ENERGY =   -0.453022
 -0.43868139D+00 -0.42427355D+00 -0.13222753D+00 -0.12851647D+00  0.17190116D+00
  0.12973637D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00  0.00000000D+00  0.13009724D+01  0.81808637D+00  0.12959863D+00
 -0.77016288D-01 -0.74486801D-01 -0.23214282D-01 -0.77016288D-01 -0.74486801D-01
 -0.23214282D-01
MO    5     MO 0.0        OCC NO =    2.0000000  ORB. ENERGY =   -0.391237
  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00  0.16754502D+01  0.10535680D+01  0.16690288D+00  0.00000000D+00
  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00
END DATA
 THE  HF ENERGY =    -74.963023163253 THE VIRIAL(-V/T)=   2.00503378
"""#

    /// Excerpt of a Gaussian 09 `#p hf/sto-3g pop=full gfinput` log: orientation, basis printout, MO coefficients.
    static let waterPopFullLog = #"""
 Entering Gaussian System, Link 0=C:\G09W\g09.exe
                         Standard orientation:                         
 ---------------------------------------------------------------------
 Center     Atomic      Atomic             Coordinates (Angstroms)
 Number     Number       Type             X           Y           Z
 ---------------------------------------------------------------------
      1          8           0        0.000000    0.000000    0.117300
      2          1           0        0.000000    0.757200   -0.469200
      3          1           0        0.000000   -0.757200   -0.469200
 ---------------------------------------------------------------------
 Rotational constants (GHZ):    820.7510136    437.3013788    285.2945967
 Leave Link  202 at Tue Dec 01 21:28:24 2026, MaxMem=   33554432 cpu:       0.0
 (Enter C:\G09W\l301.exe)
 Standard basis: STO-3G (5D, 7F)
 Ernie: Thresh=  0.10000D-02 Tol=  0.10000D-05 Strict=F.
 AO basis set in the form of general basis input (Overlap normalization):
      1 0
 S   3 1.00       0.000000000000
      0.1307093214D+03  0.1543289673D+00
      0.2380886605D+02  0.5353281423D+00
      0.6443608313D+01  0.4446345422D+00
 SP   3 1.00       0.000000000000
      0.5033151319D+01 -0.9996722919D-01  0.1559162750D+00
      0.1169596125D+01  0.3995128261D+00  0.6076837186D+00
      0.3803889600D+00  0.7001154689D+00  0.3919573931D+00
 ****
      2 0
 S   3 1.00       0.000000000000
      0.3425250914D+01  0.1543289673D+00
      0.6239137298D+00  0.5353281423D+00
      0.1688554040D+00  0.4446345422D+00
 ****
      3 0
 S   3 1.00       0.000000000000
      0.3425250914D+01  0.1543289673D+00
      0.6239137298D+00  0.5353281423D+00
      0.1688554040D+00  0.4446345422D+00
 ****

     7 basis functions,    21 primitive gaussians,     7 cartesian basis functions
     5 alpha electrons        5 beta electrons
 SCF Done:  E(RHF) =  -74.9630231633     A.U. after    7 cycles
 Alpha  occ. eigenvalues --  -20.24186  -1.26816  -0.61756  -0.45302  -0.39124
 Alpha virt. eigenvalues --    0.60517   0.74160
     Molecular Orbital Coefficients:
                           1         2         3         4         5
                        (A1)--O   (A1)--O   (B2)--O   (A1)--O   (B1)--O
     Eigenvalues --   -20.24186  -1.26816  -0.61756  -0.45302  -0.39124
   1 1   O  1S          0.99413  -0.23280   0.00000  -0.10317   0.00000
   2        2S          0.02655   0.83369   0.00000   0.53680   0.00000
   3        2PX         0.00000   0.00000   0.00000   0.00000   1.00000
   4        2PY         0.00000   0.00000   0.60648   0.00000   0.00000
   5        2PZ        -0.00434  -0.12944   0.00000   0.77649   0.00000
   6 2   H  1S         -0.00597   0.15868   0.44506  -0.27810   0.00000
   7 3   H  1S         -0.00597   0.15868  -0.44506  -0.27810   0.00000
                           6         7
                        (A1)--V   (B2)--V
     Eigenvalues --     0.60517   0.74160
   1 1   O  1S         -0.13229   0.00000
   2        2S          0.88366   0.00000
   3        2PX         0.00000   0.00000
   4        2PY         0.00000   0.99015
   5        2PZ        -0.74250   0.00000
   6 2   H  1S         -0.79670  -0.83820
   7 3   H  1S         -0.79670   0.83820
 Normal termination of Gaussian 09 at Tue Dec 01 21:28:26 2026.
"""#

    static func runWavefunction(call: Call, check: Report, err: (JSON) -> String, dataDirectory: String?) async {
        func docId(_ r: JSON) -> String { r["result"]?["docId"]?.stringValue ?? "" }

        // .wfn document: orbitals, HOMO surface, density.
        let w = await call("doc.openText", ["text": .string(waterWFN), "fileName": "water.wfn"])
        let wId = docId(w)
        check("wfn: opened with wavefunction", w["result"]?["hasWavefunction"]?.boolValue == true
              && w["result"]?["format"]?.stringValue == "aimWavefunction" && w["result"]?["atomCount"]?.intValue == 3, err(w))
        let wl = await call("analysis.orbitals", ["docId": .string(wId)])
        let levels = wl["result"]?["columns"]?.arrayValue?.first?["levels"]?.arrayValue ?? []
        check("wfn: analysis.orbitals", wl["result"]?["canDrawSurfaces"]?.boolValue == true && levels.count == 5
              && wl["result"]?["noSurfacesReason"] == .null, err(wl))
        let ws = await call("analysis.orbitalSurface", ["docId": .string(wId), "orbital": 4, "isovalue": 0.05, "quality": "draft"])
        let wm = ws["result"]?["meshes"]?.arrayValue ?? []
        check("wfn: HOMO surface", wm.count == 2 && (wm.first?["triangleCount"]?.intValue ?? 0) > 50
              && ws["result"]?["isHOMO"]?.boolValue == true, err(ws))
        let wd = await call("analysis.densitySurface", ["docId": .string(wId), "quality": "draft"])
        check("wfn: density surface", (wd["result"]?["meshes"]?.arrayValue?.first?["triangleCount"]?.intValue ?? 0) > 50, err(wd))

        // Gaussian log with pop=full + gfinput: same orbital as from the .wfn.
        let g = await call("doc.openText", ["text": .string(waterPopFullLog), "fileName": "water.log"])
        let gId = docId(g)
        check("log: pop=full gives a wavefunction", g["result"]?["hasWavefunction"]?.boolValue == true
              && g["result"]?["orbitalCount"]?.intValue == 7, err(g))
        let gl = await call("analysis.orbitals", ["docId": .string(gId)])
        check("log: analysis.orbitals", gl["result"]?["canDrawSurfaces"]?.boolValue == true
              && gl["result"]?["wavefunctionSource"]?.stringValue == "printed coefficients"
              && gl["result"]?["missingOrbitals"]?["alpha"]?.arrayValue?.isEmpty == true, err(gl))
        let gs = await call("analysis.orbitalSurface", ["docId": .string(gId), "orbital": 4, "isovalue": 0.05, "quality": "draft"])
        let gm = gs["result"]?["meshes"]?.arrayValue ?? []
        let tw = wm.first?["triangleCount"]?.intValue ?? 0, tg = gm.first?["triangleCount"]?.intValue ?? 0
        check("log: HOMO surface matches the .wfn one", gm.count == 2 && tg > 50 && abs(tg - tw) <= max(8, tw / 50),
              "\(tg) vs \(tw) triangles; \(err(gs))")
        let lumo = await call("analysis.orbitalSurface", ["docId": .string(gId), "orbital": 5, "isovalue": 0.05, "quality": "draft"])
        check("log: LUMO surface (virtuals are printed too)", (lumo["result"]?["meshes"]?.arrayValue?.count ?? 0) == 2, err(lumo))

        // Partial coefficients: drop the virtual-orbital group, as pop=regular does for larger molecules.
        var partial = waterPopFullLog.components(separatedBy: "\n")
        if let k = partial.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("6         7") }) {
            partial.removeSubrange(k..<min(k + 10, partial.count))
        }
        let p = await call("doc.openText", ["text": .string(partial.joined(separator: "\n")), "fileName": "partial.log"])
        let pId = docId(p)
        let pl = await call("analysis.orbitals", ["docId": .string(pId)])
        check("log: partial coefficients listed", pl["result"]?["missingOrbitals"]?["alpha"]?.arrayValue?.compactMap(\.intValue) == [5, 6], err(pl))
        let ps = await call("analysis.orbitalSurface", ["docId": .string(pId), "orbital": 6, "quality": "draft"])
        check("log: unprinted orbital explains pop=full", ps["error"]?["message"]?.stringValue?.contains("pop=full") == true, err(ps))
        let ph = await call("analysis.orbitalSurface", ["docId": .string(pId), "orbital": 4, "isovalue": 0.05, "quality": "draft"])
        check("log: printed orbital still drawn", (ph["result"]?["meshes"]?.arrayValue?.count ?? 0) == 2, err(ph))

        // No coefficients: the reason says what to do.
        let noMO = waterPopFullLog.components(separatedBy: "\n").filter { !$0.contains("Molecular Orbital Coefficients") }
        let n = await call("doc.openText", ["text": .string(noMO.joined(separator: "\n")), "fileName": "nomo.log"])
        let nl = await call("analysis.orbitals", ["docId": .string(docId(n))])
        let reason = nl["result"]?["noSurfacesReason"]?.stringValue ?? ""
        check("log: noSurfacesReason without coefficients", nl["result"]?["canDrawSurfaces"]?.boolValue == false
              && reason.contains("pop=full") && reason.contains(".fchk"), reason + err(nl))
        let ns = await call("analysis.orbitalSurface", ["docId": .string(docId(n)), "orbital": 4])
        check("log: orbitalSurface error carries the reason", ns["error"]?["message"]?.stringValue?.contains("pop=full") == true, err(ns))

        for k in [wId, gId, pId, docId(n)] { _ = await call("doc.close", ["docId": .string(k)]) }

        guard let dir = dataDirectory else { return }
        let base = URL(fileURLWithPath: dir)
        // Real files: a .wfx, an unrestricted .wfn, an ORCA output without PrintBasis.
        let x = base.appendingPathComponent("io/wfn/w1.wfx").path
        if FileManager.default.fileExists(atPath: x) {
            let r = await call("doc.open", ["path": .string(x)])
            check("data: .wfx opens with orbitals", r["result"]?["hasWavefunction"]?.boolValue == true, err(r))
            _ = await call("doc.close", ["docId": .string(docId(r))])
        }
        let u = base.appendingPathComponent("io/wfn/w4.wfn").path
        if FileManager.default.fileExists(atPath: u) {
            let r = await call("doc.open", ["path": .string(u)])
            check("data: UHF .wfn is unrestricted", r["result"]?["isUnrestricted"]?.boolValue == true
                  && r["result"]?["multiplicity"]?.intValue == 2, err(r))
            let s = await call("analysis.orbitalSurface", ["docId": .string(docId(r)), "orbital": 3, "spin": "beta", "quality": "draft"])
            check("data: UHF .wfn beta orbital", (s["result"]?["meshes"]?.arrayValue?.count ?? 0) == 2, err(s))
            _ = await call("doc.close", ["docId": .string(docId(r))])
        }
        let o = base.appendingPathComponent("io/orca/h2co_tddft.out").path
        if FileManager.default.fileExists(atPath: o) {
            let r = await call("doc.open", ["path": .string(o)])
            let l = await call("analysis.orbitals", ["docId": .string(docId(r))])
            let why = l["result"]?["noSurfacesReason"]?.stringValue ?? ""
            let ok = l["result"]?["canDrawSurfaces"]?.boolValue == true || (why.contains("PrintBasis") && why.contains("orca_2mkl"))
            check("data: ORCA output reason", ok, why + err(l))
            _ = await call("doc.close", ["docId": .string(docId(r))])
        }
    }
}
