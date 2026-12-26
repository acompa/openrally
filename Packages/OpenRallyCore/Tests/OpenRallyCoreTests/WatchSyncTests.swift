import Foundation
import Testing
@testable import OpenRallyCore

@Suite("WatchSync")
struct WatchSyncTests {
    @Test("OfflineEventQueue deduplicates by UUID, orders by sequenceNumber, and reconciles with undo")
    func offlineQueueDedupOrderAndReconcile() throws {
        let matchID = UUID()
        let recordingStartPhone: TimeInterval = 1_700_000_000.0
        let clockOffset: Double = 1.5 // phoneTime = watchTime + 1.5

        let e1 = WatchPointEvent(
            id: UUID(),
            matchID: matchID,
            winner: .me,
            watchTimestamp: recordingStartPhone + 8.5, // phone: +10.0s
            monotonicUptime: 100.0,
            sequenceNumber: 1
        )
        let e2 = WatchPointEvent(
            id: UUID(),
            matchID: matchID,
            winner: .opponent,
            watchTimestamp: recordingStartPhone + 23.5, // phone: +25.0s
            monotonicUptime: 115.0,
            sequenceNumber: 2
        )
        let e3Undo = WatchPointEvent(
            id: UUID(),
            matchID: matchID,
            winner: .opponent,
            watchTimestamp: recordingStartPhone + 25.5, // phone: +27.0s
            monotonicUptime: 117.0,
            sequenceNumber: 3,
            isUndo: true
        )
        let e4 = WatchPointEvent(
            id: UUID(),
            matchID: matchID,
            winner: .me,
            watchTimestamp: recordingStartPhone + 38.5, // phone: +40.0s
            monotonicUptime: 130.0,
            sequenceNumber: 4
        )

        var queue = OfflineEventQueue()
        // Enqueue out of order with duplicates (simulating far-baseline reconnect retries).
        #expect(queue.enqueue(e4) == true)
        #expect(queue.enqueue(e2) == true)
        #expect(queue.enqueue(e2) == false) // duplicate ignored
        #expect(queue.enqueue(contentsOf: [e3Undo, e1, e4]) == 2)

        #expect(queue.totalCount == 4)
        #expect(queue.pendingCount == 4)
        #expect(queue.pendingEvents.map(\.sequenceNumber) == [1, 2, 3, 4])

        // Mark first two delivered
        queue.markDelivered(ids: [e1.id, e2.id])
        #expect(queue.pendingCount == 2)
        #expect(queue.pendingEvents.map(\.sequenceNumber) == [3, 4])

        // Codable persistence round-trip
        let data = try JSONEncoder().encode(queue)
        let decoded = try JSONDecoder().decode(OfflineEventQueue.self, from: data)
        #expect(decoded == queue)

        // Reconcile into timeline
        let (engine, timeline) = decoded.reconcileTimeline(
            matchID: matchID,
            config: .standardBestOfThree,
            recordingStartPhoneTimestamp: recordingStartPhone,
            clockOffsetSeconds: clockOffset
        )

        #expect(timeline.count == 4)
        #expect(abs(timeline[0].videoOffsetSeconds - 10.0) < 1e-6)
        #expect(abs(timeline[3].videoOffsetSeconds - 40.0) < 1e-6)

        // e1 (15-0), e2 (15-15), e3Undo (15-0), e4 (30-0)
        #expect(engine.snapshot.mePointDisplay == "30")
        #expect(engine.snapshot.opponentPointDisplay == "0")
    }

    @Test("ClockOffsetEstimator computes NTP offset and filters Bluetooth RTT spikes")
    func clockOffsetEstimatorMath() {
        var estimator = ClockOffsetEstimator(maxSamples: 8, maxAcceptableRTT: 0.30)

        // True offset: phone is 2.25s ahead of watch (phone = watch + 2.25)
        // Low-RTT symmetric sample 1: RTT = 0.04s
        let s1 = estimator.recordSample(
            watchSendTime: 100.00,
            phoneReceiveTime: 102.27,
            phoneSendTime: 102.28,
            watchReceiveTime: 100.05
        )
        #expect(s1 != nil)
        #expect(abs((s1?.offsetSeconds ?? 0) - 2.25) < 1e-6)
        #expect(abs((s1?.roundTripSeconds ?? 0) - 0.04) < 1e-6)

        // Low-RTT symmetric sample 2: RTT = 0.02s
        let s2 = estimator.recordSample(
            watchSendTime: 200.00,
            phoneReceiveTime: 202.26,
            phoneSendTime: 202.27,
            watchReceiveTime: 200.03
        )
        #expect(s2 != nil)

        // Asymmetric high-RTT sample (still below 0.30s cutoff, RTT = 0.25s, biased offset)
        let s3 = estimator.recordSample(
            watchSendTime: 300.00,
            phoneReceiveTime: 302.48,
            phoneSendTime: 302.49,
            watchReceiveTime: 300.26
        )
        #expect(s3 != nil)

        // Excessive RTT sample (0.80s > 0.30s) must be rejected
        let rejected = estimator.recordSample(
            watchSendTime: 400.00,
            phoneReceiveTime: 402.70,
            phoneSendTime: 402.71,
            watchReceiveTime: 400.81
        )
        #expect(rejected == nil)
        #expect(estimator.sampleCount == 3)

        // Lowest-RTT half picks s1 & s2 -> median offset is exactly 2.25s!
        #expect(abs(estimator.estimatedOffsetSeconds - 2.25) < 1e-6)
        #expect(abs(estimator.convertWatchTimestampToPhoneTime(500.0) - 502.25) < 1e-6)
        #expect(
            abs(estimator.convertWatchTimestampToVideoOffset(510.0, recordingStartPhoneTimestamp: 502.25) - 10.0)
                < 1e-6
        )
    }

    @Test("ClockOffsetEstimator phone-initiated NTP matches sign convention and filters RTT spikes")
    func phoneInitiatedClockOffsetMath() {
        var estimator = ClockOffsetEstimator(maxSamples: 8, maxAcceptableRTT: 0.30)

        // True offset: phone = watch + 2.25s (same sign convention as Watch-initiated)
        // Phone sends at t1=102.25 (watch true 100.00), 0.02s flight -> watch recv t2=100.02,
        // 0.01s processing -> watch send t3=100.03, 0.02s flight -> phone recv t4=102.30 (RTT = 0.04s)
        let s1 = estimator.recordPhoneInitiatedSample(
            phoneSendTime: 102.25,
            watchReceiveTime: 100.02,
            watchSendTime: 100.03,
            phoneReceiveTime: 102.30
        )
        #expect(s1 != nil)
        #expect(abs((s1?.offsetSeconds ?? 0) - 2.25) < 1e-6)
        #expect(abs((s1?.roundTripSeconds ?? 0) - 0.04) < 1e-6)

        // Via ClockPongPayload convenience helper (phoneSend=202.25, watchRecv=200.01, watchSend=200.02, phoneRecv=202.28 -> RTT=0.02s)
        let pong = ClockPongPayload(
            pingID: UUID(),
            watchSendTime: 202.25,
            phoneReceiveTime: 200.01,
            phoneSendTime: 200.02
        )
        let s2 = estimator.recordPhoneInitiatedPong(pong, phoneReceiveTime: 202.28)
        #expect(s2 != nil)
        #expect(abs((s2?.offsetSeconds ?? 0) - 2.25) < 1e-6)
        #expect(abs((s2?.roundTripSeconds ?? 0) - 0.02) < 1e-6)

        // Excessive RTT (0.80s > 0.30s) rejected
        let rejected = estimator.recordPhoneInitiatedSample(
            phoneSendTime: 302.25,
            watchReceiveTime: 300.40,
            watchSendTime: 300.41,
            phoneReceiveTime: 303.06
        )
        #expect(rejected == nil)
        #expect(estimator.sampleCount == 2)

        // Negative offset case check: phone is 1.50s BEHIND watch (offset = -1.50)
        var negEstimator = ClockOffsetEstimator(maxSamples: 8, maxAcceptableRTT: 0.30)
        let neg = negEstimator.recordPhoneInitiatedSample(
            phoneSendTime: 98.50,
            watchReceiveTime: 100.02,
            watchSendTime: 100.03,
            phoneReceiveTime: 98.55
        )
        #expect(neg != nil)
        #expect(abs((neg?.offsetSeconds ?? 0) - (-1.50)) < 1e-6)
        #expect(abs(negEstimator.convertWatchTimestampToPhoneTime(200.0) - 198.50) < 1e-6)
    }

    @Test("WatchSyncMessage round-trips all enum cases through JSON")
    func watchSyncMessageRoundTrip() throws {
        let matchID = UUID()
        let engine = TennisMatchEngine(matchID: matchID)
        let messages: [WatchSyncMessage] = [
            .pointEvent(
                WatchPointEvent(
                    matchID: matchID,
                    winner: .me,
                    watchTimestamp: 1000.0,
                    monotonicUptime: 50.0,
                    sequenceNumber: 1
                )
            ),
            .matchStateSync(
                WatchMatchStatePayload(
                    matchID: matchID,
                    config: .standardBestOfThree,
                    snapshot: engine.snapshot,
                    lastProcessedSequenceNumber: 1,
                    phoneTimestamp: 1001.0
                )
            ),
            .clockPing(ClockPingPayload(watchSendTime: 1002.0)),
            .clockPong(
                ClockPongPayload(
                    pingID: UUID(),
                    watchSendTime: 1002.0,
                    phoneReceiveTime: 1003.0,
                    phoneSendTime: 1003.01
                )
            ),
        ]

        for message in messages {
            let encoded = try message.encodeJSONData()
            let decoded = try WatchSyncMessage.decodeJSONData(encoded)
            #expect(decoded == message)
        }
    }
}
