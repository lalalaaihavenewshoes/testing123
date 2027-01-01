@preconcurrency import AVFoundation

enum ASREvent: Sendable {
    case partial(String)   // the whole current utterance
    case utteranceEnd      // the next partial starts a new utterance
    case failure(String)
}

/// A speech recognition backend. `append` is called on the audio thread.
protocol ASRProvider: AnyObject, Sendable {
    func start() async throws
    func append(_ buffer: AVAudioPCMBuffer)
    func stop()
}

enum ASRError: LocalizedError {
    case notAuthorized
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .notAuthorized: return "Allow Speech Recognition in Settings > BiliSubs."
        case .unavailable(let what): return what
        }
    }
}

enum EngineKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case legacy = "Apple Legacy"
    case analyzer = "Apple SpeechAnalyzer"
    case whisper = "Whisper Local"
    var id: String { rawValue }
}

/// Converts microphone buffers to an engine's format. Use from one thread.
final class Resampler {
    private final class Feed: @unchecked Sendable {
        var buffer: AVAudioPCMBuffer?
    }
    private let format: AVAudioFormat
    private var converter: AVAudioConverter?

    init(to format: AVAudioFormat) { self.format = format }

    func convert(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter?.inputFormat != input.format {
            converter = AVAudioConverter(from: input.format, to: format)
            converter?.primeMethod = .none
        }
        let ratio = format.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 32
        guard let converter,
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        let feed = Feed()
        feed.buffer = input
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            guard let next = feed.buffer else {
                status.pointee = .noDataNow
                return nil
            }
            feed.buffer = nil
            status.pointee = .haveData
            return next
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}
