@preconcurrency import AVFoundation

enum AudioError: LocalizedError {
    case noInput
    var errorDescription: String? { "No microphone input is available." }
}

/// Captures the microphone. While paused, silent mixable audio keeps PiP alive.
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
        // Not .voiceChat: its echo cancellation would remove the video playing on this iPad.
        // Not Bluetooth HFP: a headset mic cannot hear the iPad speaker.
        let options: AVAudioSession.CategoryOptions = [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP]
        do {
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: options)
        } catch {
            try session.setCategory(.playAndRecord, mode: .default, options: options)
        }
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
            let inputFormat = input.outputFormat(forBus: 0)
            // installTap raises an exception if no input is available.
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw AudioError.noInput }
            let filter = VoiceFilter(sampleRate: inputFormat.sampleRate,
                                     channelCount: Int(inputFormat.channelCount))
            input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
                recognizer.append(filter.process(buffer))
            }
            hasTap = true
        }

        try engine.start()
        player.scheduleBuffer(silence, at: nil, options: .loops, completionHandler: nil)
        player.play()
        self.engine = engine
    }
}
