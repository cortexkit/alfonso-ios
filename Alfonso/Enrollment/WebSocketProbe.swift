import Foundation

/// Checks whether the network allows a WebSocket connection. The first
/// frame is enough: discard its contents and close without sending a message.
final class WebSocketProbe: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    enum Outcome: Equatable, Sendable {
        case succeeded, refused, failed, timedOut, cancelled
        /// The service shares no protocol version with this app.
        case appTooOld
    }

    private enum State {
        case idle
        case waiting(CheckedContinuation<Outcome, Never>)
        case resolved(Outcome)
        case done
    }

    private let finishLock = NSLock()
    private var state = State.idle

    func run(request: URLRequest) async -> Outcome {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: request)
        defer {
            task.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }
        return await waitForOutcome {
            task.resume()
            // The server sends its first frame unprompted; the probe sends nothing.
            task.receive { [weak self] result in
                self?.received(result, code: task.closeCode.rawValue, reason: task.closeReason,
                               status: (task.response as? HTTPURLResponse)?.statusCode)
            }
        }
    }

    func waitForOutcome(timeout: Duration = .seconds(15), start: () -> Void) async -> Outcome {
        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            finish(.timedOut)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let ready = finishLock.withLock { () -> Outcome? in
                    switch state {
                    case .idle:
                        state = .waiting(continuation)
                        return nil
                    case .resolved(let value):
                        state = .done
                        return value
                    case .waiting, .done:
                        preconditionFailure("A probe can only be used once")
                    }
                }
                if let ready { continuation.resume(returning: ready) }
                else if !Task.isCancelled { start() }
            }
        } onCancel: {
            finish(.cancelled)
        }
    }

    func finish(_ value: Outcome) {
        // Cancellation can arrive before the continuation, or race a delegate callback.
        let winner = finishLock.withLock { () -> CheckedContinuation<Outcome, Never>? in
            switch state {
            case .idle:
                state = .resolved(value)
                return nil
            case .waiting(let continuation):
                state = .done
                return continuation
            case .resolved, .done:
                return nil
            }
        }
        winner?.resume(returning: value)
    }

    func received(_ result: Result<URLSessionWebSocketTask.Message, any Error>, code: Int, reason: Data?, status: Int? = nil) {
        switch result {
        case .success: finish(.succeeded)
        case .failure(let error): finish(Self.failure(error, code: code, reason: reason, status: status))
        }
    }

    func closed(code: Int, reason: Data?) {
        // A diagnostic check reports a refusal. It must not try to renew the device token.
        finish(Self.isRefusal(code: code, reason: reason) ? .refused : .failed)
    }

    private static func isRefusal(code: Int, reason: Data?) -> Bool {
        code == URLSessionWebSocketTask.CloseCode.policyViolation.rawValue
            || (code == 4003 && reason == Data("device_token_expired".utf8))
    }

    private static func failure(_ error: any Error, code: Int, reason: Data?, status: Int?) -> Outcome {
        let urlError = (error as? URLError)?.code
        if error is CancellationError || urlError == .cancelled { return .cancelled }
        if status == CortexKitServiceCall.tooOldStatus { return .appTooOld }
        if status == 401 || status == 403 || isRefusal(code: code, reason: reason) { return .refused }
        return urlError == .timedOut ? .timedOut : .failed
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        closed(code: closeCode.rawValue, reason: reason)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            let socket = task as? URLSessionWebSocketTask
            let outcome = Self.failure(error, code: socket?.closeCode.rawValue ?? 0, reason: socket?.closeReason,
                                       status: (task.response as? HTTPURLResponse)?.statusCode)
            finish(outcome)
        }
    }
}


