#if DEBUG
import Foundation

/// The real program for a read-only run (`-readOnly YES`) that setup can be clicked through with.
/// `ProcessRunner` refuses every command that changes this Mac; for setup's own commands, this
/// answers then as if they had worked. The menu's on and off, and its login switch, stay refused.
struct ReadOnlyRunner: ProgramRunner {
    private let real: ProcessRunner

    init(program: URL) { real = ProcessRunner(program: program, readOnly: true) }

    func run(_ command: PocketCommand) async throws -> ProgramOutput {
        do {
            return try await real.run(command)
        } catch ProcessRunner.Problem.refused {
            let json = switch command {
            case .configure: Canned.configured
            case .serve: Canned.serveOn
            case .serviceInstall: Canned.installed
            case .check, .status, .pair, .start, .stop, .restart, .serviceAtLogin: throw ProcessRunner.Problem.refused
            }
            return ProgramOutput(exitCode: 0, stdout: Data(json.utf8))
        }
    }
}
#endif
