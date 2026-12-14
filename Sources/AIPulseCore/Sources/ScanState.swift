import Foundation

public struct FileMark: Codable, Equatable {
    public var size: Int
    public var mtime: Double
    public var offset: Int

    public init(size: Int, mtime: Double, offset: Int) {
        self.size = size
        self.mtime = mtime
        self.offset = offset
    }
}

public struct ScanState: Codable, Equatable {
    public static let version = 1

    public var version: Int
    public var files: [String: FileMark]
    public var days: [String: [String: TokenCounts]]
    public var seen: [String: [String]]

    public init(files: [String: FileMark], days: [String: [String: TokenCounts]], seen: [String: [String]]) {
        self.version = Self.version
        self.files = files
        self.days = days
        self.seen = seen
    }

    public init() {
        self.init(files: [:], days: [:], seen: [:])
    }

    public static func load(from url: URL) -> ScanState {
        guard
            let data = try? Data(contentsOf: url),
            let state = try? JSONDecoder().decode(ScanState.self, from: data),
            state.version == Self.version
        else {
            return ScanState()
        }
        return state
    }

    public func save(to url: URL) throws {
        try AtomicWrite.write(JSONEncoder().encode(self), to: url)
    }
}

enum AtomicWrite {
    static func write(_ data: Data, to url: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = url.appendingPathExtension("tmp")
        try data.write(to: temp)
        if fileManager.fileExists(atPath: url.path) {
            _ = try fileManager.replaceItemAt(url, withItemAt: temp)
        } else {
            try fileManager.moveItem(at: temp, to: url)
        }
    }
}
