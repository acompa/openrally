import Accelerate
import Foundation

/// Configuration for decoding single-channel WASB / TrackNet probability or logit heatmaps.
public struct WASBHeatmapDecoderConfig: Codable, Sendable, Hashable {
    public var confidenceThreshold: Float
    /// Set `true` when the CoreML model outputs raw logits instead of post-sigmoid probabilities.
    public var applySigmoid: Bool
    /// When `true`, performs local parabolic subpixel interpolation around interior peaks.
    public var useSubpixelRefinement: Bool

    public init(
        confidenceThreshold: Float = 0.5,
        applySigmoid: Bool = false,
        useSubpixelRefinement: Bool = true
    ) {
        self.confidenceThreshold = confidenceThreshold
        self.applySigmoid = applySigmoid
        self.useSubpixelRefinement = useSubpixelRefinement
    }
}

/// Decoded peak from a single heatmap frame.
public struct WASBHeatmapPeak: Codable, Sendable, Hashable {
    public let normalizedX: Double
    public let normalizedY: Double
    public let confidence: Double
    public let peakRow: Int
    public let peakCol: Int

    public init(
        normalizedX: Double,
        normalizedY: Double,
        confidence: Double,
        peakRow: Int,
        peakCol: Int
    ) {
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.confidence = confidence
        self.peakRow = peakRow
        self.peakCol = peakCol
    }
}

/// Production Accelerate (`vDSP_maxvi`) heatmap peak decoder shared with the iOS `CoreMLWASBTracker` adapter.
public struct WASBHeatmapDecoder: Sendable {
    public let config: WASBHeatmapDecoderConfig

    public init(config: WASBHeatmapDecoderConfig = .init()) {
        self.config = config
    }

    /// Decodes a row-major `width * height` heatmap into a normalized peak coordinate in `[0, 1]`.
    public func decode(
        heatmap: [Float],
        width: Int,
        height: Int
    ) -> WASBHeatmapPeak? {
        heatmap.withUnsafeBufferPointer { buffer in
            decode(heatmap: buffer, width: width, height: height)
        }
    }

    /// Zero-copy overload suitable for decoding directly from an `MLMultiArray` float buffer.
    public func decode(
        heatmap: UnsafeBufferPointer<Float>,
        width: Int,
        height: Int
    ) -> WASBHeatmapPeak? {
        guard width > 0, height > 0 else {
            return nil
        }
        let expectedCount = width * height
        guard let baseAddress = heatmap.baseAddress, heatmap.count >= expectedCount else {
            return nil
        }

        var maxRawValue: Float = -.greatestFiniteMagnitude
        var maxIndex: vDSP_Length = 0
        vDSP_maxvi(baseAddress, 1, &maxRawValue, &maxIndex, vDSP_Length(expectedCount))

        guard maxRawValue.isFinite else {
            return nil
        }

        let peakConfidence = config.applySigmoid ? Self.sigmoid(maxRawValue) : maxRawValue
        guard peakConfidence >= config.confidenceThreshold else {
            return nil
        }

        let flatIndex = Int(maxIndex)
        let row = flatIndex / width
        let col = flatIndex % width

        var subpixelDX = 0.0
        var subpixelDY = 0.0

        if config.useSubpixelRefinement, row > 0, row < height - 1, col > 0, col < width - 1 {
            let center = Double(peakConfidence)
            let leftRaw = baseAddress[row * width + (col - 1)]
            let rightRaw = baseAddress[row * width + (col + 1)]
            let upRaw = baseAddress[(row - 1) * width + col]
            let downRaw = baseAddress[(row + 1) * width + col]

            let left = Double(config.applySigmoid ? Self.sigmoid(leftRaw) : leftRaw)
            let right = Double(config.applySigmoid ? Self.sigmoid(rightRaw) : rightRaw)
            let up = Double(config.applySigmoid ? Self.sigmoid(upRaw) : upRaw)
            let down = Double(config.applySigmoid ? Self.sigmoid(downRaw) : downRaw)

            subpixelDX = Self.parabolicOffset(minus: left, center: center, plus: right)
            subpixelDY = Self.parabolicOffset(minus: up, center: center, plus: down)
        }

        let normX = min(1.0, max(0.0, (Double(col) + 0.5 + subpixelDX) / Double(width)))
        let normY = min(1.0, max(0.0, (Double(row) + 0.5 + subpixelDY) / Double(height)))

        return WASBHeatmapPeak(
            normalizedX: normX,
            normalizedY: normY,
            confidence: Double(peakConfidence),
            peakRow: row,
            peakCol: col
        )
    }

    /// Decodes a heatmap directly into a `BallObservation`, optionally gating by `courtROI`.
    public func decodeObservation(
        heatmap: [Float],
        width: Int,
        height: Int,
        frameIndex: Int,
        timestampSeconds: Double,
        courtROI: CourtROI? = nil
    ) -> BallObservation? {
        guard let peak = decode(heatmap: heatmap, width: width, height: height) else {
            return nil
        }
        if let courtROI, !courtROI.contains(x: peak.normalizedX, y: peak.normalizedY) {
            return nil
        }
        return BallObservation(
            frameIndex: frameIndex,
            timestampSeconds: timestampSeconds,
            normalizedX: peak.normalizedX,
            normalizedY: peak.normalizedY,
            confidence: peak.confidence,
            isInterpolated: false
        )
    }

    /// Decodes a contiguous batch of heatmaps (e.g., 3-frame WASB output stack) into observations.
    public func decodeBatch(
        heatmaps: [[Float]],
        width: Int,
        height: Int,
        startFrameIndex: Int,
        timestamps: [Double],
        courtROI: CourtROI? = nil
    ) -> [BallObservation] {
        let count = min(heatmaps.count, timestamps.count)
        var results: [BallObservation] = []
        results.reserveCapacity(count)

        for i in 0..<count {
            if let obs = decodeObservation(
                heatmap: heatmaps[i],
                width: width,
                height: height,
                frameIndex: startFrameIndex + i,
                timestampSeconds: timestamps[i],
                courtROI: courtROI
            ) {
                results.append(obs)
            }
        }
        return results
    }

    @inline(__always)
    private static func sigmoid(_ x: Float) -> Float {
        if x >= 0 {
            let z = exp(-x)
            return 1.0 / (1.0 + z)
        } else {
            let z = exp(x)
            return z / (1.0 + z)
        }
    }

    @inline(__always)
    private static func parabolicOffset(minus: Double, center: Double, plus: Double) -> Double {
        let denom = minus - 2.0 * center + plus
        guard denom < -1e-6 else {
            return 0.0
        }
        let delta = 0.5 * (minus - plus) / denom
        return min(0.5, max(-0.5, delta))
    }
}
