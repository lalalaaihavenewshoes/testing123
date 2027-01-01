@preconcurrency import CoreMedia
@preconcurrency import ReplayKit

/// Receives other apps' audio. Only `.audioApp` is used; video frames are dropped
/// to stay within the extension's small memory limit.
final class SampleHandler: RPBroadcastSampleHandler {
    private var recognizer: LiveRecognizer?
    private var publisher: CaptionPublisher?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard SharedStore.groupID != nil else {
            stop(because: "Shared App Group is missing. Re-sign with app extensions and App Groups kept.")
            return
        }
        let publisher = CaptionPublisher()
        do {
            let recognizer = try LiveRecognizer(
                localeID: SharedStore.sourceLocale,
                onSegment: { publisher.add($0) },
                onError: { publisher.fail($0) })
            recognizer.start()
            publisher.setRunning(true)
            self.recognizer = recognizer
            self.publisher = publisher
        } catch {
            publisher.fail(error.localizedDescription)
            publisher.setRunning(false)
            stop(because: error.localizedDescription)
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .audioApp else { return }
        recognizer?.append(sampleBuffer)
    }

    override func broadcastFinished() {
        recognizer?.stop()
        recognizer = nil
        publisher?.setRunning(false)
    }

    private func stop(because message: String) {
        finishBroadcastWithError(NSError(domain: "BiliSubs", code: 1,
                                         userInfo: [NSLocalizedFailureReasonErrorKey: message]))
    }
}
