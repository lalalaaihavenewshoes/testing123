import AVKit
import Combine

/// AVPictureInPictureController wrapper for an AVSampleBufferDisplayLayer.
final class PiPController: NSObject, ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var isPossible = false
    @Published private(set) var errorMessage: String?

    private let player: AVPlayer
    private var controller: AVPictureInPictureController?
    private var cancellable: AnyCancellable?

    init(displayLayer: AVSampleBufferDisplayLayer, player: AVPlayer) {
        self.player = player
        super.init()
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }

        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        cancellable = controller.publisher(for: \.isPictureInPicturePossible, options: [.initial, .new])
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.isPossible = $0 }
        self.controller = controller
    }

    func toggle() {
        guard let controller else { return }
        errorMessage = nil
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else {
            controller.startPictureInPicture()
        }
    }

    /// Call when play state or duration changes so the PiP controls refresh.
    func invalidatePlaybackState() {
        controller?.invalidatePlaybackState()
    }
}

extension PiPController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = true
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        isActive = false
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        isActive = false
        errorMessage = error.localizedDescription
    }
}

extension PiPController: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        if playing { player.play() } else { player.pause() }
        controller.invalidatePlaybackState()
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        guard let duration = player.currentItem?.duration, duration.isNumeric, duration.seconds > 0 else {
            return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
        }
        return CMTimeRange(start: .zero, duration: duration)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        player.timeControlStatus == .paused
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        player.seek(to: player.currentTime() + skipInterval) { _ in
            DispatchQueue.main.async { completionHandler() }
        }
    }
}
