import Foundation

enum StreamMessage: Sendable, Equatable {
    /// The socket is open (the first ping came back).
    case open
    case event(StreamEvent)
}

/// `/v0/stream` as an async sequence. Events are hints to refetch; the stream ends with an error
/// when the socket drops, and the caller reconnects. Event ids carry the client's host.
enum EventStream {
    static func connect(_ client: APIClient) -> AsyncThrowingStream<StreamMessage, Error> {
        AsyncThrowingStream { continuation in
            let task = client.session.webSocketTask(with: client.streamRequest())
            task.resume()

            let reader = Task {
                do {
                    try await ping(task)
                    continuation.yield(.open)
                    while !Task.isCancelled {
                        let message = try await task.receive()
                        guard case .string(let text) = message,
                            let event = try? client.decode(StreamEvent.self, from: Data(text.utf8))
                        else { continue }
                        continuation.yield(.event(event))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                reader.cancel()
                task.cancel(with: .goingAway, reason: nil)
            }
        }
    }

    private static func ping(_ task: URLSessionWebSocketTask) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            }
        }
    }
}
