import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import OpenRallyCore

/// Metadata produced by `SyntheticTennisClipGenerator` for immediate end-to-end testing on Simulator or device.
public struct SyntheticMatchClipResult: Sendable {
    public let videoURL: URL
    public let durationSeconds: Double
    public let byteSize: Int64
    public let captureConfig: CaptureConfigRecord
    public let watchEvents: [WatchPointEvent]
    public let courtROI: CourtROI
}

/// Real `AVAssetWriter` + `CoreGraphics` + PCM audio generator producing a genuine playable `.mov` tennis match clip
/// with 3 distinct active rallies (moving `#C8E64E` tennis ball + 3 kHz synthetic racket-hit bursts + Watch point events)
/// separated by realistic dead-time pauses.
public struct SyntheticTennisClipGenerator: Sendable {
    public init() {}

    public func generateClip(
        outputURL: URL,
        matchID: UUID,
        recordingStartPhoneTimestamp: TimeInterval
    ) async throws -> SyntheticMatchClipResult {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let width = 640
        let height = 360
        let fps = 30
        let totalDurationSeconds = 18.0
        let totalFrames = Int(totalDurationSeconds) * fps
        let sampleRate: Double = 48_000.0

        // 3 active rallies separated by dead time:
        // Rally 1: 1.5s ... 5.0s (Me wins)
        // Dead time: 5.0s ... 8.0s
        // Rally 2: 8.0s ... 11.5s (Opponent wins)
        // Dead time: 11.5s ... 14.0s
        // Rally 3: 14.0s ... 17.0s (Me wins)
        // Tail: 17.0s ... 18.0s
        let rallies: [(start: Double, end: Double, hitTimes: [Double], winner: PlayerSide)] = [
            (1.5, 5.0, [1.65, 2.45, 3.30, 4.20], .me),
            (8.0, 11.5, [8.15, 8.95, 9.80, 10.70], .opponent),
            (14.0, 17.0, [14.15, 14.90, 15.65, 16.45], .me),
        ]

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 3_000_000,
                AVVideoExpectedSourceFrameRateKey: fps,
            ],
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false

        let pixelBufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: pixelBufferAttrs
        )

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audioInput.expectsMediaDataInRealTime = false

        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else {
            throw SyntheticClipError.writerSetupFailed
        }
        writer.add(videoInput)
        writer.add(audioInput)

        guard writer.startWriting() else {
            throw writer.error ?? SyntheticClipError.writerSetupFailed
        }
        writer.startSession(atSourceTime: .zero)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        // 1. Write synthetic video frames.
        for frameIndex in 0..<totalFrames {
            while !videoInput.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(2))
            }

            let t = Double(frameIndex) / Double(fps)
            var pixelBufferOut: CVPixelBuffer?
            if let pool = adaptor.pixelBufferPool {
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBufferOut)
            } else {
                CVPixelBufferCreate(
                    kCFAllocatorDefault,
                    width,
                    height,
                    kCVPixelFormatType_32BGRA,
                    pixelBufferAttrs as CFDictionary,
                    &pixelBufferOut
                )
            }

            guard let pixelBuffer = pixelBufferOut else {
                throw SyntheticClipError.pixelBufferAllocationFailed
            }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer),
               let ctx = CGContext(
                   data: base,
                   width: width,
                   height: height,
                   bitsPerComponent: 8,
                   bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                   space: colorSpace,
                   bitmapInfo: bitmapInfo
               )
            {
                // Flip into top-left origin so normalized coordinates match CourtROI directly.
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                Self.drawTennisFrame(
                    ctx: ctx,
                    width: CGFloat(width),
                    height: CGFloat(height),
                    timeSeconds: t,
                    rallies: rallies
                )
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            let pts = CMTime(value: CMTimeValue(frameIndex), timescale: CMTimeScale(fps))
            adaptor.append(pixelBuffer, withPresentationTime: pts)
        }
        videoInput.markAsFinished()

        // 2. Write synthetic 48 kHz mono Float32 PCM audio with 3 kHz racket-hit bursts.
        let allHitTimes = rallies.flatMap(\.hitTimes)
        let totalSamples = Int(totalDurationSeconds * sampleRate)
        let chunkSamples = 4_800 // 100 ms chunks

        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )

        var formatDescOut: CMAudioFormatDescription?
        let descStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDescOut
        )
        guard descStatus == noErr, let audioFormatDesc = formatDescOut else {
            throw SyntheticClipError.audioFormatFailed
        }

        var sampleOffset = 0
        while sampleOffset < totalSamples {
            while !audioInput.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(2))
            }
            let count = min(chunkSamples, totalSamples - sampleOffset)
            var samples = [Float](repeating: 0, count: count)

            for i in 0..<count {
                let globalSample = sampleOffset + i
                let t = Double(globalSample) / sampleRate
                // Tiny deterministic low-frequency court ambience.
                var value = Float(0.002 * sin(2.0 * .pi * 120.0 * t))

                for hitTime in allHitTimes {
                    let dt = t - hitTime
                    if dt >= 0.0 && dt < 0.045 {
                        let envelope = exp(-dt / 0.008)
                        // Sharp 3 kHz + 4.8 kHz acoustic pop right in AudioHitDetector's 1.5–8 kHz passband.
                        let tone = 0.72 * sin(2.0 * .pi * 3_000.0 * dt)
                            + 0.28 * sin(2.0 * .pi * 4_800.0 * dt)
                        value += Float(envelope * tone)
                    }
                }
                samples[i] = max(-0.98, min(0.98, value))
            }

            if let sampleBuffer = Self.makePCMSampleBuffer(
                samples: samples,
                formatDescription: audioFormatDesc,
                presentationSampleOffset: sampleOffset,
                sampleRate: Int32(sampleRate)
            ) {
                audioInput.append(sampleBuffer)
            }
            sampleOffset += count
        }
        audioInput.markAsFinished()

        await withCheckedContinuation { continuation in
            writer.finishWriting {
                continuation.resume()
            }
        }

        guard writer.status == .completed else {
            throw writer.error ?? SyntheticClipError.writerSetupFailed
        }

        let attrs = try FileManager.default.attributesOfItem(atPath: outputURL.path)
        let byteSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0

        let watchEvents: [WatchPointEvent] = rallies.enumerated().map { idx, rally in
            WatchPointEvent(
                id: UUID(),
                matchID: matchID,
                winner: rally.winner,
                watchTimestamp: recordingStartPhoneTimestamp + rally.end,
                monotonicUptime: 1_000.0 + rally.end,
                sequenceNumber: idx + 1,
                isUndo: false
            )
        }

        return SyntheticMatchClipResult(
            videoURL: outputURL,
            durationSeconds: totalDurationSeconds,
            byteSize: byteSize,
            captureConfig: CaptureConfigRecord(
                width: width,
                height: height,
                fps: Double(fps),
                codec: "h264-synthetic",
                segmentDurationSeconds: 60.0
            ),
            watchEvents: watchEvents,
            courtROI: .defaultFenceCourt
        )
    }

    // MARK: - CoreGraphics Frame Drawing

    private static func drawTennisFrame(
        ctx: CGContext,
        width: CGFloat,
        height: CGFloat,
        timeSeconds: Double,
        rallies: [(start: Double, end: Double, hitTimes: [Double], winner: PlayerSide)]
    ) {
        // Outer clay-tinted surround
        ctx.setFillColor(CGColor(red: 0.36, green: 0.21, blue: 0.16, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Fence/sky band at top
        ctx.setFillColor(CGColor(red: 0.11, green: 0.14, blue: 0.16, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height * 0.24))

        // Perspective tennis court trapezoid matching CourtROI.defaultFenceCourt
        let roi = CourtROI.defaultFenceCourt
        let tl = CGPoint(x: roi.topLeft.x * width, y: roi.topLeft.y * height)
        let tr = CGPoint(x: roi.topRight.x * width, y: roi.topRight.y * height)
        let br = CGPoint(x: roi.bottomRight.x * width, y: roi.bottomRight.y * height)
        let bl = CGPoint(x: roi.bottomLeft.x * width, y: roi.bottomLeft.y * height)

        ctx.setFillColor(CGColor(red: 0.12, green: 0.34, blue: 0.26, alpha: 1.0))
        ctx.beginPath()
        ctx.move(to: tl)
        ctx.addLine(to: tr)
        ctx.addLine(to: br)
        ctx.addLine(to: bl)
        ctx.closePath()
        ctx.fillPath()

        // Crisp white court lines
        ctx.setStrokeColor(CGColor(red: 0.94, green: 0.94, blue: 0.92, alpha: 0.95))
        ctx.setLineWidth(2.5)
        ctx.beginPath()
        ctx.move(to: tl)
        ctx.addLine(to: tr)
        ctx.addLine(to: br)
        ctx.addLine(to: bl)
        ctx.closePath()
        ctx.strokePath()

        // Service & center lines
        let midTop = CGPoint(x: (tl.x + tr.x) * 0.5, y: tl.y)
        let midBot = CGPoint(x: (bl.x + br.x) * 0.5, y: bl.y)
        let netY = tl.y + (bl.y - tl.y) * 0.44
        ctx.setLineWidth(2.0)
        ctx.move(to: CGPoint(x: width * 0.16, y: netY))
        ctx.addLine(to: CGPoint(x: width * 0.84, y: netY))
        ctx.move(to: CGPoint(x: midTop.x, y: tl.y + (bl.y - tl.y) * 0.22))
        ctx.addLine(to: CGPoint(x: midBot.x, y: tl.y + (bl.y - tl.y) * 0.72))
        ctx.strokePath()

        // Check if currently inside an active rally
        if let activeRally = rallies.first(where: { timeSeconds >= $0.start && timeSeconds <= $0.end }) {
            let localT = timeSeconds - activeRally.start
            let rallyLen = max(0.1, activeRally.end - activeRally.start)
            let phase = localT / rallyLen

            // Active players moving laterally on near and far baselines (triggers CourtROI motion energy cleanly)
            let nearPlayerX = width * (0.50 + 0.22 * sin(localT * 3.1))
            let farPlayerX = width * (0.50 - 0.16 * cos(localT * 2.7))

            ctx.setFillColor(CGColor(red: 0.92, green: 0.45, blue: 0.18, alpha: 1.0))
            ctx.fillEllipse(in: CGRect(x: nearPlayerX - 11, y: height * 0.79, width: 22, height: 28))
            ctx.setFillColor(CGColor(red: 0.88, green: 0.88, blue: 0.92, alpha: 1.0))
            ctx.fillEllipse(in: CGRect(x: farPlayerX - 8, y: height * 0.27, width: 16, height: 20))

            // Optic yellow-green (#C8E64E) tennis ball arcing back and forth between baselines
            let strokes = 4.0
            let strokeCycle = phase * strokes
            let strokeIndex = Int(floor(strokeCycle))
            let u = strokeCycle - floor(strokeCycle) // 0...1 within single shot
            let goingFar = strokeIndex.isMultiple(of: 2)

            let startY = goingFar ? 0.78 : 0.31
            let endY = goingFar ? 0.31 : 0.78
            let startX = goingFar ? (0.34 + 0.30 * sin(Double(strokeIndex) * 1.4)) : (0.64 - 0.26 * cos(Double(strokeIndex) * 1.2))
            let endX = goingFar ? (0.62 - 0.24 * cos(Double(strokeIndex + 1) * 1.2)) : (0.36 + 0.28 * sin(Double(strokeIndex + 1) * 1.4))

            let bxNorm = startX + (endX - startX) * u
            // Parabolic height arc over net
            let arcLift = -0.08 * sin(.pi * u)
            let byNorm = startY + (endY - startY) * u + arcLift

            let ballRadius: CGFloat = CGFloat(4.5 + 3.0 * byNorm)
            let bx = CGFloat(bxNorm) * width
            let by = CGFloat(byNorm) * height

            // Subtle court shadow beneath ball
            ctx.setFillColor(CGColor(red: 0.04, green: 0.08, blue: 0.06, alpha: 0.45))
            ctx.fillEllipse(in: CGRect(x: bx - ballRadius, y: by + 7, width: ballRadius * 2, height: ballRadius * 0.8))

            // Bright optic yellow-green tennis ball (#C8E64E)
            ctx.setFillColor(CGColor(red: 200 / 255.0, green: 230 / 255.0, blue: 78 / 255.0, alpha: 1.0))
            ctx.fillEllipse(in: CGRect(x: bx - ballRadius, y: by - ballRadius, width: ballRadius * 2, height: ballRadius * 2))
        } else {
            // Dead time: players resting stationary outside active stroke motion, no ball in flight.
            ctx.setFillColor(CGColor(red: 0.92, green: 0.45, blue: 0.18, alpha: 0.75))
            ctx.fillEllipse(in: CGRect(x: width * 0.48, y: height * 0.82, width: 20, height: 24))
            ctx.setFillColor(CGColor(red: 0.88, green: 0.88, blue: 0.92, alpha: 0.75))
            ctx.fillEllipse(in: CGRect(x: width * 0.50, y: height * 0.27, width: 15, height: 18))
        }
    }

    private static func makePCMSampleBuffer(
        samples: [Float],
        formatDescription: CMAudioFormatDescription,
        presentationSampleOffset: Int,
        sampleRate: Int32
    ) -> CMSampleBuffer? {
        let byteCount = samples.count * MemoryLayout<Float>.stride
        var blockBufferOut: CMBlockBuffer?
        let allocStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBufferOut
        )
        guard allocStatus == kCMBlockBufferNoErr, let blockBuffer = blockBufferOut else {
            return nil
        }

        let copyStatus = samples.withUnsafeBytes { rawBytes -> OSStatus in
            guard let baseAddress = rawBytes.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: baseAddress,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else {
            return nil
        }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: sampleRate),
            presentationTimeStamp: CMTime(value: CMTimeValue(presentationSampleOffset), timescale: sampleRate),
            decodeTimeStamp: .invalid
        )
        var sampleSize = MemoryLayout<Float>.stride
        var sampleBufferOut: CMSampleBuffer?
        let createStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: samples.count,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBufferOut
        )
        guard createStatus == noErr else { return nil }
        return sampleBufferOut
    }
}

public enum SyntheticClipError: LocalizedError, Sendable {
    case writerSetupFailed
    case pixelBufferAllocationFailed
    case audioFormatFailed

    public var errorDescription: String? {
        switch self {
        case .writerSetupFailed:
            return "Could not configure synthetic match clip writer."
        case .pixelBufferAllocationFailed:
            return "Could not allocate video frame pixel buffer."
        case .audioFormatFailed:
            return "Could not configure synthetic PCM audio stream."
        }
    }
}
