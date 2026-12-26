import Foundation
import Testing
@testable import OpenRallyCore

@Suite("AudioHitDetector")
struct AudioHitDetectorTests {
    /// Deterministic xorshift32 PRNG so audio noise tests never flake.
    private struct DeterministicRNG {
        var state: UInt32 = 0x1234_5678
        mutating func nextFloatSigned() -> Float {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            let unit = Float(state & 0x00FF_FFFF) / Float(0x0100_0000)
            return unit * 2.0 - 1.0
        }
    }

    @Test("Detects synthetic 3 kHz racket-hit bursts accurately over background noise")
    func detectsThreeKilohertzBursts() {
        let sampleRate = 48_000.0
        let durationSeconds = 5.0
        let totalSamples = Int(sampleRate * durationSeconds)
        var rng = DeterministicRNG()

        // Low-level stationary background noise.
        var samples = [Float](repeating: 0.0, count: totalSamples)
        for i in 0..<totalSamples {
            samples[i] = rng.nextFloatSigned() * 0.015
        }

        // Inject 3 short damped 3 kHz racket-impact bursts at 1.0s, 2.2s, and 3.5s.
        let hitTimes = [1.0, 2.2, 3.5]
        let burstLength = Int(0.030 * sampleRate) // 30 ms acoustic pop
        for hitTime in hitTimes {
            let startIdx = Int(hitTime * sampleRate)
            for k in 0..<burstLength where startIdx + k < totalSamples {
                let t = Double(k) / sampleRate
                let env = Float(exp(-t * 95.0))
                let tone = Float(sin(2.0 * Double.pi * 3_000.0 * t))
                samples[startIdx + k] += 0.65 * env * tone
            }
        }

        let detector = AudioHitDetector(
            config: AudioHitDetectorConfig(sampleRate: sampleRate)
        )
        let hits = detector.detectHits(samples: samples, startTimeOffset: 10.0)

        #expect(hits.count == 3)
        for (detected, expectedOffset) in zip(hits, hitTimes) {
            let expected = 10.0 + expectedOffset
            #expect(abs(detected.timestampSeconds - expected) < 0.04)
            #expect(detected.confidence >= 0.5)
        }
    }

    @Test("Suppresses stationary white noise and low-frequency 100 Hz rumble")
    func suppressesWhiteNoiseAndLowFrequencyRumble() {
        let sampleRate = 48_000.0
        let totalSamples = Int(sampleRate * 4.0)
        var rng = DeterministicRNG(state: 0xBEEF_CAFE)

        var whiteNoise = [Float](repeating: 0.0, count: totalSamples)
        for i in 0..<totalSamples {
            whiteNoise[i] = rng.nextFloatSigned() * 0.08
        }

        let detector = AudioHitDetector(
            config: AudioHitDetectorConfig(sampleRate: sampleRate)
        )
        let noiseHits = detector.detectHits(samples: whiteNoise)
        #expect(noiseHits.isEmpty)

        // Low-frequency 100 Hz bursts (wind / footstep thud) should be attenuated by the 1.5-8 kHz bandpass.
        var rumble = [Float](repeating: 0.0, count: totalSamples)
        let burstLength = Int(0.060 * sampleRate)
        let startIdx = Int(1.5 * sampleRate)
        for k in 0..<burstLength where startIdx + k < totalSamples {
            let t = Double(k) / sampleRate
            rumble[startIdx + k] = 0.25 * Float(sin(2.0 * Double.pi * 100.0 * t))
        }
        let rumbleHits = detector.detectHits(samples: rumble)
        #expect(rumbleHits.isEmpty)
    }

    @Test("Enforces 250 ms refractory period between closely spaced bursts")
    func enforcesRefractoryPeriod() {
        let sampleRate = 48_000.0
        let totalSamples = Int(sampleRate * 3.0)
        var samples = [Float](repeating: 0.0, count: totalSamples)

        // Two bursts only 100 ms apart (inside 250 ms refractory window) + one burst 1.0s later.
        let burstTimes = [1.0, 1.10, 2.1]
        let burstLength = Int(0.025 * sampleRate)
        for (idx, t0) in burstTimes.enumerated() {
            let start = Int(t0 * sampleRate)
            let amp: Float = idx == 1 ? 0.85 : 0.60
            for k in 0..<burstLength where start + k < totalSamples {
                let t = Double(k) / sampleRate
                samples[start + k] += amp * Float(exp(-t * 90.0)) * Float(sin(2.0 * Double.pi * 3_200.0 * t))
            }
        }

        let detector = AudioHitDetector(config: AudioHitDetectorConfig(sampleRate: sampleRate))
        let hits = detector.detectHits(samples: samples)
        #expect(hits.count == 2)
        // Stronger second peak (1.10s) replaces 1.0s within the refractory window.
        #expect(abs(hits[0].timestampSeconds - 1.10) < 0.04)
        #expect(abs(hits[1].timestampSeconds - 2.10) < 0.04)
    }
}
