import Foundation

struct HistoryStore: Sendable {
    private let url: URL
    static let limit = 40

    init(directory: URL? = nil) {
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appending(path: "Liuli")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        url = root.appending(path: "history.jsonl")
    }

    func load() -> [HistoryEntry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let lines = text.split(separator: "\n")
        let entries = lines.reversed().compactMap { line in
            try? decoder.decode(HistoryEntry.self, from: Data(line.utf8))
        }
        let recent = Array(entries.prefix(Self.limit))
        // Migrate older 200-entry archives without overwriting unreadable records.
        if entries.count > Self.limit && entries.count == lines.count {
            do { try save(recent) } catch { NSLog("[liuli] history migration failed: \(error)") }
        }
        return recent
    }

    func save(_ newestFirst: [HistoryEntry]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var blob = Data()
        for entry in newestFirst.prefix(Self.limit).reversed() {
            blob.append(try encoder.encode(entry))
            blob.append(0x0A)
        }
        try blob.write(to: url, options: .atomic)
    }

    func clear() throws {
        do { try FileManager.default.removeItem(at: url) }
        catch CocoaError.fileNoSuchFile {}
    }
}
