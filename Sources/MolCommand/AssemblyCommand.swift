import Foundation

// `assembly [list|asu|<id>]`: the biological assemblies a PDB or mmCIF file describes, built as atoms or taken back to the
// atoms of the file (the asymmetric unit). Contexts that know the source file adopt `AssemblyCommandHost`.

public protocol AssemblyCommandHost: AnyObject {
    /// One line per choice ("* 1  tetramer (author and PISA) · 4 chains · 4,779 atoms").
    func assemblyList() throws -> [String]
    /// nil: the file's own atoms. Returns what was done.
    func showAssembly(_ id: String?) throws -> String
}

extension CommandRegistry {
    public static let assemblyCommand = CommandDefinition(
        name: "assembly", aliases: ["biounit"], usage: "assembly [list|asu|<id>]",
        summary: "Biological assemblies of a PDB or mmCIF file: list them, build one (assembly 1), or go back to the atoms of the file (assembly asu)."
    ) { inv in
        guard let host = inv.context as? AssemblyCommandHost else { throw CommandError("assemblies are not supported here") }
        guard inv.arguments.count <= 1 else { throw CommandError("usage: assembly [list|asu|<id>]") }
        switch inv.arguments.first?.lowercased() {
        case nil, "list"?:
            return CommandOutput(try host.assemblyList().map { CommandMessage(.info, $0) })
        case "asu"?, "file"?, "off"?:
            return CommandOutput(try host.showAssembly(nil))
        default:
            return CommandOutput(try host.showAssembly(inv.arguments[0]))
        }
    }
}
