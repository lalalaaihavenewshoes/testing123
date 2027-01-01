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

exit(failures == 0 ? 0 : 1)
