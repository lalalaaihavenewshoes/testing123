import Foundation

/// Turns engine events into caption lines. State is confined to `queue`.
final class CaptionPipeline: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.bilisubs.pipeline")
    private var segmenter = ClauseSegmenter()
    private var timer: DispatchSourceTimer?
    private var closed = false
    private let onSegment: @Sendable (CaptionSegment) -> Void
    private let onError: @Sendable (String) -> Void

    init(config: SegmentationConfig,
         onSegment: @escaping @Sendable (CaptionSegment) -> Void,
         onError: @escaping @Sendable (String) -> Void) {
        segmenter.config = config
        self.onSegment = onSegment
        self.onError = onError

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.2, repeating: 0.2)
        timer.setEventHandler { [weak self] in
            guard let self, !self.closed else { return }
            self.emit(self.segmenter.tick(now: Date()))
        }
        timer.resume()
        self.timer = timer
    }

    func handle(_ event: ASREvent) {
        queue.async { [self] in
            guard !closed else { return }
            switch event {
            case .partial(let text):
                emit(segmenter.update(text.trimmingCharacters(in: .whitespacesAndNewlines), now: Date()))
            case .utteranceEnd:
                segmenter.endUtterance()
            case .failure(let message):
                onError(message)
            }
        }
    }

    func update(_ config: SegmentationConfig) {
        queue.async { [self] in segmenter.config = config }
    }

    /// Commits what is left and ignores later events.
    func finish() {
        queue.sync {
            guard !closed else { return }
            emit(segmenter.commitTail(now: Date()))
            closed = true
            timer?.cancel()
            timer = nil
        }
    }

    private func emit(_ segments: [CaptionSegment]) {
        segments.forEach(onSegment)
    }
}
