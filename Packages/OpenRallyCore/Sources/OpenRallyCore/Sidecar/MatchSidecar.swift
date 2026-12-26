import Foundation

/// Recording capture parameters stored inside the Match Sidecar for reproducibility.
public struct CaptureConfigRecord: Codable, Sendable, Hashable {
    public let width: Int
    public let height: Int
    public let fps: Double
    public let codec: String
    public let segmentDurationSeconds: Double

    public init(
        width: Int = 1920,
        height: Int = 1080,
        fps: Double = 60.0,
        codec: String = "hevc",
        segmentDurationSeconds: Double = 60.0
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.codec = codec
        self.segmentDurationSeconds = segmentDurationSeconds
    }

    public static let default1080p60HEVC = CaptureConfigRecord()
}

/// Metadata for a single crash-safe staged video segment (`.mov`).
public struct VideoSegmentRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let filename: String
    public let startOffsetSeconds: Double
    public let durationSeconds: Double
    public let byteSize: Int64
    public let finalized: Bool

    public init(
        index: Int,
        filename: String,
        startOffsetSeconds: Double,
        durationSeconds: Double,
        byteSize: Int64,
        finalized: Bool
    ) {
        self.index = index
        self.filename = filename
        self.startOffsetSeconds = startOffsetSeconds
        self.durationSeconds = durationSeconds
        self.byteSize = byteSize
        self.finalized = finalized
    }
}

/// Single-frame ball detection or interpolated track observation (serialized as JSONL for high-FPS tracks).
public struct BallObservation: Codable, Sendable, Hashable {
    public let frameIndex: Int
    public let timestampSeconds: Double
    public let normalizedX: Double
    public let normalizedY: Double
    public let confidence: Double
    public let isInterpolated: Bool

    public init(
        frameIndex: Int,
        timestampSeconds: Double,
        normalizedX: Double,
        normalizedY: Double,
        confidence: Double,
        isInterpolated: Bool = false
    ) {
        self.frameIndex = frameIndex
        self.timestampSeconds = timestampSeconds
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.confidence = confidence
        self.isInterpolated = isInterpolated
    }

    /// Serializes an array of `BallObservation` records into newline-delimited JSON (JSONL).
    public static func encodeJSONL(_ observations: [BallObservation]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var lines: [String] = []
        lines.reserveCapacity(observations.count)
        for observation in observations {
            let data = try encoder.encode(observation)
            guard let line = String(data: data, encoding: .utf8) else {
                throw SidecarSerializationError.invalidUTF8Encoding
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// Serializes an array of `BallObservation` records into UTF-8 JSONL `Data`.
    public static func encodeJSONLData(_ observations: [BallObservation]) throws -> Data {
        let text = try encodeJSONL(observations)
        guard let data = text.data(using: .utf8) else {
            throw SidecarSerializationError.invalidUTF8Encoding
        }
        return data
    }

    /// Parses newline-delimited JSON (JSONL) into `[BallObservation]`, ignoring empty lines.
    public static func decodeJSONL(_ jsonl: String) throws -> [BallObservation] {
        let decoder = JSONDecoder()
        var results: [BallObservation] = []
        for rawLine in jsonl.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard let lineData = trimmed.data(using: .utf8) else {
                throw SidecarSerializationError.invalidUTF8Encoding
            }
            results.append(try decoder.decode(BallObservation.self, from: lineData))
        }
        return results
    }

    /// Parses UTF-8 JSONL `Data` into `[BallObservation]`.
    public static func decodeJSONLData(_ data: Data) throws -> [BallObservation] {
        guard let text = String(data: data, encoding: .utf8) else {
            throw SidecarSerializationError.invalidUTF8Encoding
        }
        return try decodeJSONL(text)
    }
}

/// A detected or Watch-anchored active rally interval on the match timeline.
public struct RallyInterval: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let startSeconds: Double
    public let endSeconds: Double
    public let confidence: Double
    public let contributingSignals: [SlicingSignal]
    public let pointEventID: UUID?
    public var isIncluded: Bool

    public init(
        id: UUID = UUID(),
        startSeconds: Double,
        endSeconds: Double,
        confidence: Double,
        contributingSignals: [SlicingSignal],
        pointEventID: UUID? = nil,
        isIncluded: Bool = true
    ) {
        self.id = id
        self.startSeconds = startSeconds
        self.endSeconds = max(startSeconds, endSeconds)
        self.confidence = confidence
        self.contributingSignals = contributingSignals
        self.pointEventID = pointEventID
        self.isIncluded = isIncluded
    }

    public var durationSeconds: Double {
        max(0.0, endSeconds - startSeconds)
    }
}

/// Standardized summary metrics recorded for both tracking and slicing ablation runs.
public struct AblationRunSummary: Codable, Sendable, Hashable {
    public let backendID: BallTrackingBackendID?
    /// Preset or signal config identifier (e.g. `"watch-only"`, `"audio-only"`, `"motion-only"`, `"fused"`).
    public let signalConfig: String?
    public let elapsedMilliseconds: Double
    public let framesProcessed: Int
    public let detectionsCount: Int
    public let activeDurationSeconds: Double
    public let deadTimeRemovedRatio: Double

    public init(
        backendID: BallTrackingBackendID? = nil,
        signalConfig: String? = nil,
        elapsedMilliseconds: Double,
        framesProcessed: Int,
        detectionsCount: Int,
        activeDurationSeconds: Double,
        deadTimeRemovedRatio: Double
    ) {
        self.backendID = backendID
        self.signalConfig = signalConfig
        self.elapsedMilliseconds = elapsedMilliseconds
        self.framesProcessed = framesProcessed
        self.detectionsCount = detectionsCount
        self.activeDurationSeconds = activeDurationSeconds
        self.deadTimeRemovedRatio = deadTimeRemovedRatio
    }

    public init(
        backendID: BallTrackingBackendID? = nil,
        slicingConfig: SlicingAblationConfig,
        elapsedMilliseconds: Double,
        framesProcessed: Int,
        detectionsCount: Int,
        activeDurationSeconds: Double,
        deadTimeRemovedRatio: Double
    ) {
        self.init(
            backendID: backendID,
            signalConfig: slicingConfig.presetName,
            elapsedMilliseconds: elapsedMilliseconds,
            framesProcessed: framesProcessed,
            detectionsCount: detectionsCount,
            activeDurationSeconds: activeDurationSeconds,
            deadTimeRemovedRatio: deadTimeRemovedRatio
        )
    }
}

/// Recorded result of a single slicing ablation configuration run.
public struct SlicingAblationRun: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let createdAt: Date
    public let config: SlicingAblationConfig
    public let intervals: [RallyInterval]
    public let summary: AblationRunSummary

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        config: SlicingAblationConfig,
        intervals: [RallyInterval],
        summary: AblationRunSummary
    ) {
        self.id = id
        self.createdAt = createdAt
        self.config = config
        self.intervals = intervals
        self.summary = summary
    }
}

/// Recorded result of a single ball-tracking backend ablation run.
public struct TrackingAblationRun: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let createdAt: Date
    public let backendID: BallTrackingBackendID
    /// Relative JSONL filename inside the sidecar directory (e.g., `"tracks_wasb-coreml.jsonl"`).
    public let observationsFile: String?
    /// Optional inline observations for compact fixtures or unit tests.
    public let observations: [BallObservation]?
    public let summary: AblationRunSummary

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        backendID: BallTrackingBackendID,
        observationsFile: String? = nil,
        observations: [BallObservation]? = nil,
        summary: AblationRunSummary
    ) {
        self.id = id
        self.createdAt = createdAt
        self.backendID = backendID
        self.observationsFile = observationsFile
        self.observations = observations
        self.summary = summary
    }
}

public enum SidecarSerializationError: Error, Sendable {
    case invalidUTF8Encoding
}

/// Versioned (v1) OpenRally Match Sidecar schema powering on-device review and offline Python eval/ablation.
public struct MatchSidecar: Codable, Sendable, Hashable {
    public static let currentSchemaVersion: Int = 1

    public let schemaVersion: Int
    public let matchID: UUID
    public let createdAt: Date
    public let sport: String
    public var scoringConfig: TennisScoringConfig
    public var captureConfig: CaptureConfigRecord
    public var segments: [VideoSegmentRecord]
    public var courtROI: CourtROI?
    public var watchEvents: [WatchPointEvent]
    public var slicingRuns: [SlicingAblationRun]
    public var trackingRuns: [TrackingAblationRun]
    public var selectedRallyIDs: [UUID]
    public var clockOffsetSeconds: Double

    public init(
        schemaVersion: Int = MatchSidecar.currentSchemaVersion,
        matchID: UUID = UUID(),
        createdAt: Date = Date(),
        sport: String = "tennis",
        scoringConfig: TennisScoringConfig = .standardBestOfThree,
        captureConfig: CaptureConfigRecord = .default1080p60HEVC,
        segments: [VideoSegmentRecord] = [],
        courtROI: CourtROI? = nil,
        watchEvents: [WatchPointEvent] = [],
        slicingRuns: [SlicingAblationRun] = [],
        trackingRuns: [TrackingAblationRun] = [],
        selectedRallyIDs: [UUID] = [],
        clockOffsetSeconds: Double = 0.0
    ) {
        self.schemaVersion = schemaVersion
        self.matchID = matchID
        self.createdAt = createdAt
        self.sport = sport
        self.scoringConfig = scoringConfig
        self.captureConfig = captureConfig
        self.segments = segments
        self.courtROI = courtROI
        self.watchEvents = watchEvents
        self.slicingRuns = slicingRuns
        self.trackingRuns = trackingRuns
        self.selectedRallyIDs = selectedRallyIDs
        self.clockOffsetSeconds = clockOffsetSeconds
    }

    public var totalVideoDurationSeconds: Double {
        segments.reduce(0.0) { $0 + max(0.0, $1.durationSeconds) }
    }

    public func encodeJSON(prettyPrinted: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if prettyPrinted {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        } else {
            encoder.outputFormatting = [.sortedKeys]
        }
        return try encoder.encode(self)
    }

    public static func decodeJSON(_ data: Data) throws -> MatchSidecar {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(MatchSidecar.self, from: data)
    }
}
