import Foundation
import MolCore
import MolIO

// Frozen coordinates, solvents, reaction-path options, and followed excited states in the program inputs. The
// expected text is the syntax of each manual: gaussian.com (opt, irc, td, scrf), the ORCA manual (Constrained Optimization,
// IRC, Excited State Geometry Optimization, C-PCM/SMD), Q-Chem 7.0 (9.4, 9.7, 7.3.x, 11.2.4, 11.2.9) and xtb-docs.

/// Hydrogen peroxide-like chain: 0-1 is 0.95 Å, 0-1-2 is 90°, 0-1-2-3 is 180°.
fileprivate func chain() -> Molecule {
    Molecule(atoms: [Atom(id: 0, atomicNumber: 1, position: Vec3(0.95, 0, 0)), Atom(id: 1, atomicNumber: 8, position: Vec3(0, 0, 0)),
                     Atom(id: 2, atomicNumber: 8, position: Vec3(0, 1.45, 0)), Atom(id: 3, atomicNumber: 1, position: Vec3(-0.95, 1.45, 0))])
}

fileprivate func spec(_ p: QCProgram, _ t: CalcTask) -> CalcSpec {
    var s = CalcSpec(program: p, task: t, method: p == .xtb ? "GFN2-xTB" : "B3LYP", basis: p == .xtb ? "" : "def2-SVP", molecule: chain())
    s.nprocs = 0; s.memoryMB = 0
    return s
}

fileprivate func has(_ text: String, _ parts: String...) throws { for p in parts { try expect(text.contains(p), "lacks “\(p)”:\n\(text)") } }
fileprivate func lacks(_ text: String, _ parts: String...) throws { for p in parts { try expect(!text.contains(p), "has “\(p)”:\n\(text)") } }
fileprivate func refused(_ s: CalcSpec, _ why: String) throws {
    try expect(s.validationErrors().contains { $0.contains(why) }, "expected “\(why)”: \(s.validationErrors())")
}

extension Checks {
    static let ioCalcOptions: [Check] = [
        Check("io.calcoptions.frozen") {
            func frozen(_ p: QCProgram, _ t: CalcTask) -> CalcSpec {
                var s = spec(p, t); s.frozenAtoms = [0, 3]; s.frozenCoordinates = [[1, 2], [0, 1, 2], [0, 1, 2, 3]]; return s
            }
            var t = try CalcInputWriter.write(frozen(.gaussian, .optimize))
            try has(t, "Opt(ModRedundant)", "X 1 F\nX 4 F\nB 2 3 F\nA 1 2 3 F\nD 1 2 3 4 F\n")
            try has(try CalcInputWriter.write(frozen(.gaussian, .transitionState)), "Opt(TS,CalcFC,NoEigenTest,ModRedundant)", "X 1 F")
            t = try CalcInputWriter.write(frozen(.orca, .optimize))
            try has(t, "  Constraints\n    { C 0 C }\n    { C 3 C }\n    { B 1 2 C }\n    { A 0 1 2 C }\n    { D 0 1 2 3 C }\n  end")
            t = try CalcInputWriter.write(frozen(.qchem, .optimize))
            try has(t, "$opt\nCONSTRAINT\n  stre 2 3 1.450000\n  bend 1 2 3 90.000000\n  tors 1 2 3 4 180.000000\nENDCONSTRAINT\nFIXED\n  1 XYZ\n  4 XYZ\nENDFIXED\n$end")
            let x = XTBInput.xcontrol(for: frozen(.xtb, .optimize)) ?? ""
            try expect(x == "$fix\n  atoms: 1,4\n$constrain\n  force constant=0.5\n  distance: 2,3,auto\n  angle: 1,2,3,auto\n  dihedral: 1,2,3,4,auto\n$end\n", x)
            // The scanned coordinate is xtb's first constraint, which $scan counts from 1.
            var sc = frozen(.xtb, .scan); sc.frozenAtoms = []; sc.frozenCoordinates = [[1, 2]]
            sc.scan = SpecScan(atoms: [0, 1], start: 0.9, end: 1.1, steps: 3)
            try has(XTBInput.xcontrol(for: sc) ?? "", "distance: 1,2,auto\n  distance: 2,3,auto\n$scan\n  1: 0.9")
            // Nothing moves: nothing is written.
            for task in [CalcTask.energy, .frequencies, .gradient, .irc] {
                try lacks(try CalcInputWriter.write(frozen(.gaussian, task)), "X 1 F", "ModRedundant")
                try lacks(try CalcInputWriter.write(frozen(.orca, task)), "Constraints")
                try lacks(try CalcInputWriter.write(frozen(.qchem, task)), "$opt")
            }
            var bad = spec(.orca, .optimize); bad.frozenCoordinates = [[0]]; try refused(bad, "2, 3 or 4")
            bad.frozenCoordinates = [[0, 0]]; try refused(bad, "different atoms")
            bad.frozenCoordinates = [[0, 9]]; try refused(bad, "out of range")
            bad.frozenCoordinates = []; bad.frozenAtoms = [0, 1, 2, 3]; try refused(bad, "every atom is frozen")
        },
        Check("io.calcoptions.solvents") {
            // Entries the manuals list, in their spelling.
            func name(_ s: String, _ p: QCProgram, _ m: SolvationModel) -> String? { CalcSolvents.match(s, p, m)?.name }
            try expect(name("dmf", .gaussian, .smd) == "n,n-DiMethylFormamide" && name("DCM", .gaussian, .pcm) == "Dichloromethane"
                       && name("thf", .gaussian, .pcm) == "TetraHydroFuran" && name("hexane", .gaussian, .pcm) == "n-Hexane", "Gaussian")
            try expectClose(CalcSolvents.match("water", .gaussian, .pcm)?.epsilon ?? 0, 78.3553, tol: 1e-9)
            try expect(name("DiMethylSulfoxide", .qchem, .smd) == "DMSO" && name("chloroform", .qchem, .smd) == "trichloromethane"
                       && name("TetraHydroFuran", .qchem, .pcm) == "tetrahydrofuran" && name("1-hexanol", .qchem, .smd) == "1hexanol", "Q-Chem")
            try expect(name("Acetonitrile", .orca, .smd) == "acetonitrile" && name("AceticAcid", .orca, .cpcm) == "aceticacid", "ORCA")
            try expect(name("phenol", .orca, .smd) == nil && name("phenol", .orca, .cpcm) == "phenol", "ORCA's SMD has no phenol")
            try expect(name("Dichloromethane", .xtb, .alpb) == "ch2cl2" && name("n-hexane", .xtb, .alpb) == "hexane" && name("hexane", .xtb, .gbsa) == "n-hexane", "xtb")
            try expect(CalcSolvents.match("dmf", .xtb, .gbsa, method: "GFN1-xTB") == nil && name("ethanol", .xtb, .gbsa) == nil, "GBSA")
            try expect(name("unobtainium", .gaussian, .pcm) == nil && name("", .orca, .cpcm) == nil)
            try expect(CalcSolvents.names(.gaussian, .smd).count > 175 && CalcSolvents.names(.orca, .smd).count == 179 && CalcSolvents.names(.qchem, .smd).count > 170)
            for p in QCProgram.allCases { for m in SolvationModel.allCases {
                let n = CalcSolvents.names(p, m).map { $0.name.lowercased() }
                try expect(Set(n).count == n.count && !n.contains(""), "\(p) \(m): twice")
                try expect(name("water", p, m) != nil, "\(p) \(m): water")
            } }
            // A name with a space can't stand in the "!" line.
            var s = spec(.orca, .energy); s.solvation = SpecSolvation(model: .cpcm, solvent: "formic acid")
            try has(try CalcInputWriter.write(s), "! B3LYP def2-SVP CPCM\n", "%cpcm\n  solvent \"formic acid\"\nend")
            s.solvation?.solvent = "unobtainium"
            try expect(s.notes().contains { $0.contains("unobtainium") }, "unknown solvent is named")
            s.solvation?.solvent = "acetonitrile"; try expect(s.notes().isEmpty, "\(s.notes())")
            s.solvation?.solvent = "a\"\nb"; try refused(s, "solvent name")
        },
        Check("io.calcoptions.customSolvent") {
            // Ethanol by hand, the manuals' own example (Gaussian SCRF, ORCA %cpcm).
            let ethanol = CustomSolvent(epsilon: 24.852, refractiveIndex: 1.3611, acidity: 0.37, basicity: 0.48, surfaceTension: 31.62, aromaticity: 0, halogenicity: 0)
            var s = spec(.gaussian, .energy); s.solvation = SpecSolvation(model: .smd, solvent: "", custom: ethanol)
            try has(try CalcInputWriter.write(s), "SCRF=(SMD,Solvent=Generic,Read)", "\n\nEps=24.852000\nEpsInf=1.852593\nHbondAcidity=0.370000\nHbondBasicity=0.480000\n"
                    + "SurfaceTensionAtInterface=31.620000\nCarbonAromaticity=0.000000\nElectronegativeHalogenicity=0.000000\n\n")
            s.solvation?.model = .pcm; s.extraInput = "C H O 0\n6-31G(d)\n****"
            try has(try CalcInputWriter.write(s), "SCRF=(PCM,Solvent=Generic,Read)", "****\n\nEps=24.852000\nEpsInf=1.852593\n\n")
            s = spec(.orca, .energy); s.solvation = SpecSolvation(model: .smd, solvent: "", custom: ethanol)
            try has(try CalcInputWriter.write(s), "CPCM\n", "  smd true\n  epsilon 24.852000\n  refrac 1.361100\n  soln 1.361100\n", "  sola 0.370000\n  solb 0.480000\n  solg 31.620000\n  solc 0.000000\n  solh 0.000000\nend")
            s.solvation?.model = .cpcm
            let c = try CalcInputWriter.write(s)
            try has(c, "%cpcm\n  epsilon 24.852000\n  refrac 1.361100\nend"); try lacks(c, "CPCM(", "sola")
            s = spec(.qchem, .energy); s.solvation = SpecSolvation(model: .cpcm, solvent: "", custom: ethanol)
            try has(try CalcInputWriter.write(s), "theory cpcm", "$solvent\nDielectric 24.852000\nOpticalDielectric 1.852593\n$end")
            s.solvation?.model = .smd; try refused(s, "Q-Chem")
            s = spec(.xtb, .energy); s.solvation = SpecSolvation(model: .alpb, solvent: "", custom: ethanol); try refused(s, "named solvents")
            s = spec(.orca, .energy); s.solvation = SpecSolvation(model: .iefpcm, solvent: "", custom: ethanol); try refused(s, "MOIST")
            s.solvation = SpecSolvation(model: .smd, solvent: "", custom: CustomSolvent(epsilon: 24.852, refractiveIndex: 1.3611)); try refused(s, "acidity")
            s.solvation = SpecSolvation(model: .cpcm, solvent: "", custom: CustomSolvent(epsilon: 0.5, refractiveIndex: 1.3)); try refused(s, "1 or more")
        },
        Check("io.calcoptions.irc") {
            var s = spec(.gaussian, .irc)
            try has(try CalcInputWriter.write(s), "IRC(CalcFC,MaxPoints=20)")
            s.irc.direction = .reverse; s.irc.maxPoints = 40; s.irc.stepSize = 0.05; s.irc.hessian = .read; s.irc.hessianFile = "ts.chk"
            s.irc.massWeighted = false; s.irc.algorithm = "LQA"
            try has(try CalcInputWriter.write(s), "%oldchk=ts.chk", "IRC(RCFC,Reverse,MaxPoints=40,StepSize=5,Cartesian,LQA)")   // StepSize counts 0.01 Bohr
            s.irc.hessianFile = " "; try refused(s, "name the file")
            s.irc.hessian = .every; try has(try CalcInputWriter.write(s), "IRC(CalcAll,Reverse"); s.irc.hessian = .numerical; try refused(s, "Hessian")
            s = spec(.orca, .irc)
            try lacks(try CalcInputWriter.write(s), "%irc")
            s.irc.direction = .reverse; s.irc.maxPoints = 40; s.irc.stepSize = 0.1; s.irc.hessian = .read; s.irc.hessianFile = "my ts.hess"
            s.irc.massWeighted = true; s.irc.algorithm = "Morokuma"
            try has(try CalcInputWriter.write(s), "%irc\n  Direction backward\n  MaxIter 40\n  Scale_Displ_SD 0.1000\n  InitHess read\n  Hess_Filename \"my ts.hess\"\n  Follow_CoordType MassWeighted\n  Method Morokuma\nend")
            s.irc.algorithm = "HPC"; try refused(s, "HPC"); s.irc.algorithm = nil; s.irc.maxPoints = 0; try refused(s, "at least 1")
            // Q-Chem: the frequency job with the Hessian first; RPATH_MAX_STEPSIZE counts 0.001 a.u.; always both directions.
            s = spec(.qchem, .irc); s.irc.maxPoints = 50; s.irc.stepSize = 0.1; s.irc.massWeighted = true
            let q = try QChemInputFile.parse(try CalcInputWriter.write(s))
            try expect(q.jobs.map(\.jobType) == ["freq", "rpath"] && q.jobs[1].readsGeometry && q.jobs[0].rem["RPATH_MAX_CYCLES"] == nil)
            try expect(q.jobs[1].rem["RPATH_MAX_CYCLES"] == "50" && q.jobs[1].rem["RPATH_MAX_STEPSIZE"] == "100" && q.jobs[1].rem["RPATH_COORDS"] == "0", "\(q.jobs[1].rem)")
            s.irc.direction = .forward; try refused(s, "both directions")
        },
        Check("io.calcoptions.excitedRoot") {
            func es(_ p: QCProgram, _ t: CalcTask, root: Int? = 2, triplet: Bool = false) -> CalcSpec {
                var s = spec(p, t); s.excitedStates = ExcitedStatesSpec(roots: 5, tammDancoff: true, root: root, rootTriplet: triplet, followRoot: true); return s
            }
            try has(try CalcInputWriter.write(es(.gaussian, .optimize)), "TDA(NStates=5,Root=2)")
            try has(try CalcInputWriter.write(es(.gaussian, .optimize, triplet: true)), "TDA(NStates=5,Triplets,Root=2)")
            try has(try CalcInputWriter.write(es(.orca, .optimize)), "%tddft\n  nroots 5\n  tda true\n  iroot 2\n  followiroot true\nend")
            try has(try CalcInputWriter.write(es(.orca, .optimize, triplet: true)), "  triplets true\n  iroot 2\n  irootmult triplet\n")
            var q = try QChemInputFile.parse(try CalcInputWriter.write(es(.qchem, .optimizeAndFrequencies)))
            try expect(q.jobs.map(\.jobType) == ["opt", "freq"] && q.jobs.allSatisfy { $0.rem["CIS_STATE_DERIV"] == "2" && $0.rem["CIS_TRIPLETS"] == "false" && $0.rem["CIS_N_ROOTS"] == "5" }, "\(q.jobs.map(\.rem))")
            q = try QChemInputFile.parse(try CalcInputWriter.write(es(.qchem, .optimize, triplet: true)))
            try expect(q.jobs[0].rem["CIS_SINGLETS"] == "false" && q.jobs[0].rem["CIS_TRIPLETS"] == "true", "\(q.jobs[0].rem)")
            // No state chosen: the ground state is optimised, the spectrum computed at the end (as before).
            q = try QChemInputFile.parse(try CalcInputWriter.write(es(.qchem, .optimizeAndFrequencies, root: nil)))
            try expect(q.jobs.map(\.jobType) == ["opt", "freq", "sp"] && q.jobs[0].rem["CIS_N_ROOTS"] == nil && q.jobs[2].rem["CIS_STATE_DERIV"] == nil)
            try refused(es(.orca, .optimize, root: 6), "not among the 5"); try refused(es(.gaussian, .optimize, root: 0), "not among")
            var s = es(.gaussian, .optimize); s.excitedStates?.triplets = true; try refused(s, "turn Triplets off")
            s = es(.orca, .optimize, triplet: true); s.unrestricted = true; try refused(s, "closed-shell")
        },
        Check("io.calcoptions.isotopes") {
            // Masses: deuterium 2.014102, carbon-13 13.003355, oxygen-18 17.999160 (AME).
            func labelled(_ p: QCProgram, _ t: CalcTask) -> CalcSpec { var s = spec(p, t); s.molecule.atoms[0].isotope = 2; s.molecule.atoms[2].isotope = 18; return s }
            func isotopes(_ m: Molecule) -> [Int?] { m.atoms.map(\.isotope) }
            let want: [Int?] = [2, nil, 18, nil]
            var t = try CalcInputWriter.write(labelled(.gaussian, .frequencies))
            try has(t, "\nH(Iso=2) ", "\nO(Iso=18) "); try expect(isotopes(try GaussianInputReader.parse(t)[0].molecule) == want, t)
            t = try CalcInputWriter.write(labelled(.orca, .frequencies))
            try has(t, " 0.00000000 M=2.014102\n", " M=17.999160\n"); try expect(isotopes(try OrcaInputFile.parse(t).molecule) == want, t)
            t = try CalcInputWriter.write(labelled(.qchem, .optimizeAndFrequencies))
            let q = try QChemInputFile.parse(t)
            try has(t, "$isotopes\n1 0\n2\n1 2.014102\n3 17.999160\n$end")
            try expect(q.jobs[0].rem["ISOTOPES"] == nil && q.jobs[1].rem["ISOTOPES"] == "TRUE" && isotopes(q.jobs[0].molecule!) == want, t)
            try lacks(try CalcInputWriter.write(labelled(.qchem, .energy)), "isotopes", "ISOTOPES")
            try expect(labelled(.xtb, .frequencies).notes().contains { $0.contains("isotopes") } && spec(.xtb, .frequencies).notes().isEmpty)
            // Masses that are no nuclide's, and an isotope changed after reading.
            let o = try OrcaInputFile.parse("! HF\n* xyz 0 1\nCl 0 0 0 M = 35.45\nH 0 0 1.27 M=2.014\n*\n")
            try expect(isotopes(o.molecule) == [nil, 2] && o.unreadMasses.count == 1, "\(o.unreadMasses)")
            var g = try GaussianInputReader.parse("# hf\n\nt\n\n0 1\nC(Iso=13,Fragment=1) 0 0 0\nO(Fragment=1) 0 0 1.13\n\n")[0]
            try has(g.inputText, "C(Iso=13,Fragment=1) ")
            g.molecule.atoms[0].isotope = 14; try has(g.inputText, "C(Iso=14,Fragment=1) ")
            g.molecule.atoms[0].isotope = nil; try has(g.inputText, "C(Fragment=1) "); try lacks(g.inputText, "Iso")
        },
    ]
}
