@preconcurrency import AVFoundation
@preconcurrency import Speech

/// SFSpeechRecognizer, on-device when the language supports it. State is confined to `queue`.
final class AppleLegacyProvider: ASRProvider, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.bilisubs.legacy")
    private let localeID: String
    private let restartInterval: TimeInterval
    private let handler: @Sendable (ASREvent) -> Void

    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var timer: DispatchSourceTimer?
    private var isRunning = false
    private var generation = 0
    private var requestStart = Date()
    private var lastResult = Date()
    private var failures = 0

    init(localeID: String, restartInterval: TimeInterval, handler: @escaping @Sendable (ASREvent) -> Void) {
        self.localeID = localeID
        self.restartInterval = restartInterval
        self.handler = handler
    }

    func start() async throws {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw ASRError.notAuthorized }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)),
              recognizer.isAvailable || recognizer.supportsOnDeviceRecognition else {
            throw ASRError.unavailable("Apple speech recognition is not available for \(localeID).")
        }
        let operations = OperationQueue()
        operations.maxConcurrentOperationCount = 1
        operations.underlyingQueue = queue
        recognizer.queue = operations

        queue.sync {
            self.recognizer = recognizer
            isRunning = true
            startRequest()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
            timer.setEventHandler { [weak self] in self?.checkAge() }
            timer.resume()
            self.timer = timer
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        queue.sync { request?.append(buffer) }
    }

    func stop() {
        queue.sync {
            isRunning = false
            timer?.cancel()
            timer = nil
            task?.cancel()
            task = nil
            request = nil
        }
    }

    private func startRequest() {
        guard let recognizer else { return }
        generation += 1
        let current = generation
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        self.request = request
        requestStart = Date()
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.receive(result, error, generation: current)
        }
    }

    private func receive(_ result: SFSpeechRecognitionResult?, _ error: Error?, generation current: Int) {
        guard isRunning, current == generation else { return }
        if let result {
            failures = 0
            lastResult = Date()
            handler(.partial(result.bestTranscription.formattedString))
            if result.isFinal || result.speechRecognitionMetadata != nil {
                restart(after: 0)
                return
            }
        }
        if let error {
            failures += 1
            if failures == 10 { handler(.failure("Speech: \(error.localizedDescription)")) }
            restart(after: min(Double(failures) * 0.3, 3))
        }
    }

    /// Restarts in a quiet moment after the interval, or 10 seconds later regardless.
    private func checkAge() {
        guard request != nil else { return }
        let age = Date().timeIntervalSince(requestStart)
        let quiet = Date().timeIntervalSince(lastResult) > 1
        if age > restartInterval + 10 || (age > restartInterval && quiet) { restart(after: 0) }
    }

    private func restart(after delay: TimeInterval) {
        generation += 1
        let expected = generation
        let oldRequest = request
        let oldTask = task
        request = nil
        task = nil
        handler(.utteranceEnd)
        if delay == 0 {
            startRequest()
        } else {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isRunning, self.generation == expected else { return }
                self.startRequest()
            }
        }
        oldRequest?.endAudio()
        oldTask?.cancel()
    }
}
