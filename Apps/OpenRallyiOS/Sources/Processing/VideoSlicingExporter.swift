import AVFoundation
import Foundation
import OpenRallyCore

public enum VideoExportError: LocalizedError, Sendable {
    case noPlayableSegments
    case noIncludedRallies
    case exportSessionCreationFailed
    case exportFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noPlayableSegments:
            return "No playable video segments were found to merge."
        case .noIncludedRallies:
            return "Select at least one rally interval before exporting a sliced highlight reel."
        case .exportSessionCreationFailed:
            return "Could not create AVAssetExportSession for the composed video."
        case let .exportFailed(reason):
            return "Video export failed: \(reason)"
        }
    }
}

/// Real `AVMutableComposition` + `AVAssetExportSession` stitcher and dead-time rally slicer.
public struct VideoSlicingExporter: Sendable {
    public init() {}

    /// Losslessly stitches finalized capture `.mov` segments into `merged_raw.mov`.
    public func mergeSegments(
        segmentURLs: [URL],
        outputURL: URL
    ) async throws -> URL {
        let existing = segmentURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            throw VideoExportError.noPlayableSegments
        }

        // Single-segment fast path: copy atomically without re-muxing overhead.
        if existing.count == 1, let single = existing.first {
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try FileManager.default.removeItem(at: outputURL)
            }
            try FileManager.default.copyItem(at: single, to: outputURL)
            return outputURL
        }

        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw VideoExportError.exportSessionCreationFailed
        }
        let compAudio = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )

        var insertCursor = CMTime.zero
        var insertedAny = false

        for url in existing {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            guard duration.isNumeric, CMTimeGetSeconds(duration) > 0.05 else { continue }
            let range = CMTimeRange(start: .zero, duration: duration)

            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            if let vTrack = videoTracks.first {
                try compVideo.insertTimeRange(range, of: vTrack, at: insertCursor)
                if !insertedAny {
                    compVideo.preferredTransform = try await vTrack.load(.preferredTransform)
                }
                insertedAny = true
            }

            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            if let aTrack = audioTracks.first, let compAudio {
                try? compAudio.insertTimeRange(range, of: aTrack, at: insertCursor)
            }

            insertCursor = CMTimeAdd(insertCursor, duration)
        }

        guard insertedAny else {
            throw VideoExportError.noPlayableSegments
        }

        return try await export(composition: composition, outputURL: outputURL, preferPassthrough: true)
    }

    /// Concatenates all included `RallyInterval`s from `sourceURL` into a dead-time-free `.mov` highlight reel.
    public func exportSlicedVideo(
        sourceURL: URL,
        intervals: [RallyInterval],
        outputURL: URL
    ) async throws -> URL {
        let included = intervals
            .filter(\.isIncluded)
            .sorted { $0.startSeconds < $1.startSeconds }
        guard !included.isEmpty else {
            throw VideoExportError.noIncludedRallies
        }

        let asset = AVURLAsset(url: sourceURL)
        let totalDuration = try await asset.load(.duration)
        let totalSeconds = CMTimeGetSeconds(totalDuration)
        guard totalSeconds > 0 else {
            throw VideoExportError.noPlayableSegments
        }

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let sourceVideo = videoTracks.first else {
            throw VideoExportError.noPlayableSegments
        }
        let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first

        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw VideoExportError.exportSessionCreationFailed
        }
        compVideo.preferredTransform = try await sourceVideo.load(.preferredTransform)

        let compAudio: AVMutableCompositionTrack?
        if sourceAudio != nil {
            compAudio = composition.addMutableTrack(
                withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid
            )
        } else {
            compAudio = nil
        }

        var cursor = CMTime.zero
        for rally in included {
            let clampedStart = max(0.0, min(totalSeconds, rally.startSeconds))
            let clampedEnd = max(clampedStart, min(totalSeconds, rally.endSeconds))
            let dur = clampedEnd - clampedStart
            guard dur >= 0.1 else { continue }

            let timeRange = CMTimeRange(
                start: CMTime(seconds: clampedStart, preferredTimescale: 600),
                duration: CMTime(seconds: dur, preferredTimescale: 600)
            )
            try compVideo.insertTimeRange(timeRange, of: sourceVideo, at: cursor)
            if let sourceAudio, let compAudio {
                try? compAudio.insertTimeRange(timeRange, of: sourceAudio, at: cursor)
            }
            cursor = CMTimeAdd(cursor, timeRange.duration)
        }

        return try await export(composition: composition, outputURL: outputURL, preferPassthrough: false)
    }

    private func export(
        composition: AVMutableComposition,
        outputURL: URL,
        preferPassthrough: Bool
    ) async throws -> URL {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        let preset = preferPassthrough ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: composition, presetName: preset)
            ?? AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)
        else {
            throw VideoExportError.exportSessionCreationFailed
        }

        session.shouldOptimizeForNetworkUse = true

        do {
            try await session.export(to: outputURL, as: .mov)
            return outputURL
        } catch {
            throw VideoExportError.exportFailed(error.localizedDescription)
        }
    }
}
