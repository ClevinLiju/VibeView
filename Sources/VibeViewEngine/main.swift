import Foundation
import MolCompute

// vibeview-engine: headless VibeView core for the Windows desktop front end (windows/).
// Protocol: docs/WINDOWS_PROTOCOL.md (newline-delimited JSON on stdin/stdout; diagnostics on stderr).

let arguments = Array(CommandLine.arguments.dropFirst())

func argumentValue(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}

if arguments.contains("--version") || arguments.contains("-v") {
    print("vibeview-engine \(engineVersion) (protocol \(protocolVersion), \(platformName))")
    exit(0)
}

if arguments.contains("--help") || arguments.contains("-h") {
    print("""
    usage: vibeview-engine [--stdio] [--wait-jobs]
           vibeview-engine --selftest [--data <TestData dir>] [--part main|fuzz:K/N]
           vibeview-engine --version

      --stdio       newline-delimited JSON requests on stdin, responses/events on stdout (default)
      --wait-jobs   at end of input, wait for running jobs instead of cancelling them
      --selftest    run in-process protocol round trips and exit 0 (pass) or 1 (fail)
      --data DIR    with --selftest: also open sample files from DIR (Sources/MolChecks/TestData)
      --part P      with --selftest: only a part, to run several at once: everything but the fuzzing (main), or the
                    K-th of N shares of it (fuzz:1/4 … fuzz:4/4)
    """)
    exit(0)
}

#if DEBUG
// Development builds: stands in for ssh.exe (VIBEVIEW_SSH names this program), with the made-up cluster in this folder.
if arguments.first == "-T", let folder = ProcessInfo.processInfo.environment["VIBEVIEW_FAKE_SSH"], let fake = FakeCluster(root: URL(fileURLWithPath: folder)) {
    let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    do {
        let e = try await fake.run(arguments, input, 60) { d in (try? FileHandle.standardOutput.write(contentsOf: d)) != nil }
        FileHandle.standardError.write(Data(e.stderr.utf8))
        exit(e.code)
    } catch { exit(255) }
}
// Makes that folder: --fake-cluster <folder> <slurm|pbspro|torque> <output file to answer with>
if arguments.first == "--fake-cluster", arguments.count == 4, let kind = ClusterScheduler(rawValue: arguments[2]), let fake = FakeCluster(root: URL(fileURLWithPath: arguments[1])) {
    do { try fake.install(kind, automatic: true, sample: arguments[3]) } catch { print("\(error)"); exit(1) }
    exit(0)
}
#endif

if arguments.contains("--selftest") {
    guard let part = SelfTest.Part(argumentValue("--part")) else { print("--part must be main or fuzz:K/N"); exit(2) }
    let ok = await SelfTest.run(dataDirectory: argumentValue("--data"), part: part)
    exit(ok ? 0 : 1)
}

await StdioServer.run(waitForJobs: arguments.contains("--wait-jobs"))
exit(0)
