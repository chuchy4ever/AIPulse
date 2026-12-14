import Foundation

public enum CorePaths {
    public static var claudeProjectsDirectory: URL {
        let base: URL
        if let configured = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !configured.isEmpty {
            base = URL(fileURLWithPath: configured, isDirectory: true)
        } else {
            base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        }
        return base.appendingPathComponent("projects", isDirectory: true)
    }

    public static var pricingFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/aipulse/pricing.json")
    }

    public static var reportFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/aipulse/report-v1.json")
    }

    public static var tokenDeadMarker: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/aipulse/.token-dead")
    }

    public static var tokenAlertMarker: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/aipulse/.token-alert")
    }

    public static var signedInFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/aipulse/.signed-in-at")
    }

    public static var tokenReminderMarker: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/aipulse/.token-reminder")
    }
}
