import Foundation

/// Text rules for short subtitle clauses. Foundation only, so CI can test it.
enum CaptionText {
    /// A Chinese or Japanese character, or one word in other scripts.
    struct Unit {
        let range: Range<String.Index>
        let key: String
        let isCJK: Bool
        var weight: Double { isCJK ? 1 : 1.8 }
    }

    static let strongStops: Set<Character> = ["。", "！", "？", ".", "!", "?", "；", ";"]
    static let softStops: Set<Character> = ["，", ",", "、"]
    private static let fillers: Set<String> = ["嗯", "啊", "呃", "哦", "唔", "诶", "uh", "um", "hmm", "mm", "ah", "oh"]

    static func isCJK(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0x3040...0x30FF).contains(value) || (0x3400...0x9FFF).contains(value)
            || (0xF900...0xFAFF).contains(value)
    }

    static func units(_ text: String) -> [Unit] {
        var units: [Unit] = []
        var wordStart: String.Index?
        var index = text.startIndex

        func endWord(at end: String.Index) {
            guard let start = wordStart else { return }
            units.append(Unit(range: start..<end, key: text[start..<end].lowercased(), isCJK: false))
            wordStart = nil
        }

        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if isCJK(character) {
                endWord(at: index)
                units.append(Unit(range: index..<next, key: String(character), isCJK: true))
            } else if character.isLetter || character.isNumber {
                if wordStart == nil { wordStart = index }
            } else if wordStart != nil, "'’.,".contains(character), next < text.endIndex,
                      text[next].isLetter || text[next].isNumber, !isCJK(text[next]) {
                // Part of a word: I'm, 3.5, 1,000
            } else {
                endWord(at: index)
            }
            index = next
        }
        endWord(at: text.endIndex)
        return units
    }

    static func isFiller(_ text: String) -> Bool {
        units(text).allSatisfy { fillers.contains($0.key) }
    }

    /// Joins two pieces of one sentence, adding a space only between non-CJK words.
    static func join(_ first: String, _ second: String) -> String {
        guard let end = first.last, let start = second.first else { return first + second }
        let noSpace = isCJK(end) || isCJK(start) || "，、。！？；".contains(end)
        return first + (noSpace ? "" : " ") + second
    }

    /// Single stray words and fillers are usually music mistaken for speech.
    static func isNoise(_ text: String) -> Bool {
        let found = units(text)
        if found.isEmpty || found.allSatisfy({ fillers.contains($0.key) }) { return true }
        return found.count == 1 && !text.contains(where: { strongStops.contains($0) })
    }

    /// Keeps the newest part of `text`, cutting only between words.
    static func latest(_ text: String, maxCharacters: Int = 42, maxWords: Int = 28) -> String {
        let found = units(text)
        let limit = found.contains(where: \.isCJK) ? maxCharacters : maxWords
        guard found.count > limit else { return text }
        return "…" + String(text[found[found.count - limit].range.lowerBound...])
    }

    /// The longest tail of `text`, cut between words, that `fits`.
    static func tail(_ text: String, fits: (String) -> Bool) -> String {
        if fits(text) { return text }
        let found = units(text)
        guard found.count > 1 else { return text }
        var low = 1, high = found.count - 1
        while low < high {
            let middle = (low + high) / 2
            if fits("…" + String(text[found[middle].range.lowerBound...])) { high = middle } else { low = middle + 1 }
        }
        return "…" + String(text[found[low].range.lowerBound...])
    }
}

struct SegmentationConfig: Codable, Equatable, Sendable {
    var pause: TimeInterval = 2.2
    var maxLength: Double = 40
    var splitOnClauses = false
}

/// Splits a growing transcript into clauses. A committed clause never changes again,
/// even if the recognizer later rewrites the words.
struct ClauseSegmenter {
    var config = SegmentationConfig()
    /// Wait after a final full stop, which the recognizer often rewrites.
    static let stopDelay: TimeInterval = 0.9

    private(set) var tail = ""
    private var committed: [String] = []
    /// Unfinished words kept from an earlier recognition utterance.
    private var carry = ""
    private var raw = ""
    /// `carry` followed by the current utterance.
    private var transcript = ""
    private var nextID = 1
    private var shown = false
    private var start = Date()
    private var lastChange = Date()

    /// Call when the recognizer starts a new utterance or request. Unfinished words are
    /// carried over, so only punctuation, a real pause or the length limit ends a line.
    mutating func endUtterance() {
        var kept = tail
        // Apple adds a full stop whenever an utterance ends, even in mid-sentence.
        while let last = kept.last, last == "。" || last == "." { kept.removeLast() }
        if CaptionText.isFiller(kept) { kept = "" }
        carry = kept
        tail = kept
        transcript = kept
        raw = ""
        committed = []
    }

    /// Once the carried words are committed they can be forgotten.
    private mutating func dropCarry() {
        let count = CaptionText.units(carry).count
        guard count > 0, committed.count >= count else { return }
        committed.removeFirst(count)
        carry = ""
        transcript = raw
    }

    mutating func update(_ newTranscript: String, now: Date) -> [CaptionSegment] {
        guard !newTranscript.isEmpty, newTranscript != raw else { return [] }
        raw = newTranscript
        transcript = CaptionText.join(carry, raw)
        var output: [CaptionSegment] = []

        while true {
            let units = CaptionText.units(transcript)
            let offset = tailOffset(units)
            let rest = Array(units[offset...])
            guard !rest.isEmpty, let cut = cutIndex(rest) else { break }
            let end = cut + 1 < rest.count ? rest[cut + 1].range.lowerBound : transcript.endIndex
            let clause = String(transcript[rest[0].range.lowerBound..<end])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            committed += rest[0...cut].map(\.key)
            dropCarry()
            output += finish(clause, now: now)
        }

        let units = CaptionText.units(transcript)
        let offset = tailOffset(units)
        let latest = offset < units.count
            ? String(transcript[units[offset].range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        if !latest.isEmpty, latest != tail {
            if tail.isEmpty { start = now }
            tail = latest
            lastChange = now
            if !tail.isEmpty, shown || !CaptionText.isNoise(tail) {
                shown = true
                output.append(segment(tail, isFinal: false, now: now))
            }
        }
        return output
    }

    /// Commits after a pause, or sooner when the clause already ends in punctuation.
    mutating func tick(now: Date) -> [CaptionSegment] {
        guard let last = tail.last else { return [] }
        let stopped = CaptionText.strongStops.contains(last)
            || (config.splitOnClauses && CaptionText.softStops.contains(last))
        guard now.timeIntervalSince(lastChange) >= (stopped ? min(Self.stopDelay, config.pause) : config.pause) else { return [] }
        return commitTail(now: now)
    }

    mutating func commitTail(now: Date) -> [CaptionSegment] {
        guard !tail.isEmpty else { return [] }
        let units = CaptionText.units(transcript)
        let offset = tailOffset(units)
        committed += units[offset...].map(\.key)
        dropCarry()
        let clause = tail
        tail = ""
        return finish(clause, now: now)
    }

    private mutating func finish(_ clause: String, now: Date) -> [CaptionSegment] {
        if !shown, CaptionText.isNoise(clause) { return [] }
        if !shown { start = now }
        let done = segment(clause, isFinal: true, now: now)
        nextID += 1
        shown = false
        tail = ""
        start = now
        return [done]
    }

    private func segment(_ text: String, isFinal: Bool, now: Date) -> CaptionSegment {
        CaptionSegment(id: nextID, text: text, isFinal: isFinal, start: start, end: now)
    }

    /// Index of the first uncommitted unit, found by matching the last committed words.
    private mutating func tailOffset(_ units: [CaptionText.Unit]) -> Int {
        guard !committed.isEmpty else { return 0 }
        let expected = committed.count
        // Try the last three words, then fewer in case one of them was rewritten.
        for length in stride(from: min(3, committed.count), through: 1, by: -1) {
            let anchor = Array(committed.suffix(length))
            for distance in 0...6 {
                for end in [expected - distance, expected + distance]
                where end >= length && end <= units.count {
                    if units[(end - length)..<end].map(\.key) == anchor { return end }
                }
            }
        }
        // The recognizer started over with a new utterance.
        if units.count + 4 < committed.count
            || (units.count < committed.count && units.first?.key != committed.first) {
            committed = []
            return 0
        }
        return min(expected, units.count)
    }

    /// Where to cut the uncommitted words: at punctuation, or at the length limit.
    private func cutIndex(_ rest: [CaptionText.Unit]) -> Int? {
        var weight = 0.0
        var lengthCut = 0
        for index in rest.indices {
            weight += rest[index].weight
            if weight > config.maxLength {
                // Leave the two newest words free, as they are still likely to change.
                return max(min(lengthCut, rest.count - 3), 0)
            }
            lengthCut = index
            // Punctuation counts once more words follow it.
            guard index + 1 < rest.count else { break }
            let between = transcript[rest[index].range.upperBound..<rest[index + 1].range.lowerBound]
            if between.contains(where: { CaptionText.strongStops.contains($0) }), weight >= 2 { return index }
            if config.splitOnClauses, weight >= 4,
               between.contains(where: { CaptionText.softStops.contains($0) }) { return index }
        }
        return nil
    }
}
