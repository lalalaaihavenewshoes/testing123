import Foundation

struct SpeechLanguage: Identifiable, Sendable {
    let id: String            // SFSpeechRecognizer locale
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
}

enum DisplayMode: String, CaseIterable, Identifiable, Sendable {
    case bilingual = "Bilingual"
    case translated = "Translated Only"
    case original = "Original Only"
    var id: String { rawValue }
}

struct HistoryEntry: Codable, Identifiable, Sendable {
    var id = UUID()
    let session: String
    let start: Date
    let end: Date
    let original: String
    let translation: String
}

struct TranslationJob: Sendable {
    let session: String
    let segment: CaptionSegment
    let source: String
    let target: String
    var key: String { "\(session)#\(segment.id)" }
}
