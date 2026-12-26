import Foundation
import Testing
@testable import OpenRallyCore

@Suite("RallyIntervalFuser")
struct RallyIntervalFuserTests {
    @Test("Separates watchOnly, audioOnly, motionOnly, and fused ablation configs strictly")
    func ablationAcrossAllFourConfigs() {
        let matchID = UUID()
        let recordingStart: TimeInterval = 1_000.0
        let videoDuration = 120.0

        // Rally 1 (~10s–18s): has audio + motion + ball + watch point at 18s
        // Rally 2 (~50s–56s): has audio + watch point at 56s (no motion sample)
        // Rally 3 (~90s–96s): has motion only (warm-up rally, no watch tap or audio)
        let watchEvents = [
            WatchPointEvent(
                matchID: matchID,
                winner: .me,
                watchTimestamp: recordingStart + 18.0,
                monotonicUptime: 18.0,
                sequenceNumber: 1
            ),
            WatchPointEvent(
                matchID: matchID,
                winner: .opponent,
                watchTimestamp: recordingStart + 56.0,
                monotonicUptime: 56.0,
                sequenceNumber: 2
            ),
            // Mistap + undo at 60s should not create a phantom rally.
            WatchPointEvent(
                matchID: matchID,
                winner: .me,
                watchTimestamp: recordingStart + 60.0,
                monotonicUptime: 60.0,
                sequenceNumber: 3
            ),
            WatchPointEvent(
                matchID: matchID,
                winner: .me,
                watchTimestamp: recordingStart + 61.0,
                monotonicUptime: 61.0,
                sequenceNumber: 4,
                isUndo: true
            ),
        ]

        let audioHits = [
            AudioHitEvent(timestampSeconds: 10.0, energyRMS: 0.3, snrScore: 12.0, confidence: 0.85),
            AudioHitEvent(timestampSeconds: 12.5, energyRMS: 0.35, snrScore: 14.0, confidence: 0.9),
            AudioHitEvent(timestampSeconds: 15.0, energyRMS: 0.32, snrScore: 13.0, confidence: 0.88),
            AudioHitEvent(timestampSeconds: 50.0, energyRMS: 0.28, snrScore: 11.0, confidence: 0.8),
            AudioHitEvent(timestampSeconds: 53.0, energyRMS: 0.31, snrScore: 12.5, confidence: 0.85),
        ]

        let motionSamples = [
            MotionEnergySample(timestampSeconds: 11.0, normalizedEnergy: 0.65),
            MotionEnergySample(timestampSeconds: 14.0, normalizedEnergy: 0.70),
            MotionEnergySample(timestampSeconds: 17.0, normalizedEnergy: 0.55),
            MotionEnergySample(timestampSeconds: 35.0, normalizedEnergy: 0.08), // dead time
            MotionEnergySample(timestampSeconds: 90.0, normalizedEnergy: 0.60),
            MotionEnergySample(timestampSeconds: 93.0, normalizedEnergy: 0.65),
            MotionEnergySample(timestampSeconds: 96.0, normalizedEnergy: 0.58),
        ]

        let ballObs = [
            BallObservation(frameIndex: 600, timestampSeconds: 10.5, normalizedX: 0.4, normalizedY: 0.5, confidence: 0.9),
            BallObservation(frameIndex: 720, timestampSeconds: 12.0, normalizedX: 0.5, normalizedY: 0.4, confidence: 0.92),
            BallObservation(frameIndex: 840, timestampSeconds: 14.0, normalizedX: 0.6, normalizedY: 0.5, confidence: 0.89),
        ]

        let fuser = RallyIntervalFuser()

        // 1. Watch-only: 2 rallies (undone 3rd event excluded), strictly .watchMarker signal
        let watchResult = fuser.fuse(
            videoDurationSeconds: videoDuration,
            watchEvents: watchEvents,
            recordingStartPhoneTimestamp: recordingStart,
            audioHits: audioHits,
            motionSamples: motionSamples,
            ballObservations: ballObs,
            config: .watchOnly
        )
        #expect(watchResult.intervals.count == 2)
        #expect(watchResult.intervals.allSatisfy { $0.contributingSignals == [.watchMarker] })
        #expect(watchResult.stats.deadTimeRemovedRatio > 0.7)

        // 2. Audio-only: 2 rallies (10-15s padded, 50-53s padded), strictly .audioHit
        let audioResult = fuser.fuse(
            videoDurationSeconds: videoDuration,
            watchEvents: watchEvents,
            recordingStartPhoneTimestamp: recordingStart,
            audioHits: audioHits,
            motionSamples: motionSamples,
            ballObservations: ballObs,
            config: .audioOnly
        )
        #expect(audioResult.intervals.count == 2)
        #expect(audioResult.intervals.allSatisfy { $0.contributingSignals == [.audioHit] })
        #expect(abs(audioResult.intervals[0].startSeconds - 8.5) < 1e-6)
        #expect(abs(audioResult.intervals[0].endSeconds - 16.5) < 1e-6)

        // 3. Motion-only: 2 rallies (11-17s padded, 90-96s padded), strictly .courtMotion
        let motionResult = fuser.fuse(
            videoDurationSeconds: videoDuration,
            watchEvents: watchEvents,
            recordingStartPhoneTimestamp: recordingStart,
            audioHits: audioHits,
            motionSamples: motionSamples,
            ballObservations: ballObs,
            config: .motionOnly
        )
        #expect(motionResult.intervals.count == 2)
        #expect(motionResult.intervals.allSatisfy { $0.contributingSignals == [.courtMotion] })

        // 4. Fused: captures all 3 rallies, with Rally 1 combining all 4 signals!
        let fusedResult = fuser.fuse(
            videoDurationSeconds: videoDuration,
            watchEvents: watchEvents,
            recordingStartPhoneTimestamp: recordingStart,
            audioHits: audioHits,
            motionSamples: motionSamples,
            ballObservations: ballObs,
            config: .fused
        )
        #expect(fusedResult.intervals.count == 3)
        #expect(Set(fusedResult.intervals[0].contributingSignals) == Set(SlicingSignal.allCases))
        #expect(fusedResult.intervals[0].pointEventID == watchEvents[0].id)
        #expect(fusedResult.intervals[1].pointEventID == watchEvents[1].id)
        #expect(fusedResult.intervals[2].contributingSignals == [.courtMotion])
    }

    @Test("Toggling rally inclusion updates active duration and dead-time stats without trim handles")
    func rallyInclusionToggling() throws {
        let fuser = RallyIntervalFuser()
        let hits = [
            AudioHitEvent(timestampSeconds: 10.0, energyRMS: 0.4, snrScore: 10.0, confidence: 0.9),
            AudioHitEvent(timestampSeconds: 12.0, energyRMS: 0.4, snrScore: 10.0, confidence: 0.9),
            AudioHitEvent(timestampSeconds: 14.0, energyRMS: 0.4, snrScore: 10.0, confidence: 0.9),
            AudioHitEvent(timestampSeconds: 40.0, energyRMS: 0.4, snrScore: 10.0, confidence: 0.9),
            AudioHitEvent(timestampSeconds: 42.0, energyRMS: 0.4, snrScore: 10.0, confidence: 0.9),
            AudioHitEvent(timestampSeconds: 44.0, energyRMS: 0.4, snrScore: 10.0, confidence: 0.9),
        ]

        let result = fuser.fuse(
            videoDurationSeconds: 100.0,
            audioHits: hits,
            config: .audioOnly
        )
        try #require(result.intervals.count == 2)
        #expect(result.stats.includedRallyCount == 2)
        #expect(abs(result.stats.activeDurationSeconds - 14.0) < 1e-6) // two 7s padded rallies

        let toggled = RallyIntervalFuser.togglingInclusion(of: result.intervals[0].id, in: result.intervals)
        #expect(toggled[0].isIncluded == false)
        #expect(toggled[1].isIncluded == true)

        let updatedStats = RallyIntervalFuser.computeStats(intervals: toggled, videoDurationSeconds: 100.0)
        #expect(updatedStats.includedRallyCount == 1)
        #expect(abs(updatedStats.activeDurationSeconds - 7.0) < 1e-6)
        #expect(abs(updatedStats.deadTimeRemovedRatio - 0.93) < 1e-6)
    }

    @Test("Clips padded intervals cleanly to [0, videoDurationSeconds]")
    func clipsPaddingToVideoBounds() {
        let fuser = RallyIntervalFuser()
        let hits = [
            AudioHitEvent(timestampSeconds: 0.4, energyRMS: 0.4, snrScore: 10.0, confidence: 0.9),
            AudioHitEvent(timestampSeconds: 2.0, energyRMS: 0.4, snrScore: 10.0, confidence: 0.9),
            AudioHitEvent(timestampSeconds: 18.0, energyRMS: 0.4, snrScore: 10.0, confidence: 0.9),
            AudioHitEvent(timestampSeconds: 19.8, energyRMS: 0.4, snrScore: 10.0, confidence: 0.9),
        ]

        let result = fuser.fuse(
            videoDurationSeconds: 20.0,
            audioHits: hits,
            config: .audioOnly
        )
        #expect(result.intervals.count == 2)
        #expect(result.intervals[0].startSeconds == 0.0)
        #expect(result.intervals[1].endSeconds == 20.0)
    }
}
