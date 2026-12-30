import Foundation

/// The solvents each program knows by name, as its manual spells them, per solvation model.
public struct CalcSolventName: Sendable, Equatable {
    /// What goes into the input.
    public var name: String
    /// Other spellings the manual gives for the same entry.
    public var aliases: [String] = []
    /// Static dielectric constant, where the manual lists it.
    public var epsilon: Double? = nil
}

/// A solvent described by its numbers instead of a name. Surface tension in cal mol⁻¹ Å⁻² (the SMD descriptor).
public struct CustomSolvent: Sendable, Codable, Equatable {
    public var epsilon: Double?
    public var refractiveIndex: Double?
    // SMD only.
    public var acidity: Double?
    public var basicity: Double?
    public var surfaceTension: Double?
    public var aromaticity: Double?
    public var halogenicity: Double?
    public init(epsilon: Double? = nil, refractiveIndex: Double? = nil, acidity: Double? = nil, basicity: Double? = nil,
                surfaceTension: Double? = nil, aromaticity: Double? = nil, halogenicity: Double? = nil) {
        self.epsilon = epsilon; self.refractiveIndex = refractiveIndex; self.acidity = acidity; self.basicity = basicity
        self.surfaceTension = surfaceTension; self.aromaticity = aromaticity; self.halogenicity = halogenicity
    }

    /// Optical dielectric constant n².
    var epsilonInfinity: Double { let n = refractiveIndex ?? 1; return n * n }

    /// The index of refraction of an optical dielectric constant read from an input.
    public static func refractiveIndex(epsilonInfinity e: Double) -> Double { (e.squareRoot() * 1e5).rounded() / 1e5 }

    /// What is missing or impossible, in words.
    func problems(model: SolvationModel) -> [String] {
        var e: [String] = []
        func check(_ v: Double?, _ what: String, _ ok: (Double) -> Bool, _ range: String) {
            guard let v, v.isFinite else { e.append("the custom solvent needs its \(what)"); return }
            if !ok(v) { e.append("the \(what) of the custom solvent must be \(range)") }
        }
        check(epsilon, "dielectric constant", { $0 >= 1 }, "1 or more")
        check(refractiveIndex, "refractive index", { $0 >= 1 && $0 < 5 }, "between 1 and 5")
        guard model == .smd else { return e }
        check(acidity, "hydrogen-bond acidity (SMD)", { $0 >= 0 }, "0 or more")
        check(basicity, "hydrogen-bond basicity (SMD)", { $0 >= 0 }, "0 or more")
        check(surfaceTension, "surface tension (SMD)", { $0 >= 0 }, "0 or more")
        check(aromaticity, "aromaticity (SMD)", { (0...1).contains($0) }, "between 0 and 1")
        check(halogenicity, "electronegative halogenicity (SMD)", { (0...1).contains($0) }, "between 0 and 1")
        return e
    }
}

public enum CalcSolvents {
    /// The solvents `program` knows by name for `model`. `method` matters for xtb's GBSA only.
    public static func names(_ program: QCProgram, _ model: SolvationModel, method: String = "") -> [CalcSolventName] {
        switch (program, model) {
        case (.gaussian, _): return gaussianList
        case (.orca, .smd): return orcaList.filter { !orcaNotSMD.contains($0.name) }
        // "! IEFPCM(name)" is one word, and MOIST's list lacks three names of the C-PCM one.
        case (.orca, .iefpcm): return orcaList.filter { !$0.name.contains(" ") && !orcaNotMOIST.contains($0.name) }
        case (.orca, _): return orcaList
        case (.qchem, .smd): return qchemSMx
        case (.qchem, _): return qchemPCM
        case (.xtb, .gbsa):
            let gfn1 = method.uppercased().contains("GFN1")
            return xtbGBSA.filter { !(gfn1 && ["dmf", "n-hexane"].contains($0.name)) }
        case (.xtb, _): return xtbALPB
        }
    }

    /// Letters and digits only: "N,N-DiMethylFormamide" and "n-n-dimethylformamide" are the same name.
    static func key(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter { $0.isASCII && CharacterSet.alphanumerics.contains($0) }) }

    /// The entry of `program` for a solvent named in any program's spelling, or nil when it has none.
    public static func match(_ solvent: String, _ program: QCProgram, _ model: SolvationModel, method: String = "") -> CalcSolventName? {
        let list = names(program, model, method: method), k = key(solvent)
        guard !k.isEmpty else { return nil }
        func find(_ keys: Set<String>) -> CalcSolventName? { list.first { !keys.isDisjoint(with: Set(([$0.name] + $0.aliases).map(key))) } }
        return find([k]) ?? synonyms.first { $0.contains(k) }.flatMap(find)
    }

    /// The same solvent under names that differ by more than punctuation from one program to another (keys).
    private static let synonyms: [Set<String>] = """
        water h2o|acetonitrile mecn ch3cn|dichloromethane ch2cl2 dcm methylenechloride|chloroform chcl3 trichloromethane| \
        carbontetrachloride ccl4 tetrachloromethane|tetrahydrofuran thf|dimethylsulfoxide dmso|dimethylformamide nndimethylformamide dmf| \
        dimethylacetamide nndimethylacetamide|diethylether ether et2o|dioxane 14dioxane|pentane npentane|hexane nhexane|heptane nheptane| \
        octane noctane|nonane nnonane|decane ndecane|undecane nundecane|dodecane ndodecane|pentadecane npentadecane|hexadecane nhexadecane| \
        ethylacetate ethylethanoate etoac|methylacetate methylethanoate|butylacetate butylethanoate|propylacetate propylethanoate| \
        ethylformate ethylmethanoate|methylformate methylmethanoate|methanol meoh|ethanol etoh|propanol 1propanol|isopropanol 2propanol| \
        butanol 1butanol|2butanol secbutanol|isobutanol 2methyl1propanol|tbutanol tertbutanol 2methyl2propanol|pentanol 1pentanol| \
        hexanol 1hexanol|heptanol 1heptanol|octanol 1octanol noctanol|nonanol 1nonanol|decanol 1decanol|carbondisulfide cs2| \
        nitromethane meno2|butanone 2butanone|diethylketone 3pentanone|dichloroethane 12dichloroethane dce|xylene xylenemixture| \
        furan furane|diphenylether phenylether|bromoform tribromomethane|12ethanediol ethyleneglycol|isooctane 224trimethylpentane| \
        perfluorobenzene hexafluorobenzene|diisopropylether isopropylether|ethoxybenzene ethylphenylether|butylbenzene nbutylbenzene| \
        secbutylbenzene|tertbutylbenzene tbutylbenzene|isopropyltoluene pisopropyltoluene|decalin decalinmixture|bromooctane 1bromooctane| \
        hexadecyliodide 1iodohexadecane|methylaniline nmethylaniline|methylformamide nmethylformamide nmethylformamidemixture| \
        acetophenone methylphenylketone|dimethoxyethane glyme|octanolwet wetoctanol woctanol| \
        tetrahydrothiophenessdioxide tetrahydrothiophenedioxide tetrahyrothiophenedioxide sulfolane
        """.split(separator: "|").map { Set($0.split(separator: " ").map(String.init)) }

    /// "name/alias=epsilon; name; …"
    private static func parse(_ text: String) -> [CalcSolventName] {
        text.split(separator: ";").compactMap { item in
            let halves = item.split(separator: "=")
            let names = (halves.first ?? "").split(separator: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let first = names.first, !first.isEmpty else { return nil }
            return CalcSolventName(name: first, aliases: Array(names.dropFirst()),
                                   epsilon: halves.count > 1 ? Double(halves[1].trimmingCharacters(in: .whitespacesAndNewlines)) : nil)
        }
    }

    private static let orcaNotSMD: Set<String> = ["ammonia", "conductor", "phenol"]
    private static let orcaNotMOIST: Set<String> = ["ammonia", "butanonitrile", "propanonitrile"]

    /// xtb documentation, "Implicit Solvation": parameterised solvents of ALPB and GBSA (GBSA has DMF and n-hexane for GFN2-xTB only).
    private static let xtbALPB = parse("""
        acetone; acetonitrile; aniline; benzaldehyde; benzene; ch2cl2; chcl3; cs2; dioxane; dmf; dmso; ethanol; ether; \
        ethylacetate; furane; hexadecane; hexane; methanol; nitromethane; octanol; woctanol; phenol; toluene; thf; water
        """)
    private static let xtbGBSA = parse("acetone; acetonitrile; benzene; ch2cl2; chcl3; cs2; dmf; dmso; ether; water/h2o; methanol; n-hexane; thf; toluene")

    /// gaussian.com/scrf, "Solvents" (name=static dielectric constant).
    private static let gaussianList = parse("""
        Water=78.3553; Acetonitrile=35.688; Methanol=32.613; Ethanol=24.852; IsoQuinoline=11; Quinoline=9.16; \
        Chloroform=4.7113; DiethylEther=4.24; Dichloromethane=8.93; DiChloroEthane=10.125; CarbonTetraChloride=2.228; \
        Benzene=2.2706; Toluene=2.3741; ChloroBenzene=5.6968; NitroMethane=36.562; Heptane=1.9113; CycloHexane=2.0165; \
        Aniline=6.8882; Acetone=20.493; TetraHydroFuran=7.4257; DiMethylSulfoxide=46.826; Argon=1.43; Krypton=1.519; \
        Xenon=1.706; n-Octanol=9.8629; 1,1,1-TriChloroEthane=7.0826; 1,1,2-TriChloroEthane=7.1937; \
        1,2,4-TriMethylBenzene=2.3653; 1,2-DiBromoEthane=4.9313; 1,2-EthaneDiol=40.245; 1,4-Dioxane=2.2099; \
        1-Bromo-2-MethylPropane=7.7792; 1-BromoOctane=5.0244; 1-BromoPentane=6.269; 1-BromoPropane=8.0496; 1-Butanol=17.332; \
        1-ChloroHexane=5.9491; 1-ChloroPentane=6.5022; 1-ChloroPropane=8.3548; 1-Decanol=7.5305; 1-FluoroOctane=3.89; \
        1-Heptanol=11.321; 1-Hexanol=12.51; 1-Hexene=2.0717; 1-Hexyne=2.615; 1-IodoButane=6.173; 1-IodoHexaDecane=3.5338; \
        1-IodoPentane=5.6973; 1-IodoPropane=6.9626; 1-NitroPropane=23.73; 1-Nonanol=8.5991; 1-Pentanol=15.13; \
        1-Pentene=1.9905; 1-Propanol=20.524; 2,2,2-TriFluoroEthanol=26.726; 2,2,4-TriMethylPentane=1.9358; \
        2,4-DiMethylPentane=1.8939; 2,4-DiMethylPyridine=9.4176; 2,6-DiMethylPyridine=7.1735; 2-BromoPropane=9.361; \
        2-Butanol=15.944; 2-ChloroButane=8.393; 2-Heptanone=11.658; 2-Hexanone=14.136; 2-MethoxyEthanol=17.2; \
        2-Methyl-1-Propanol=16.777; 2-Methyl-2-Propanol=12.47; 2-MethylPentane=1.89; 2-MethylPyridine=9.9533; \
        2-NitroPropane=25.654; 2-Octanone=9.4678; 2-Pentanone=15.2; 2-Propanol=19.264; 2-Propen-1-ol=19.011; \
        3-MethylPyridine=11.645; 3-Pentanone=16.78; 4-Heptanone=12.257; 4-Methyl-2-Pentanone=12.887; 4-MethylPyridine=11.957; \
        5-Nonanone=10.6; AceticAcid=6.2528; AcetoPhenone=17.44; a-ChloroToluene=6.7175; Anisole=4.2247; Benzaldehyde=18.22; \
        BenzoNitrile=25.592; BenzylAlcohol=12.457; BromoBenzene=5.3954; BromoEthane=9.01; Bromoform=4.2488; Butanal=13.45; \
        ButanoicAcid=2.9931; Butanone=18.246; ButanoNitrile=24.291; ButylAmine=4.6178; ButylEthanoate=4.9941; \
        CarbonDiSulfide=2.6105; Cis-1,2-DiMethylCycloHexane=2.06; Cis-Decalin=2.2139; CycloHexanone=15.619; \
        CycloPentane=1.9608; CycloPentanol=16.989; CycloPentanone=13.58; Decalin-mixture=2.196; DiBromomEthane=7.2273; \
        DiButylEther=3.0473; DiEthylAmine=3.5766; DiEthylSulfide=5.723; DiIodoMethane=5.32; DiIsoPropylEther=3.38; \
        DiMethylDiSulfide=9.6; DiPhenylEther=3.73; DiPropylAmine=2.9112; e-1,2-DiChloroEthene=2.14; e-2-Pentene=2.051; \
        EthaneThiol=6.667; EthylBenzene=2.4339; EthylEthanoate=5.9867; EthylMethanoate=8.331; EthylPhenylEther=4.1797; \
        FluoroBenzene=5.42; Formamide=108.94; FormicAcid=51.1; HexanoicAcid=2.6; IodoBenzene=4.547; IodoEthane=7.6177; \
        IodoMethane=6.865; IsoPropylBenzene=2.3712; m-Cresol=12.44; Mesitylene=2.265; MethylBenzoate=6.7367; \
        MethylButanoate=5.5607; MethylCycloHexane=2.024; MethylEthanoate=6.8615; MethylMethanoate=8.8377; \
        MethylPropanoate=6.0777; m-Xylene=2.3478; n-ButylBenzene=2.36; n-Decane=1.9846; n-Dodecane=2.006; \
        n-Hexadecane=2.0402; n-Hexane=1.8819; NitroBenzene=34.809; NitroEthane=28.29; n-MethylAniline=5.96; \
        n-MethylFormamide-mixture=181.56; n,n-DiMethylAcetamide=37.781; n,n-DiMethylFormamide=37.219; n-Nonane=1.9605; \
        n-Octane=1.9406; n-Pentadecane=2.0333; n-Pentane=1.8371; n-Undecane=1.991; o-ChloroToluene=4.6331; o-Cresol=6.76; \
        o-DiChloroBenzene=9.9949; o-NitroToluene=25.669; o-Xylene=2.5454; Pentanal=10; PentanoicAcid=2.6924; \
        PentylAmine=4.201; PentylEthanoate=4.7297; PerFluoroBenzene=2.029; p-IsoPropylToluene=2.2322; Propanal=18.5; \
        PropanoicAcid=3.44; PropanoNitrile=29.324; PropylAmine=4.9912; PropylEthanoate=5.5205; p-Xylene=2.2705; \
        Pyridine=12.978; sec-ButylBenzene=2.3446; tert-ButylBenzene=2.3447; TetraChloroEthene=2.268; \
        TetraHydroThiophene-s,s-dioxide=43.962; Tetralin=2.771; Thiophene=2.727; Thiophenol=4.2728; trans-Decalin=2.1781; \
        TriButylPhosphate=8.1781; TriChloroEthene=3.422; TriEthylAmine=2.3832; Xylene-mixture=2.3879; \
        z-1,2-DiChloroEthene=9.2
        """)

    /// ORCA manual, table "Available solvents" of Implicit Solvation: the native C-PCM; SMD lacks `orcaNotSMD`.
    private static let orcaList = parse("""
        1,1,1-trichloroethane; 1,1,2-trichloroethane; 1,2,4-trimethylbenzene; 1,2-dibromoethane; 1,2-dichloroethane; \
        1,2-ethanediol; 1,4-dioxane/dioxane; 1-bromo-2-methylpropane; 1-bromooctane/bromooctane; 1-bromopentane; \
        1-bromopropane; 1-butanol/butanol; 1-chlorohexane/chlorohexane; 1-chloropentane; 1-chloropropane; 1-decanol/decanol; \
        1-fluorooctane; 1-heptanol/heptanol; 1-hexanol/hexanol; 1-hexene; 1-hexyne; 1-iodobutane; \
        1-iodohexadecane/hexadecyliodide; 1-iodopentane; 1-iodopropane; 1-nitropropane; 1-nonanol/nonanol; 1-octanol/octanol; \
        1-pentanol/pentanol; 1-pentene; 1-propanol/propanol; 2,2,2-trifluoroethanol; 2,2,4-trimethylpentane/isooctane; \
        2,4-dimethylpentane; 2,4-dimethylpyridine; 2,6-dimethylpyridine; 2-bromopropane; 2-butanol/secbutanol; \
        2-chlorobutane; 2-heptanone; 2-hexanone; 2-methoxyethanol/methoxyethanol; 2-methyl-1-propanol/isobutanol; \
        2-methyl-2-propanol; 2-methylpentane; 2-methylpyridine/2methylpyridine; 2-nitropropane; 2-octanone; 2-pentanone; \
        2-propanol/isopropanol; 2-propen-1-ol; e-2-pentene; 3-methylpyridine; 3-pentanone; 4-heptanone; \
        4-methyl-2-pentanone/4methyl2pentanone; 4-methylpyridine; 5-nonanone; aceticacid/acetic acid; acetone; \
        acetonitrile/mecn/ch3cn; acetophenone; ammonia; aniline; anisole; benzaldehyde; benzene; benzonitrile; \
        benzylalcohol/benzyl alcohol; bromobenzene; bromoethane; bromoform; butanal; butanoic acid; butanone; butanonitrile; \
        butylacetate/butyl ethanoate/butyl acetate; butylamine; n-butylbenzene/butylbenzene; \
        sec-butylbenzene/secbutylbenzene; tert-butylbenzene/tbutylbenzene; carbondisulfide/carbon disulfide/cs2; \
        ccl4/carbon tetrachloride; chlorobenzene; chloroform/chcl3; a-chlorotoluene; o-chlorotoluene; conductor; \
        m-cresol/mcresol; o-cresol; cyclohexane; cyclohexanone; cyclopentane; cyclopentanol; cyclopentanone; decalin; \
        cis-decalin; n-decane/decane; dibromomethane; dibutylether; o-dichlorobenzene/odichlorobenzene; e-1,2-dichloroethene; \
        z-1,2-dichloroethene; dichloromethane/ch2cl2/dcm; diethylether/diethyl ether; diethyl sulfide; diethylamine; \
        diiodomethane; diisopropylether/diisopropyl ether; cis-1,2-dimethylcyclohexane; dimethyl disulfide; \
        n,n-dimethylacetamide/dimethylacetamide; n,n-dimethylformamide/dimethylformamide/dmf; dimethylsulfoxide/dmso; \
        diphenylether; dipropylamine; n-dodecane/dodecane; ethanethiol; ethanol; ethylacetate/ethyl acetate/ethanoate; \
        ethyl methanoate; ethoxybenzene/ethyl phenyl ether; ethylbenzene; fluorobenzene; formamide; formic acid; \
        n-heptane/heptane; n-hexadecane/hexadecane; n-hexane/hexane; hexanoic acid; iodobenzene; iodoethane; iodomethane; \
        isopropylbenzene; p-isopropyltoluene/isopropyltoluene; mesitylene; methanol; methyl benzoate; methyl butanoate; \
        methyl ethanoate; methyl methanoate; methyl propanoate; n-methylaniline; methylcyclohexane; \
        n-methylformamide/methylformamide; nitrobenzene/phno2; nitroethane; nitromethane/meno2; o-nitrotoluene/onitrotoluene; \
        n-nonane/nonane; n-octane/octane; n-pentadecane/pentadecane; pentanal; n-pentane/pentane; pentanoic acid; \
        pentyl ethanoate; pentylamine; perfluorobenzene/hexafluorobenzene; phenol; propanal; propanoic acid; propanonitrile; \
        propyl ethanoate; propylamine; pyridine; tetrachloroethene/c2cl4; tetrahydrofuran/thf; \
        tetrahydrothiophene-s,s-dioxide/tetrahydrothiophenedioxide/sulfolane; tetralin; thiophene; thiophenol; toluene; \
        trans-decalin; tributylphosphate; trichloroethene; triethylamine; n-undecane/undecane; water/h2o; xylene; m-xylene; \
        o-xylene; p-xylene
        """)

    /// Q-Chem manual 11.2.4.3, table 11.4: SolventName of the $solvent section.
    private static let qchemPCM = parse("""
        acetic_acid=6.2; acetone=21.1; acetonitrile=36.6; acetylacetone/pentane-2-4-dione/2-4-pentanedione=26.5; \
        aniline/benzenamine=7.1; anisole/methoxybenzene=4.4; benzaldehyde=17.8; benzene=2.3; benzonitrile=25.6; \
        benzyl_alcohol/phenyl_methanol=13.7; bromobenzene=5.5; 1-butanol/butanol=18.1; 2-butanol=17.1; \
        butanone/2-butanone/butan-2-one/methyl_ethyl_ketone=18.6; carbon_tetrachloride/tetrachloromethane=2.2; \
        chlorobenzene=5.7; chloroform/trichloromethane=4.8; cyclohexane=2; cyclohexanol=16.4; cyclohexanone=16.1; \
        1-1-dichloroethane=10.1; 1-2-dichloroethane=10.4; dichloromethane/methylene_chloride=8.9; diethylamine=3.7; \
        diethyl_ether=4.3; diethyl_ketone/3-pentanone/pentan-3-one=17; dimethoxyethane/1-2-dimethoxyethane/glyme=7.3; \
        dimethylacetamide=40.2; dimethylaminobenzene/n-n-dimethylaniline=5; dimethylformamide/N-N-dimethylformamide=38.2; \
        dimethylsulfoxide/DMSO=47.2; dioxane/1-4-dioxane=2.2; ethanol=25.3; ethanolamine=31.9; \
        ethyl_acetate/ethyl_ethanoate/acetic_acid_ethyl_ester=6.1; \
        ethyl_acetoacetate/ethyl-3-oxobutanoate/acetoacetic_acid_ethyl_ester=14; ethyl_benzoate/benzoic_acid_ethyl_ester=6.2; \
        decane/n-decane=2; ethyl_formate/ethyl_methanoate=8.7; ethylene_glycol/1-2-ethanediol=42.8; fluorobenzene=5.5; \
        formamide=111.8; formic_acid=51.1; heptane/n-heptane=1.9; heptanol/1-heptanol=11.9; hexane/n-hexane=1.9; \
        hexanol/1-hexanol=13.6; iodobenzene=4.7; isobutanol/2-methyl-1-propanol=18.1; isopropanol/2-propanol=20.2; \
        mesitylene/1-3-5-trimethylbenzene=2.3; methanol=33; methyl_acetate/acetic_acid_methyl_ester/methyl_ethanoate=6.8; \
        nitrobenzene=35.6; nonane/n-nonane=2; octanol/1-octanol=10.1; p-xylene/para-xylene/1-4-dimethylbenzene=2.3; \
        pentane/n-pentane=1.8; 1-pentanol=15.1; 2-pentanol=13.4; 3-pentanol=14; \
        2-pentanone/pentan-2-one/methyl_propyl_ketone=15.4; phenol=13.4; 1-propanol=20.8; propanal/propionaldehyde=17.4; \
        pyridine=13.3; t-butanol/tert-butanol/2-methyl-2-propanol=12; tetrahydrofuran/THF=7.5; toluene=2.4; \
        triethylamine/n-n-diethylethanamine=2.4; water=80.2
        """)

    /// Q-Chem manual 11.2.9, table 11.7: solvent of the $smx section, written without hyphens and spaces.
    private static let qchemSMx = parse("""
        1,1,1trichloroethane; bromoethane; methylbenzoate; 1,1,2trichloroethane; bromooctane; methylethanoate; \
        1,1dichloroethane; butanal; methylmethanoate; 1,2,4trimethylbenzene; butanoicacid; methylphenylketone; 1,4dioxane; \
        butanone; methylpropanoate; 1bromo2methylpropane; butanonitrile; methylbutanoate; 1bromopentane; butylethanoate; \
        methylcyclohexane; 1bromopropane; butylamine; methylformamide; 1butanol; butylbenzene; mxylene; 1chloropentane; \
        carbondisulfide; heptane; 1chloropropane; carbontetrachloride; hexadecane; 1decanol; chlorobenzene; hexane; \
        1fluorooctane; chlorotoluene; nitrobenzene; 1heptanol; cis1,2dimethylcyclohexane; nitroethane; 1hexanol; decalin; \
        nitromethane; 1hexene; cyclohexane; methylaniline; 1hexyne; cyclohexanone; nonane; 1iodobutane; cyclopentane; octane; \
        1iodopentene; cyclopentanol; pentane; 1iodopropane; cyclopentanone; ochlorotoluene; 1nitropropane; decane; ocresol; \
        1nonanol; dibromomethane; odichlorobenzene; 1octanol; dibutylether; onitrotoluene; 1pentanol; dichloromethane; \
        oxylene; 1pentene; diethylether; pentadecane; 1pentyne; diethylsulfide; pentanal; 1propanol; diethylamine; \
        pentanoicacid; 2,2,2trifluoroethanol; diiodomethane; pentylethanoate; 2,2,4trimethylpentane; dimethyldisulfide; \
        pentylamine; 2,4dimethylpentane; dimethylacetamide; perfluorobenzene; 2,4dimethylpyridine; dimethylformamide; \
        phenylether; 2,6dimethylpyridine; dimethylpyridine; propanal; 2bromopropane; DMSO; propanoicacid; 2chlorobutane; \
        dipropylamine; propanonitrile; 2heptanone; dodecane; propylethanoate; 2hexanone; E1,2dichloroethene; propylamine; \
        2methylpentane; E2pentene; pxylene; 2methylpyridine; ethanethiol; pyridine; 2nitropropane; ethanol; pyrrolidine; \
        2octanone; ethylethanoate; secbutanol; 2pentanone; ethylmethanoate; tbutanol; 2propanol; ethylphenylether; \
        tbutylbenzene; 2propen1ol; ethylbenzene; tetrachloroethene; 3methylpyridine; ethyleneglycol; tetrahydrofuran; \
        3pentanone; fluorobenzene; tetrahyrothiophenedioxide; 4heptanone; formamide; tetralin; 4methyl2pentanone; formicacid; \
        thiophene; 4methylpyridine; hexadecyliodide; thiophenol; 5nonanone; hexanoicacid; toluene; aceticacid; iodobenzene; \
        transdecalin; acetone; iodoethane; tribromomethane; acetonitrile; iodomethane; tributylphosphate; aniline; \
        isobutanol; trichloroethene; anisole; isopropylether; trichloromethane; benzaldehyde; isopropylbenzene; \
        triethylamine; benzene; isopropyltoluene; undecane; benzonitrile; mcresol; water; benzylalcohol; mesitylene; \
        Z1,2dichloroethene; bromobenzene; methanol
        """)
}
