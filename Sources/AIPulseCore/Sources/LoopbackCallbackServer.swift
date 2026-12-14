import Foundation
import Network

public struct CallbackResult: Equatable, Sendable {
    public let query: [String: String]
}

public final class LoopbackCallbackServer: @unchecked Sendable {
    private let donePage: String
    private let failPage: String
    private let queue = DispatchQueue(label: "aipulse.loopback-callback")
    private let lock = NSLock()
    private var listener: NWListener?
    private var received: CallbackResult?
    private var waiter: CheckedContinuation<CallbackResult?, Never>?

    public init(donePage: String, failPage: String) {
        self.donePage = donePage
        self.failPage = failPage
    }

    public func start() async throws -> Int {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 0)
        let listener = try NWListener(using: parameters)
        lock.withLock { self.listener = listener }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    if let port = listener.port {
                        continuation.resume(returning: Int(port.rawValue))
                    } else {
                        continuation.resume(throwing: URLError(.cannotConnectToHost))
                    }
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func waitForCallback(timeout: Duration) async -> CallbackResult? {
        await withCheckedContinuation { (continuation: CheckedContinuation<CallbackResult?, Never>) in
            let ready = lock.withLock { () -> CallbackResult? in
                if let received {
                    return received
                }
                waiter = continuation
                return nil
            }
            if let ready {
                continuation.resume(returning: ready)
            }
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.resolve(nil)
            }
        }
    }

    public func stop() {
        let listener = lock.withLock { () -> NWListener? in
            let current = self.listener
            self.listener = nil
            return current
        }
        listener?.cancel()
    }

    private func resolve(_ result: CallbackResult?) {
        let continuation = lock.withLock { () -> CheckedContinuation<CallbackResult?, Never>? in
            if let waiting = waiter {
                waiter = nil
                return waiting
            }
            if let result {
                received = result
            }
            return nil
        }
        continuation?.resume(returning: result)
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            var buffer = buffer
            if let data {
                buffer.append(data)
            }
            let headersComplete = buffer.range(of: Data("\r\n\r\n".utf8)) != nil
            if headersComplete || isComplete || error != nil {
                self?.respond(connection, to: buffer)
            } else {
                self?.receive(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, to request: Data) {
        guard let text = String(data: request, encoding: .utf8),
              let requestLine = text.components(separatedBy: "\r\n").first else {
            connection.cancel()
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2,
              parts[0] == "GET",
              let components = URLComponents(string: String(parts[1])),
              components.path == "/callback" else {
            write(connection, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            return
        }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            if let value = item.value, query[item.name] == nil {
                query[item.name] = value
            }
        }
        let body = query["code"] != nil ? donePage : failPage
        write(connection, "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)")
        resolve(CallbackResult(query: query))
    }

    private func write(_ connection: NWConnection, _ response: String) {
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
