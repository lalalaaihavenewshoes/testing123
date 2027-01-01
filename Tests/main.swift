import AVFoundation
import Foundation

var failures = 0
func check(_ condition: Bool, _ name: String) {
    print(condition ? "ok   \(name)" : "FAIL \(name)")
    if !condition { failures += 1 }
}
func finals(_ segments: [CaptionSegment]) -> [String] { segments.filter(\.isFinal).map(\.text) }

let t0 = Date()
func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

// Punctuation commits a clause, and later rewrites do not change or repeat it.
var s = ClauseSegmenter()
_ = s.update("Hello there I'm Xin", now: at(0))
var out = s.update("Hello there, I'm Xin. Welcome to", now: at(0.3))
check(finals(out) == ["Hello there, I'm Xin."], "punctuation commits: \(finals(out))")
out = s.update("Hello there I am Xin. Welcome to my channel", now: at(0.6))
check(finals(out).isEmpty, "rewrite does not recommit: \(finals(out))")
check(s.tail == "Welcome to my channel", "tail holds only new words: \(s.tail)")

// A pause commits the tail; the next words start a new clause.
check(s.tick(now: at(2.0)).isEmpty, "1.4 s gap does not commit")
out = s.tick(now: at(3.0))
check(finals(out) == ["Welcome to my channel"], "pause commits: \(finals(out))")
out = s.update("Hello there I am Xin. Welcome to my channel today we cook", now: at(3.5))
check(s.tail == "today we cook", "new clause after pause: \(s.tail)")

// An utterance break in mid-sentence does not split the line.
var u = ClauseSegmenter()
_ = u.update("通过进一步观察我们。", now: at(0))
u.endUtterance()
check(u.tick(now: at(1.8)).isEmpty, "1.8 s pause keeps the line open")
out = u.update("可以发现褶皱都是沿着荷叶边向上的面两边产生的", now: at(2.0))
check(finals(out).isEmpty, "no split: \(finals(out))")
check(u.tail == "通过进一步观察我们可以发现褶皱都是沿着荷叶边向上的面两边产生的", "sentence stays whole: \(u.tail)")
out = u.tick(now: at(4.5))
check(finals(out).count == 1, "long pause commits once")
u.endUtterance()
_ = u.update("然后我们继续", now: at(5))
check(u.tail == "然后我们继续", "committed words are not repeated: \(u.tail)")

// English pieces are joined with a space.
var e = ClauseSegmenter()
_ = e.update("we can", now: at(0))
e.endUtterance()
_ = e.update("see it", now: at(1))
check(e.tail == "we can see it", "joined: \(e.tail)")

// Commas never split.
var c = ClauseSegmenter()
out = c.update("首先我们打开软件，然后新建一个图层，", now: at(0))
check(finals(out).isEmpty && c.tick(now: at(1.5)).isEmpty, "commas do not split")

// Very long Chinese speech is cut at the length limit.
var zh = ClauseSegmenter()
let piece = "今天我们来看一下这个非常有意思的游戏它的画面和音乐都做得特别好大家一定要试试看"
let long = piece + piece
out = zh.update(long, now: at(0))
check(!finals(out).isEmpty && finals(out).allSatisfy { $0.count > 30 && $0.count <= 40 },
      "length limit: \(finals(out))")
check(finals(out).joined() + zh.tail == long, "no characters lost or repeated")

// A recognizer reset starts over.
var r = ClauseSegmenter()
_ = r.update("one two three four five six seven", now: at(0))
_ = r.tick(now: at(3))
_ = r.update("fresh start", now: at(4))
check(r.tail == "fresh start", "reset detected: \(r.tail)")

// Noise and fillers are not shown.
var n = ClauseSegmenter()
check(n.update("嗯", now: at(0)).isEmpty, "filler hidden")
check(n.tick(now: at(3)).isEmpty, "filler not committed")

// Trimming keeps whole words.
let words = (1...40).map { "word\($0)" }.joined(separator: " ")
check(CaptionText.latest(words).hasPrefix("…word13 "), "trim keeps whole words")

// Settings for line splitting are honoured.
var k = ClauseSegmenter()
k.config.splitOnClauses = true
out = k.update("首先我们打开软件，然后新建一个图层", now: at(0))
check(finals(out) == ["首先我们打开软件，"], "clause mode splits on commas: \(finals(out))")
var p = ClauseSegmenter()
p.config.pause = 0.8
_ = p.update("short pause setting", now: at(0))
check(finals(p.tick(now: at(1))) == ["short pause setting"], "pause setting")

// Fitting a single line keeps the newest words.
check(CaptionText.tail("one two three four five") { $0.count <= 12 } == "…four five", "ticker fit")

// History: old saves still load, and exports keep every line.
let old = """
[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","session":"a","start":0,"end":2,"original":"你好","translation":"Hello"}]
"""
let loaded = (try? JSONDecoder().decode([HistoryEntry].self, from: Data(old.utf8))) ?? []
check(loaded.first?.translated == "Hello" && loaded.first?.end.timeIntervalSinceReferenceDate == 2, "old history loads")
let many = (0..<2500).map { i in
    HistoryEntry(session: "s", timestamp: at(Double(i)), sourceLang: "zh-Hans", targetLang: "en-US",
                 original: "line \(i)", translated: "T\(i)", isFinal: true, segments: [])
}
check(HistoryStore.srt(many).contains("\n2500\n"), "SRT keeps every line")
check(HistoryStore.search(many, "t2499").count == 1, "search")

// Audio: gain is applied without clipping; filters are off by default.
func peak(_ tuning: AudioTuning, _ frequency: Double, amplitude: Float) -> Float {
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
    buffer.frameLength = 44_100
    for i in 0..<44_100 {
        buffer.floatChannelData![0][i] = amplitude * Float(sin(2 * .pi * frequency * Double(i) / 44_100))
    }
    let processor = AudioProcessor()
    processor.update(tuning)
    let output = processor.process(buffer).buffer
    return (22_050..<44_100).map { abs(output.floatChannelData![0][$0]) }.max()!
}
check(abs(peak(AudioTuning(), 60, amplitude: 0.5) - 0.5) < 0.01, "audio unchanged by default")
check(abs(peak(AudioTuning(gainDB: 12), 1000, amplitude: 0.1) - 0.398) < 0.01, "12 dB gain")
check(peak(AudioTuning(gainDB: 30), 1000, amplitude: 0.9) <= 1, "no clipping")
check(peak(AudioTuning(highPass: true), 40, amplitude: 0.5) < 0.05, "high-pass")

exit(failures == 0 ? 0 : 1)
