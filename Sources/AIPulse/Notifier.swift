import Foundation

enum Notifier {
    static func deliver(title: String, subtitle: String, body: String) {
        var script = "display notification \"\(escapeApplescript(body))\""
        script += " with title \"\(escapeApplescript(title))\""
        if !subtitle.isEmpty {
            script += " subtitle \"\(escapeApplescript(subtitle))\""
        }

        let run = {
            var error: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&error)
            if let error = error {
                fputs("notification failed: \(error)\n", stderr)
            }
        }

        if Thread.isMainThread {
            run()
        } else {
            DispatchQueue.main.async(execute: run)
        }
    }

    private static func escapeApplescript(_ text: String) -> String {
        var result = ""
        for char in text {
            if char == "\\" {
                result.append("\\\\")
            } else if char == "\"" {
                result.append("\\\"")
            } else {
                result.append(char)
            }
        }
        return result
    }
}
