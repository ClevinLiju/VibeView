import Foundation

// Protocol fuzz: every method gets every one of its parameters replaced by values no front end should send (NaN,
// infinity, huge, negative, fractional, empty, the wrong type, atoms that don't exist). Each request must be answered
// once, with a result or an error other than "internal", within a few seconds; a trap ends the self-test here.
//
// The table: method | parameters of a request that works | further parameter names to try. $W is a water molecule,
// $O a structure with a wavefunction, $V one with normal modes, $F one with frames, $X a crystal, $T one with an MD
// trajectory, $L a layer of $F, $C a collection, $K a cluster (the self-test has no ssh: nothing is connected to).
// Left out on purpose: requests that reach the network (lookup.*), start programs (calc.run, xtb.run, autoopt.surff;
// calc.preview reads the same parameters) or change My Fragments and the folders in use (calc.setFolder, fragments.save…delete).

extension SelfTest {
    static let fuzzTable = #"""
    engine.info|{}|x
    engine.ping|{}|x
    doc.new|{"title":"t","molecule":{"atoms":[{"z":6,"pos":[0,0,0]},{"z":8,"pos":[1.2,0,0]}],"bonds":[{"a":0,"b":1,"order":2}],"charge":0,"multiplicity":1}}|
    doc.open|{"path":"Z:/none/x.xyz","companions":true}|
    doc.openText|{"text":"2\n\nC 0 0 0\nO 0 0 1.2\n","format":"xyz","fileName":"a.xyz"}|
    doc.close|{"docId":"zz"}|
    doc.list|{}|x
    doc.save|{"docId":"$W","path":"","format":"xyz"}|
    doc.export|{"docId":"$W","format":"pdb"}|
    doc.exportAs|{"docId":"$F","format":"xyz","atoms":[0],"frames":"all","volume":0,"energies":true}|
    doc.exportAs|{"docId":"$F","format":"pdb","frames":[0,1]}|
    doc.exportAs|{"docId":"$W","format":"gaussianInput"}|
    doc.exportFormats|{"docId":"$W"}|
    doc.molecule|{"docId":"$F","frame":1}|
    doc.summary|{"docId":"$W"}|
    doc.undo|{"docId":"$W"}|
    doc.redo|{"docId":"$W"}|
    doc.result|{"docId":"$V"}|
    doc.frames|{"docId":"$F"}|
    doc.frameCoordinates|{"docId":"$F"}|start count
    doc.profile|{"docId":"$F"}|
    doc.profileCoordinates|{"docId":"$F"}|
    doc.profileMolecule|{"docId":"$F","index":0}|
    doc.setSelection|{"docId":"$W","atoms":[0]}|
    edit.apply|{"docId":"$W","op":{"type":"addAtom","z":6,"pos":[4,0,0],"addHydrogens":true}}|
    edit.apply|{"docId":"$W","op":{"type":"deleteAtoms","atoms":[1]}}|
    edit.apply|{"docId":"$W","op":{"type":"setElement","atom":0,"z":7,"adjustHydrogens":true}}|
    edit.apply|{"docId":"$W","op":{"type":"addBond","a":1,"b":2,"order":1}}|
    edit.apply|{"docId":"$W","op":{"type":"deleteBond","a":0,"b":1}}|
    edit.apply|{"docId":"$W","op":{"type":"setBondOrder","a":0,"b":1,"order":2,"adjustHydrogens":true}}|
    edit.apply|{"docId":"$W","op":{"type":"placeFragment","fragmentId":"methyl","pos":[4,0,0]}}|
    edit.apply|{"docId":"$W","op":{"type":"placeElement","z":6,"at":1,"pos":[4,0,0],"addHydrogens":true}}|
    edit.apply|{"docId":"$W","op":{"type":"growAtom","from":0,"z":6,"addHydrogens":true}}|
    edit.apply|{"docId":"$W","op":{"type":"placeGroup","groupId":"C.methyl","at":1,"pos":[4,0,0]}}|
    edit.apply|{"docId":"$W","op":{"type":"modifyGeometry","atoms":[0,1],"value":1.1,"moving":"smaller"}}|
    edit.apply|{"docId":"$W","op":{"type":"manipulate","atoms":[0],"translate":[1,0,0],"rotate":[0,0,90],"centre":"atom","atom":1}}|
    edit.apply|{"docId":"$W","op":{"type":"alignPrincipalAxes"}}|
    edit.apply|{"docId":"$W","op":{"type":"centerAtOrigin"}}|
    edit.apply|{"docId":"$W","op":{"type":"setDistance","atoms":[0,1],"value":1.1}}|
    edit.apply|{"docId":"$W","op":{"type":"setAngle","atoms":[1,0,2],"value":110}}|
    edit.apply|{"docId":"$F","op":{"type":"setDihedral","atoms":[2,0,1,3],"value":60}}|
    edit.apply|{"docId":"$W","op":{"type":"moveAtoms","atoms":[0],"delta":[1,0,0]}}|
    edit.apply|{"docId":"$W","op":{"type":"rotateAtoms","atoms":[1],"axis":[0,0,1],"axisPoint":[0,0,0],"degrees":30}}|
    edit.apply|{"docId":"$W","op":{"type":"setPositions","positions":[[0,0,0],[0,0,1],[0,1,0]]}}|
    edit.apply|{"docId":"$W","op":{"type":"addHydrogens","atoms":[0]}}|
    edit.apply|{"docId":"$W","op":{"type":"removeHydrogens","atoms":[1]}}|
    edit.apply|{"docId":"$W","op":{"type":"cleanUp","steps":20,"frozen":[0]}}|
    edit.apply|{"docId":"$W","op":{"type":"symmetrize","tolerance":0.1}}|
    edit.apply|{"docId":"$W","op":{"type":"setCharge","charge":1,"multiplicity":2}}|
    edit.apply|{"docId":"$W","op":{"type":"setTitle","title":"t"}}|
    edit.apply|{"docId":"$W","op":{"type":"replaceMolecule","name":"n","perceiveBonds":true,"molecule":{"atoms":[{"z":6,"pos":[0,0,0]},{"z":8,"pos":[1.2,0,0]}],"bonds":[{"a":0,"b":1,"order":2}]}}}|
    edit.copyFragment|{"docId":"$W","atoms":[0,1],"frame":0}|
    edit.pasteFragment|{"docId":"$W","text":"2\n\nC 0 0 0\nO 0 0 1.2\n","replaceAtom":1,"attachHydrogen":0,"relax":true,"direction":[0,0,1],"capHydrogens":true}|fragment
    edit.parseFragment|{"text":"CCO"}|
    geometry.modifyPreview|{"docId":"$W","atoms":[0,1],"value":1.1,"moving":"last"}|
    geometry.chain|{"docId":"$W","atoms":[0,1]}|
    selection.grow|{"docId":"$W","atoms":[0]}|
    selection.fragments|{"docId":"$W","atoms":[0]}|
    selection.parse|{"docId":"$W","spec":"1-2","selection":[0]}|
    layer.load|{"docId":"$W","path":"Z:/none/x.xyz","maxFrames":5,"align":true}|
    layer.add|{"docId":"$W","name":"n","align":true,"frame":0,"atoms":"all","matching":"auto"}|molecule
    layer.addFrames|{"docId":"$F","frames":[0,1],"align":true,"frame":0}|
    layer.list|{"docId":"$W"}|
    layer.align|{"docId":"$F","layerId":"$L","atoms":"heavy","frame":0}|
    layer.reset|{"docId":"$F","layerId":"$L"}|
    layer.rmsd|{"docId":"$W","molecule":{"atoms":[{"z":8,"pos":[0,0,0]},{"z":1,"pos":[1,0,0]},{"z":1,"pos":[0,1,0]}],"bonds":[]},"atoms":"all","frame":0}|path
    layer.remove|{"docId":"$F","layerId":"$L"}|all
    md.probe|{"path":"Z:/none/x.xtc"}|
    md.load|{"docId":"$W","path":"Z:/none/x.xtc","budgetMB":10,"every":1}|
    md.info|{"docId":"$T"}|
    md.frames|{"docId":"$T","start":0,"count":1,"whole":true,"align":true}|
    md.series|{"docId":"$T","measure":[[0,1]],"whole":true}|
    md.frameMolecule|{"docId":"$T","frame":0,"whole":true}|align
    md.close|{"docId":"$W"}|
    build.fragments|{}|x
    build.groups|{"element":6}|
    fragments.list|{}|x
    fragments.fromSmiles|{"smiles":"CCO","name":"e"}|
    zmatrix.get|{"docId":"$F"}|order method connectivity units
    zmatrix.edit|{"docId":"$F","row":1,"field":"bond","value":1.2}|order
    zmatrix.edit|{"docId":"$F","changes":[{"row":1,"field":"bond","value":1.2}]}|
    zmatrix.parse|{"text":"O\nH 1 0.96\nH 1 0.96 2 104.5\n"}|
    zmatrix.apply|{"docId":"$W","text":"O\nH 1 0.96\nH 1 0.96 2 104.5\n","title":"t","order":[0,1,2]}|newDocument
    zmatrix.addAtom|{"docId":"$W","z":6,"bond":1.4,"angle":109,"dihedral":60}|element refs atoms
    xyztext.get|{"docId":"$W","full":true}|
    xyztext.parse|{"text":"2\n\nC 0 0 0\nO 0 0 1.2\n"}|
    xyztext.apply|{"docId":"$W","text":"3\n\nO 0 0 0\nH 0 0 1\nH 0 1 0\n","title":"t"}|newDocument
    analysis.measure|{"docId":"$W","atoms":[1,0,2],"frame":0}|
    analysis.symmetry|{"docId":"$W","tolerance":0.1}|
    analysis.symmetryElements|{"docId":"$W","tolerance":0.1,"maxAtoms":100}|
    analysis.orbitals|{"docId":"$O"}|windowEV
    analysis.orbitalSurface|{"docId":"$O","orbital":0,"spin":"alpha","isovalue":0.05,"quality":"draft","smoothing":1,"maxTriangles":5000}|enclosed localized pathFrame track method
    analysis.localizedOrbitals|{"docId":"$O","spin":"alpha","method":"ibo"}|
    analysis.orbitalMakeup|{"docId":"$O","orbital":0,"spin":"alpha"}|localized method orbitals
    analysis.pathOrbitals|{"docId":"$W","maxPoints":3,"nprocs":1,"method":"x","basis":"y"}|
    analysis.pathOrbitalSettings|{"docId":"$W"}|
    analysis.clearPathOrbitals|{"docId":"$W"}|
    analysis.densitySurface|{"docId":"$O","kind":"total","isovalue":0.02,"esp":true,"quality":"draft","espMin":-0.05,"espMax":0.05}|
    analysis.excitedStates|{"docId":"$O"}|
    analysis.excitedDensity|{"docId":"$O","state":1,"kind":"difference","isovalue":0.002,"quality":"draft","pair":0}|
    analysis.wavefunction|{"docId":"$O","numerical":true,"addCharges":false}|
    analysis.nmr|{"docId":"$W","protonMHz":400,"reference":31.0,"equivalence":true,"multiplets":true}|referenceId element
    analysis.nmrReference|{"path":"Z:/none/x.log"}|
    analysis.nmrCompare|{"docId":"$W","element":1,"text":"H2 1.2","reference":{"1":31.0},"equivalence":"topological"}|referenceId ensemble
    analysis.dipole|{"docId":"$O","frame":0}|
    analysis.espExtrema|{"docId":"$O","isovalue":0.002}|
    analysis.dos|{"docId":"$O","fwhm":0.3,"shape":"gaussian","xMin":-30,"xMax":10,"points":500,"partial":"atoms","atoms":[0]}|
    cube.save|{"docId":"$O","path":"","what":{"orbital":99,"spin":"beta"},"quality":"draft"}|
    cube.save|{"docId":"$O","path":"","what":{"state":0,"kind":"difference","pair":0}}|
    cube.combine|{"docId":"$O","a":{"volume":"x"},"scaleA":1,"b":{"path":"Z:/none/x.cube"},"scaleB":-1}|
    render.rayTrace|{"spheresB64":"AAAAAAAAAAAAAAAAAACAPwAAgD8AAAAAAAAAAAAAgD8=","camera":{"origin":[0,0,5],"forward":[0,0,-1],"up":[0,1,0],"fovY":35},"width":24,"height":16,"samples":1,"aoRays":1,"clip":{"normal":[1,0,0],"constant":0}}|
    analysis.volumeSurface|{"docId":"$W","name":"x","isovalue":0.02,"signed":true}|
    analysis.modes|{"docId":"$V"}|
    analysis.spectrum|{"docId":"$V","kind":"ir","fwhm":20,"scale":0.97,"xMin":400,"xMax":4000,"points":500,"shape":"voigt","gaussianFWHM":12,"lorentzianFWHM":9,"eta":0.4,"transmittance":true,"minimumPercent":15}|axis excitationNM
    analysis.spectrum|{"docId":"$V","kind":"raman","fwhm":20,"xMin":400,"xMax":4000,"points":500,"excitationNM":532}|
    analysis.spectrum|{"docId":"$O","kind":"dos","fwhm":0.5,"xMin":-30,"xMax":10,"points":500}|occupiedYB64
    analysis.spectrum|{"docId":"$O","kind":"uvvis","fwhm":0.3,"xMin":150,"xMax":700,"points":500,"axis":"nm"}|
    analysis.spectrum|{"docId":"$V","kind":"vcd","fwhm":20,"scale":0.97,"points":500,"enantiomer":true,"ensemble":{"docIds":["$V","$W"]}}|
    analysis.spectrum|{"docId":"$O","kind":"ecd","fwhm":0.3,"points":500,"axis":"energyEV","gauge":"velocity","shift":-0.2,"enantiomer":true}|
    analysis.populations|{"docIds":["$V","$W"],"basis":"auto","temperature":298.15,"pressure":1,"frequencyScale":1,"quasiRRHO":true}|
    analysis.thermo|{"docId":"$V","temperature":298.15,"pressure":1,"symmetryNumber":2,"frequencyScale":1,"quasiRRHO":100}|
    analysis.secondaryStructure|{"docId":"$W","frame":0,"source":"auto"}|
    analysis.molecularSurface|{"docId":"$W","kind":"ses","probe":1.4,"colouring":"charge","spacing":0.5,"atoms":[0,1],"hydrogens":true,"charges":[-0.4,0.2,0.2],"valueRange":[-1,1],"frame":0}|valuesB64 chargeScheme chains coloring
    autoopt.uff|{"docId":"$W","steps":20,"tolerance":0.1,"frozen":[0]}|
    autoopt.apply|{"docId":"$W","positions":[[0,0,0],[0,0,1],[0,1,0]]}|
    command.agentRefusal|{"line":"save x"}|
    calc.programs|{}|x
    calc.setProgramPath|{"program":"xtb","path":"Z:/none/xtb.exe"}|
    calc.setDefaults|{"programs":{"gaussian":{"method":"B3LYP","basis":"6-31G(d)"}},"nprocs":0,"memoryMB":0}|
    calc.preview|{"docId":"$W","baseName":"job","spec":{"program":"gaussian","task":"optimize","charge":0,"multiplicity":1,"method":"B3LYP","basis":"6-31G(d)","nprocs":4,"memoryMB":4000,"frozenAtoms":[0],"excitedStates":{"roots":5},"solvation":{"model":"pcm","solvent":"water"},"extraKeywords":["SCF=XQC"],"extraInput":"x","checkpointName":"c"}}|geometry
    calc.preview|{"docId":"$W","spec":{"program":"orca","task":"scan","method":"B3LYP","basis":"def2-SVP","nprocs":4,"memoryMB":4000,"scan":{"atoms":[0,1],"start":0.9,"end":1.5,"steps":5}}}|
    calc.preview|{"docId":"$W","spec":{"program":"qchem","task":"scan","method":"B3LYP","basis":"def2-SVP","nprocs":4,"memoryMB":4000,"scan":{"atoms":[1,0,2],"start":90,"end":120,"steps":5}}}|
    calc.preview|{"docId":"$W","spec":{"program":"xtb","task":"optimize","charge":0,"multiplicity":1,"frozenAtoms":[0]}}|
    calc.checkInput|{"program":"gaussian","text":"%mem=99999999999999999999GB\n#p hf\n\nt\n\n0 1\nH 0 0 0\n\n","inputFile":"job.xyz"}|
    calc.parseGeometry|{"text":"! B3LYP def2-SVP\n%maxcore 9000000000000000000\n%pal nprocs 9000000000 end\n* xyz 0 1\nH 0 0 0\nH 0 0 0.7\n*\n","fileName":"a.inp","open":false,"title":"t"}|path
    calc.parseGeometry|{"text":"%mem=90000000000000000000GB\n%nprocshared=99999999999\n#p hf/sto-3g\n\nt\n\n0 1\nH 0 0 0\nH 0 0 0.7\n\n","fileName":"a.gjf"}|
    calc.cancel|{"jobId":"j99"}|
    jobs.list|{}|x
    calc.preflight|{"docId":"$W"}|
    job.files|{"jobId":"j99"}|directory
    job.readFile|{"jobId":"j99","name":"x.out","maxBytes":100}|directory
    lookup.sources|{}|x
    lookup.identify|{"docId":"$W","offline":true}|
    drawing.depict|{"docId":"$F","atoms":[0],"selection":[0],"explicitHydrogens":true,"atomNumbers":true,"bondLength":20}|smiles colorByElement frame
    drawing.depict|{"smiles":"CCO","bondLength":20}|
    drawing.export|{"smiles":"CCO","format":"svg","bondLength":20,"atomNumbers":true}|
    drawing.export|{"smiles":"CCO","format":"pdf","bondLength":20}|
    structure.fromSMILES|{"smiles":"CO","target":"none","name":"n"}|
    structure.build|{"kind":"complex","geometry":"octahedral","metal":"Co3+","ligands":["Cl","Cl","en","en"],"isomer":1,"target":"none"}|
    structure.build|{"kind":"peptide","sequence":"AG","shape":"beta","mirrored":true,"start":"acetyl","end":"methylamide"}|
    structure.build|{"kind":"dna","sequence":"AC","single":true}|
    structure.build|{"kind":"solvent","docId":"$W","solvent":"water","padding":4,"distance":2,"seed":1}|edge count shell
    structure.buildOptions|{}|x
    protein.ramachandran|{"docId":"$F"}|
    structure.fromSketch|{"atoms":[{"x":0,"y":0,"z":6,"charge":0},{"x":1,"y":0,"z":8,"charge":0}],"bonds":[{"a":0,"b":1,"order":1}],"layout":true,"build":true,"target":"none"}|name
    collection.open|{"path":"Z:/none/x.sdf"}|
    collection.rows|{"collectionId":"$C","indices":[0,1]}|
    collection.rows|{"collectionId":"$C","offset":1,"limit":2}|
    collection.depict|{"collectionId":"$C","indices":[0],"bondLength":20}|
    collection.filter|{"collectionId":"$C","text":"a","substructure":"CO","sort":"index","descending":true}|
    collection.entry|{"collectionId":"$C","index":0,"open":false}|
    collection.close|{"collectionId":"zz"}|
    energy.read|{"paths":["Z:/none/x.out"]}|
    energy.diagram|{"levels":[{"label":"a","energy":-1,"ts":false},{"label":"b","energy":-0.99,"ts":true}],"unit":"kcal","kind":"electronic","reference":0,"decimals":1,"title":"t","width":760,"height":460,"format":"svg"}|showValues showAxis highlightTS colors
    energy.diagram|{"levels":[{"label":"a","energy":-1,"ts":false},{"label":"b","energy":-0.99,"ts":true}],"width":760,"height":460,"format":"pdf"}|
    crystal.supercell|{"docId":"$X","n":[2,1,1]}|
    crystal.wrap|{"docId":"$X"}|
    render.rayTrace|{"spheresB64":"AAAAAAAAAAAAAAAAAACAPwAAgD8AAAAAAAAAAAAAgD8=","camera":{"origin":[0,0,5],"forward":[0,0,-1],"up":[0,1,0],"fovY":35,"orthoHalfHeight":3,"orthographic":true},"width":24,"height":16,"samples":1,"aoRays":1,"aoDistance":3,"specular":0.3,"shininess":40,"background":[1,1,1,1]}|meshes flat shadows cylindersB64
    render.rayTrace|{"spheresB64":"AAAAAAAAAAAAAAAAAACAPwAAgD8AAAAAAAAAAAAAgD8=","camera":{"origin":[0,0,5],"forward":[0,0,-1],"up":[0,1,0],"tanHalfFovY":0.3},"width":24,"height":16,"samples":1,"aoRays":1}|
    command.execute|{"docId":"$W","line":"measure 1 2","shownOrbital":0}|chargeScheme pathOrbitals autoOptimise frame view
    command.complete|{"docId":"$W","line":"sty","cursor":3}|
    command.writeExport|{"token":"x","base64":"AAAA"}|text
    session.save|{"path":"Z:/none/x.vibeview","docs":["$W"],"views":{}}|
    session.load|{"path":"Z:/none/x.vibeview"}|
    files.list|{"folder":"Z:/none"}|
    files.convert|{"path":"Z:/none/x.xyz","format":"pdb"}|destination
    cancel|{"id":99999999}|
    cluster.list|{}|x
    cluster.hosts|{}|x
    cluster.templates|{"scheduler":"slurm"}|
    cluster.save|{"cluster":{"id":"","name":"fuzz","host":"hpc.example.org","user":"me","port":22,"scheduler":"slurm","folder":"~/vibeview","cores":4,"memoryMB":8000,"wallTime":"24:00:00","modules":{"orca":"orca"},"templates":{}}}|
    cluster.delete|{"clusterId":"zz"}|
    cluster.test|{"cluster":{"id":"","name":"t","host":"hpc.example.org","scheduler":"torque","port":22}}|
    cluster.acceptHostKey|{"fingerprint":"SHA256:x"}|
    cluster.forgetHostKey|{"names":["hpc.example.org"]}|
    cluster.prepare|{"clusterId":"$K","docId":"$W","spec":{"program":"orca","task":"optimize","method":"B3LYP","basis":"def2-SVP","nprocs":4,"memoryMB":4000},"resources":{"cores":4,"memoryMB":5000,"wallTime":"1-00:00:00","partition":"p","account":"a","modules":"orca"},"script":"x"}|
    cluster.submit|{"clusterId":"$K","docId":"$W","spec":{"program":"xtb","task":"optimize"},"resources":{"cores":4},"script":"x"}|
    cluster.poll|{"clusterId":"$K"}|
    cluster.cancel|{"jobId":"zz"}|
    cluster.fetch|{"jobId":"zz"}|
    cluster.forget|{"jobId":"zz"}|
    """#

    /// JSON text put in place of a parameter.
    static let fuzzValues = ["null", "true", "0", "-1", "0.5", "1000000", "9007199254740000", "-9000000000000000", "1e300", "-1e300", "1e999", "-1e999",
                             "\"\"", #""nan""#, #""1e999""#, #""\u0000x""#, "[]", "[-1]", "[99999999]", "[0,0,0]", "[1e300,1e300,1e300]", "[[]]", "{}"]

    /// Console lines with numbers out of range.
    static let fuzzCommands = ["measure 0 1", "measure 1 99999999999999999999", "select 1-99999999", "select 5-1", "supercell 99999999 2 2", "supercell -1",
                               "shift 1e300 0 0", "shift nan 0 0", "shift rotate 1e300 0 0", "orbital 99999999999", "orbital -5", "vibration -3", "vibration 1e30",
                               "layer opacity all nan", "layer show 99999999", "traj 9999999999", "traj speed 1e300", "density total nan", "density total 1e300",
                               "surface ses probe=nan", "surface ses probe=1e300", "surface ses probe=-1", "excited 99999999 nto nan", "label 1e9",
                               "export image x.png width 99999999999", "color 1 #zzzzzz", "nmr H 1e300", "traj -1",
                               "clip 1e300", "clip x nan", "esp extrema 1e300", "esp extrema -1", "cube scale x 1e999", "cube subtract x y 0 0", "dipole 5"]

    /// Every variant of `base` with one value (at any depth) replaced by `raw`, plus `extra` top-level names.
    static func fuzzVariants(_ base: JSON, extra: [String]) -> [(String, JSON)] {
        let mark = JSON.string("@FUZZ@")
        func walk(_ j: JSON, _ name: String) -> [(String, JSON)] {
            switch j {
            case .object(let o):
                return o.keys.sorted().flatMap { k -> [(String, JSON)] in
                    var here = o; here[k] = mark
                    return [(name + "." + k, .object(here))] + walk(o[k]!, name + "." + k).map { n, v in var c = o; c[k] = v; return (n, .object(c)) }
                }
            case .array(let a):
                return a.indices.flatMap { i -> [(String, JSON)] in
                    var here = a; here[i] = mark
                    return [("\(name)[\(i)]", .array(here))] + walk(a[i], "\(name)[\(i)]").map { n, v in var c = a; c[i] = v; return (n, .array(c)) }
                }
            default: return []
            }
        }
        var out = walk(base, "")
        if case .object(let o) = base { for k in extra { var c = o; c[k] = mark; out.append(("." + k, .object(c))) } }
        return out
    }

    static func runFuzz(check: (String, Bool, String) -> Void, dataDirectory: String?, share: Int = 0, of shares: Int = 1) async {
        let sent = Collector()
        let writer = OutputWriter()
        writer.setSink { sent.add($0) }
        let engine = Engine(out: writer)
        var id = 0
        /// Sends a request given as text; returns the reply, or nil when there isn't exactly one.
        func send(_ method: String, _ params: String) async -> JSON? {
            id += 1
            let before = sent.count
            engine.handleLine(#"{"id":\#(id),"method":"\#(method)","params":\#(params)}"#)
            await engine.tracker.waitAll()
            let replies = sent.from(before).compactMap { try? JSON.parse($0) }.filter { $0["id"]?.intValue == id }
            return replies.count == 1 ? replies[0] : nil
        }
        func open(_ text: String, _ name: String) async -> String {
            let p: JSON = ["text": .string(text), "fileName": .string(name)]
            return await send("doc.openText", p.serialized())?["result"]?["docId"]?.stringValue ?? ""
        }
        let frames = "4\na\nC 0 0 0\nO 0 0 1.4\nH 0.9 0 -0.4\nH 0 0.9 1.7\n4\nb\nC 0 0 0\nO 0 0 1.5\nH 0.9 0 -0.4\nH 0 0.9 1.8\n"
        let poscar = "NaCl\n1.0\n5.6 0 0\n0 5.6 0\n0 0 5.6\nNa Cl\n1 1\nDirect\n0 0 0\n0.5 0.5 0.5\n"
        let sdf = FileManager.default.temporaryDirectory.appendingPathComponent("vv-fuzz-\(UUID().uuidString).smi")
        try? "CCO ethanol\nCC(=O)O acid\nc1ccccc1 benzene\n".write(to: sdf, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: sdf) }
        let cp: JSON = ["path": .string(sdf.path)]
        let collection = await send("collection.open", cp.serialized())?["result"]?["collectionId"]?.stringValue ?? "C1"

        let texts = ["$W": (waterXYZ, "water.xyz"), "$O": (h2Molden, "h2.molden"), "$V": (waterModesMolden, "w.molden"),
                     "$F": (frames, "f.xyz"), "$X": (poscar, "POSCAR")]
        /// Opens the documents that `line` names.
        func documents(for line: String = "$W $O $V $F $X") async -> [String: String] {
            var d = ["$C": collection]
            for (k, t) in texts where line.contains(k) { d[k] = await open(t.0, t.1) }
            if line.contains("$L"), let f = d["$F"] {
                d["$L"] = await send("layer.add", #"{"docId":"\#(f)"}"#)?["result"]?["layer"]?["layerId"]?.stringValue ?? ""
            }
            if line.contains("$K") {
                let c = #"{"cluster":{"name":"\#(UUID().uuidString)","host":"hpc.example.org"}}"#
                d["$K"] = await send("cluster.save", c)?["result"]?["cluster"]?["id"]?.stringValue ?? ""
            }
            if line.contains("$T"), let dir = dataDirectory {
                let md = URL(fileURLWithPath: dir).appendingPathComponent("io/md")
                let p: JSON = ["path": .string(md.appendingPathComponent("water_box.gro").path)]
                let t = await send("doc.open", p.serialized())?["result"]?["docId"]?.stringValue ?? ""
                let q: JSON = ["docId": .string(t), "path": .string(md.appendingPathComponent("water_box.xtc").path)]
                _ = await send("md.load", q.serialized())
                d["$T"] = t
            }
            return d
        }
        func close(_ d: [String: String]) async { for (k, v) in d where k != "$C" && k != "$L" && k != "$K" { _ = await send("doc.close", #"{"docId":"\#(v)"}"#) } }
        let first = await documents()
        check("fuzz: documents", first.values.allSatisfy { !$0.isEmpty }, "\(first)")
        await close(first)

        let changing: Set<String> = ["edit.apply", "edit.pasteFragment", "zmatrix.edit", "zmatrix.apply", "zmatrix.addAtom", "xyztext.apply",
                                     "crystal.supercell", "crystal.wrap", "autoopt.uff", "autoopt.apply", "structure.fromSMILES", "layer.remove"]
        for (row, line) in fuzzTable.split(separator: "\n").enumerated() where row % shares == share {
            let f = line.split(separator: "|", maxSplits: 1).map(String.init)
            let bar = f[1].lastIndex(of: "|")!
            let method = f[0], extra = f[1][f[1].index(after: bar)...].split(separator: " ").map(String.init)
            guard let base = try? JSON.parse(String(f[1][..<bar])) else { check("fuzz: \(method) table", false, String(f[1])); continue }
            if Log.verbose { Log.info("fuzz \(line.prefix(120))") }
            var docs = await documents(for: String(line))
            func filled(_ s: String) -> String { docs.reduce(s) { $0.replacingOccurrences(of: $1.key, with: $1.value) } }
            var bad: [String] = [], n = 0
            for (name, variant) in fuzzVariants(base, extra: extra) {
                for raw in fuzzValues {   // file names among them end up in the self-test's scratch folder
                    if changing.contains(method) { await close(docs); docs = await documents(for: String(line)) }
                    let text = filled(variant.serialized()).replacingOccurrences(of: "\"@FUZZ@\"", with: raw)
                    let t0 = Date()
                    let r = await send(method, text)
                    n += 1
                    let s = Date().timeIntervalSince(t0)
                    if r == nil { bad.append("\(name)=\(raw): no reply") }
                    if let c = r?["error"]?["code"]?.stringValue, c == "internal" { bad.append("\(name)=\(raw): \(r!["error"]!.serialized())") }
                    if s > 30 { bad.append("\(name)=\(raw): \(Int(s)) s") }
                }
            }
            await close(docs)
            check("fuzz: \(method)", bad.isEmpty, bad.isEmpty ? "\(n) requests" : bad.prefix(4).joined(separator: "; "))
        }
        guard share == 0 else { return }   // the rest once
        // The console
        var docs = await documents()
        var bad: [String] = []
        for c in fuzzCommands {
            for d in ["$W", "$O", "$X"] {
                let p: JSON = ["docId": .string(docs[d]!), "line": .string(c)]
                let r = await send("command.execute", p.serialized())
                if r == nil || r?["error"]?["code"]?.stringValue == "internal" { bad.append(c) }
            }
            await close(docs); docs = await documents()
        }
        await close(docs)
        check("fuzz: console", bad.isEmpty, bad.isEmpty ? "\(fuzzCommands.count) lines" : bad.joined(separator: "; "))

        // Broken lines: one error each, and the engine goes on.
        let lines = ["{", "[]", "3", "\"x\"", "{\"id\":1e999,\"method\":\"engine.ping\"}", "{\"id\":-5}", "{\"id\":7,\"method\":3}",
                     "{\"id\":7,\"method\":\"engine.ping\",\"params\":\"\\ud800\"}x", String(repeating: "[", count: 200_000),
                     "{\"id\":7,\"params\":" + String(repeating: "{\"a\":", count: 100_000), "{\"id\":7,\"method\":\"engine.ping\",\"params\":\"\\u12\"}", "\u{FFFD}\u{0}"]
        var unanswered: [Int] = []
        for (k, l) in lines.enumerated() {
            let before = sent.count
            engine.handleLine(l)
            await engine.tracker.waitAll()
            let r = sent.from(before)
            if r.count != 1 || (try? JSON.parse(r[0]))?["error"] == nil { unanswered.append(k) }
        }
        let ping = await send("engine.ping", #"{"s":"\ud800 \udc00\ud83d"}"#)
        check("fuzz: broken lines", unanswered.isEmpty && ping?["result"]?["pong"]?.boolValue == true, "\(unanswered)")
        let left = await engine.store.all().map(\.displayTitle)
        check("fuzz: documents closed", left.count < 700, "\(left.count) left by doc.new and the like")
    }
}
