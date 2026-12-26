import Foundation
import Observation
import OpenRallyCore
import SwiftUI
import UIKit

/// Root application state coordinating recording, Watch sync, match storage, post-match processing,
/// crash recovery, Photos export, and user preferences.
@MainActor
@Observable
public final class AppState {
    // MARK: - Persistent User Preferences

    public var themePreference: AppThemePreference {
        didSet { saveCodable(themePreference, key: DefaultsKey.theme) }
    }

    public var scoringConfig: TennisScoringConfig {
        didSet { saveCodable(scoringConfig, key: DefaultsKey.scoringConfig) }
    }

    public var captureSettings: CaptureSettings {
        didSet { saveCodable(captureSettings, key: DefaultsKey.captureSettings) }
    }

    public var defaultSlicingPreset: SlicingPreset {
        didSet { saveCodable(defaultSlicingPreset, key: DefaultsKey.slicingPreset) }
    }

    public var defaultTrackerBackend: BallTrackingBackendID {
        didSet { saveCodable(defaultTrackerBackend, key: DefaultsKey.trackerBackend) }
    }

    // MARK: - Core Services

    public let repository: MatchRepository
    public let watchManager: PhoneWatchSessionManager
    public let recorder: SegmentedVideoRecorder
    public let pipeline: MatchProcessingPipeline
    public let videoExporter: VideoSlicingExporter
    public let photosExporter: PhotosAlbumExporter

    // MARK: - Active Session & UI State

    public var selectedTab: MainTab = .record
    public var matches: [StoredMatch] = []
    public var recoveryCandidates: [CrashRecoveryCandidate] = []
    public var activeRecordingSidecar: MatchSidecar?
    public var activeRecordingStartTimestamp: TimeInterval?

    public var isGeneratingDemo: Bool = false
    public var isProcessingMatch: Bool = false
    public var processingProgress: ProcessingProgress?
    public var statusBannerMessage: String?
    public var lastErrorMessage: String?
    public var batteryLevel: Float = 1.0

    public init(repository: MatchRepository = MatchRepository()) {
        let loadedTheme: AppThemePreference = Self.loadCodable(key: DefaultsKey.theme) ?? .dark
        let loadedScoring: TennisScoringConfig = Self.loadCodable(key: DefaultsKey.scoringConfig) ?? .standardBestOfThree
        let loadedCapture: CaptureSettings = Self.loadCodable(key: DefaultsKey.captureSettings) ?? CaptureSettings()
        let loadedPreset: SlicingPreset = Self.loadCodable(key: DefaultsKey.slicingPreset) ?? .fused
        let loadedBackend: BallTrackingBackendID = Self.loadCodable(key: DefaultsKey.trackerBackend) ?? .classicalMotionColor

        self.themePreference = loadedTheme
        self.scoringConfig = loadedScoring
        self.captureSettings = loadedCapture
        self.defaultSlicingPreset = loadedPreset
        self.defaultTrackerBackend = loadedBackend

        self.repository = repository
        self.watchManager = PhoneWatchSessionManager(config: loadedScoring)
        self.recorder = SegmentedVideoRecorder()
        self.pipeline = MatchProcessingPipeline(repository: repository)
        self.videoExporter = VideoSlicingExporter()
        self.photosExporter = PhotosAlbumExporter()

        UIDevice.current.isBatteryMonitoringEnabled = true
        refreshBatteryLevel()

        watchManager.onEventReconciled = { [weak self] event, _ in
            guard let self else { return }
            self.appendWatchEventToActiveSidecar(event)
        }
        watchManager.onClockOffsetUpdated = { [weak self] offsetSeconds in
            guard let self, var sidecar = self.activeRecordingSidecar else { return }
            sidecar.clockOffsetSeconds = offsetSeconds
            self.activeRecordingSidecar = sidecar
            let snapshot = sidecar
            Task {
                try? await self.repository.saveSidecar(snapshot)
            }
        }
    }

    // MARK: - Startup & Library Refresh

    public func performStartupCheck() async {
        refreshBatteryLevel()
        await refreshMatches()
        recoveryCandidates = await repository.scanForCrashRecovery()
    }

    public func refreshMatches() async {
        matches = await repository.listMatches()
    }

    public func refreshBatteryLevel() {
        let level = UIDevice.current.batteryLevel
        batteryLevel = level >= 0 ? level : 1.0
    }

    // MARK: - Recording Lifecycle

    public func startMatchRecording() async {
        lastErrorMessage = nil
        let matchID = UUID()
        let segDir = repository.segmentsDirectory(for: matchID)

        watchManager.startNewMatch(matchID: matchID, config: scoringConfig)

        let initialSidecar = MatchSidecar(
            matchID: matchID,
            createdAt: Date(),
            sport: scoringConfig.sportIdentifier,
            scoringConfig: scoringConfig,
            captureConfig: captureSettings.configRecord,
            segments: [],
            courtROI: .defaultFenceCourt,
            watchEvents: [],
            slicingRuns: [],
            trackingRuns: [],
            selectedRallyIDs: [],
            clockOffsetSeconds: watchManager.estimatedClockOffsetSeconds
        )
        activeRecordingSidecar = initialSidecar

        do {
            try await repository.saveSidecar(initialSidecar)
            let startTS = try await recorder.startRecording(
                matchID: matchID,
                segmentsDirectory: segDir,
                settings: captureSettings
            ) { [weak self] finalizedSegment in
                guard let self else { return }
                self.recordFinalizedSegment(finalizedSegment)
            }
            activeRecordingStartTimestamp = startTS
            // Re-save sidecar with exact recording start time aligned to createdAt.
            if var sidecar = activeRecordingSidecar {
                let aligned = MatchSidecar(
                    matchID: sidecar.matchID,
                    createdAt: Date(timeIntervalSince1970: startTS),
                    sport: sidecar.sport,
                    scoringConfig: sidecar.scoringConfig,
                    captureConfig: sidecar.captureConfig,
                    segments: sidecar.segments,
                    courtROI: sidecar.courtROI,
                    watchEvents: sidecar.watchEvents,
                    slicingRuns: sidecar.slicingRuns,
                    trackingRuns: sidecar.trackingRuns,
                    selectedRallyIDs: sidecar.selectedRallyIDs,
                    clockOffsetSeconds: watchManager.estimatedClockOffsetSeconds
                )
                sidecar = aligned
                activeRecordingSidecar = aligned
                try? await repository.saveSidecar(sidecar)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
            activeRecordingSidecar = nil
        }
    }

    public func stopMatchRecording() async {
        guard var sidecar = activeRecordingSidecar else { return }
        let segments = await recorder.stopRecording()

        // Merge any final segments that completed right on stop.
        let existingFilenames = Set(sidecar.segments.map(\.filename))
        for seg in segments where !existingFilenames.contains(seg.filename) {
            sidecar.segments.append(seg)
        }
        sidecar.segments.sort { $0.index < $1.index }
        sidecar.watchEvents = watchManager.currentMatchEvents
        sidecar.clockOffsetSeconds = watchManager.estimatedClockOffsetSeconds

        let matchID = sidecar.matchID
        let startTS = activeRecordingStartTimestamp ?? sidecar.createdAt.timeIntervalSince1970
        activeRecordingSidecar = nil
        activeRecordingStartTimestamp = nil

        do {
            try await repository.saveSidecar(sidecar)

            let segDir = repository.segmentsDirectory(for: matchID)
            let segmentURLs = sidecar.segments.map { segDir.appendingPathComponent($0.filename) }
            let mergedURL = repository.mergedRawURL(for: matchID)

            if !segmentURLs.isEmpty {
                _ = try await videoExporter.mergeSegments(segmentURLs: segmentURLs, outputURL: mergedURL)

                if captureSettings.autoSaveRawToPhotos {
                    _ = try? await photosExporter.saveVideo(at: mergedURL)
                }

                // Automatically run post-match slicing & default ball tracker.
                await runPostMatchProcessing(
                    matchID: matchID,
                    sidecar: sidecar,
                    videoURL: mergedURL,
                    slicingPreset: defaultSlicingPreset,
                    trackerBackend: defaultTrackerBackend,
                    recordingStartTimestamp: startTS
                )
            }

            await refreshMatches()
            selectedTab = .matches
        } catch {
            lastErrorMessage = error.localizedDescription
            await refreshMatches()
        }
    }

    // MARK: - One-Tap Demo Match Generator (Simulator & Device End-to-End)

    public func generateDemoMatch() async {
        guard !isGeneratingDemo else { return }
        isGeneratingDemo = true
        lastErrorMessage = nil
        statusBannerMessage = "Generating synthetic tennis match clip..."
        defer { isGeneratingDemo = false }

        let matchID = UUID()
        let startDate = Date()
        let startTS = startDate.timeIntervalSince1970

        do {
            _ = try await repository.prepareMatchDirectory(for: matchID)
            let segURL = repository.segmentsDirectory(for: matchID).appendingPathComponent("seg_0000.mov")
            let generated = try await SyntheticTennisClipGenerator().generateClip(
                outputURL: segURL,
                matchID: matchID,
                recordingStartPhoneTimestamp: startTS
            )

            let mergedURL = repository.mergedRawURL(for: matchID)
            _ = try await videoExporter.mergeSegments(segmentURLs: [segURL], outputURL: mergedURL)

            let segmentRecord = VideoSegmentRecord(
                index: 0,
                filename: segURL.lastPathComponent,
                startOffsetSeconds: 0.0,
                durationSeconds: generated.durationSeconds,
                byteSize: generated.byteSize,
                finalized: true
            )

            let sidecar = MatchSidecar(
                matchID: matchID,
                createdAt: startDate,
                sport: scoringConfig.sportIdentifier,
                scoringConfig: scoringConfig,
                captureConfig: generated.captureConfig,
                segments: [segmentRecord],
                courtROI: generated.courtROI,
                watchEvents: generated.watchEvents,
                slicingRuns: [],
                trackingRuns: [],
                selectedRallyIDs: [],
                clockOffsetSeconds: 0.0
            )
            try await repository.saveSidecar(sidecar)

            await runPostMatchProcessing(
                matchID: matchID,
                sidecar: sidecar,
                videoURL: mergedURL,
                slicingPreset: defaultSlicingPreset,
                trackerBackend: defaultTrackerBackend == .wasbCoreML ? .classicalMotionColor : defaultTrackerBackend,
                recordingStartTimestamp: startTS
            )

            await refreshMatches()
            statusBannerMessage = "Demo match ready — 3 rallies sliced & tracked."
            selectedTab = .matches
        } catch {
            lastErrorMessage = error.localizedDescription
            statusBannerMessage = nil
        }
    }

    // MARK: - Post-Match Processing & Ablation

    public func runPostMatchProcessing(
        matchID: UUID,
        sidecar: MatchSidecar,
        videoURL: URL,
        slicingPreset: SlicingPreset,
        trackerBackend: BallTrackingBackendID,
        recordingStartTimestamp: TimeInterval? = nil
    ) async {
        isProcessingMatch = true
        lastErrorMessage = nil
        defer { isProcessingMatch = false }

        do {
            let output = try await pipeline.processMatch(
                sidecar: sidecar,
                videoURL: videoURL,
                slicingPreset: slicingPreset,
                trackerBackend: trackerBackend,
                recordingStartPhoneTimestamp: recordingStartTimestamp
            ) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.processingProgress = progress
                }
            }
            if let warning = output.trackerWarning {
                statusBannerMessage = warning
            } else if output.pausedEarlyForThermal {
                statusBannerMessage = "Processing paused due to high device temperature. Partial results saved."
            } else {
                statusBannerMessage = "Processed \(output.slicingRun.intervals.count) rallies (\(output.observations.count) ball detections)."
            }
            await refreshMatches()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func runAblationSweep(
        for match: StoredMatch,
        presets: [SlicingPreset],
        backends: [BallTrackingBackendID]
    ) async -> (MatchSidecar?, [String]) {
        guard let videoURL = match.preferredPlaybackURL else {
            lastErrorMessage = "No video file available for ablation."
            return (nil, [])
        }

        isProcessingMatch = true
        lastErrorMessage = nil
        defer { isProcessingMatch = false }

        do {
            let result = try await pipeline.runAblationSweep(
                sidecar: match.sidecar,
                videoURL: videoURL,
                presets: presets,
                backends: backends
            ) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.processingProgress = progress
                }
            }
            await refreshMatches()
            return (result.sidecar, result.warnings)
        } catch {
            lastErrorMessage = error.localizedDescription
            return (nil, [error.localizedDescription])
        }
    }

    // MARK: - Crash Recovery, Delete & Photos Export

    public func recoverMatch(_ candidate: CrashRecoveryCandidate) async {
        do {
            let recovered = try await repository.recoverMatch(matchID: candidate.matchID)
            let segDir = repository.segmentsDirectory(for: candidate.matchID)
            let urls = recovered.segments.map { segDir.appendingPathComponent($0.filename) }
            if !urls.isEmpty {
                let mergedURL = repository.mergedRawURL(for: candidate.matchID)
                _ = try? await videoExporter.mergeSegments(segmentURLs: urls, outputURL: mergedURL)
            }
            recoveryCandidates = await repository.scanForCrashRecovery()
            await refreshMatches()
            statusBannerMessage = "Recovered \(recovered.segments.count) finalized segment(s)."
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func deleteMatch(matchID: UUID) async {
        do {
            try await repository.deleteMatch(matchID: matchID)
            await refreshMatches()
            recoveryCandidates = await repository.scanForCrashRecovery()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func exportSlicedVideoToPhotos(for match: StoredMatch, intervals: [RallyInterval]) async throws -> URL {
        guard let sourceURL = match.preferredPlaybackURL else {
            throw VideoExportError.noPlayableSegments
        }
        let slicedURL = repository.slicedVideoURL(for: match.sidecar.matchID)
        _ = try await videoExporter.exportSlicedVideo(
            sourceURL: sourceURL,
            intervals: intervals,
            outputURL: slicedURL
        )
        _ = try await photosExporter.saveVideo(at: slicedURL)
        await refreshMatches()
        return slicedURL
    }

    public func exportRawVideoToPhotos(for match: StoredMatch) async throws {
        guard let sourceURL = match.preferredPlaybackURL else {
            throw VideoExportError.noPlayableSegments
        }
        _ = try await photosExporter.saveVideo(at: sourceURL)
    }

    // MARK: - Internal Sidecar Helpers

    private func recordFinalizedSegment(_ segment: VideoSegmentRecord) {
        guard var sidecar = activeRecordingSidecar else { return }
        sidecar.segments.append(segment)
        activeRecordingSidecar = sidecar
        let snapshot = sidecar
        Task {
            try? await repository.saveSidecar(snapshot)
        }
    }

    private func appendWatchEventToActiveSidecar(_ event: WatchPointEvent) {
        guard var sidecar = activeRecordingSidecar else { return }
        sidecar.watchEvents = watchManager.currentMatchEvents
        sidecar.clockOffsetSeconds = watchManager.estimatedClockOffsetSeconds
        activeRecordingSidecar = sidecar
        let snapshot = sidecar
        Task {
            try? await repository.saveSidecar(snapshot)
        }
    }

    // MARK: - UserDefaults Persistence

    private enum DefaultsKey {
        static let theme = "openrally.ios.theme"
        static let scoringConfig = "openrally.ios.scoringConfig"
        static let captureSettings = "openrally.ios.captureSettings"
        static let slicingPreset = "openrally.ios.slicingPreset"
        static let trackerBackend = "openrally.ios.trackerBackend"
    }

    private func saveCodable<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private static func loadCodable<T: Decodable>(key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

public enum MainTab: String, CaseIterable, Hashable, Sendable {
    case record
    case matches
    case settings
}
