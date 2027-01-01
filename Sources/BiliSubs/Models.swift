import Foundation

struct SubtitleCue: Identifiable, Equatable, Sendable {
    let id = UUID()
    let startTime: TimeInterval
    let endTime: TimeInterval
    let text: String
}

struct VideoSource: Equatable, Sendable {
    let url: URL
    let title: String
    var subtitlesURL: URL? = nil
}
