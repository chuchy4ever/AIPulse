import Foundation

public struct CLIAuthProbe: Sendable {
    public static let searchPath = ["~/.local/bin", "~/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

    private let timeout: Duration
    private let argumentsOverride: [String]?
    private let resolveExecutable: @Sendable (String) -> URL?

    public init(
        timeout: Duration = .seconds(10),
        argumentsOverride: [String]? = nil,
        resolveExecutable: (@Sendable (String) -> URL?)? = nil
    ) {
        self.timeout = timeout
        self.argumentsOverride = argumentsOverride
        self.resolveExecutable = resolveExecutable ?? { Self.executable(named: $0) }
    }

    public func claude() async -> ProviderAuth {
        guard let output = await run("claude", arguments: ["auth", "status"], mergeStderr: false) else {
            return Self.notLoggedIn
        }
        return Self.parseClaude(output)
    }

    public func codex() async -> ProviderAuth {
        guard let output = await run("codex", arguments: ["login", "status"], mergeStderr: true) else {
            return Self.notLoggedIn
        }
        return Self.parseCodex(String(decoding: output, as: UTF8.self))
    }

    public static func parseClaude(_ data: Data) -> ProviderAuth {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return notLoggedIn
        }
        return ProviderAuth(
            loggedIn: object["loggedIn"] as? Bool ?? false,
            email: object["email"] as? String,
            subscriptionType: object["subscriptionType"] as? String,
            method: object["authMethod"] as? String,
            account: nil
        )
    }

    public static func parseCodex(_ text: String) -> ProviderAuth {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("Logged in") else {
            return notLoggedIn
        }
        let method: String?
        if trimmed.contains("API key") {
            method = "API key"
        } else if trimmed.contains("ChatGPT") {
            method = "ChatGPT"
        } else {
            method = nil
        }
        var account: String?
        let parts = trimmed.components(separatedBy: " - ")
        if parts.count > 1 {
            let candidate = parts[parts.count - 1].trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.contains("***") {
                account = candidate
            }
        }
        return ProviderAuth(loggedIn: true, email: nil, subscriptionType: nil, method: method, account: account)
    }

    private static let notLoggedIn = ProviderAuth(loggedIn: false, email: nil, subscriptionType: nil, method: nil, account: nil)

    private static func executable(named name: String) -> URL? {
        for directory in searchPath {
            let expanded = (directory as NSString).expandingTildeInPath
            let candidate = (expanded as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    private func run(_ name: String, arguments: [String], mergeStderr: Bool) async -> Data? {
        guard let executable = resolveExecutable(name) else {
            return nil
        }
        let process = Process()
        let pipe = Pipe()
        let state = RunState()
        let handle = pipe.fileHandleForReading
        process.executableURL = executable
        process.arguments = argumentsOverride ?? arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = mergeStderr ? pipe : FileHandle.nullDevice
        handle.readabilityHandler = { readable in
            let chunk = readable.availableData
            if chunk.isEmpty {
                readable.readabilityHandler = nil
            } else {
                state.append(chunk)
            }
        }
        let limit = timeout
        let launched = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            process.terminationHandler = { _ in
                continuation.resume(returning: true)
            }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: false)
                return
            }
            try? pipe.fileHandleForWriting.close()
            Task {
                do {
                    try await Task.sleep(for: limit)
                } catch {
                    return
                }
                guard process.isRunning else {
                    return
                }
                state.markTimedOut()
                process.terminate()
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }
        guard launched else {
            handle.readabilityHandler = nil
            try? handle.close()
            return nil
        }
        handle.readabilityHandler = nil
        state.drainPending(from: handle)
        // Closing the read end is required: a child that outlives the CLI keeps the pipe open and would block the reader.
        try? handle.close()
        guard !state.timedOut, process.terminationReason == .exit else {
            return nil
        }
        return state.output
    }
}

private final class RunState: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var didTimeOut = false

    var output: Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }

    var timedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didTimeOut
    }

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        data.append(chunk)
    }

    func markTimedOut() {
        lock.lock()
        defer { lock.unlock() }
        didTimeOut = true
    }

    func drainPending(from handle: FileHandle) {
        let descriptor = handle.fileDescriptor
        var chunk = [UInt8](repeating: 0, count: 4096)
        var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        while poll(&poller, 1, 0) > 0 {
            let count = read(descriptor, &chunk, chunk.count)
            guard count > 0 else {
                return
            }
            append(Data(chunk[0..<count]))
        }
    }
}
