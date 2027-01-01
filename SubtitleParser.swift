import Foundation

enum SubtitleError: LocalizedError {
    case unreadable
    case noCues

    var errorDescription: String? {
        switch self {
        case .unreadable: return "Could not decode the subtitle file."
        case .noCues: return "No SRT or WebVTT cues were found."
        }
    }
}

/// Handles both SRT and WebVTT: a cue is a "start --> end" line followed by text lines.
enum SubtitleParser {
    static func parse(data: Data) throws -> [SubtitleCue] {
        let hasUTF16BOM = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        let decoded = hasUTF16BOM
            ? String(data: data, encoding: .utf16)
            : String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
        guard let text = decoded else { throw SubtitleError.unreadable }
        return try parse(text)
    }

    static func parse(_ raw: String) throws -> [SubtitleCue] {
        let text = raw
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = text.components(separatedBy: "\n")

        var cues: [SubtitleCue] = []
        var index = 0
        while index < lines.count {
            let parts = lines[index].components(separatedBy: "-->")
            index += 1
            guard parts.count == 2,
                  let start = timestamp(parts[0]),
                  let end = timestamp(parts[1]),
                  end > start else { continue }

            var body: [String] = []
            while index < lines.count,
                  !lines[index].trimmingCharacters(in: .whitespaces).isEmpty,
                  !lines[index].contains("-->") {
                body.append(clean(lines[index]))
                index += 1
            }
            let joined = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                cues.append(SubtitleCue(startTime: start, endTime: end, text: joined))
            }
        }

        guard !cues.isEmpty else { throw SubtitleError.noCues }
        return cues.sorted { $0.startTime < $1.startTime }
    }

    /// Accepts HH:MM:SS,mmm (SRT), HH:MM:SS.mmm and MM:SS.mmm (VTT), plus trailing cue settings.
    private static func timestamp(_ field: String) -> TimeInterval? {
        guard let token = field.split(whereSeparator: \.isWhitespace).first else { return nil }
        let pieces = token.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard pieces.count == 2 || pieces.count == 3 else { return nil }
        var total: TimeInterval = 0
        for piece in pieces {
            guard let value = Double(piece), value >= 0 else { return nil }
            total = total * 60 + value
        }
        return total
    }

    private static func clean(_ line: String) -> String {
        line
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\{\\\\[^}]*\\}", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// Time lookup over cues sorted by start time.
struct SubtitleTrack {
    let cues: [SubtitleCue]
    private let longestCue: TimeInterval

    init(cues: [SubtitleCue] = []) {
        self.cues = cues.sorted { $0.startTime < $1.startTime }
        self.longestCue = cues.map { $0.endTime - $0.startTime }.max() ?? 0
    }

    /// All cues active at `time` (overlaps are stacked), or an empty string.
    func text(at time: TimeInterval) -> String {
        // Binary search for the first cue that starts after `time`.
        var low = 0
        var high = cues.count
        while low < high {
            let mid = (low + high) / 2
            if cues[mid].startTime <= time { low = mid + 1 } else { high = mid }
        }

        var active: [String] = []
        var i = low - 1
        while i >= 0, time - cues[i].startTime <= longestCue {
            if time < cues[i].endTime { active.append(cues[i].text) }
            i -= 1
        }
        return active.reversed().joined(separator: "\n")
    }
}
