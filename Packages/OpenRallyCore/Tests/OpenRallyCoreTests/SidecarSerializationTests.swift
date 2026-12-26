import Foundation
import Testing
@testable import OpenRallyCore

@Suite("SidecarAndTokens")
struct SidecarSerializationTests {
    @Test("MatchSidecar v1 JSON round-trips cleanly with segments, runs, and watch events")
    func sidecarJSONRoundTrip() throws {
        let matchID = UUID()
        let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)
        let watchEvent = WatchPointEvent(
            matchID: matchID,
            winner: .me,
            watchTimestamp: 1_760_000_015.0,
            monotonicUptime: 42.5,
            sequenceNumber: 1
        )
        let rally = RallyInterval(
            startSeconds: 5.0,
            endSeconds: 16.5,
            confidence: 0.92,
            contributingSignals: [.watchMarker, .audioHit],
            pointEventID: watchEvent.id,
            isIncluded: true
        )
        let slicingSummary = AblationRunSummary(
            backendID: nil,
            slicingConfig: .fused,
            elapsedMilliseconds: 12.4,
            framesProcessed: 3_600,
            detectionsCount: 1,
            activeDurationSeconds: 11.5,
            deadTimeRemovedRatio: 1.0 - (11.5 / 120.0)
        )
        let trackingSummary = AblationRunSummary(
            backendID: .classicalMotionColor,
            signalConfig: nil,
            elapsedMilliseconds: 185.0,
            framesProcessed: 3_600,
            detectionsCount: 410,
            activeDurationSeconds: 11.5,
            deadTimeRemovedRatio: 0.904
        )

        let sidecar = MatchSidecar(
            matchID: matchID,
            createdAt: fixedDate,
            sport: "tennis",
            scoringConfig: .standardBestOfThree,
            captureConfig: .default1080p60HEVC,
            segments: [
                VideoSegmentRecord(
                    index: 0,
                    filename: "seg_0000.mov",
                    startOffsetSeconds: 0.0,
                    durationSeconds: 60.0,
                    byteSize: 45_000_000,
                    finalized: true
                ),
                VideoSegmentRecord(
                    index: 1,
                    filename: "seg_0001.mov",
                    startOffsetSeconds: 60.0,
                    durationSeconds: 60.0,
                    byteSize: 44_100_000,
                    finalized: true
                ),
            ],
            courtROI: .defaultFenceCourt,
            watchEvents: [watchEvent],
            slicingRuns: [
                SlicingAblationRun(
                    createdAt: fixedDate,
                    config: .fused,
                    intervals: [rally],
                    summary: slicingSummary
                )
            ],
            trackingRuns: [
                TrackingAblationRun(
                    createdAt: fixedDate,
                    backendID: .classicalMotionColor,
                    observationsFile: "tracks_classical.jsonl",
                    observations: nil,
                    summary: trackingSummary
                )
            ],
            selectedRallyIDs: [rally.id],
            clockOffsetSeconds: 0.142
        )

        #expect(sidecar.schemaVersion == 1)
        #expect(abs(sidecar.totalVideoDurationSeconds - 120.0) < 1e-6)

        let jsonData = try sidecar.encodeJSON(prettyPrinted: true)
        let decoded = try MatchSidecar.decodeJSON(jsonData)
        #expect(decoded == sidecar)
    }

    @Test("BallObservation JSONL serialization round-trips cleanly and tolerates blank lines")
    func ballObservationJSONLRoundTrip() throws {
        let observations = [
            BallObservation(
                frameIndex: 0,
                timestampSeconds: 0.0,
                normalizedX: 0.25,
                normalizedY: 0.42,
                confidence: 0.91,
                isInterpolated: false
            ),
            BallObservation(
                frameIndex: 1,
                timestampSeconds: 1.0 / 60.0,
                normalizedX: 0.27,
                normalizedY: 0.40,
                confidence: 0.88,
                isInterpolated: false
            ),
            BallObservation(
                frameIndex: 2,
                timestampSeconds: 2.0 / 60.0,
                normalizedX: 0.29,
                normalizedY: 0.38,
                confidence: 0.60,
                isInterpolated: true
            ),
        ]

        let jsonl = try BallObservation.encodeJSONL(observations)
        #expect(jsonl.split(separator: "\n").count == 3)

        let decoded = try BallObservation.decodeJSONL("\n\(jsonl)\n\n")
        #expect(decoded == observations)

        let data = try BallObservation.encodeJSONLData(observations)
        let decodedFromData = try BallObservation.decodeJSONLData(data)
        #expect(decodedFromData == observations)

        let emptyDecoded = try BallObservation.decodeJSONL("")
        #expect(emptyDecoded.isEmpty)
    }

    @Test("Design tokens match RallySlice Brand Identity v3.1 hex values and typography")
    func designTokensVerification() {
        #expect(OpenRallyColors.paletteAGold.hex == "#E5A80E")
        #expect(OpenRallyColors.paletteAOrange.hex == "#E56210")
        #expect(OpenRallyColors.paletteARed.hex == "#D93636")
        #expect(OpenRallyColors.tennisBall.hex == "#C8E64E")
        #expect(abs(OpenRallyColors.tennisBall.red - (200.0 / 255.0)) < 1e-6)
        #expect(abs(OpenRallyColors.tennisBall.green - (230.0 / 255.0)) < 1e-6)
        #expect(abs(OpenRallyColors.tennisBall.blue - (78.0 / 255.0)) < 1e-6)
        #expect(OpenRallyColors.darkBackground.hex == "#0B0A08")
        #expect(OpenRallyColors.lightBackground.hex == "#FBF8F4")

        #expect(OpenRallyTypography.displayFontFamily == "Cabinet Grotesk")
        #expect(OpenRallyTypography.bodyFontFamily == "DM Sans")
        #expect(OpenRallyTypography.monoFontFamily == "JetBrains Mono")
        #expect(OpenRallyLogoGeometry.viewBoxSize == 100.0)
    }
}
