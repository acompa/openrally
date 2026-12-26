import Foundation

/// Individual signals that can contribute to automatic dead-time removal and rally slicing.
public enum SlicingSignal: String, Codable, Sendable, CaseIterable, Hashable {
    case watchMarker = "watch_marker"
    case audioHit = "audio_hit"
    case courtMotion = "court_motion"
    case ballTrack = "ball_track"

    public var displayName: String {
        switch self {
        case .watchMarker:
            return "Watch Markers"
        case .audioHit:
            return "Audio Hits"
        case .courtMotion:
            return "Court Motion"
        case .ballTrack:
            return "Ball Track"
        }
    }
}

/// Named presets for systematic slicing ablation studies.
public enum SlicingPreset: String, Codable, Sendable, CaseIterable, Hashable {
    case watchOnly = "watch-only"
    case audioOnly = "audio-only"
    case motionOnly = "motion-only"
    case fused = "fused"
}

/// Configuration controlling which signals participate in rally slicing and how intervals are merged.
public struct SlicingAblationConfig: Codable, Sendable, Hashable {
    public let presetName: String
    public let enabledSignals: Set<SlicingSignal>
    public let prePaddingSeconds: Double
    public let postPaddingSeconds: Double
    public let minRallyDurationSeconds: Double
    public let maxGapBridgeSeconds: Double
    /// Default backward rally lookback when a Watch point marker has no accompanying audio/motion start.
    public let watchDefaultLookbackSeconds: Double
    public let motionEnergyThreshold: Double
    public let audioMinHitsPerRally: Int
    public let ballMinObservationsPerRally: Int

    public init(
        presetName: String = "custom",
        enabledSignals: Set<SlicingSignal>,
        paddingSeconds: Double = 1.5,
        postPaddingSeconds: Double? = nil,
        minRallyDuration: Double = 2.0,
        maxGapBridgeSeconds: Double = 4.0,
        watchDefaultLookbackSeconds: Double = 8.0,
        motionEnergyThreshold: Double = 0.25,
        audioMinHitsPerRally: Int = 2,
        ballMinObservationsPerRally: Int = 3
    ) {
        self.presetName = presetName
        self.enabledSignals = enabledSignals
        self.prePaddingSeconds = max(0.0, paddingSeconds)
        self.postPaddingSeconds = max(0.0, postPaddingSeconds ?? paddingSeconds)
        self.minRallyDurationSeconds = max(0.1, minRallyDuration)
        self.maxGapBridgeSeconds = max(0.0, maxGapBridgeSeconds)
        self.watchDefaultLookbackSeconds = max(1.0, watchDefaultLookbackSeconds)
        self.motionEnergyThreshold = min(1.0, max(0.0, motionEnergyThreshold))
        self.audioMinHitsPerRally = max(1, audioMinHitsPerRally)
        self.ballMinObservationsPerRally = max(1, ballMinObservationsPerRally)
    }

    public var paddingSeconds: Double {
        prePaddingSeconds
    }

    public var minRallyDuration: Double {
        minRallyDurationSeconds
    }

    public static let watchOnly = SlicingAblationConfig(
        presetName: SlicingPreset.watchOnly.rawValue,
        enabledSignals: [.watchMarker]
    )

    public static let audioOnly = SlicingAblationConfig(
        presetName: SlicingPreset.audioOnly.rawValue,
        enabledSignals: [.audioHit]
    )

    public static let motionOnly = SlicingAblationConfig(
        presetName: SlicingPreset.motionOnly.rawValue,
        enabledSignals: [.courtMotion]
    )

    public static let fused = SlicingAblationConfig(
        presetName: SlicingPreset.fused.rawValue,
        enabledSignals: [.watchMarker, .audioHit, .courtMotion, .ballTrack]
    )

    public static func preset(_ preset: SlicingPreset) -> SlicingAblationConfig {
        switch preset {
        case .watchOnly:
            return .watchOnly
        case .audioOnly:
            return .audioOnly
        case .motionOnly:
            return .motionOnly
        case .fused:
            return .fused
        }
    }
}
