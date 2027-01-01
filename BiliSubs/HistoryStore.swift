import Foundation

enum HistoryStore {
    private static var fileURL: URL {
        URL.applicationSupportDirectory.appending(path: "history.json")
    }

    static func load() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([HistoryEntry].self, from: data)) ?? []
    }

    static func save(_ entries: [HistoryEntry]) {
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory,
                                                 withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
    }

    static func plainText(_ entries: [HistoryEntry]) -> String {
        entries.sorted { $0.start < $1.start }.map {
            let time = $0.start.formatted(date: .omitted, time: .standard)
            return "[\(time)]\n\($0.original)\n\($0.translation)"
        }.joined(separator: "\n\n")
    }

    /// Times are relative to the first line of the session.
    static func srt(_ entries: [HistoryEntry]) -> String {
        let sorted = entries.sorted { $0.start < $1.start }
        guard let origin = sorted.first?.start else { return "" }
        return sorted.enumerated().map { index, entry in
            let start = entry.start.timeIntervalSince(origin)
            let end = max(entry.end.timeIntervalSince(origin), start + 1)
            let lines = [entry.original, entry.translation].filter { !$0.isEmpty }.joined(separator: "\n")
            return "\(index + 1)\n\(stamp(start)) --> \(stamp(end))\n\(lines)\n"
        }.joined(separator: "\n")
    }

    private static func stamp(_ seconds: TimeInterval) -> String {
        let ms = Int((seconds * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d",
                      ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
}
