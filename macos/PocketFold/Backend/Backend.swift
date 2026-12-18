import Foundation

enum BackendError: Error, Equatable {
    /// The command said no (exit 1), with its code and its sentence for a person.
    case failed(code: String, message: String)
    /// A usage error (exit 2): the program doesn't know the command, so it's older than the app.
    case tooOld
    /// A read-only run doesn't do what would change this Mac.
    case refused
    /// It didn't run, or answered something that isn't in docs/cli-json.md.
    case unreadable

    static let tooOldMessage = "Pocket's server is too old for this app."

    var message: String {
        switch self {
        case .failed(_, let message): message
        case .tooOld: Self.tooOldMessage
        case .refused: "Read-only run: nothing was changed."
        case .unreadable: "Pocket's server didn't give an answer this app can read."
        }
    }
}

/// pocketfold's commands with their answers decoded.
struct Backend: Sendable {
    let runner: any ProgramRunner
    /// A read-only run (Debug): what setup changes is only pretended, and its window says so.
    var isReadOnly = false

    func check() async throws(BackendError) -> CheckAnswer { try await ask(.check) }
    func status() async throws(BackendError) -> StatusAnswer { try await ask(.status) }
    func pair() async throws(BackendError) -> PairAnswer { try await ask(.pair) }
    func configure(_ settings: ConfigureSettings) async throws(BackendError) -> ConfigureAnswer {
        try await ask(.configure(settings))
    }
    func serve(replace: Bool = false) async throws(BackendError) -> ServeAnswer {
        try await ask(.serve(replace: replace))
    }
    func serviceInstall(atLogin: Bool?) async throws(BackendError) -> ServiceInstallAnswer {
        try await ask(.serviceInstall(atLogin: atLogin))
    }
    /// Doesn't start or stop the server.
    func serviceAtLogin(_ on: Bool) async throws(BackendError) -> AtLoginAnswer { try await ask(.serviceAtLogin(on)) }
    func start() async throws(BackendError) -> StatusAnswer { try await ask(.start) }
    func stop() async throws(BackendError) -> StatusAnswer { try await ask(.stop) }
    func restart() async throws(BackendError) -> StatusAnswer { try await ask(.restart) }

    private func ask<Answer: Decodable>(_ command: PocketCommand) async throws(BackendError) -> Answer {
        let output: ProgramOutput
        do {
            output = try await runner.run(command)
        } catch ProcessRunner.Problem.refused {
            throw .refused
        } catch {
            throw .unreadable
        }
        return try Self.read(output)
    }

    static func read<Answer: Decodable>(_ output: ProgramOutput) throws(BackendError) -> Answer {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        switch output.exitCode {
        case 0:
            guard let answer = try? decoder.decode(Answer.self, from: output.stdout) else { throw .unreadable }
            return answer
        case 2:
            throw .tooOld
        default:
            guard let no = try? decoder.decode(ErrorAnswer.self, from: output.stdout), let code = no.error
            else { throw .unreadable }
            throw .failed(code: code, message: no.message ?? code)
        }
    }
}
