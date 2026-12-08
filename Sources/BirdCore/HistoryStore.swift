import Foundation

public struct HistoryStore {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() throws -> [Identification] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([Identification].self, from: Data(contentsOf: url))
    }

    public func save(_ history: [Identification]) throws {
        let data = try JSONEncoder().encode(Array(history.prefix(100)))
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var excludedURL = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excludedURL.setResourceValues(values)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }
}
