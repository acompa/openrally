import Foundation

/// Tunable parameters for the zero-dependency classical motion + color tennis ball tracker.
public struct ClassicalBallTrackerConfig: Codable, Sendable, Hashable {
    /// Minimum per-pixel L1 RGB difference (0...255) against the previous frame.
    public var motionDiffThreshold: Double
    /// Minimum tennis-ball optic yellow-green color score (0...1).
    public var minYellowGreenScore: Double
    /// Minimum connected foreground pixel count to accept as a ball blob.
    public var minCandidatePixels: Int
    /// Maximum connected foreground pixel count (rejects large moving players/shirts).
    public var maxCandidatePixels: Int
    /// Maximum normalized Euclidean distance to associate a blob with the Kalman prediction.
    public var maxAssociationDistanceNormalized: Double
    /// Consecutive matched frames required before emitting a track (filters single-frame flicker).
    public var minTrackContinuityFrames: Int
    /// Maximum frames to coast via Kalman prediction when the ball is briefly occluded.
    public var maxCoastFrames: Int
    /// Minimum candidate confidence required to emit an observation.
    public var confidenceThreshold: Double
    /// Pixel sampling stride (1 = full resolution, 2 = half resolution for faster processing).
    public var sampleStride: Int

    public init(
        motionDiffThreshold: Double = 28.0,
        minYellowGreenScore: Double = 0.35,
        minCandidatePixels: Int = 2,
        maxCandidatePixels: Int = 400,
        maxAssociationDistanceNormalized: Double = 0.14,
        minTrackContinuityFrames: Int = 2,
        maxCoastFrames: Int = 2,
        confidenceThreshold: Double = 0.35,
        sampleStride: Int = 1
    ) {
        self.motionDiffThreshold = motionDiffThreshold
        self.minYellowGreenScore = minYellowGreenScore
        self.minCandidatePixels = max(1, minCandidatePixels)
        self.maxCandidatePixels = max(self.minCandidatePixels, maxCandidatePixels)
        self.maxAssociationDistanceNormalized = maxAssociationDistanceNormalized
        self.minTrackContinuityFrames = max(1, minTrackContinuityFrames)
        self.maxCoastFrames = max(0, maxCoastFrames)
        self.confidenceThreshold = confidenceThreshold
        self.sampleStride = max(1, sampleStride)
    }
}

/// Zero-dependency on-device classical baseline tracker for ablation:
/// CourtROI gating -> temporal frame differencing -> optic yellow-green HSV/RGB scoring ->
/// blob clustering -> 2D constant-velocity Kalman filter -> track continuity filtering.
public struct ClassicalBallTracker: BallTrackingEngine, Sendable {
    public let backendID: BallTrackingBackendID = .classicalMotionColor
    public let config: ClassicalBallTrackerConfig

    public init(config: ClassicalBallTrackerConfig = .init()) {
        self.config = config
    }

    /// Computes a deterministic `[0, 1]` score indicating how closely `(r, g, b)` matches
    /// an optic yellow-green tennis ball (e.g., `#C8E64E`, hue ~65–80 deg).
    public static func tennisBallColorScore(r: UInt8, g: UInt8, b: UInt8) -> Double {
        let rf = Double(r) / 255.0
        let gf = Double(g) / 255.0
        let bf = Double(b) / 255.0

        let maxC = max(rf, max(gf, bf))
        let minC = min(rf, min(gf, bf))
        let delta = maxC - minC

        // Reject dark, washed-out, or blue-dominant pixels immediately.
        guard maxC >= 0.35, delta >= 0.12 else {
            return 0.0
        }
        let saturation = delta / maxC
        guard saturation >= 0.28 else {
            return 0.0
        }
        guard gf >= bf * 1.25 && rf >= bf * 1.10 else {
            return 0.0
        }

        // Hue in degrees [0, 360).
        var hue: Double
        if maxC == rf {
            hue = 60.0 * (((gf - bf) / delta).truncatingRemainder(dividingBy: 6.0))
        } else if maxC == gf {
            hue = 60.0 * (((bf - rf) / delta) + 2.0)
        } else {
            hue = 60.0 * (((rf - gf) / delta) + 4.0)
        }
        if hue < 0 {
            hue += 360.0
        }

        // Tennis balls cluster tightly around hue 72 deg (acceptable band 46...102 deg).
        let targetHue = 72.0
        let halfBand = 28.0
        let hueDistance = abs(hue - targetHue)
        guard hueDistance <= halfBand else {
            return 0.0
        }

        let hueScore = 1.0 - (hueDistance / halfBand)
        let satScore = min(1.0, (saturation - 0.25) / 0.45)
        let valScore = min(1.0, (maxC - 0.30) / 0.55)
        let greenDominance = min(1.0, max(0.0, (gf - bf) / max(0.2, maxC)))

        let combined = 0.45 * hueScore + 0.25 * satScore + 0.15 * valScore + 0.15 * greenDominance
        return min(1.0, max(0.0, combined))
    }

    public func track(
        frames: [TrackingFrameInput],
        courtROI: CourtROI?
    ) async throws -> TrackingBatchResult {
        let clock = ContinuousClock()
        var emittedObservations: [BallObservation] = []

        let elapsed = clock.measure {
            emittedObservations = runPipeline(frames: frames, roi: courtROI ?? .fullFrame)
        }

        let elapsedMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15

        return TrackingBatchResult(
            backendID: backendID,
            observations: emittedObservations,
            framesProcessed: frames.count,
            elapsedMilliseconds: elapsedMs
        )
    }

    // MARK: - Internal Pipeline

    private struct CandidateBlob {
        let normalizedX: Double
        let normalizedY: Double
        let confidence: Double
        let pixelCount: Int
    }

    private func runPipeline(
        frames: [TrackingFrameInput],
        roi: CourtROI
    ) -> [BallObservation] {
        guard frames.count >= 2 else {
            return []
        }

        var kalman = ConstantVelocityKalman2D()
        var isTrackActive = false
        var lastTimestamp: Double = frames[0].timestampSeconds
        var consecutiveHits = 0
        var missedFrames = 0
        var pendingBuffer: [BallObservation] = []
        var confirmed: [BallObservation] = []

        for index in 1..<frames.count {
            let previous = frames[index - 1]
            let current = frames[index]
            let dt = max(1e-4, current.timestampSeconds - lastTimestamp)
            lastTimestamp = current.timestampSeconds

            let candidates = detectCandidates(previous: previous, current: current, roi: roi)

            if isTrackActive {
                kalman.predict(dt: dt)
                let predicted = kalman.position

                // Pick closest candidate within gating distance, breaking ties by confidence.
                let matched = candidates
                    .compactMap { blob -> (blob: CandidateBlob, dist: Double)? in
                        let dx = blob.normalizedX - predicted.x
                        let dy = blob.normalizedY - predicted.y
                        let dist = hypot(dx, dy)
                        guard dist <= config.maxAssociationDistanceNormalized else {
                            return nil
                        }
                        return (blob, dist)
                    }
                    .min { lhs, rhs in
                        let lhsScore = lhs.dist - 0.02 * lhs.blob.confidence
                        let rhsScore = rhs.dist - 0.02 * rhs.blob.confidence
                        return lhsScore < rhsScore
                    }?.blob

                if let matched {
                    // On the second consecutive hit, seed velocity cleanly from measured displacement.
                    if consecutiveHits == 1 {
                        kalman.seedVelocity(
                            vx: (matched.normalizedX - predicted.x) / dt,
                            vy: (matched.normalizedY - predicted.y) / dt
                        )
                    }
                    kalman.update(measuredX: matched.normalizedX, measuredY: matched.normalizedY)
                    consecutiveHits += 1
                    missedFrames = 0

                    let pos = kalman.position
                    let obs = BallObservation(
                        frameIndex: current.frameIndex,
                        timestampSeconds: current.timestampSeconds,
                        normalizedX: min(1.0, max(0.0, pos.x)),
                        normalizedY: min(1.0, max(0.0, pos.y)),
                        confidence: matched.confidence,
                        isInterpolated: false
                    )

                    if consecutiveHits >= config.minTrackContinuityFrames {
                        if !pendingBuffer.isEmpty {
                            confirmed.append(contentsOf: pendingBuffer)
                            pendingBuffer.removeAll()
                        }
                        confirmed.append(obs)
                    } else {
                        pendingBuffer.append(obs)
                    }
                } else {
                    missedFrames += 1
                    if consecutiveHits >= config.minTrackContinuityFrames
                        && missedFrames <= config.maxCoastFrames
                        && roi.contains(x: predicted.x, y: predicted.y)
                    {
                        let coastConfidence = max(config.confidenceThreshold * 0.8, 0.25)
                        confirmed.append(
                            BallObservation(
                                frameIndex: current.frameIndex,
                                timestampSeconds: current.timestampSeconds,
                                normalizedX: min(1.0, max(0.0, predicted.x)),
                                normalizedY: min(1.0, max(0.0, predicted.y)),
                                confidence: coastConfidence,
                                isInterpolated: true
                            )
                        )
                    } else if missedFrames > config.maxCoastFrames {
                        isTrackActive = false
                        consecutiveHits = 0
                        missedFrames = 0
                        pendingBuffer.removeAll()
                    }
                }
            } else {
                // Uninitialized: pick highest-confidence candidate to start a tentative track.
                if let best = candidates.max(by: { $0.confidence < $1.confidence }) {
                    kalman.reset(x: best.normalizedX, y: best.normalizedY)
                    isTrackActive = true
                    consecutiveHits = 1
                    missedFrames = 0

                    let obs = BallObservation(
                        frameIndex: current.frameIndex,
                        timestampSeconds: current.timestampSeconds,
                        normalizedX: best.normalizedX,
                        normalizedY: best.normalizedY,
                        confidence: best.confidence,
                        isInterpolated: false
                    )
                    if config.minTrackContinuityFrames <= 1 {
                        confirmed.append(obs)
                    } else {
                        pendingBuffer = [obs]
                    }
                }
            }
        }

        return confirmed
    }

    private func detectCandidates(
        previous: TrackingFrameInput,
        current: TrackingFrameInput,
        roi: CourtROI
    ) -> [CandidateBlob] {
        guard previous.width == current.width,
              previous.height == current.height,
              current.width > 0,
              current.height > 0
        else {
            return []
        }

        let stride = config.sampleStride
        let gridW = (current.width + stride - 1) / stride
        let gridH = (current.height + stride - 1) / stride

        let box = roi.boundingBox
        let startGX = max(0, Int(floor(box.minX * Double(current.width))) / stride)
        let endGX = min(gridW - 1, Int(ceil(box.maxX * Double(current.width))) / stride)
        let startGY = max(0, Int(floor(box.minY * Double(current.height))) / stride)
        let endGY = min(gridH - 1, Int(ceil(box.maxY * Double(current.height))) / stride)
        guard startGX <= endGX, startGY <= endGY else {
            return []
        }

        // Sparse weight map over the strided grid.
        var weights = [Double](repeating: 0.0, count: gridW * gridH)
        var activeCells: [Int] = []
        activeCells.reserveCapacity(64)

        let invW = 1.0 / Double(current.width)
        let invH = 1.0 / Double(current.height)

        for gy in startGY...endGY {
            let py = min(current.height - 1, gy * stride)
            let ny = (Double(py) + 0.5) * invH
            for gx in startGX...endGX {
                let px = min(current.width - 1, gx * stride)
                let nx = (Double(px) + 0.5) * invW
                guard roi.contains(x: nx, y: ny) else { continue }

                guard let curRGB = current.rgb(atX: px, y: py),
                      let prevRGB = previous.rgb(atX: px, y: py)
                else {
                    continue
                }

                let diff = (
                    abs(Double(curRGB.r) - Double(prevRGB.r))
                    + abs(Double(curRGB.g) - Double(prevRGB.g))
                    + abs(Double(curRGB.b) - Double(prevRGB.b))
                ) / 3.0
                guard diff >= config.motionDiffThreshold else { continue }

                let colorScore = Self.tennisBallColorScore(r: curRGB.r, g: curRGB.g, b: curRGB.b)
                guard colorScore >= config.minYellowGreenScore else { continue }

                let motionWeight = min(1.0, diff / 90.0)
                let score = 0.65 * colorScore + 0.35 * motionWeight
                let idx = gy * gridW + gx
                weights[idx] = score
                activeCells.append(idx)
            }
        }

        guard !activeCells.isEmpty else {
            return []
        }

        // 8-connected component clustering over active cells.
        var visited = [Bool](repeating: false, count: gridW * gridH)
        var blobs: [CandidateBlob] = []
        var queue: [Int] = []
        queue.reserveCapacity(32)

        for startIdx in activeCells where !visited[startIdx] {
            visited[startIdx] = true
            queue.removeAll(keepingCapacity: true)
            queue.append(startIdx)

            var head = 0
            var sumX = 0.0
            var sumY = 0.0
            var sumW = 0.0
            var maxW = 0.0
            var count = 0

            while head < queue.count {
                let idx = queue[head]
                head += 1

                let gx = idx % gridW
                let gy = idx / gridW
                let w = weights[idx]

                let px = min(current.width - 1, gx * stride)
                let py = min(current.height - 1, gy * stride)
                sumX += (Double(px) + 0.5) * w
                sumY += (Double(py) + 0.5) * w
                sumW += w
                if w > maxW { maxW = w }
                count += 1

                for dy in -1...1 {
                    let ny = gy + dy
                    guard ny >= startGY && ny <= endGY else { continue }
                    for dx in -1...1 where !(dx == 0 && dy == 0) {
                        let nx = gx + dx
                        guard nx >= startGX && nx <= endGX else { continue }
                        let nIdx = ny * gridW + nx
                        if !visited[nIdx] && weights[nIdx] > 0 {
                            visited[nIdx] = true
                            queue.append(nIdx)
                        }
                    }
                }
            }

            let effectivePixels = count * stride * stride
            guard effectivePixels >= config.minCandidatePixels,
                  effectivePixels <= config.maxCandidatePixels,
                  sumW > 0
            else {
                continue
            }

            let meanScore = sumW / Double(count)
            let confidence = min(1.0, 0.6 * meanScore + 0.4 * maxW)
            guard confidence >= config.confidenceThreshold else { continue }

            blobs.append(
                CandidateBlob(
                    normalizedX: (sumX / sumW) * invW,
                    normalizedY: (sumY / sumW) * invH,
                    confidence: confidence,
                    pixelCount: effectivePixels
                )
            )
        }

        return blobs
    }
}

// MARK: - 2D Constant-Velocity Kalman Filter

private struct ConstantVelocityKalman2D {
    // State vector [x, y, vx, vy]
    private var x: [Double] = [0, 0, 0, 0]
    // 4x4 covariance matrix stored row-major
    private var p: [Double] = [
        0.01, 0, 0, 0,
        0, 0.01, 0, 0,
        0, 0, 0.5, 0,
        0, 0, 0, 0.5,
    ]
    private let processNoisePos = 1e-4
    private let processNoiseVel = 2e-2
    private let measurementNoise = 4e-4

    var position: (x: Double, y: Double) {
        (x[0], x[1])
    }

    mutating func reset(x px: Double, y py: Double) {
        x = [px, py, 0, 0]
        p = [
            0.005, 0, 0, 0,
            0, 0.005, 0, 0,
            0, 0, 0.5, 0,
            0, 0, 0, 0.5,
        ]
    }

    mutating func seedVelocity(vx: Double, vy: Double) {
        x[2] = vx
        x[3] = vy
    }

    mutating func predict(dt: Double) {
        // State transition x = F * x
        x[0] += x[2] * dt
        x[1] += x[3] * dt

        // F * P * F^T + Q
        let f: [Double] = [
            1, 0, dt, 0,
            0, 1, 0, dt,
            0, 0, 1, 0,
            0, 0, 0, 1,
        ]
        var fp = [Double](repeating: 0, count: 16)
        for r in 0..<4 {
            for c in 0..<4 {
                var sum = 0.0
                for k in 0..<4 {
                    sum += f[r * 4 + k] * p[k * 4 + c]
                }
                fp[r * 4 + c] = sum
            }
        }
        var nextP = [Double](repeating: 0, count: 16)
        for r in 0..<4 {
            for c in 0..<4 {
                var sum = 0.0
                for k in 0..<4 {
                    sum += fp[r * 4 + k] * f[c * 4 + k]
                }
                nextP[r * 4 + c] = sum
            }
        }
        let dt2 = dt * dt
        nextP[0] += processNoisePos * (1.0 + dt2)
        nextP[5] += processNoisePos * (1.0 + dt2)
        nextP[10] += processNoiseVel * max(dt, 0.01)
        nextP[15] += processNoiseVel * max(dt, 0.01)
        p = nextP
    }

    mutating func update(measuredX: Double, measuredY: Double) {
        // Innovation y = z - H * x
        let y0 = measuredX - x[0]
        let y1 = measuredY - x[1]

        // S = H * P * H^T + R (2x2)
        let s00 = p[0] + measurementNoise
        let s01 = p[1]
        let s10 = p[4]
        let s11 = p[5] + measurementNoise
        let det = s00 * s11 - s01 * s10
        guard abs(det) > 1e-12 else { return }

        let invDet = 1.0 / det
        let invS00 = s11 * invDet
        let invS01 = -s01 * invDet
        let invS10 = -s10 * invDet
        let invS11 = s00 * invDet

        // K = P * H^T * S^-1 (4x2)
        var k = [Double](repeating: 0, count: 8)
        for r in 0..<4 {
            let pR0 = p[r * 4 + 0]
            let pR1 = p[r * 4 + 1]
            k[r * 2 + 0] = pR0 * invS00 + pR1 * invS10
            k[r * 2 + 1] = pR0 * invS01 + pR1 * invS11
        }

        // x = x + K * y
        for r in 0..<4 {
            x[r] += k[r * 2 + 0] * y0 + k[r * 2 + 1] * y1
        }

        // P = (I - K * H) * P
        var nextP = p
        for r in 0..<4 {
            let k0 = k[r * 2 + 0]
            let k1 = k[r * 2 + 1]
            for c in 0..<4 {
                nextP[r * 4 + c] = p[r * 4 + c] - k0 * p[0 * 4 + c] - k1 * p[1 * 4 + c]
            }
        }
        p = nextP
    }
}
