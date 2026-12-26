import Foundation

/// Null ablation baseline tracker that returns zero detections while recording timing metadata.
public struct NoneBallTracker: BallTrackingEngine, Sendable {
    public let backendID: BallTrackingBackendID = .none

    public init() {}

    public func track(
        frames: [TrackingFrameInput],
        courtROI: CourtROI?
    ) async throws -> TrackingBatchResult {
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            // Deliberate no-op baseline for honest ablation against classical and ML trackers.
        }
        let elapsedMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15

        return TrackingBatchResult(
            backendID: backendID,
            observations: [],
            framesProcessed: frames.count,
            elapsedMilliseconds: elapsedMs
        )
    }
}
