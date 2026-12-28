import Foundation

// `--selftest` checks for orbitals from AIM wavefunction files and printed MO coefficients:
// .wfn documents, a Gaussian log with pop=full + gfinput, partial (pop=regular) coefficients, and the
// `noSurfacesReason` that explains missing orbitals. Inline data: HF/STO-3G water
// (TestData/io/wfn/w1.wfn and w1.log, made by a program of our own in Gaussian's layout). With --data, the TestData fixtures are opened too.

extension SelfTest {
    static let waterWFN = #"""
 water HF/STO-3G                                         
GAUSSIAN              5 MOL ORBITALS     21 PRIMITIVES        3 NUCLEI
  O    1    (CENTRE  1)   0.00000000  0.00000000  0.22298768  CHARGE =  8.0
  H    2    (CENTRE  2)   0.00000000  1.43619185 -0.89195073  CHARGE =  1.0
  H    3    (CENTRE  3)   0.00000000 -1.43619185 -0.89195073  CHARGE =  1.0
CENTRE ASSIGNMENTS    1  1  1  1  1  1  1  1  1  1  1  1  1  1  1  2  2  2  3  3
CENTRE ASSIGNMENTS    3
TYPE ASSIGNMENTS      1  1  1  1  1  1  2  2  2  3  3  3  4  4  4  1  1  1  1  1
TYPE ASSIGNMENTS      1
EXPONENTS  0.1307093D+03 0.2380887D+02 0.6443608D+01 0.5033151D+01 0.1169596D+01
EXPONENTS  0.3803890D+00 0.5033151D+01 0.1169596D+01 0.3803890D+00 0.5033151D+01
EXPONENTS  0.1169596D+01 0.3803890D+00 0.5033151D+01 0.1169596D+01 0.3803890D+00
EXPONENTS  0.3425251D+01 0.6239137D+00 0.1688554D+00 0.3425251D+01 0.6239137D+00
EXPONENTS  0.1688554D+00
MO    1     MO 0.0        OCC NO =    2.0000000  ORB. ENERGY =  -20.242557
  0.42270343D+01  0.40882035D+01  0.12741145D+01 -0.63338485D-02  0.84720341D-02
  0.63939705D-02  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00  0.00000000D+00 -0.72102370D-02 -0.45339905D-02 -0.71826027D-03
 -0.16382492D-02 -0.15844433D-02 -0.49380176D-03 -0.16382492D-02 -0.15844433D-02
 -0.49380176D-03
MO    2     MO 0.0        OCC NO =    2.0000000  ORB. ENERGY =   -1.266088
 -0.99055705D+00 -0.95802366D+00 -0.29857413D+00 -0.19997479D+00  0.26748244D+00
  0.20187299D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00  0.00000000D+00 -0.21455149D+00 -0.13491574D+00 -0.21372919D-01
  0.43853057D-01  0.42412768D-01  0.13218207D-01  0.43853057D-01  0.42412768D-01
  0.13218207D-01
MO    3     MO 0.0        OCC NO =    2.0000000  ORB. ENERGY =   -0.615064
  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.10161528D+01
  0.63898415D+00  0.10122583D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.12335290D+00  0.11930156D+00  0.37181084D-01 -0.12335290D+00 -0.11930156D+00
 -0.37181084D-01
MO    4     MO 0.0        OCC NO =    2.0000000  ORB. ENERGY =   -0.452796
 -0.43804680D+00 -0.42365979D+00 -0.13203625D+00 -0.12826637D+00  0.17156663D+00
  0.12948390D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00  0.00000000D+00  0.12987087D+01  0.81666289D+00  0.12937312D+00
 -0.77536963D-01 -0.74990375D-01 -0.23371224D-01 -0.77536963D-01 -0.74990375D-01
 -0.23371224D-01
MO    5     MO 0.0        OCC NO =    2.0000000  ORB. ENERGY =   -0.391047
  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00  0.16754502D+01  0.10535680D+01  0.16690288D+00  0.00000000D+00
  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00  0.00000000D+00
  0.00000000D+00
END DATA
 THE  HF ENERGY =    -74.963630821849 THE VIRIAL(-V/T)=   2.00517896
"""#

    /// Log in the layout of `#p hf/sto-3g pop=full gfinput`: orientation, basis printout, MO coefficients.
    static let waterPopFullLog = #"""
 Entering Gaussian System, Link 0=g09
 ******************************************
 Gaussian 09:  IA32W-G09RevA.02 11-Jun-2009
 ******************************************
 ----------------------------------------
 #p hf/sto-3g pop=full gfinput output=wfn
 ----------------------------------------
 --------------------------------------------------------------
 water HF/STO-3G (own Hartree-Fock program, not a Gaussian run)
 --------------------------------------------------------------
 Charge =  0 Multiplicity = 1
                          Input orientation:                          
 ---------------------------------------------------------------------
 Center     Atomic      Atomic             Coordinates (Angstroms)
 Number     Number       Type             X           Y           Z
 ---------------------------------------------------------------------
      1          8           0        0.000000    0.000000    0.118000
      2          1           0        0.000000    0.760000   -0.472000
      3          1           0        0.000000   -0.760000   -0.472000
 ---------------------------------------------------------------------
                         Standard orientation:                         
 ---------------------------------------------------------------------
 Center     Atomic      Atomic             Coordinates (Angstroms)
 Number     Number       Type             X           Y           Z
 ---------------------------------------------------------------------
      1          8           0        0.000000    0.000000    0.118000
      2          1           0        0.000000    0.760000   -0.472000
      3          1           0        0.000000   -0.760000   -0.472000
 ---------------------------------------------------------------------
 Standard basis: STO-3G (5D, 7F)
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
       nuclear repulsion energy         9.1482100043 Hartrees.

 SCF Done:  E(RHF) =  -74.9636308218     A.U. after    9 cycles
             -V/T =  2.0052

 **********************************************************************

            Population analysis using the SCF density.

 **********************************************************************

 Alpha  occ. eigenvalues --  -20.24256  -1.26609  -0.61506  -0.45280  -0.39105
 Alpha virt. eigenvalues --    0.60106   0.73607
     Molecular Orbital Coefficients:
                           1         2         3         4         5
                        (A1)--O   (A1)--O   (B2)--O   (A1)--O   (B1)--O
     Eigenvalues --   -20.24256  -1.26609  -0.61506  -0.45280  -0.39105
   1 1   O  1S          0.99414  -0.23297   0.00000  -0.10302   0.00000
   2        2S          0.02646   0.83527   0.00000   0.53575   0.00000
   3        2PX         0.00000   0.00000   0.00000   0.00000   1.00000
   4        2PY         0.00000   0.00000   0.60650   0.00000   0.00000
   5        2PZ        -0.00430  -0.12806   0.00000   0.77514   0.00000
   6 2   H  1S         -0.00592   0.15835   0.44542  -0.27998   0.00000
   7 3   H  1S         -0.00592   0.15835  -0.44542  -0.27998   0.00000
                           6         7
                        (A1)--V   (B2)--V
     Eigenvalues --     0.60106   0.73607
   1 1   O  1S         -0.13162   0.00000
   2        2S          0.87578   0.00000
   3        2PX         0.00000   0.00000
   4        2PY         0.00000   0.98729
   5        2PZ        -0.74292   0.00000
   6 2   H  1S         -0.79340  -0.83431
   7 3   H  1S         -0.79340   0.83431
 Mulliken atomic charges:
              1
     1  O   -0.361465
     2  H    0.180733
     3  H    0.180733
 Sum of Mulliken atomic charges =   0.00000
 Charge=              0.0000 electrons
 Dipole moment (field-independent basis, Debye):
    X=              0.0000    Y=              0.0000    Z=             -1.7204  Tot=              1.7204

 Normal termination of Gaussian 09.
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
