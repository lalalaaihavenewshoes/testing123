@preconcurrency import AVFoundation

/// Keeps the app running in the background with silent, mixable audio,
/// and captures the microphone in Microphone mode.
/// Not actor-isolated: the tap block runs on an audio thread.
final class AudioController {
    private var engine: AVAudioEngine?
    private var hasTap = false

    func startKeepAlive() throws {
        stop()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try session.setActive(true)
        try startEngine(recognizer: nil)
    }

    func startMicrophone(_ recognizer: LiveRecognizer) throws {
        stop()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true)
        try startEngine(recognizer: recognizer)
    }

    var isRunning: Bool { engine?.isRunning == true }

    func stop() {
        // Touching inputNode on a playback-only engine is avoided.
        if hasTap { engine?.inputNode.removeTap(onBus: 0) }
        hasTap = false
        engine?.stop()
        engine = nil
    }

    private func startEngine(recognizer: LiveRecognizer?) throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100) else { return }
        silence.frameLength = silence.frameCapacity
        if let samples = silence.floatChannelData?[0] {
            samples.update(repeating: 0, count: Int(silence.frameLength))
        }
        engine.connect(player, to: engine.mainMixerNode, format: format)

        if let recognizer {
            let input = engine.inputNode
            input.installTap(onBus: 0, bufferSize: 4096, format: input.outputFormat(forBus: 0)) { buffer, _ in
                recognizer.append(buffer)
            }
            hasTap = true
        }

        try engine.start()
        player.scheduleBuffer(silence, at: nil, options: .loops, completionHandler: nil)
        player.play()
        self.engine = engine
    }
}
