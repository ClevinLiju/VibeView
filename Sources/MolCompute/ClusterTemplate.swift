import Foundation
import MolIO

/// Job scripts with placeholders. A line whose placeholder has no value is left out ("#SBATCH --account={account}"
/// without an account), so that one script serves with and without it.
public enum ClusterTemplate {
    /// {name: what it stands for}, in the order the editor lists them.
    public static let placeholders: [(name: String, meaning: String)] = [
        ("name", "job name"), ("cores", "cores"), ("memory", "memory of the job in MB"), ("walltime", "wall time, hours:minutes:seconds"),
        ("partition", "partition or queue"), ("account", "account or project"), ("modules", "a \"module load …\" line"),
        ("input", "input file"), ("output", "output file"), ("base", "file name without its ending"), ("arguments", "command line of xtb"),
    ]
    public static let scriptName = "job.sh"
    /// What the job leaves behind when its program has ended: its exit code. Tells a finished job from a killed one when
    /// the queue has already forgotten it.
    public static let exitName = "vibeview.exit"
    /// What the queue system itself says (killed for its wall time, out of memory).
    public static let logName = "scheduler.log"

    /// The script for a new cluster. Slurm: sbatch(1). PBS Pro: qsub(1B), "-l select=1:ncpus=…:mem=…". Torque: qsub "-l nodes=1:ppn=…".
    public static func standard(_ scheduler: ClusterScheduler, _ program: QCProgram) -> String {
        let mpi = program == .orca   // ORCA starts one MPI process per core; the others run threads
        var l = ["#!/bin/bash -l"]
        switch scheduler {
        case .slurm:
            l += ["#SBATCH --job-name={name}", "#SBATCH --nodes=1", mpi ? "#SBATCH --ntasks={cores}" : "#SBATCH --ntasks=1"]
            if !mpi { l.append("#SBATCH --cpus-per-task={cores}") }
            l += ["#SBATCH --mem={memory}M", "#SBATCH --time={walltime}", "#SBATCH --partition={partition}", "#SBATCH --account={account}",
                  "#SBATCH --output=\(logName)", "#SBATCH --no-requeue", "", "cd \"$SLURM_SUBMIT_DIR\" || exit 1"]
        case .pbspro:
            l += ["#PBS -S /bin/bash", "#PBS -N {name}", "#PBS -l select=1:ncpus={cores}\(mpi ? ":mpiprocs={cores}" : ":ompthreads={cores}"):mem={memory}mb",
                  "#PBS -l walltime={walltime}", "#PBS -q {partition}", "#PBS -A {account}", "#PBS -j oe", "#PBS -o \(logName)", "#PBS -r n", "",
                  "cd \"$PBS_O_WORKDIR\" || exit 1"]
        case .torque:
            l += ["#PBS -S /bin/bash", "#PBS -N {name}", "#PBS -l nodes=1:ppn={cores}", "#PBS -l mem={memory}mb", "#PBS -l walltime={walltime}",
                  "#PBS -q {partition}", "#PBS -A {account}", "#PBS -j oe", "#PBS -o \(logName)", "#PBS -r n", "", "cd \"$PBS_O_WORKDIR\" || exit 1"]
        }
        l += ["{modules}", ""]
        switch program {
        case .orca:
            l += ["# With several cores ORCA must be started by its full path.", "\"$(command -v orca)\" {input} > {output} 2> {base}.stderr.txt", "status=$?",
                  "# The orbitals, in a form VibeView can draw.", "orca_2mkl {base} -molden > /dev/null 2>&1"]
        case .gaussian:
            l += ["export GAUSS_SCRDIR=\"${TMPDIR:-$PWD}\"", "g16 < {input} > {output} 2> {base}.stderr.txt", "status=$?",
                  "# The orbitals, in a form VibeView can draw.", "[ -f {base}.chk ] && formchk {base}.chk {base}.fchk > /dev/null 2>&1"]
        case .qchem:
            l += ["export QCSCRATCH=\"${TMPDIR:-$PWD}\"", "qchem -nt {cores} {input} {output} 2> {base}.stderr.txt", "status=$?"]
        case .xtb:
            l += ["export OMP_NUM_THREADS={cores} OMP_MAX_ACTIVE_LEVELS=1 OMP_STACKSIZE=1G", "ulimit -s unlimited 2> /dev/null",
                  "xtb {arguments} > {output} 2>&1", "status=$?"]
        }
        l += ["", "echo $status > \(exitName)", "exit $status", ""]
        return l.joined(separator: "\n")
    }

    /// Puts the values in. `{word}` that isn't a placeholder, and `${word}` of the shell, stay as they are.
    public static func fill(_ template: String, _ values: [String: String]) -> String {
        let known = Set(placeholders.map(\.name))
        var lines: [String] = []
        for line in template.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            var out = "", rest = line[...], drop = false
            while let open = rest.firstIndex(of: "{") {
                let after = rest.index(after: open)
                let dollar = open > rest.startIndex && rest[rest.index(before: open)] == "$"
                if !dollar, let close = rest[after...].firstIndex(of: "}"), known.contains(String(rest[after..<close])) {
                    let v = values[String(rest[after..<close])] ?? ""
                    if v.isEmpty { drop = true }
                    out += rest[..<open] + v
                    rest = rest[rest.index(after: close)...]
                } else {
                    out += rest[...open]
                    rest = rest[after...]
                }
            }
            if !drop { lines.append(out + rest) }
        }
        return lines.joined(separator: "\n")
    }

    /// The values for a planned job. Every one passed ClusterRules, or is quoted.
    public static func values(_ plan: CalcJobPlan, name: String, resources r: ClusterResources, scheduler: ClusterScheduler) -> [String: String] {
        let modules = r.modules.split(separator: " ").joined(separator: " ")
        return [
            "name": ClusterRules.jobName(name, scheduler), "cores": String(r.cores), "memory": String(r.memoryMB),
            "walltime": ClusterRules.wallTime(r.wallTime) ?? "", "partition": r.partition, "account": r.account,
            "modules": modules.isEmpty ? "" : "module load " + modules, "input": plan.inputFileName, "output": plan.outputFileName,
            "base": plan.baseName,
            "arguments": plan.arguments.map { a in
                a.utf8.allSatisfy { ("a"..."z").contains(Character(UnicodeScalar($0))) || ("A"..."Z").contains(Character(UnicodeScalar($0)))
                    || ("0"..."9").contains(Character(UnicodeScalar($0))) || "._-/=,:+".utf8.contains($0) } && !a.isEmpty ? a : ShellQuote.single(a)
            }.joined(separator: " "),
        ]
    }

    /// What looks wrong in a script about to be sent, for the user to decide.
    public static func warnings(_ script: String, plan: CalcJobPlan, resources r: ClusterResources, memoryMB: Int) -> [String] {
        let inputFile = plan.inputFileName
        var out: [String] = []
        if [.orca, .gaussian].contains(plan.program) {
            let asked = cores(in: plan.inputText, program: plan.program)
            if let a = asked, a != r.cores { out.append("The input asks for \(a) core\(a == 1 ? "" : "s"), the job for \(r.cores).") }
            if asked == nil, r.cores > 1 { out.append("The input sets no number of cores, so \(plan.program.displayName) will use only one of the \(r.cores).") }
        }
        if memoryMB > 0, r.memoryMB < memoryMB { out.append("The input may use \(memoryMB) MB, but the job gets only \(r.memoryMB) MB.") }
        if !script.hasPrefix("#!") { out.append("The job script doesn't start with a \"#!\" line, which Slurm refuses.") }
        if !script.contains(inputFile) { out.append("The job script doesn't mention the input file \(inputFile).") }
        if !script.contains(exitName) { out.append("Without the \(exitName) line VibeView may not see how the job ended once the queue has forgotten it.") }
        return out
    }

    /// The number of cores an ORCA or Gaussian input asks for; nil when it doesn't say.
    static func cores(in text: String, program: QCProgram) -> Int? {
        let patterns = program == .orca ? ["(?i)\\bnprocs\\s*=?\\s*[0-9]+", "(?im)^\\s*!.*\\bpal[0-9]+\\b"] : ["(?im)^\\s*%nproc[a-z]*\\s*=\\s*[0-9]+"]
        for p in patterns {
            guard let r = text.range(of: p, options: .regularExpression) else { continue }
            let t = text[r]
            // "PAL8" may stand anywhere in its line; the other two end with the number.
            let digits = p.contains("pal") ? t.lowercased().components(separatedBy: "pal").last ?? "" : String(t.reversed().prefix(while: \.isNumber).reversed())
            if let n = Int(digits.prefix(while: \.isNumber)) { return n }
        }
        return nil
    }
}
