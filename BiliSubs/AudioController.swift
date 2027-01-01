@preconcurrency import AVFoundation

enum AudioError: LocalizedError {
    case noInput
    var errorDescription: String? { "No microphone input is available." }
}

enum SessionMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard = "Default"
    case spokenAudio = "Spoken Audio"
    case measurement = "Measurement"
    var id: String { rawValue }

    var value: AVAudioSession.Mode {
        switch self {
        case .standard: return .default
        case .spokenAudio: return .spokenAudio
        case .measurement: return .measurement
        }
    }
}

struct SessionOptions: Codable, Equatable, Sendable {
    var mode = SessionMode.standard
    var mixWithOthers = true
    var bluetoothMic = false
}

/// Captures the microphone. While paused, silent mixable audio keeps PiP alive.
/// Not actor-isolated: the tap block runs on an audio thread.
final class AudioController {
    private var engine: AVAudioEngine?
    private var hasTap = false

    var isRunning: Bool { engine?.isRunning == true }

    func startKeepAlive() throws {
        stop()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try session.setActive(true)
        try startEngine(tap: nil)
    }

    /// `tap` must be @Sendable: otherwise a closure written in main-actor code traps on the audio thread.
    func startMicrophone(_ settings: SessionOptions,
                         tap: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        stop()
        var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP]
        if settings.mixWithOthers { options.insert(.mixWithOthers) }
        if settings.bluetoothMic { options.insert(.allowBluetooth) }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: settings.mode.value, options: options)
        try session.setActive(true)
        try startEngine(tap: tap)
    }

    func stop() {
        // Touching inputNode on a playback-only engine is avoided.
        if hasTap { engine?.inputNode.removeTap(onBus: 0) }
        hasTap = false
        engine?.stop()
        engine = nil
    }

    private func startEngine(tap: (@Sendable (AVAudioPCMBuffer) -> Void)?) throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100) else { return }
        silence.frameLength = silence.frameCapacity
        silence.floatChannelData?[0].update(repeating: 0, count: Int(silence.frameLength))
        engine.connect(player, to: engine.mainMixerNode, format: format)

        if let tap {
            let input = engine.inputNode
            let inputFormat = input.outputFormat(forBus: 0)
            // installTap raises an exception if no input is available.
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw AudioError.noInput }
            input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in tap(buffer) }
            hasTap = true
        }

        try engine.start()
        player.scheduleBuffer(silence, at: nil, options: .loops, completionHandler: nil)
        player.play()
        self.engine = engine
    }
}
