import Foundation
import AppKit
import AIPulseCore

class ServiceWatcher {
    private let stateFilePath: URL

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dir = home.appendingPathComponent(".local/share/aipulse")
        self.stateFilePath = dir.appendingPathComponent("notify-state.json")

        // Ensure directory exists
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func checkAndNotify(report: UsageReport, config: Config) {
        var previousStates = loadStates()
        var hasChanges = false

        // Check Anthropic components
        for component in report.services["anthropic"]?.components ?? [] {
            let key = "anthropic:\(component.id)"
            let oldStatus = previousStates[key]
            if oldStatus != component.status {
                previousStates[key] = component.status
                hasChanges = true
            }

            // Only notify if we've seen this component before
            if let oldStatus = oldStatus, oldStatus != component.status {
                if config.notifyServices.contains(key) {
                    sendNotification(componentName: component.name, fromStatus: oldStatus, toStatus: component.status, language: config.language)
                }
            }
        }

        // Check OpenAI components
        for component in report.services["openai"]?.components ?? [] {
            let key = "openai:\(component.id)"
            let oldStatus = previousStates[key]
            if oldStatus != component.status {
                previousStates[key] = component.status
                hasChanges = true
            }

            // Only notify if we've seen this component before
            if let oldStatus = oldStatus, oldStatus != component.status {
                if config.notifyServices.contains(key) {
                    sendNotification(componentName: component.name, fromStatus: oldStatus, toStatus: component.status, language: config.language)
                }
            }
        }

        if hasChanges {
            saveStates(previousStates)
        }
    }

    private func sendNotification(componentName: String, fromStatus: String, toStatus: String, language: String) {
        let key = toStatus == "operational" ? "notifications.up_title" : "notifications.down_title"
        send(headlineKey: key, componentName: componentName, status: toStatus, language: language)
    }

    private func send(headlineKey: String, componentName: String, status: String, language: String) {
        let headline = String(format: L.t(headlineKey, language), componentName as NSString)

        // The status itself is the useful part, so it goes in the body: a partial
        // outage and a full one are worth telling apart at a glance.
        let statusKey = "status.\(status)"
        var statusText = L.t(statusKey, language)
        if statusText == statusKey {
            statusText = L.t("status.unknown", language)
        }

        Notifier.deliver(title: "AIPulse", subtitle: headline, body: statusText)
    }

    private func loadStates() -> [String: String] {
        guard FileManager.default.fileExists(atPath: stateFilePath.path) else {
            return [:]
        }

        do {
            let data = try Data(contentsOf: stateFilePath)
            if let decoded = try JSONDecoder().decode([String: String].self, from: data) as [String: String]? {
                return decoded
            }
        } catch {
            fputs("Failed to load service state: \(error)\n", stderr)
        }

        return [:]
    }

    private func saveStates(_ states: [String: String]) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let encoded = try encoder.encode(states)
            try encoded.write(to: stateFilePath)
        } catch {
            fputs("Failed to save service state: \(error)\n", stderr)
        }
    }
}
