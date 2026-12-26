import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import OpenRallyCore

/// Stages reported by `MatchProcessingPipeline` during post-match slicing and tracking.
public enum ProcessingStage: String, Sendable {
    case extractingAudio = "Extracting Audio Hits"
    case scanningVideo = "Decoding Court Frames & Motion"
    case trackingBall = "Running Ball Tracker"
    case fusingRallies = "Fusing Rally Intervals"
    case savingSidecar = "Saving Sidecar & Tracks"
    case pausedForThermal = "Paused (Thermal Protection)"
    case completed = "Completed"
}

/// Incremental progress update emitted during post-match analysis.
public struct ProcessingProgress: Sendable {
    public let stage: ProcessingStage
    public let fractionCompleted: Double
    public let detail: String
    public let thermalState: ProcessInfo.ThermalState

    public init(
        stage: ProcessingStage,
        fractionCompleted: Double,
        detail: String,
        thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    ) {
        self.stage = stage
        self.fractionCompleted = min(1.0, max(0.0, fractionCompleted))
        self.detail = detail
        self.thermalState = thermalState
    }
}

/// Output summary of a single post-match processing or ablation run.
public struct MatchProcessingOutput: Sendable {
    public let sidecar: MatchSidecar
    public let slicingRun: SlicingAblationRun
    public let trackingRun: TrackingAblationRun
    public let observations: [BallObservation]
    public let audioHitsDetected: Int
    public let motionSamplesCollected: Int
    public let pausedEarlyForThermal: Bool
    public let trackerWarning: String?
}

/// Thermal-aware post-match processor decoding audio & video via `AVAssetReader`, running `AudioHitDetector`,
/// lightweight `CourtROI` motion energy, pluggable `BallTrackingEngine`, and `RallyIntervalFuser`.
public struct MatchProcessingPipeline: Sendable {
    public let repository: MatchRepository

    public init(repository: MatchRepository) {
        self.repository = repository
    }

    /// Processes `videoURL` for a given `SlicingPreset` and `BallTrackingBackendID`, writing ablation runs
    /// and JSONL ball tracks into the match's `MatchSidecar`.
    public func processMatch(
        sidecar initialSidecar: MatchSidecar,
        videoURL: URL,
        slicingPreset: SlicingPreset,
        trackerBackend: BallTrackingBackendID,
        recordingStartPhoneTimestamp: TimeInterval? = nil,
        onProgress: (@Sendable (ProcessingProgress) -> Void)? = nil
    ) async throws -> MatchProcessingOutput {
        var sidecar = initialSidecar
        let courtROI = sidecar.courtROI ?? .defaultFenceCourt
        let asset = AVURLAsset(url: videoURL)
        let cmDuration = try await asset.load(.duration)
        let videoDuration = max(0.1, CMTimeGetSeconds(cmDuration))

        // Infer recording start timestamp cleanly from createdAt when not explicitly supplied.
        let startTimestamp = recordingStartPhoneTimestamp ?? sidecar.createdAt.timeIntervalSince1970

        // 1. Decode audio & detect acoustic racket hits via vDSP.
        onProgress?(ProcessingProgress(stage: .extractingAudio, fractionCompleted: 0.1, detail: "Running 1.5–8 kHz vDSP bandpass..."))
        let audioHits = (try? await extractAudioHits(from: asset)) ?? []

        // 2. Decode video frames with thermal-aware adaptive stride + compute CourtROI motion energy.
        onProgress?(ProcessingProgress(stage: .scanningVideo, fractionCompleted: 0.3, detail: "Sampling court-ROI motion & frames..."))
        let decoded = try await decodeFramesAndMotion(
            from: asset,
            videoDuration: videoDuration,
            courtROI: courtROI,
            onProgress: onProgress
        )

        // 3. Run selected BallTrackingEngine.
        onProgress?(ProcessingProgress(
            stage: .trackingBall,
            fractionCompleted: 0.65,
            detail: "Running \(trackerBackend.displayName)..."
        ))

        let (trackingResult, trackerWarning) = try await runTracker(
            backend: trackerBackend,
            frames: decoded.frames,
            courtROI: courtROI
        )

        // 4. Fuse multi-signal rally intervals according to `slicingPreset`.
        onProgress?(ProcessingProgress(
            stage: .fusingRallies,
            fractionCompleted: 0.85,
            detail: "Fusing intervals (\(slicingPreset.rawValue))..."
        ))

        let slicingConfig = SlicingAblationConfig.preset(slicingPreset)
        let fuser = RallyIntervalFuser()
        let fusion = fuser.fuse(
            videoDurationSeconds: videoDuration,
            watchEvents: sidecar.watchEvents,
            recordingStartPhoneTimestamp: startTimestamp,
            clockOffsetSeconds: sidecar.clockOffsetSeconds,
            audioHits: audioHits,
            motionSamples: decoded.motionSamples,
            ballObservations: trackingResult.observations,
            config: slicingConfig
        )

        // 5. Persist JSONL tracks and record both ablation runs into `MatchSidecar`.
        onProgress?(ProcessingProgress(stage: .savingSidecar, fractionCompleted: 0.94, detail: "Writing tracks JSONL & sidecar..."))

        let tracksFilename = try await repository.saveTracks(
            trackingResult.observations,
            matchID: sidecar.matchID,
            backend: trackerBackend
        )

        let slicingSummary = AblationRunSummary(
            backendID: trackerBackend,
            slicingConfig: slicingConfig,
            elapsedMilliseconds: fusion.elapsedMilliseconds,
            framesProcessed: decoded.frames.count,
            detectionsCount: fusion.intervals.count,
            activeDurationSeconds: fusion.stats.activeDurationSeconds,
            deadTimeRemovedRatio: fusion.stats.deadTimeRemovedRatio
        )
        let slicingRun = SlicingAblationRun(
            config: slicingConfig,
            intervals: fusion.intervals,
            summary: slicingSummary
        )

        let trackingSummary = AblationRunSummary(
            backendID: trackerBackend,
            signalConfig: slicingPreset.rawValue,
            elapsedMilliseconds: trackingResult.elapsedMilliseconds,
            framesProcessed: trackingResult.framesProcessed,
            detectionsCount: trackingResult.observations.count,
            activeDurationSeconds: fusion.stats.activeDurationSeconds,
            deadTimeRemovedRatio: fusion.stats.deadTimeRemovedRatio
        )
        let trackingRun = TrackingAblationRun(
            backendID: trackerBackend,
            observationsFile: tracksFilename,
            observations: nil,
            summary: trackingSummary
        )

        sidecar.slicingRuns.append(slicingRun)
        sidecar.trackingRuns.append(trackingRun)
        sidecar.selectedRallyIDs = fusion.intervals.filter(\.isIncluded).map(\.id)

        try await repository.saveSidecar(sidecar)

        onProgress?(ProcessingProgress(
            stage: decoded.pausedForThermal ? .pausedForThermal : .completed,
            fractionCompleted: 1.0,
            detail: "\(fusion.intervals.count) rallies · \(trackingResult.observations.count) ball detections"
        ))

        return MatchProcessingOutput(
            sidecar: sidecar,
            slicingRun: slicingRun,
            trackingRun: trackingRun,
            observations: trackingResult.observations,
            audioHitsDetected: audioHits.count,
            motionSamplesCollected: decoded.motionSamples.count,
            pausedEarlyForThermal: decoded.pausedForThermal,
            trackerWarning: trackerWarning
        )
    }

    /// Runs a side-by-side ablation sweep over multiple `SlicingPreset`s and `BallTrackingBackendID`s
    /// reusing the same decoded audio & frames for fast on-device comparison.
    public func runAblationSweep(
        sidecar initialSidecar: MatchSidecar,
        videoURL: URL,
        presets: [SlicingPreset],
        backends: [BallTrackingBackendID],
        onProgress: (@Sendable (ProcessingProgress) -> Void)? = nil
    ) async throws -> (sidecar: MatchSidecar, warnings: [String]) {
        var sidecar = initialSidecar
        let courtROI = sidecar.courtROI ?? .defaultFenceCourt
        let asset = AVURLAsset(url: videoURL)
        let cmDuration = try await asset.load(.duration)
        let videoDuration = max(0.1, CMTimeGetSeconds(cmDuration))
        let startTimestamp = sidecar.createdAt.timeIntervalSince1970

        onProgress?(ProcessingProgress(stage: .extractingAudio, fractionCompleted: 0.15, detail: "Extracting audio for ablation sweep..."))
        let audioHits = (try? await extractAudioHits(from: asset)) ?? []

        onProgress?(ProcessingProgress(stage: .scanningVideo, fractionCompleted: 0.35, detail: "Decoding frames & court motion..."))
        let decoded = try await decodeFramesAndMotion(
            from: asset,
            videoDuration: videoDuration,
            courtROI: courtROI,
            onProgress: onProgress
        )

        var warnings: [String] = []
        var bestObservations: [BallObservation] = []

        for (idx, backend) in backends.enumerated() {
            let frac = 0.50 + 0.25 * (Double(idx) / Double(max(1, backends.count)))
            onProgress?(ProcessingProgress(stage: .trackingBall, fractionCompleted: frac, detail: "Ablating tracker: \(backend.displayName)"))

            let (result, warning) = try await runTracker(
                backend: backend,
                frames: decoded.frames,
                courtROI: courtROI
            )
            if let warning {
                warnings.append(warning)
            }
            if !result.observations.isEmpty {
                bestObservations = result.observations
            }

            let file = try await repository.saveTracks(
                result.observations,
                matchID: sidecar.matchID,
                backend: backend
            )

            let summary = AblationRunSummary(
                backendID: backend,
                signalConfig: "ablation-sweep",
                elapsedMilliseconds: result.elapsedMilliseconds,
                framesProcessed: result.framesProcessed,
                detectionsCount: result.observations.count,
                activeDurationSeconds: videoDuration,
                deadTimeRemovedRatio: 0.0
            )
            sidecar.trackingRuns.append(
                TrackingAblationRun(
                    backendID: backend,
                    observationsFile: file,
                    observations: nil,
                    summary: summary
                )
            )
        }

        let fuser = RallyIntervalFuser()
        for (idx, preset) in presets.enumerated() {
            let frac = 0.78 + 0.18 * (Double(idx) / Double(max(1, presets.count)))
            onProgress?(ProcessingProgress(stage: .fusingRallies, fractionCompleted: frac, detail: "Ablating slicer: \(preset.rawValue)"))

            let config = SlicingAblationConfig.preset(preset)
            let fusion = fuser.fuse(
                videoDurationSeconds: videoDuration,
                watchEvents: sidecar.watchEvents,
                recordingStartPhoneTimestamp: startTimestamp,
                clockOffsetSeconds: sidecar.clockOffsetSeconds,
                audioHits: audioHits,
                motionSamples: decoded.motionSamples,
                ballObservations: bestObservations,
                config: config
            )

            let summary = AblationRunSummary(
                backendID: backends.last,
                slicingConfig: config,
                elapsedMilliseconds: fusion.elapsedMilliseconds,
                framesProcessed: decoded.frames.count,
                detectionsCount: fusion.intervals.count,
                activeDurationSeconds: fusion.stats.activeDurationSeconds,
                deadTimeRemovedRatio: fusion.stats.deadTimeRemovedRatio
            )
            sidecar.slicingRuns.append(
                SlicingAblationRun(
                    config: config,
                    intervals: fusion.intervals,
                    summary: summary
                )
            )
        }

        if let latestIntervals = sidecar.slicingRuns.last?.intervals {
            sidecar.selectedRallyIDs = latestIntervals.filter(\.isIncluded).map(\.id)
        }

        try await repository.saveSidecar(sidecar)
        onProgress?(ProcessingProgress(stage: .completed, fractionCompleted: 1.0, detail: "Ablation sweep complete"))
        return (sidecar, warnings)
    }

    // MARK: - Audio Decoding (`AVAssetReader` -> `AudioHitDetector`)

    private func extractAudioHits(from asset: AVURLAsset) async throws -> [AudioHitEvent] {
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let audioTrack = audioTracks.first else {
            return []
        }

        let sampleRate = 48_000.0
        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else { return [] }
        reader.add(trackOutput)
        guard reader.startReading() else { return [] }

        var samples: [Float] = []
        samples.reserveCapacity(Int(sampleRate * 20))

        while reader.status == .reading {
            try Task.checkCancellation()
            guard let sampleBuffer = trackOutput.copyNextSampleBuffer() else { break }
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }

            var length = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer,
                atOffset: 0,
                lengthAtOffsetOut: nil,
                totalLengthOut: &length,
                dataPointerOut: &dataPointer
            )
            if status == kCMBlockBufferNoErr, let ptr = dataPointer, length > 0 {
                let floatCount = length / MemoryLayout<Float>.stride
                ptr.withMemoryRebound(to: Float.self, capacity: floatCount) { floatPtr in
                    samples.append(contentsOf: UnsafeBufferPointer(start: floatPtr, count: floatCount))
                }
            }
        }

        let detector = AudioHitDetector(config: AudioHitDetectorConfig(sampleRate: sampleRate))
        return detector.detectHits(samples: samples, startTimeOffset: 0.0)
    }

    // MARK: - Thermal-Aware Video Decoding & Court-ROI Motion Energy

    private struct DecodedVideoBatch {
        let frames: [TrackingFrameInput]
        let motionSamples: [MotionEnergySample]
        let pausedForThermal: Bool
    }

    private func decodeFramesAndMotion(
        from asset: AVURLAsset,
        videoDuration: Double,
        courtROI: CourtROI,
        onProgress: (@Sendable (ProcessingProgress) -> Void)?
    ) async throws -> DecodedVideoBatch {
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            return DecodedVideoBatch(frames: [], motionSamples: [], pausedForThermal: false)
        }

        let nominalFPS = Double(try await videoTrack.load(.nominalFrameRate))
        let effectiveFPS = nominalFPS > 1 ? nominalFPS : 30.0
        // Cap analyzed frame budget for long recordings while keeping high fidelity on short clips.
        let targetAnalysisFPS: Double = videoDuration <= 30.0 ? min(effectiveFPS, 15.0) : 6.0
        let baseStride = max(1, Int(round(effectiveFPS / targetAnalysisFPS)))

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else {
            return DecodedVideoBatch(frames: [], motionSamples: [], pausedForThermal: false)
        }
        reader.add(trackOutput)
        guard reader.startReading() else {
            return DecodedVideoBatch(frames: [], motionSamples: [], pausedForThermal: false)
        }

        var frames: [TrackingFrameInput] = []
        var motionSamples: [MotionEnergySample] = []
        var previousFrame: TrackingFrameInput?
        var rawFrameIndex = 0
        var pausedForThermal = false

        while reader.status == .reading {
            try Task.checkCancellation()

            let thermal = ProcessInfo.processInfo.thermalState
            if thermal == .critical {
                pausedForThermal = true
                onProgress?(ProcessingProgress(
                    stage: .pausedForThermal,
                    fractionCompleted: 0.6,
                    detail: "Device reached critical thermal state; checkpointing processed frames.",
                    thermalState: thermal
                ))
                break
            }

            let dynamicStride = thermal == .serious ? baseStride * 2 : baseStride

            guard let sampleBuffer = trackOutput.copyNextSampleBuffer() else { break }
            defer { rawFrameIndex += 1 }

            guard rawFrameIndex.isMultiple(of: dynamicStride) else { continue }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { continue }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let timestamp = pts.isNumeric ? max(0.0, CMTimeGetSeconds(pts)) : Double(rawFrameIndex) / effectiveFPS

            if let frameInput = Self.makeTrackingFrame(
                from: pixelBuffer,
                frameIndex: rawFrameIndex,
                timestampSeconds: timestamp,
                maxWidth: 512
            ) {
                if let prev = previousFrame {
                    let energy = Self.computeCourtROIMotionEnergy(previous: prev, current: frameInput, roi: courtROI)
                    motionSamples.append(MotionEnergySample(timestampSeconds: timestamp, normalizedEnergy: energy))
                }
                previousFrame = frameInput
                frames.append(frameInput)
            }

            if thermal == .serious && frames.count.isMultiple(of: 10) {
                try await Task.sleep(for: .milliseconds(80))
            }

            if frames.count.isMultiple(of: 25) {
                let frac = 0.30 + 0.32 * min(1.0, timestamp / videoDuration)
                onProgress?(ProcessingProgress(
                    stage: .scanningVideo,
                    fractionCompleted: frac,
                    detail: String(format: "Analyzed %.1fs / %.1fs", timestamp, videoDuration),
                    thermalState: thermal
                ))
            }
        }

        reader.cancelReading()
        return DecodedVideoBatch(frames: frames, motionSamples: motionSamples, pausedForThermal: pausedForThermal)
    }

    private func runTracker(
        backend: BallTrackingBackendID,
        frames: [TrackingFrameInput],
        courtROI: CourtROI
    ) async throws -> (TrackingBatchResult, String?) {
        switch backend {
        case .none:
            let result = try await NoneBallTracker().track(frames: frames, courtROI: courtROI)
            return (result, nil)

        case .classicalMotionColor:
            let tracker = ClassicalBallTracker(
                config: ClassicalBallTrackerConfig(
                    motionDiffThreshold: 22.0,
                    minYellowGreenScore: 0.32,
                    minCandidatePixels: 2,
                    maxCandidatePixels: 500,
                    maxAssociationDistanceNormalized: 0.25,
                    minTrackContinuityFrames: 2,
                    maxCoastFrames: 2,
                    confidenceThreshold: 0.30,
                    sampleStride: 1
                )
            )
            let result = try await tracker.track(frames: frames, courtROI: courtROI)
            return (result, nil)

        case .wasbCoreML:
            let searchPaths = repository.wasbModelSearchPaths()
            let tracker = CoreMLWASBTracker(modelSearchPaths: searchPaths)
            do {
                let result = try await tracker.track(frames: frames, courtROI: courtROI)
                return (result, nil)
            } catch let error as CoreMLWASBTrackerError {
                // Report cleanly for ablation visibility instead of crashing the entire batch run.
                let fallback = TrackingBatchResult(
                    backendID: .wasbCoreML,
                    observations: [],
                    framesProcessed: 0,
                    elapsedMilliseconds: 0
                )
                return (fallback, error.localizedDescription)
            }
        }
    }

    // MARK: - Downsampling & Court-ROI Motion Helpers

    private static func makeTrackingFrame(
        from pixelBuffer: CVPixelBuffer,
        frameIndex: Int,
        timestampSeconds: Double,
        maxWidth: Int
    ) -> TrackingFrameInput? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        let srcBPR = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard srcW > 0, srcH > 0, let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }

        let step = max(1, srcW / maxWidth)
        let dstW = max(1, srcW / step)
        let dstH = max(1, srcH / step)
        let dstBPR = dstW * 4
        var bytes = [UInt8](repeating: 0, count: dstH * dstBPR)
        let srcPtr = base.assumingMemoryBound(to: UInt8.self)

        for y in 0..<dstH {
            let sy = min(srcH - 1, y * step)
            let srcRow = sy * srcBPR
            let dstRow = y * dstBPR
            for x in 0..<dstW {
                let sx = min(srcW - 1, x * step)
                let sIdx = srcRow + sx * 4
                let dIdx = dstRow + x * 4
                bytes[dIdx] = srcPtr[sIdx]
                bytes[dIdx + 1] = srcPtr[sIdx + 1]
                bytes[dIdx + 2] = srcPtr[sIdx + 2]
                bytes[dIdx + 3] = srcPtr[sIdx + 3]
            }
        }

        return TrackingFrameInput(
            frameIndex: frameIndex,
            timestampSeconds: timestampSeconds,
            width: dstW,
            height: dstH,
            bytesPerRow: dstBPR,
            pixelFormat: .bgra8,
            pixelBytes: bytes
        )
    }

    private static func computeCourtROIMotionEnergy(
        previous: TrackingFrameInput,
        current: TrackingFrameInput,
        roi: CourtROI
    ) -> Double {
        guard previous.width == current.width, previous.height == current.height else {
            return 0.0
        }
        let w = current.width
        let h = current.height
        let stride = 4
        let box = roi.boundingBox
        let minX = max(0, Int(floor(box.minX * Double(w))))
        let maxX = min(w - 1, Int(ceil(box.maxX * Double(w))))
        let minY = max(0, Int(floor(box.minY * Double(h))))
        let maxY = min(h - 1, Int(ceil(box.maxY * Double(h))))

        var changedCount = 0
        var totalSampled = 0

        var y = minY
        while y <= maxY {
            let ny = (Double(y) + 0.5) / Double(h)
            var x = minX
            while x <= maxX {
                let nx = (Double(x) + 0.5) / Double(w)
                if roi.contains(x: nx, y: ny),
                   let c = current.rgb(atX: x, y: y),
                   let p = previous.rgb(atX: x, y: y)
                {
                    totalSampled += 1
                    let diff = (
                        abs(Int(c.r) - Int(p.r))
                        + abs(Int(c.g) - Int(p.g))
                        + abs(Int(c.b) - Int(p.b))
                    ) / 3
                    if diff >= 18 {
                        changedCount += 1
                    }
                }
                x += stride
            }
            y += stride
        }

        guard totalSampled > 0 else { return 0.0 }
        // In wide-angle back-fence tennis footage, active rallies move ~1.5–6% of court pixels per step.
        let fractionChanged = Double(changedCount) / Double(totalSampled)
        return min(1.0, fractionChanged * 25.0)
    }
}
