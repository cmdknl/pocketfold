import Foundation

/// The pocketfold commands the app uses (docs/cli-json.md). Nothing else in the app starts a
/// program.
enum PocketCommand: Equatable, Sendable {
    case check, status, pair
    case configure(ConfigureSettings)
    case serve(replace: Bool)
    /// `atLogin`: whether the service starts at login; `nil` keeps what it is.
    case serviceInstall(atLogin: Bool?)
    case serviceAtLogin(Bool)
    case start, stop, restart

    var arguments: [String] {
        switch self {
        case .check: ["check", "--json"]
        case .status: ["status", "--json"]
        case .pair: ["pair", "--json"]
        case .configure: ["configure", "--json", "--stdin"]
        case .serve(let replace): ["serve", "--json"] + (replace ? ["--replace"] : [])
        case .serviceInstall(let atLogin):
            ["service", "install"] + (atLogin.map { ["--at-login", $0 ? "on" : "off"] } ?? []) + ["--json"]
        case .serviceAtLogin(let on): ["service", "at-login", on ? "on" : "off", "--json"]
        case .start: ["start", "--json"]
        case .stop: ["stop", "--json"]
        case .restart: ["restart", "--json"]
        }
    }

    /// What goes to the program's stdin.
    var input: Data? {
        guard case .configure(let settings) = self else { return nil }
        return try? JSONEncoder().encode(settings)
    }

    /// False for the commands that only look.
    var changesThisMac: Bool {
        switch self {
        case .check, .status, .pair: false
        default: true
        }
    }
}

struct ProgramOutput: Equatable, Sendable {
    var exitCode: Int32
    var stdout: Data
}

/// Runs one pocketfold command. The real one is `ProcessRunner`; tests and the Debug screens
/// use stand-ins.
protocol ProgramRunner: Sendable {
    func run(_ command: PocketCommand) async throws -> ProgramOutput
}

/// Runs pocketfold, the program inside the app.
struct ProcessRunner: ProgramRunner {
    enum Problem: Error { case refused }

    let program: URL
    /// Refuses every command that changes this Mac (Debug: `-readOnly YES`).
    var readOnly = false
    /// How long a command that only looks may take before it is stopped. The others are never
    /// stopped halfway.
    var lookTimeout: TimeInterval = 30

    /// `Contents/MacOS/pocketfold`, put there by scripts/build-backend.sh.
    static var bundledProgram: URL {
        Bundle.main.bundleURL.appending(path: "Contents/MacOS/pocketfold")
    }

    /// The app's own, and one more. pocketfold runs the program inside Tailscale.app, which is
    /// a command-line tool only when it seems to be in a terminal or this is set. From the Finder
    /// it would otherwise try to open Tailscale's window.
    static var environment: [String: String] {
        ProcessInfo.processInfo.environment.merging(["TAILSCALE_BE_CLI": "1"]) { $1 }
    }

    func run(_ command: PocketCommand) async throws -> ProgramOutput {
        if readOnly && command.changesThisMac { throw Problem.refused }
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result { try runAndWait(command) })
            }
        }
    }

    private func runAndWait(_ command: PocketCommand) throws -> ProgramOutput {
        let process = Process()
        process.executableURL = program
        process.arguments = command.arguments
        process.environment = Self.environment
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        let (stdin, stdout) = (Pipe(), Pipe())
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()

        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        if !command.changesThisMac {
            DispatchQueue.global().asyncAfter(deadline: .now() + lookTimeout, execute: timeout)
        }
        defer { timeout.cancel() }

        let writer = stdin.fileHandleForWriting
        // A program that ended already must not take the app down with SIGPIPE.
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        if let input = command.input { try? writer.write(contentsOf: input) }
        try? writer.close()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ProgramOutput(exitCode: process.terminationStatus, stdout: data)
    }
}
