@preconcurrency import AVFoundation
@preconcurrency import Speech

/// SpeechAnalyzer with SpeechTranscriber: volatile results are replaced until finalized.
@available(iOS 26.0, *)
final class SpeechAnalyzerProvider: ASRProvider, @unchecked Sendable {
    private let localeID: String
    private let handler: @Sendable (ASREvent) -> Void

    private let lock = NSLock()
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var resampler: Resampler?
    private var analyzer: SpeechAnalyzer?
    private var results: Task<Void, Never>?
    private var stopped = false

    init(localeID: String, handler: @escaping @Sendable (ASREvent) -> Void) {
        self.localeID = localeID
        self.handler = handler
    }

    func start() async throws {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: localeID)) else {
            throw ASRError.unavailable("SpeechAnalyzer does not support \(localeID) on this device.")
        }
        let transcriber = SpeechTranscriber(locale: locale,
                                            transcriptionOptions: [],
                                            reportingOptions: [.volatileResults],
                                            attributeOptions: [])
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await installation.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw ASRError.unavailable("SpeechAnalyzer has no usable audio format.")
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let handler = self.handler
        let results = Task {
            do {
                for try await result in transcriber.results {
                    handler(.partial(String(result.text.characters)))
                    if result.isFinal { handler(.utteranceEnd) }
                }
            } catch {
                if !Task.isCancelled { handler(.failure("SpeechAnalyzer: \(error.localizedDescription)")) }
            }
        }
        try await analyzer.start(inputSequence: stream)
        let alreadyStopped = lock.withLock { () -> Bool in
            self.input = continuation
            self.resampler = Resampler(to: format)
            self.analyzer = analyzer
            self.results = results
            return stopped
        }
        if alreadyStopped { stop() }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard let converted = resampler?.convert(buffer) else { return }
            input?.yield(AnalyzerInput(buffer: converted))
        }
    }

    func stop() {
        let (analyzer, results) = lock.withLock { () -> (SpeechAnalyzer?, Task<Void, Never>?) in
            stopped = true
            input?.finish()
            input = nil
            resampler = nil
            defer { self.analyzer = nil; self.results = nil }
            return (self.analyzer, self.results)
        }
        results?.cancel()
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
