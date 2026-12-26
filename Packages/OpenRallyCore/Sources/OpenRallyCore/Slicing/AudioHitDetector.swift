import Accelerate
import Foundation

/// Configuration for the Accelerate (`vDSP`) acoustic racket-hit detector.
public struct AudioHitDetectorConfig: Codable, Sendable, Hashable {
    public var sampleRate: Double
    public var lowCutoffHz: Double
    public var highCutoffHz: Double
    public var frameDurationSeconds: Double
    public var rollingWindowFrames: Int
    public var madMultiplier: Double
    public var absoluteMinRMS: Float
    public var refractorySeconds: Double

    public init(
        sampleRate: Double = 48_000.0,
        lowCutoffHz: Double = 1_500.0,
        highCutoffHz: Double = 8_000.0,
        frameDurationSeconds: Double = 0.010,
        rollingWindowFrames: Int = 101,
        madMultiplier: Double = 6.0,
        absoluteMinRMS: Float = 0.015,
        refractorySeconds: Double = 0.250
    ) {
        self.sampleRate = max(8_000.0, sampleRate)
        self.lowCutoffHz = max(100.0, lowCutoffHz)
        self.highCutoffHz = max(self.lowCutoffHz + 100.0, highCutoffHz)
        self.frameDurationSeconds = max(0.002, frameDurationSeconds)
        self.rollingWindowFrames = max(5, rollingWindowFrames)
        self.madMultiplier = max(1.0, madMultiplier)
        self.absoluteMinRMS = max(1e-5, absoluteMinRMS)
        self.refractorySeconds = max(0.01, refractorySeconds)
    }
}

/// Detected acoustic transient corresponding to a tennis racket-ball impact.
public struct AudioHitEvent: Codable, Sendable, Hashable {
    public let timestampSeconds: Double
    public let energyRMS: Float
    public let snrScore: Double
    public let confidence: Double

    public init(
        timestampSeconds: Double,
        energyRMS: Float,
        snrScore: Double,
        confidence: Double
    ) {
        self.timestampSeconds = timestampSeconds
        self.energyRMS = energyRMS
        self.snrScore = snrScore
        self.confidence = confidence
    }
}

/// Cross-platform `Accelerate` (`vDSP`) acoustic racket-hit detector:
/// 1.5–8 kHz cascaded Butterworth biquad bandpass -> 10 ms RMS envelope (`vDSP_rmsqv`) ->
/// rolling median + MAD adaptive thresholding -> 250 ms refractory peak picking.
public struct AudioHitDetector: Sendable {
    public let config: AudioHitDetectorConfig

    public init(config: AudioHitDetectorConfig = .init()) {
        self.config = config
    }

    /// Detects racket-hit events from mono floating-point PCM samples in `[-1, 1]`.
    public func detectHits(
        samples: [Float],
        startTimeOffset: Double = 0.0
    ) -> [AudioHitEvent] {
        let frameSize = max(1, Int(round(config.sampleRate * config.frameDurationSeconds)))
        guard samples.count >= frameSize else {
            return []
        }

        let filtered = applyBandpassBiquad(samples: samples)
        let frameCount = filtered.count / frameSize
        guard frameCount > 0 else {
            return []
        }

        // Compute 10 ms RMS energy envelope using vDSP_rmsqv.
        var rmsEnvelope = [Float](repeating: 0.0, count: frameCount)
        filtered.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for frameIndex in 0..<frameCount {
                var rms: Float = 0.0
                vDSP_rmsqv(base.advanced(by: frameIndex * frameSize), 1, &rms, vDSP_Length(frameSize))
                rmsEnvelope[frameIndex] = rms
            }
        }

        // Compute rolling median + MAD adaptive thresholds.
        let halfWindow = config.rollingWindowFrames / 2
        var thresholds = [Float](repeating: config.absoluteMinRMS, count: frameCount)
        var snrScores = [Double](repeating: 0.0, count: frameCount)

        for i in 0..<frameCount {
            let lo = max(0, i - halfWindow)
            let hi = min(frameCount - 1, i + halfWindow)
            let slice = Array(rmsEnvelope[lo...hi])
            let med = Self.median(slice)
            let deviations = slice.map { abs($0 - med) }
            let mad = Self.median(deviations)
            // 1.4826 scales MAD to Gaussian standard deviation; floor avoids division by zero on flat noise.
            let robustSigma = max(1.4826 * mad, 1e-4)
            let adaptive = med + Float(config.madMultiplier) * robustSigma
            thresholds[i] = max(config.absoluteMinRMS, adaptive)
            snrScores[i] = Double(rmsEnvelope[i] - med) / Double(robustSigma)
        }

        // Find candidate local peaks above threshold.
        struct RawPeak {
            let frameIndex: Int
            let rms: Float
            let snr: Double
        }

        var peaks: [RawPeak] = []
        for i in 0..<frameCount {
            let val = rmsEnvelope[i]
            guard val >= thresholds[i] else { continue }
            let left = i > 0 ? rmsEnvelope[i - 1] : -Float.greatestFiniteMagnitude
            let right = i + 1 < frameCount ? rmsEnvelope[i + 1] : -Float.greatestFiniteMagnitude
            if val >= left && val >= right {
                peaks.append(RawPeak(frameIndex: i, rms: val, snr: snrScores[i]))
            }
        }

        // Apply refractory suppression (keep strongest peak within refractorySeconds).
        let refractoryFrames = max(1, Int(round(config.refractorySeconds / config.frameDurationSeconds)))
        var accepted: [RawPeak] = []

        for peak in peaks {
            if let last = accepted.last, (peak.frameIndex - last.frameIndex) < refractoryFrames {
                if peak.rms > last.rms {
                    accepted[accepted.count - 1] = peak
                }
            } else {
                accepted.append(peak)
            }
        }

        return accepted.map { peak in
            let timestamp = startTimeOffset + (Double(peak.frameIndex) + 0.5) * config.frameDurationSeconds
            // Map SNR above threshold smoothly into [0.5, 1.0].
            let excess = max(0.0, peak.snr - config.madMultiplier)
            let confidence = min(1.0, 0.5 + 0.5 * (1.0 - exp(-excess / 10.0)))
            return AudioHitEvent(
                timestampSeconds: timestamp,
                energyRMS: peak.rms,
                snrScore: peak.snr,
                confidence: confidence
            )
        }
    }

    // MARK: - vDSP Biquad Bandpass

    private func applyBandpassBiquad(samples: [Float]) -> [Float] {
        let nyquist = config.sampleRate * 0.5
        let lowHz = min(config.lowCutoffHz, nyquist * 0.85)
        let highHz = min(max(config.highCutoffHz, lowHz + 50.0), nyquist * 0.92)

        let hpCoeffs = Self.butterworthHighPassCoefficients(cutoffHz: lowHz, sampleRate: config.sampleRate)
        let lpCoeffs = Self.butterworthLowPassCoefficients(cutoffHz: highHz, sampleRate: config.sampleRate)
        let coefficients = hpCoeffs + lpCoeffs // 2 cascaded biquad sections (10 Doubles)

        guard let setup = vDSP_biquad_CreateSetup(coefficients, vDSP_Length(2)) else {
            return samples
        }
        defer {
            vDSP_biquad_DestroySetup(setup)
        }

        var delay = [Float](repeating: 0.0, count: 2 * 2 + 2)
        var output = [Float](repeating: 0.0, count: samples.count)

        samples.withUnsafeBufferPointer { inBuf in
            output.withUnsafeMutableBufferPointer { outBuf in
                guard let inPtr = inBuf.baseAddress, let outPtr = outBuf.baseAddress else { return }
                vDSP_biquad(
                    setup,
                    &delay,
                    inPtr,
                    1,
                    outPtr,
                    1,
                    vDSP_Length(samples.count)
                )
            }
        }

        return output
    }

    private static func butterworthHighPassCoefficients(
        cutoffHz: Double,
        sampleRate: Double
    ) -> [Double] {
        let w0 = 2.0 * Double.pi * cutoffHz / sampleRate
        let cosw = cos(w0)
        let sinw = sin(w0)
        let q = 1.0 / sqrt(2.0)
        let alpha = sinw / (2.0 * q)

        let b0 = (1.0 + cosw) * 0.5
        let b1 = -(1.0 + cosw)
        let b2 = (1.0 + cosw) * 0.5
        let a0 = 1.0 + alpha
        let a1 = -2.0 * cosw
        let a2 = 1.0 - alpha

        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }

    private static func butterworthLowPassCoefficients(
        cutoffHz: Double,
        sampleRate: Double
    ) -> [Double] {
        let w0 = 2.0 * Double.pi * cutoffHz / sampleRate
        let cosw = cos(w0)
        let sinw = sin(w0)
        let q = 1.0 / sqrt(2.0)
        let alpha = sinw / (2.0 * q)

        let b0 = (1.0 - cosw) * 0.5
        let b1 = 1.0 - cosw
        let b2 = (1.0 - cosw) * 0.5
        let a0 = 1.0 + alpha
        let a1 = -2.0 * cosw
        let a2 = 1.0 - alpha

        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }

    private static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0.0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) * 0.5
        }
        return sorted[mid]
    }
}
