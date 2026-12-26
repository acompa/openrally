import AVFoundation
import Foundation
import OpenRallyCore

/// Summary model representing a persisted match bundle on disk.
public struct StoredMatch: Sendable, Identifiable, Hashable {
    public var id: UUID { sidecar.matchID }
    public var sidecar: MatchSidecar
    public let directoryURL: URL
    public let hasMergedRawVideo: Bool
    public let hasSlicedVideo: Bool
    public let availableTrackBackends: [BallTrackingBackendID]

    public var preferredPlaybackURL: URL? {
        let merged = directoryURL.appendingPathComponent("merged_raw.mov")
        if FileManager.default.fileExists(atPath: merged.path) {
            return merged
        }
        if let firstSeg = sidecar.segments.sorted(by: { $0.index < $1.index }).first {
            let segURL = directoryURL
                .appendingPathComponent("segments", isDirectory: true)
                .appendingPathComponent(firstSeg.filename)
            if FileManager.default.fileExists(atPath: segURL.path) {
                return segURL
            }
        }
        let sliced = directoryURL.appendingPathComponent("sliced.mov")
        if FileManager.default.fileExists(atPath: sliced.path) {
            return sliced
        }
        return nil
    }

    public var mergedRawURL: URL {
        directoryURL.appendingPathComponent("merged_raw.mov")
    }

    public var slicedVideoURL: URL {
        directoryURL.appendingPathComponent("sliced.mov")
    }

    public var sidecarURL: URL {
        directoryURL.appendingPathComponent("sidecar.json")
    }

    public var latestSlicingRun: SlicingAblationRun? {
        sidecar.slicingRuns.last
    }

    public var latestTrackingRun: TrackingAblationRun? {
        sidecar.trackingRuns.last
    }
}

/// Represents a match session whose recording ended abnormally with unfinalized `.mov` segments.
public struct CrashRecoveryCandidate: Sendable, Identifiable, Hashable {
    public var id: UUID { matchID }
    public let matchID: UUID
    public let createdAt: Date
    public let finalizedSegmentCount: Int
    public let unfinalizedSegmentFiles: [String]
}

/// File-system persistence for OpenRally match bundles under `Documents/Matches/<matchID>/`.
public actor MatchRepository {
    public let matchesRootURL: URL
    public let modelsRootURL: URL

    public init(baseDocumentsURL: URL? = nil) {
        let docs = baseDocumentsURL
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        self.matchesRootURL = docs.appendingPathComponent("Matches", isDirectory: true)
        self.modelsRootURL = docs.appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: matchesRootURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: modelsRootURL, withIntermediateDirectories: true)
    }

    // MARK: - Path Helpers

    public nonisolated func matchDirectory(for matchID: UUID) -> URL {
        matchesRootURL.appendingPathComponent(matchID.uuidString, isDirectory: true)
    }

    public nonisolated func segmentsDirectory(for matchID: UUID) -> URL {
        matchDirectory(for: matchID).appendingPathComponent("segments", isDirectory: true)
    }

    public nonisolated func sidecarURL(for matchID: UUID) -> URL {
        matchDirectory(for: matchID).appendingPathComponent("sidecar.json")
    }

    public nonisolated func tracksURL(for matchID: UUID, backend: BallTrackingBackendID) -> URL {
        matchDirectory(for: matchID).appendingPathComponent("tracks_\(backend.rawValue).jsonl")
    }

    public nonisolated func mergedRawURL(for matchID: UUID) -> URL {
        matchDirectory(for: matchID).appendingPathComponent("merged_raw.mov")
    }

    public nonisolated func slicedVideoURL(for matchID: UUID) -> URL {
        matchDirectory(for: matchID).appendingPathComponent("sliced.mov")
    }

    public nonisolated func wasbModelSearchPaths() -> [URL] {
        var candidates: [URL] = []
        if let bundleCompiled = Bundle.main.url(forResource: "BallTracker", withExtension: "mlmodelc") {
            candidates.append(bundleCompiled)
        }
        if let bundlePackage = Bundle.main.url(forResource: "BallTracker", withExtension: "mlpackage") {
            candidates.append(bundlePackage)
        }
        candidates.append(modelsRootURL.appendingPathComponent("BallTracker.mlmodelc", isDirectory: true))
        candidates.append(modelsRootURL.appendingPathComponent("BallTracker.mlpackage", isDirectory: true))
        return candidates
    }

    public nonisolated func installedWASBModelURL() -> URL? {
        for url in wasbModelSearchPaths() {
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    // MARK: - CRUD

    public func prepareMatchDirectory(for matchID: UUID) throws -> URL {
        let dir = matchDirectory(for: matchID)
        let segDir = segmentsDirectory(for: matchID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: segDir, withIntermediateDirectories: true)
        return dir
    }

    public func saveSidecar(_ sidecar: MatchSidecar) throws {
        _ = try prepareMatchDirectory(for: sidecar.matchID)
        let data = try sidecar.encodeJSON(prettyPrinted: true)
        try data.write(to: sidecarURL(for: sidecar.matchID), options: [.atomic])
    }

    public func loadSidecar(matchID: UUID) throws -> MatchSidecar {
        let data = try Data(contentsOf: sidecarURL(for: matchID))
        return try MatchSidecar.decodeJSON(data)
    }

    public func saveTracks(
        _ observations: [BallObservation],
        matchID: UUID,
        backend: BallTrackingBackendID
    ) throws -> String {
        _ = try prepareMatchDirectory(for: matchID)
        let data = try BallObservation.encodeJSONLData(observations)
        let url = tracksURL(for: matchID, backend: backend)
        try data.write(to: url, options: [.atomic])
        return url.lastPathComponent
    }

    public func loadTracks(
        matchID: UUID,
        backend: BallTrackingBackendID
    ) throws -> [BallObservation] {
        let url = tracksURL(for: matchID, backend: backend)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return []
        }
        let data = try Data(contentsOf: url)
        return try BallObservation.decodeJSONLData(data)
    }

    public func listMatches() -> [StoredMatch] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: matchesRootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var loaded: [StoredMatch] = []
        for dir in entries {
            let sidecarFile = dir.appendingPathComponent("sidecar.json")
            guard let data = try? Data(contentsOf: sidecarFile),
                  let sidecar = try? MatchSidecar.decodeJSON(data)
            else {
                continue
            }

            let mergedExists = fm.fileExists(atPath: dir.appendingPathComponent("merged_raw.mov").path)
            let slicedExists = fm.fileExists(atPath: dir.appendingPathComponent("sliced.mov").path)
            let backends = BallTrackingBackendID.allCases.filter { backend in
                fm.fileExists(atPath: dir.appendingPathComponent("tracks_\(backend.rawValue).jsonl").path)
            }

            loaded.append(
                StoredMatch(
                    sidecar: sidecar,
                    directoryURL: dir,
                    hasMergedRawVideo: mergedExists,
                    hasSlicedVideo: slicedExists,
                    availableTrackBackends: backends
                )
            )
        }

        return loaded.sorted { $0.sidecar.createdAt > $1.sidecar.createdAt }
    }

    public func deleteMatch(matchID: UUID) throws {
        let dir = matchDirectory(for: matchID)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    // MARK: - Crash Recovery Scan & Repair

    /// Scans `Documents/Matches/` for sessions with unfinalized segment entries or orphaned `.mov` chunks.
    public func scanForCrashRecovery() -> [CrashRecoveryCandidate] {
        let fm = FileManager.default
        let matches = listMatches()
        var candidates: [CrashRecoveryCandidate] = []

        for match in matches {
            let segDir = segmentsDirectory(for: match.sidecar.matchID)
            let diskFiles = (try? fm.contentsOfDirectory(atPath: segDir.path))?
                .filter { $0.hasSuffix(".mov") }
                .sorted() ?? []

            let recordedFinalized = Set(
                match.sidecar.segments.filter(\.finalized).map(\.filename)
            )
            let recordedUnfinalized = match.sidecar.segments.filter { !$0.finalized }.map(\.filename)
            let orphanedOnDisk = diskFiles.filter { !recordedFinalized.contains($0) }

            let unfinalizedSet = Array(Set(recordedUnfinalized + orphanedOnDisk)).sorted()
            if !unfinalizedSet.isEmpty {
                candidates.append(
                    CrashRecoveryCandidate(
                        matchID: match.sidecar.matchID,
                        createdAt: match.sidecar.createdAt,
                        finalizedSegmentCount: recordedFinalized.count,
                        unfinalizedSegmentFiles: unfinalizedSet
                    )
                )
            }
        }

        return candidates
    }

    /// Inspects segment files on disk, retains playable `.mov` chunks, drops corrupt tail chunks,
    /// and updates `sidecar.json` cleanly.
    public func recoverMatch(matchID: UUID) async throws -> MatchSidecar {
        var sidecar = try loadSidecar(matchID: matchID)
        let segDir = segmentsDirectory(for: matchID)
        let fm = FileManager.default

        let diskFiles = (try? fm.contentsOfDirectory(atPath: segDir.path))?
            .filter { $0.hasSuffix(".mov") }
            .sorted() ?? []

        var recoveredSegments: [VideoSegmentRecord] = []
        var runningOffset = 0.0

        for (idx, filename) in diskFiles.enumerated() {
            let fileURL = segDir.appendingPathComponent(filename)
            let attrs = try? fm.attributesOfItem(atPath: fileURL.path)
            let byteSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            guard byteSize > 0 else {
                try? fm.removeItem(at: fileURL)
                continue
            }

            let asset = AVURLAsset(url: fileURL)
            let isPlayable = (try? await asset.load(.isPlayable)) ?? false
            let cmDuration = (try? await asset.load(.duration)) ?? .zero
            let durationSeconds = cmDuration.isNumeric ? max(0.0, CMTimeGetSeconds(cmDuration)) : 0.0

            if isPlayable && durationSeconds > 0.1 {
                recoveredSegments.append(
                    VideoSegmentRecord(
                        index: idx,
                        filename: filename,
                        startOffsetSeconds: runningOffset,
                        durationSeconds: durationSeconds,
                        byteSize: byteSize,
                        finalized: true
                    )
                )
                runningOffset += durationSeconds
            } else {
                // Corrupt unfinalized tail chunk (<60s): remove cleanly while keeping prior finalized chunks.
                try? fm.removeItem(at: fileURL)
            }
        }

        sidecar.segments = recoveredSegments
        try saveSidecar(sidecar)
        return sidecar
    }

    /// Exports a standalone `openrally_sidecar_<shortID>.json` bundle file (with inline tracks if present)
    /// ready for `ShareLink` and `ml/ablation_eval.py`.
    public func prepareExportableSidecarFile(matchID: UUID) throws -> URL {
        var sidecar = try loadSidecar(matchID: matchID)
        // Hydrate inline observations from JSONL files so sharing a single sidecar JSON works out-of-the-box with ml/ablation_eval.py.
        sidecar.trackingRuns = sidecar.trackingRuns.map { run in
            if run.observations != nil {
                return run
            }
            let loaded = (try? loadTracks(matchID: matchID, backend: run.backendID)) ?? []
            return TrackingAblationRun(
                id: run.id,
                createdAt: run.createdAt,
                backendID: run.backendID,
                observationsFile: run.observationsFile,
                observations: loaded,
                summary: run.summary
            )
        }

        let shortID = String(matchID.uuidString.prefix(8)).lowercased()
        let exportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("openrally_match_\(shortID)_sidecar.json")
        let data = try sidecar.encodeJSON(prettyPrinted: true)
        try data.write(to: exportURL, options: [.atomic])
        return exportURL
    }
}
