import Foundation

public enum TokenAlert: Equatable, Sendable {
    case expired
    case restored
    case reminder
}

public struct TokenAlertState: Equatable, Sendable {
    public var alertShown: Bool
    public var signedInAt: Date?
    public var reminderShown: Bool

    public init(alertShown: Bool, signedInAt: Date?, reminderShown: Bool) {
        self.alertShown = alertShown
        self.signedInAt = signedInAt
        self.reminderShown = reminderShown
    }
}

public enum TokenAlertPolicy {
    public static let remindAfter: TimeInterval = 24 * 86400

    public static func decide(signedOut: Bool, state: TokenAlertState, now: Date) -> (alerts: [TokenAlert], newState: TokenAlertState) {
        var newState = state
        var alerts: [TokenAlert] = []
        if signedOut && !state.alertShown {
            alerts.append(.expired)
            newState.alertShown = true
        }
        if !signedOut && state.alertShown {
            alerts.append(.restored)
            newState.alertShown = false
        }
        if !state.reminderShown, let signedInAt = state.signedInAt, now.timeIntervalSince(signedInAt) >= remindAfter {
            alerts.append(.reminder)
            newState.reminderShown = true
        }
        return (alerts, newState)
    }

    public static func loadState(dataDirectory: URL) -> TokenAlertState {
        let fileManager = FileManager.default
        let signedInAt = (try? String(contentsOf: dataDirectory.appendingPathComponent(".signed-in-at"), encoding: .utf8))
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return TokenAlertState(
            alertShown: fileManager.fileExists(atPath: dataDirectory.appendingPathComponent(".token-alert").path),
            signedInAt: signedInAt,
            reminderShown: fileManager.fileExists(atPath: dataDirectory.appendingPathComponent(".token-reminder").path)
        )
    }

    public static func save(_ s: TokenAlertState, dataDirectory: URL) {
        setMarker(".token-alert", present: s.alertShown, dataDirectory: dataDirectory)
        setMarker(".token-reminder", present: s.reminderShown, dataDirectory: dataDirectory)
    }

    private static func setMarker(_ name: String, present: Bool, dataDirectory: URL) {
        let url = dataDirectory.appendingPathComponent(name)
        if present {
            try? AtomicWrite.write(Data(), to: url)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
