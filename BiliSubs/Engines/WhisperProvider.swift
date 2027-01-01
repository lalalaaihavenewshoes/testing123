@preconcurrency import AVFoundation
#if canImport(whisper)
import whisper

/// whisper.cpp on the CPU (Metal is not allowed while the app is in the background).
/// Audio is re-transcribed about once a second until a silence or 12 seconds.
final class WhisperProvider: ASRProvider, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.bilisubs.whisper", qos: .userInitiated)
    private let lock = NSLock()
    private let modelURL: URL
    private let language: String
    private let handler: @Sendable (ASREvent) -> Void

    private var samples: [Float] = []          // guarded by lock
    private let resampler: Resampler?          // audio thread only
    private var context: OpaquePointer?        // queue only
    private var timer: DispatchSourceTimer?    // queue only
    private var processedCount = 0             // queue only

    init(modelURL: URL, localeID: String, handler: @escaping @Sendable (ASREvent) -> Void) {
        self.modelURL = modelURL
        self.language = String(localeID.prefix(2))
        self.handler = handler
        self.resampler = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                       channels: 1, interleaved: false).map { Resampler(to: $0) }
    }

    func start() async throws {
        let loaded: Bool = await withCheckedContinuation { continuation in
            queue.async { [self] in
                var parameters = whisper_context_default_params()
                parameters.use_gpu = false
                context = whisper_init_from_file_with_params(modelURL.path, parameters)
                if context != nil {
                    let timer = DispatchSource.makeTimerSource(queue: queue)
                    timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
                    timer.setEventHandler { [weak self] in self?.step() }
                    timer.resume()
                    self.timer = timer
                }
                continuation.resume(returning: context != nil)
            }
        }
        if !loaded { throw ASRError.unavailable("The Whisper model could not be loaded. Download it again.") }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let converted = resampler?.convert(buffer), let data = converted.floatChannelData else { return }
        let new = UnsafeBufferPointer(start: data[0], count: Int(converted.frameLength))
        lock.withLock {
            samples.append(contentsOf: new)
            // If the model cannot keep up, drop the oldest audio.
            if samples.count > 16_000 * 20 { samples.removeFirst(samples.count - 16_000 * 20) }
        }
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            if let context { whisper_free(context) }
            context = nil
        }
    }

    private func step() {
        let audio = lock.withLock { samples }
        guard context != nil, audio.count >= 16_000 else { return }
        let quiet = Self.rms(audio.suffix(12_800)) < 0.004
        if quiet && Self.rms(audio[...]) < 0.006 {
            discard(audio.count)
            return
        }
        let finished = quiet || audio.count >= 16_000 * 12
        guard finished || audio.count - processedCount >= 12_000 else { return }

        let text = transcribe(audio)
        processedCount = audio.count
        if !text.isEmpty { handler(.partial(text)) }
        if finished {
            handler(.utteranceEnd)
            discard(audio.count)
        }
    }

    private func discard(_ count: Int) {
        lock.withLock { samples.removeFirst(min(count, samples.count)) }
        processedCount = 0
    }

    private static func rms(_ values: ArraySlice<Float>) -> Float {
        (values.reduce(0) { $0 + $1 * $1 } / Float(max(values.count, 1))).squareRoot()
    }

    private func transcribe(_ audio: [Float]) -> String {
        guard let context else { return "" }
        var parameters = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        parameters.print_progress = false
        parameters.print_realtime = false
        parameters.print_timestamps = false
        parameters.print_special = false
        parameters.translate = false
        parameters.no_context = true
        parameters.suppress_blank = true
        parameters.n_threads = Int32(max(2, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        // The prompt nudges Chinese output toward simplified characters with punctuation.
        let prompt = language == "zh" ? "以下是普通话的句子。" : ""

        let status: Int32 = language.withCString { code in
            prompt.withCString { hint in
                parameters.language = code
                parameters.initial_prompt = hint
                return audio.withUnsafeBufferPointer {
                    whisper_full(context, parameters, $0.baseAddress, Int32($0.count))
                }
            }
        }
        guard status == 0 else { return "" }
        var text = ""
        for index in 0..<whisper_full_n_segments(context) {
            if let part = whisper_full_get_segment_text(context, index) { text += String(cString: part) }
        }
        // Remove sound labels such as [Music] or (音乐).
        return text.replacingOccurrences(of: "\\[[^\\]]*\\]|\\([^)]*\\)|（[^）]*）", with: "",
                                         options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
#endif

enum WhisperSupport {
    static var isBuiltIn: Bool {
        #if canImport(whisper)
        return true
        #else
        return false
        #endif
    }
}
