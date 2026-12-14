import Foundation

public struct ClaudeLogScanner {
    private static let chunkSize = 1 << 20
    private static let newline: UInt8 = 0x0A
    private static let usageMark = Data("\"usage\"".utf8)
    private static let userMark = Data("\"type\":\"user\"".utf8)
    private static let skipThreshold = 8 << 20
    private static let probeSize = 4096
    private static let syntheticModel = "<synthetic>"

    private let projectsDirectory: URL
    private let timeZone: TimeZone

    public init(projectsDirectory: URL, timeZone: TimeZone = .current) {
        self.projectsDirectory = projectsDirectory
        self.timeZone = timeZone
    }

    public func scan(state: inout ScanState, since: String) {
        var days = state.days
        var seen = state.seen.mapValues { Set($0) }
        var files: [String: FileMark] = [:]
        let decoder = JSONDecoder()

        for url in logFiles() {
            let key = url.path
            guard
                let attributes = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                attributes.isRegularFile == true,
                let size = attributes.fileSize,
                let modified = attributes.contentModificationDate
            else {
                continue
            }
            var start = 0
            if let saved = state.files[key], size >= saved.offset, canResume(url, at: saved.offset) {
                start = saved.offset
            }
            var fileDays: [String: [String: TokenCounts]] = [:]
            var fileSeen: [String: Set<String>] = [:]
            do {
                let offset = try readCompleteLines(of: url, from: start) { line in
                    guard line.range(of: Self.usageMark) != nil else {
                        return
                    }
                    add(line: line, since: since, decoder: decoder, seen: seen, days: &fileDays, fileSeen: &fileSeen)
                }
                for (day, models) in fileDays {
                    for (model, tokens) in models {
                        let current = days[day, default: [:]][model, default: .zero]
                        days[day, default: [:]][model] = current + tokens
                    }
                }
                for (day, keys) in fileSeen {
                    seen[day, default: []].formUnion(keys)
                }
                files[key] = FileMark(size: size, mtime: modified.timeIntervalSince1970, offset: offset)
            } catch {
                files[key] = state.files[key]
            }
        }

        state.files = files
        state.days = days.filter { $0.key >= since }
        state.seen = seen
            .filter { $0.key >= since && !$0.value.isEmpty }
            .mapValues { $0.sorted() }
    }

    private func logFiles() -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: projectsDirectory, includingPropertiesForKeys: nil) else {
            return []
        }
        var urls: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            urls.append(url)
        }
        return urls.sorted { $0.path < $1.path }
    }

    private func canResume(_ url: URL, at offset: Int) -> Bool {
        guard offset > 0 else {
            return true
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(offset - 1))) != nil, let byte = try? handle.read(upToCount: 1) else {
            return false
        }
        return byte == Data([Self.newline])
    }

    private func readCompleteLines(of url: URL, from start: Int, _ body: (Data) -> Void) throws -> Int {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(start))
        var offset = start
        var pending = Data()
        var searchFrom = pending.startIndex
        var skipping = false
        var skipped = 0
        while true {
            let finished: Bool = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: Self.chunkSize), !chunk.isEmpty else {
                    return true
                }
                if skipping {
                    guard let end = chunk.firstIndex(of: Self.newline) else {
                        skipped += chunk.count
                        return false
                    }
                    offset += skipped + (end - chunk.startIndex) + 1
                    skipped = 0
                    skipping = false
                    pending.append(chunk[(end + 1)...])
                } else {
                    pending.append(chunk)
                }
                var lineStart = pending.startIndex
                while let end = pending[searchFrom...].firstIndex(of: Self.newline) {
                    body(pending[lineStart..<end])
                    offset += end - lineStart + 1
                    lineStart = end + 1
                    searchFrom = lineStart
                }
                searchFrom = pending.endIndex
                let removed = lineStart - pending.startIndex
                pending.removeSubrange(pending.startIndex..<lineStart)
                searchFrom -= removed
                if pending.count > Self.skipThreshold,
                   pending.prefix(Self.probeSize).range(of: Self.usageMark) == nil,
                   pending.prefix(Self.probeSize).range(of: Self.userMark) != nil {
                    skipped = pending.count
                    pending = Data()
                    searchFrom = pending.startIndex
                    skipping = true
                }
                return false
            }
            if finished {
                break
            }
        }
        return offset
    }

    private func add(
        line: Data,
        since: String,
        decoder: JSONDecoder,
        seen: [String: Set<String>],
        days: inout [String: [String: TokenCounts]],
        fileSeen: inout [String: Set<String>]
    ) {
        guard
            let record = try? decoder.decode(LogRecord.self, from: line),
            let message = record.message,
            let model = message.model,
            model != Self.syntheticModel,
            let usage = message.usage,
            let timestamp = record.timestamp,
            let day = LocalDay.from(timestamp: timestamp, timeZone: timeZone),
            day >= since
        else {
            return
        }
        if let messageId = message.id, !messageId.isEmpty, let requestId = record.requestId, !requestId.isEmpty {
            let key = "\(messageId):\(requestId)"
            if seen[day]?.contains(key) == true || fileSeen[day]?.contains(key) == true {
                return
            }
            fileSeen[day, default: []].insert(key)
        }
        let tokens = TokenCounts(
            input: usage.inputTokens ?? 0,
            output: usage.outputTokens ?? 0,
            cacheCreation: usage.cacheCreationInputTokens ?? 0,
            cacheRead: usage.cacheReadInputTokens ?? 0
        )
        let current = days[day, default: [:]][model, default: .zero]
        days[day, default: [:]][model] = current + tokens
    }
}

private struct LogRecord: Decodable {
    let timestamp: String?
    let requestId: String?
    let message: Message?

    struct Message: Decodable {
        let id: String?
        let model: String?
        let usage: Usage?
    }

    struct Usage: Decodable {
        let inputTokens: Int?
        let outputTokens: Int?
        let cacheCreationInputTokens: Int?
        let cacheReadInputTokens: Int?

        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cacheCreationInputTokens = "cache_creation_input_tokens"
            case cacheReadInputTokens = "cache_read_input_tokens"
        }
    }
}
