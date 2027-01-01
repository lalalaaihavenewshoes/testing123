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
check(s.tick(now: at(1.0)).isEmpty, "no commit during short gap")
out = s.tick(now: at(2.0))
check(finals(out) == ["Welcome to my channel"], "pause commits: \(finals(out))")
out = s.update("Hello there I am Xin. Welcome to my channel today we cook", now: at(2.5))
check(s.tail == "today we cook", "new clause after pause: \(s.tail)")

// Long Chinese speech is cut at the length limit.
var zh = ClauseSegmenter()
let long = "今天我们来看一下这个非常有意思的游戏它的画面和音乐都做得特别好大家一定要试试看"
out = zh.update(long, now: at(0))
check(!finals(out).isEmpty && finals(out).allSatisfy { $0.count <= 20 }, "length limit: \(finals(out))")
check(finals(out).joined() + zh.tail == long, "no characters lost or repeated")

// A recognizer reset starts over.
var r = ClauseSegmenter()
_ = r.update("one two three four five six seven", now: at(0))
_ = r.tick(now: at(2))
_ = r.update("fresh start", now: at(3))
check(r.tail == "fresh start", "reset detected: \(r.tail)")

// Noise and fillers are not shown.
var n = ClauseSegmenter()
check(n.update("嗯", now: at(0)).isEmpty, "filler hidden")
check(n.tick(now: at(2)).isEmpty, "filler not committed")

// Trimming keeps whole words.
let words = (1...30).map { "word\($0)" }.joined(separator: " ")
check(CaptionText.latest(words).hasPrefix("…word15 "), "trim keeps whole words")

// Voice filter: bass is cut, mid range passes.
func level(_ frequency: Double) -> Double {
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
    buffer.frameLength = 44_100
    for i in 0..<44_100 { buffer.floatChannelData![0][i] = Float(sin(2 * .pi * frequency * Double(i) / 44_100)) }
    let output = VoiceFilter(sampleRate: 44_100, channelCount: 1).process(buffer)
    let samples = (22_050..<44_100).map { Double(output.floatChannelData![0][$0]) }
    return (samples.map { $0 * $0 }.reduce(0, +) / Double(samples.count)).squareRoot() * 2.0.squareRoot()
}
check(level(60) < 0.05, "60 Hz cut: \(level(60))")
check(level(1000) > 0.9 && level(1000) < 1.1, "1 kHz passes: \(level(1000))")
check(level(10_000) < 0.65, "10 kHz reduced: \(level(10_000))")

exit(failures == 0 ? 0 : 1)
