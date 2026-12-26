import Foundation
import Testing
@testable import OpenRallyCore

@Suite("BallTracking")
struct BallTrackingTests {
    /// Renders a synthetic BGRA frame with a dark blue court background, optional moving ball,
    /// static yellow marker, and out-of-ROI distractor.
    private func makeSyntheticFrame(
        frameIndex: Int,
        timestamp: Double,
        width: Int,
        height: Int,
        ballCenter: (x: Int, y: Int)?,
        outOfROIBallCenter: (x: Int, y: Int)? = nil,
        staticMarkerCenter: (x: Int, y: Int)? = nil
    ) -> TrackingFrameInput {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)

        // Fill court blue-gray background (BGRA: B=95, G=65, R=40, A=255)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i + 0] = 95
            bytes[i + 1] = 65
            bytes[i + 2] = 40
            bytes[i + 3] = 255
        }

        func drawCircle(cx: Int, cy: Int, radius: Int, r: UInt8, g: UInt8, b: UInt8) {
            for y in max(0, cy - radius)...min(height - 1, cy + radius) {
                for x in max(0, cx - radius)...min(width - 1, cx + radius) {
                    let dx = x - cx
                    let dy = y - cy
                    if dx * dx + dy * dy <= radius * radius {
                        let offset = (y * width + x) * 4
                        bytes[offset + 0] = b
                        bytes[offset + 1] = g
                        bytes[offset + 2] = r
                        bytes[offset + 3] = 255
                    }
                }
            }
        }

        // Optic yellow-green tennis ball (#C8E64E -> R=200, G=230, B=78)
        if let ballCenter {
            drawCircle(cx: ballCenter.x, cy: ballCenter.y, radius: 3, r: 200, g: 230, b: 78)
        }
        if let outOfROIBallCenter {
            drawCircle(cx: outOfROIBallCenter.x, cy: outOfROIBallCenter.y, radius: 3, r: 200, g: 230, b: 78)
        }
        if let staticMarkerCenter {
            drawCircle(cx: staticMarkerCenter.x, cy: staticMarkerCenter.y, radius: 3, r: 200, g: 230, b: 78)
        }

        return TrackingFrameInput(
            frameIndex: frameIndex,
            timestampSeconds: timestamp,
            width: width,
            height: height,
            pixelFormat: .bgra8,
            pixelBytes: bytes
        )
    }

    @Test("CourtROI point-in-polygon accepts interior & boundary points and rejects exterior")
    func courtROIPointInPolygon() {
        let roi = CourtROI.defaultFenceCourt
        #expect(roi.contains(NormalizedPoint(x: 0.50, y: 0.55)))
        #expect(roi.contains(roi.topLeft))
        #expect(!roi.contains(NormalizedPoint(x: 0.05, y: 0.10)))
        #expect(!roi.contains(NormalizedPoint(x: 0.95, y: 0.20)))
    }

    @Test("ClassicalBallTracker tracks a moving tennis ball inside CourtROI and compares cleanly against NoneBallTracker")
    func classicalVsNoneAblationOnSyntheticFrames() async throws {
        let width = 160
        let height = 90
        let roi = CourtROI(
            topLeft: NormalizedPoint(x: 0.15, y: 0.20),
            topRight: NormalizedPoint(x: 0.85, y: 0.20),
            bottomRight: NormalizedPoint(x: 0.90, y: 0.90),
            bottomLeft: NormalizedPoint(x: 0.10, y: 0.90)
        )

        var frames: [TrackingFrameInput] = []
        var expectedByFrame: [Int: (x: Double, y: Double)] = [:]

        for i in 0..<10 {
            let bx = 40 + i * 8
            let by = 35 + i * 3
            expectedByFrame[i] = (
                x: (Double(bx) + 0.5) / Double(width),
                y: (Double(by) + 0.5) / Double(height)
            )
            frames.append(
                makeSyntheticFrame(
                    frameIndex: i,
                    timestamp: Double(i) / 30.0,
                    width: width,
                    height: height,
                    ballCenter: (bx, by),
                    // Moving distractor outside top of CourtROI (y=6 -> normY ≈ 0.07 < 0.20)
                    outOfROIBallCenter: (120 - i * 5, 6),
                    // Static yellow cone inside ROI should be ignored by temporal differencing
                    staticMarkerCenter: (30, 70)
                )
            )
        }

        let noneTracker = NoneBallTracker()
        let noneResult = try await noneTracker.track(frames: frames, courtROI: roi)
        #expect(noneResult.backendID == .none)
        #expect(noneResult.framesProcessed == 10)
        #expect(noneResult.observations.isEmpty)

        let classical = ClassicalBallTracker()
        let classicalResult = try await classical.track(frames: frames, courtROI: roi)
        #expect(classicalResult.backendID == .classicalMotionColor)
        #expect(classicalResult.framesProcessed == 10)
        #expect(classicalResult.observations.count >= 8)

        for obs in classicalResult.observations {
            let expected = try #require(expectedByFrame[obs.frameIndex])
            let error = hypot(obs.normalizedX - expected.x, obs.normalizedY - expected.y)
            #expect(error < 0.04)
            #expect(roi.contains(x: obs.normalizedX, y: obs.normalizedY))
        }
    }

    @Test("WASBHeatmapDecoder localizes Gaussian peaks with subpixel accuracy and supports sigmoid & ROI gating")
    func wasbHeatmapDecoderAccuracy() {
        let width = 64
        let height = 36
        let trueCol = 41.3
        let trueRow = 18.75

        // Build synthetic 2D Gaussian probability heatmap
        var probHeatmap = [Float](repeating: 0.0, count: width * height)
        var logitHeatmap = [Float](repeating: -8.0, count: width * height)
        let sigma = 2.0

        for r in 0..<height {
            for c in 0..<width {
                let dx = Double(c) - trueCol
                let dy = Double(r) - trueRow
                let prob = 0.94 * exp(-(dx * dx + dy * dy) / (2.0 * sigma * sigma))
                probHeatmap[r * width + c] = Float(prob)
                let clamped = min(0.9999, max(0.0001, prob))
                logitHeatmap[r * width + c] = Float(log(clamped / (1.0 - clamped)))
            }
        }

        let expectedNormX = (trueCol + 0.5) / Double(width)
        let expectedNormY = (trueRow + 0.5) / Double(height)

        // Probability mode
        let probDecoder = WASBHeatmapDecoder(
            config: WASBHeatmapDecoderConfig(confidenceThreshold: 0.5, applySigmoid: false, useSubpixelRefinement: true)
        )
        let peak = probDecoder.decode(heatmap: probHeatmap, width: width, height: height)
        #expect(peak != nil)
        if let peak {
            #expect(abs(peak.normalizedX - expectedNormX) < 0.01)
            #expect(abs(peak.normalizedY - expectedNormY) < 0.01)
            #expect(peak.confidence > 0.85)
        }

        // Logit (sigmoid) mode
        let logitDecoder = WASBHeatmapDecoder(
            config: WASBHeatmapDecoderConfig(confidenceThreshold: 0.5, applySigmoid: true, useSubpixelRefinement: true)
        )
        let logitPeak = logitDecoder.decode(heatmap: logitHeatmap, width: width, height: height)
        #expect(logitPeak != nil)
        if let logitPeak {
            #expect(abs(logitPeak.normalizedX - expectedNormX) < 0.01)
            #expect(abs(logitPeak.normalizedY - expectedNormY) < 0.01)
        }

        // Below-threshold heatmap returns nil
        let lowHeatmap = [Float](repeating: 0.1, count: width * height)
        #expect(probDecoder.decode(heatmap: lowHeatmap, width: width, height: height) == nil)

        // Out-of-ROI observation is filtered out cleanly
        let leftOnlyROI = CourtROI(
            topLeft: NormalizedPoint(x: 0.0, y: 0.0),
            topRight: NormalizedPoint(x: 0.3, y: 0.0),
            bottomRight: NormalizedPoint(x: 0.3, y: 1.0),
            bottomLeft: NormalizedPoint(x: 0.0, y: 1.0)
        )
        let gatedObs = probDecoder.decodeObservation(
            heatmap: probHeatmap,
            width: width,
            height: height,
            frameIndex: 42,
            timestampSeconds: 0.7,
            courtROI: leftOnlyROI
        )
        #expect(gatedObs == nil)
    }
}
