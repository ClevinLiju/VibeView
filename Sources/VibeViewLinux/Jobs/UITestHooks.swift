import Foundation
import CGtk
import MolCore
import MolBuild

/// Developer hook for exercising the calculation / job windows without clicking:
/// `VIBEVIEW_UITEST=<steps>` (comma-separated) runs once the first document window exists, e.g.
///   VIBEVIEW_UITEST=calc            Calculation Setup
///   VIBEVIEW_UITEST=xtb             Run xtb sheet
///   VIBEVIEW_UITEST=lookup:caffeine Find a Molecule, searching for the text after the colon
///   VIBEVIEW_UITEST=run-xtb         submit an xtb job through the queue (needs xtb or a stand-in executable)
///   VIBEVIEW_UITEST=stream-xtb      run xtb from the settings path with a streaming log (XTBJobRunner)
///   VIBEVIEW_UITEST=queue,prefs,about,input,output,log
/// Steps run 1.5 s apart. Inactive unless the variable is set.
@MainActor
enum UITestHooks {
    private static var started = false

    static func scheduleIfRequested() {
        guard !started, let spec = AppEnv.value("UITEST") else { return }
        started = true
        let steps = spec.split(separator: ",").map(String.init)
        MainLoop.after(1.0) { run(steps, 0) }
    }

    private static func run(_ steps: [String], _ i: Int) {
        guard i < steps.count else { return }
        guard let w = MainWindow.focused ?? MainWindow.windows.first else {
            MainLoop.after(0.5) { run(steps, i) }; return
        }
        let step = steps[i]
        let (name, arg) = step.firstIndex(of: ":").map { (String(step[..<$0]), String(step[step.index(after: $0)...])) } ?? (step, "")
        let ed = w.editor
        let q = JobQueue.shared
        switch name {
        case "calc": CalcSetupSheet.present(editor: ed, parent: w.window)
        case "xtb": XTBSettingsSheet.present(editor: ed, parent: w.window)
        case "lookup":
            NameLookupSheet.present(editor: ed, parent: w.window)
            if !arg.isEmpty { NameLookupSheet.testQuery = arg }
        case "queue": JobQueueWindow.shared.present()
        case "prefs": PreferencesWindow.present(parent: w.window)
        case "about": AboutDialog.present(parent: w.window)
        case "run-xtb":
            var s = CalcSetup(molecule: ed.molecule, program: .xtb)
            s.jobType = .optimize
            do { try q.submit(setup: s, molecule: ed.molecule, name: ed.molecule.title.isEmpty ? "test" : ed.molecule.title, documentURL: nil, autoOpen: arg == "open") }
            catch { FileHandle.standardError.write(Data("UITEST run-xtb: \(error.localizedDescription)\n".utf8)) }
            JobQueueWindow.shared.present()
        case "stream-xtb":
            XTBJobRunner.run(editor: ed, settings: XTBSettingsStore.load())
        case "input": if let j = q.jobs.last { q.showInput(j.id) }
        case "output": if let j = q.jobs.last { q.showOutput(j.id) }
        case "log": if let j = q.jobs.last { LogWindow.show(job: j) }
        case "dump":
            for j in q.jobs { print("UITEST job \(j.name) \(j.program.rawValue) \(j.status.label) energies=\(j.energies.count) dir=\(j.directory.path)") }
        case "quit": exit(0)
        default: FileHandle.standardError.write(Data("UITEST: unknown step \(name)\n".utf8))
        }
        MainLoop.after(1.5) { run(steps, i + 1) }
    }
}
