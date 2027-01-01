@preconcurrency import AVFoundation

/// Keeps the voice band: 24 dB/octave high-pass at 200 Hz and a -6 dB shelf above 4 kHz.
/// Used from the audio tap thread only.
final class VoiceFilter: @unchecked Sendable {
    private struct Biquad {
        let b0, b1, b2, a1, a2: Double
        var z1 = 0.0, z2 = 0.0

        init(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double) {
            self.b0 = b0 / a0
            self.b1 = b1 / a0
            self.b2 = b2 / a0
            self.a1 = a1 / a0
            self.a2 = a2 / a0
        }

        mutating func process(_ input: Double) -> Double {
            let output = b0 * input + z1
            z1 = b1 * input - a1 * output + z2
            z2 = b2 * input - a2 * output
            return output
        }

        static func highPass(_ frequency: Double, _ sampleRate: Double) -> Biquad {
            let w = 2 * Double.pi * frequency / sampleRate
            let c = cos(w), alpha = sin(w) / (2 * 0.7071)
            return Biquad(b0: (1 + c) / 2, b1: -(1 + c), b2: (1 + c) / 2,
                          a0: 1 + alpha, a1: -2 * c, a2: 1 - alpha)
        }

        static func highShelf(_ frequency: Double, _ gain: Double, _ sampleRate: Double) -> Biquad {
            let w = 2 * Double.pi * frequency / sampleRate
            let c = cos(w), a = pow(10, gain / 40)
            let k = 2 * a.squareRoot() * sin(w) / 2 * 2.0.squareRoot()
            return Biquad(b0: a * ((a + 1) + (a - 1) * c + k),
                          b1: -2 * a * ((a - 1) + (a + 1) * c),
                          b2: a * ((a + 1) + (a - 1) * c - k),
                          a0: (a + 1) - (a - 1) * c + k,
                          a1: 2 * ((a - 1) - (a + 1) * c),
                          a2: (a + 1) - (a - 1) * c - k)
        }
    }

    private var channels: [[Biquad]]

    init(sampleRate: Double, channelCount: Int) {
        let stages: [Biquad] = [
            .highPass(200, sampleRate),
            .highPass(200, sampleRate),
            .highShelf(min(4000, sampleRate * 0.4), -6, sampleRate)
        ]
        channels = Array(repeating: stages, count: channelCount)
    }

    /// Returns a filtered copy, or the input if it is not float PCM.
    func process(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard !input.format.isInterleaved,
              let output = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: input.frameLength),
              let source = input.floatChannelData, let target = output.floatChannelData
        else { return input }
        output.frameLength = input.frameLength
        for channel in 0..<min(channels.count, Int(input.format.channelCount)) {
            for frame in 0..<Int(input.frameLength) {
                var value = Double(source[channel][frame])
                for stage in channels[channel].indices {
                    value = channels[channel][stage].process(value)
                }
                target[channel][frame] = Float(value)
            }
        }
        return output
    }
}
