import AppKit
import MolIO

/// Asked before running an input that starts other programs (Gaussian External and %Subst, ORCA ExtOpt, xtb --driver…):
/// fine when you wrote it, not when somebody sent it to you.
@MainActor
enum InputProgramsPrompt {
    static func confirm(_ text: String, program: QCProgram) -> Bool {
        let found = InputPrograms.found(in: text, program: program)
        guard !found.isEmpty else { return true }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "This input starts other programs"
        a.informativeText = "It uses \(found.joined(separator: ", ")), which makes \(program.title) run a program named in the input, with your permissions. Run it only if you wrote it or trust where it came from."
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Run Anyway")
        return a.runModal() == .alertSecondButtonReturn
    }
}
