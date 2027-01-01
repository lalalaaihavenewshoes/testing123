import Foundation

enum HistoryStore {
    private static var fileURL: URL {
        URL.applicationSupportDirectory.appending(path: "history.json")
    }

    static func load() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        if let entries = try? JSONDecoder().decode([HistoryEntry].self, from: data) { return entries }
        // Keep an unreadable file instead of overwriting it with an empty history.
        try? data.write(to: URL.applicationSupportDirectory.appending(path: "history-unreadable.json"))
        return []
    }

    static func save(_ entries: [HistoryEntry]) {
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory,
                                                 withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
    }

    static func search(_ entries: [HistoryEntry], _ query: String) -> [HistoryEntry] {
        guard !query.isEmpty else { return entries }
        return entries.filter {
            $0.original.localizedCaseInsensitiveContains(query)
                || $0.translated.localizedCaseInsensitiveContains(query)
        }
    }

    static func plainText(_ entries: [HistoryEntry]) -> String {
        entries.sorted { $0.timestamp < $1.timestamp }.map {
            let time = $0.timestamp.formatted(date: .omitted, time: .standard)
            return (["[\(time)]", $0.original, $0.translated].filter { !$0.isEmpty }).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// Times are relative to the first line.
    static func srt(_ entries: [HistoryEntry]) -> String {
        let sorted = entries.sorted { $0.timestamp < $1.timestamp }
        guard let origin = sorted.first?.timestamp else { return "" }
        return sorted.enumerated().map { index, entry in
            let start = entry.timestamp.timeIntervalSince(origin)
            let end = max(entry.end.timeIntervalSince(origin), start + 1)
            let lines = [entry.original, entry.translated].filter { !$0.isEmpty }.joined(separator: "\n")
            return "\(index + 1)\n\(stamp(start)) --> \(stamp(end))\n\(lines)\n"
        }.joined(separator: "\n")
    }

    static func stamp(_ seconds: TimeInterval) -> String {
        let ms = Int((seconds * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d",
                      ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
}
