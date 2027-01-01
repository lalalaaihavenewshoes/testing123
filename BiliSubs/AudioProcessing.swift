@preconcurrency import AVFoundation

struct AudioTuning: Codable, Equatable, Sendable {
    var gainDB: Double = 0
    var highPass = false
    var lowPass = false
    var voiceBoost = false
}

private struct Biquad {
    let b0, b1, b2, a1, a2: Double
    var z1 = 0.0, z2 = 0.0

    enum Kind { case highPass, lowPass, peak(gainDB: Double) }

    init(_ kind: Kind, frequency: Double, sampleRate: Double) {
        let w = 2 * Double.pi * min(frequency, sampleRate * 0.45) / sampleRate
        let c = cos(w), alpha = sin(w) / (2 * 0.7071)
        var n0 = 1.0, n1 = -2 * c, n2 = 1.0, d0 = 1 + alpha, d2 = 1 - alpha
        switch kind {
        case .highPass:
            n0 = (1 + c) / 2; n1 = -(1 + c); n2 = n0
        case .lowPass:
            n0 = (1 - c) / 2; n1 = 1 - c; n2 = n0
        case .peak(let gain):
            let a = pow(10, gain / 40)
            n0 = 1 + alpha * a; n2 = 1 - alpha * a
            d0 = 1 + alpha / a; d2 = 1 - alpha / a
        }
        b0 = n0 / d0; b1 = n1 / d0; b2 = n2 / d0
        a1 = -2 * c / d0; a2 = d2 / d0
    }

    mutating func process(_ input: Double) -> Double {
        let output = b0 * input + z1
        z1 = b1 * input - a1 * output + z2
        z2 = b2 * input - a2 * output
        return output
    }
}

/// Software pre-amp, optional filters and level meter. Filters are all off by default.
final class AudioProcessor: @unchecked Sendable {
    private let lock = NSLock()
    private var tuning = AudioTuning()
    private var filters: [[Biquad]] = []
    private var sampleRate = 0.0

    func update(_ newTuning: AudioTuning) {
        lock.withLock {
            tuning = newTuning
            filters = []
        }
    }

    /// Returns a processed copy and its level in dBFS.
    func process(_ input: AVAudioPCMBuffer) -> (buffer: AVAudioPCMBuffer, level: Float) {
        lock.withLock {
            guard !input.format.isInterleaved,
                  let output = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: input.frameLength),
                  let source = input.floatChannelData, let target = output.floatChannelData
            else { return (input, -80) }
            output.frameLength = input.frameLength
            let channels = Int(input.format.channelCount)
            let frames = Int(input.frameLength)
            if filters.count != channels || sampleRate != input.format.sampleRate {
                sampleRate = input.format.sampleRate
                filters = Array(repeating: stages(sampleRate), count: channels)
            }
            let gain = pow(10, tuning.gainDB / 20)
            var sum = 0.0
            for channel in 0..<channels {
                for frame in 0..<frames {
                    var value = Double(source[channel][frame])
                    for stage in filters[channel].indices {
                        value = filters[channel][stage].process(value)
                    }
                    value = Self.limit(value * gain)
                    target[channel][frame] = Float(value)
                    sum += value * value
                }
            }
            let rms = (sum / Double(max(frames * channels, 1))).squareRoot()
            return (output, Float(max(20 * log10(max(rms, 1e-7)), -80)))
        }
    }

    /// Soft clip protection above -1 dBFS.
    static func limit(_ value: Double) -> Double {
        let knee = 0.89
        guard abs(value) > knee else { return value }
        let over = (abs(value) - knee) / (1 - knee)
        return (value < 0 ? -1 : 1) * (knee + (1 - knee) * tanh(over))
    }

    private func stages(_ rate: Double) -> [Biquad] {
        var result: [Biquad] = []
        if tuning.highPass { result.append(Biquad(.highPass, frequency: 150, sampleRate: rate)) }
        if tuning.lowPass { result.append(Biquad(.lowPass, frequency: 7000, sampleRate: rate)) }
        if tuning.voiceBoost { result.append(Biquad(.peak(gainDB: 6), frequency: 2000, sampleRate: rate)) }
        return result
    }
}
