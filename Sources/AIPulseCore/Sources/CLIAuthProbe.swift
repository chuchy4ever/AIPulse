import Foundation

public struct CLIAuthProbe: Sendable {
    public static let searchPath = ["~/.local/bin", "~/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

    private let timeout: Duration

    public init(timeout: Duration = .seconds(10)) {
        self.timeout = timeout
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
        guard let executable = Self.executable(named: name) else {
            return nil
        }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = mergeStderr ? pipe : FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let handle = pipe.fileHandleForReading
        let reader = Task.detached(priority: .utility) {
            handle.readDataToEndOfFile()
        }
        let limit = timeout
        let watchdog = Task {
            do {
                try await Task.sleep(for: limit)
            } catch {
                return
            }
            if process.isRunning {
                process.terminate()
            }
        }
        let data = await reader.value
        watchdog.cancel()
        process.waitUntilExit()
        guard process.terminationReason == .exit else {
            return nil
        }
        return data
    }
}
