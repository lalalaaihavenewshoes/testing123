import Foundation

struct SpeechLanguage: Identifiable, Sendable {
    let id: String            // speech locale
    let translationID: String // Translation framework language
    let name: String

    static let all: [SpeechLanguage] = [
        .init(id: "zh-CN", translationID: "zh-Hans", name: "Chinese (Mandarin)"),
        .init(id: "zh-TW", translationID: "zh-Hant", name: "Chinese (Taiwan)"),
        .init(id: "en-US", translationID: "en-US", name: "English"),
        .init(id: "ja-JP", translationID: "ja", name: "Japanese"),
        .init(id: "ko-KR", translationID: "ko", name: "Korean"),
        .init(id: "es-ES", translationID: "es", name: "Spanish"),
        .init(id: "fr-FR", translationID: "fr", name: "French"),
        .init(id: "de-DE", translationID: "de", name: "German")
    ]

    static func translationID(for speechID: String) -> String {
        all.first { $0.id == speechID }?.translationID ?? speechID
    }
}

enum DisplayMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case bilingual = "Bilingual"
    case translated = "Translated"
    case original = "Original"
    var id: String { rawValue }
}

enum CaptionStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case stacked = "Classic Stacked"
    case karaoke = "Karaoke Scroll"
    case ticker = "Compact Ticker"
    case log = "Transcript Log"
    var id: String { rawValue }
}

/// One recognized line, possibly still being spoken.
struct CaptionSegment: Sendable, Equatable {
    let id: Int
    let text: String
    let isFinal: Bool
    let start: Date
    let end: Date
}

/// A caption as shown on screen.
struct CaptionLine: Identifiable, Equatable, Sendable {
    let id: String
    var original: String
    var translation: String
    let start: Date
    var end: Date
}

/// What a caption shows for the chosen display mode.
struct DisplayItem: Identifiable, Equatable, Sendable {
    let id: String
    let source: String?   // smaller original line in bilingual mode
    let text: String

    init(_ line: CaptionLine, mode: DisplayMode) {
        id = line.id
        switch mode {
        case .original:
            source = nil
            text = line.original
        case .translated:
            source = nil
            text = line.translation.isEmpty ? "…" : line.translation
        case .bilingual:
            source = line.original
            text = line.translation.isEmpty ? "…" : line.translation
        }
    }
}

struct TimedText: Codable, Equatable, Sendable {
    var text: String
    var start: Date
    var end: Date
}

struct HistoryEntry: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var session: String
    var timestamp: Date
    var sourceLang: String
    var targetLang: String
    var original: String
    var translated: String
    var isFinal: Bool
    var segments: [TimedText]

    var end: Date { segments.last?.end ?? timestamp }

    init(session: String, timestamp: Date, sourceLang: String, targetLang: String,
         original: String, translated: String, isFinal: Bool, segments: [TimedText]) {
        self.session = session
        self.timestamp = timestamp
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.original = original
        self.translated = translated
        self.isFinal = isFinal
        self.segments = segments
    }

    private enum CodingKeys: String, CodingKey {
        case id, session, timestamp, sourceLang, targetLang, original, translated, isFinal, segments
    }
    private enum OldKeys: String, CodingKey { case start, end, translation }

    /// Also reads entries saved by earlier builds.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let old = try decoder.container(keyedBy: OldKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        session = try c.decodeIfPresent(String.self, forKey: .session) ?? "earlier"
        original = try c.decode(String.self, forKey: .original)
        let started = try c.decodeIfPresent(Date.self, forKey: .timestamp)
            ?? old.decode(Date.self, forKey: .start)
        timestamp = started
        sourceLang = try c.decodeIfPresent(String.self, forKey: .sourceLang) ?? ""
        targetLang = try c.decodeIfPresent(String.self, forKey: .targetLang) ?? ""
        translated = try c.decodeIfPresent(String.self, forKey: .translated)
            ?? old.decodeIfPresent(String.self, forKey: .translation) ?? ""
        isFinal = try c.decodeIfPresent(Bool.self, forKey: .isFinal) ?? true
        let ended = try old.decodeIfPresent(Date.self, forKey: .end) ?? started
        segments = try c.decodeIfPresent([TimedText].self, forKey: .segments)
            ?? [TimedText(text: original, start: started, end: ended)]
    }
}

struct TranslationJob: Sendable {
    let key: String
    let segment: CaptionSegment
    let source: String
    let target: String
}
