import Foundation

/// Offline sample data so previews and first launch work without a network.
enum MockSubtitleLoader {
    static let srt = """
    1
    00:00:00,500 --> 00:00:03,500
    Welcome to BiliSubs.

    2
    00:00:04,000 --> 00:00:07,500
    Paste a BV link or a stream URL above.

    3
    00:00:08,000 --> 00:00:11,500
    Then import an .srt or .vtt file.

    4
    00:00:12,000 --> 00:00:16,000
    Drag me to move. Pinch me to resize.

    5
    00:00:16,500 --> 00:00:20,000
    Use the offset slider to fix timing drift.
    """

    static func load() -> [SubtitleCue] {
        (try? SubtitleParser.parse(srt)) ?? []
    }
}
