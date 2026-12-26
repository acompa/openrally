import Foundation
import Observation
import OpenRallyCore
@preconcurrency import WatchConnectivity

/// High-level Apple Watch link status displayed on the iPhone capture HUD and settings.
public enum WatchConnectionStatus: Sendable, Equatable {
    case unsupported
    case notPaired
    case watchAppNotInstalled
    case standby
    case reachable

    public var label: String {
        switch self {
        case .unsupported: return "No Watch"
        case .notPaired: return "Watch Unpaired"
        case .watchAppNotInstalled: return "Watch App Missing"
        case .standby: return "Watch Synced (BG)"
        case .reachable: return "Watch Live"
        }
    }

    public var isConnected: Bool {
        self == .reachable || self == .standby
    }
}

/// Companion iOS `WCSession` bridge handling live `sendMessage`, background `transferUserInfo`,
/// two-way NTP `clockPing`/`clockPong` alignment, and offline event reconciliation into `TennisMatchEngine`.
@MainActor
@Observable
public final class PhoneWatchSessionManager {
    public private(set) var connectionStatus: WatchConnectionStatus = .unsupported
    public private(set) var matchEngine: TennisMatchEngine
    public private(set) var scoreSnapshot: ScoreSnapshot
    public private(set) var offlineQueue: OfflineEventQueue = OfflineEventQueue()
    public private(set) var clockEstimator: ClockOffsetEstimator = ClockOffsetEstimator()
    public private(set) var lastSyncDate: Date?
    public private(set) var receivedEventsCount: Int = 0

    /// Hook invoked whenever a new `WatchPointEvent` is reconciled (so active `MatchSidecar` persists immediately).
    public var onEventReconciled: (@MainActor (WatchPointEvent, ScoreSnapshot) -> Void)?

    /// Hook invoked whenever the phone-initiated NTP offset estimate updates.
    public var onClockOffsetUpdated: (@MainActor (Double) -> Void)?

    private var nextLocalSequenceNumber: Int = 1
    /// Strictly tracks the highest sequence number received from Watch-originated events so
    /// `WatchMatchStatePayload.lastProcessedSequenceNumber` never falsely acks undelivered offline Watch events.
    private var lastProcessedWatchSequenceNumber: Int = 0
    private var delegateProxy: WatchSessionDelegateProxy?

    public init(config: TennisScoringConfig = .standardBestOfThree) {
        let engine = TennisMatchEngine(matchID: UUID(), config: config)
        self.matchEngine = engine
        self.scoreSnapshot = engine.snapshot
        activateSessionIfSupported()
    }

    public func activateSessionIfSupported() {
        guard WCSession.isSupported() else {
            connectionStatus = .unsupported
            return
        }

        let proxy = WatchSessionDelegateProxy(
            onStateChange: { [weak self] isPaired, isWatchAppInstalled, isReachable in
                Task { @MainActor [weak self] in
                    self?.updateConnectionStatus(
                        isPaired: isPaired,
                        isWatchAppInstalled: isWatchAppInstalled,
                        isReachable: isReachable
                    )
                }
            },
            onIncomingMessageData: { [weak self] data, receiveTime in
                Task { @MainActor [weak self] in
                    self?.handleIncomingPayloadData(data, receiveTime: receiveTime)
                }
            }
        )
        delegateProxy = proxy
        let session = WCSession.default
        session.delegate = proxy
        session.activate()
    }

    /// Starts a fresh match session on iPhone, pushes initial `matchStateSync`, and triggers clock alignment.
    public func startNewMatch(matchID: UUID, config: TennisScoringConfig) {
        matchEngine = TennisMatchEngine(matchID: matchID, config: config)
        scoreSnapshot = matchEngine.snapshot
        offlineQueue = OfflineEventQueue()
        nextLocalSequenceNumber = 1
        lastProcessedWatchSequenceNumber = 0
        receivedEventsCount = 0
        pushCurrentStateToWatch()
        sendClockPingToWatch()
    }

    /// Initiates a phone -> Watch NTP `.clockPing` exchange to measure `clockOffsetSeconds`
    /// (`phoneTime ≈ watchTime + offsetSeconds`) for video timeline reconciliation.
    public func sendClockPingToWatch() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }

        let ping = ClockPingPayload(
            pingID: UUID(),
            watchSendTime: Date().timeIntervalSince1970
        )
        guard let data = try? WatchSyncMessage.clockPing(ping).encodeJSONData() else {
            return
        }

        session.sendMessage(
            ["payload": data],
            replyHandler: { [weak self] reply in
                let receiveTime = Date().timeIntervalSince1970
                guard let pongData = reply["payload"] as? Data else { return }
                Task { @MainActor [weak self] in
                    self?.handleIncomingPayloadData(pongData, receiveTime: receiveTime)
                }
            },
            errorHandler: nil
        )
    }

    /// Scores a point directly from the iPhone HUD and delivers `.pointEvent` to Apple Watch
    /// so the Watch's local `TennisMatchEngine` & Undo history stay in lockstep.
    public func scoreLocalPoint(for side: PlayerSide) {
        let now = Date().timeIntervalSince1970
        let event = WatchPointEvent(
            id: UUID(),
            matchID: matchEngine.matchID,
            winner: side,
            watchTimestamp: now - clockEstimator.estimatedOffsetSeconds,
            monotonicUptime: ProcessInfo.processInfo.systemUptime,
            sequenceNumber: nextLocalSequenceNumber,
            isUndo: false
        )
        nextLocalSequenceNumber += 1
        ingestPointEvent(event, originatedFromWatch: false)
        // Ensure Watch knows matchID before delivering the point event.
        pushCurrentStateToWatch()
        sendPointEventToWatch(event)
    }

    /// Reverts the last scored point from the iPhone HUD and delivers the undo `.pointEvent` to Apple Watch.
    public func undoLocalPoint() {
        guard matchEngine.canUndo else { return }
        let now = Date().timeIntervalSince1970
        let event = WatchPointEvent(
            id: UUID(),
            matchID: matchEngine.matchID,
            winner: .me,
            watchTimestamp: now - clockEstimator.estimatedOffsetSeconds,
            monotonicUptime: ProcessInfo.processInfo.systemUptime,
            sequenceNumber: nextLocalSequenceNumber,
            isUndo: true
        )
        nextLocalSequenceNumber += 1
        ingestPointEvent(event, originatedFromWatch: false)
        pushCurrentStateToWatch()
        sendPointEventToWatch(event)
    }

    /// Returns all reconciled `WatchPointEvent`s for the current match in deterministic order.
    public var currentMatchEvents: [WatchPointEvent] {
        offlineQueue.allEvents.filter { $0.matchID == matchEngine.matchID }
    }

    public var estimatedClockOffsetSeconds: Double {
        clockEstimator.estimatedOffsetSeconds
    }

    /// Sends the current match state to Apple Watch via `sendMessage` (if reachable) + `updateApplicationContext`.
    public func pushCurrentStateToWatch() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }

        let payload = WatchMatchStatePayload(
            matchID: matchEngine.matchID,
            config: matchEngine.config,
            snapshot: scoreSnapshot,
            lastProcessedSequenceNumber: lastProcessedWatchSequenceNumber,
            phoneTimestamp: Date().timeIntervalSince1970
        )
        guard let data = try? WatchSyncMessage.matchStateSync(payload).encodeJSONData() else {
            return
        }

        let dict: [String: Any] = ["payload": data]
        try? session.updateApplicationContext(dict)

        if session.isReachable {
            session.sendMessage(dict, replyHandler: nil, errorHandler: nil)
        } else {
            session.transferUserInfo(dict)
        }
    }

    /// Delivers a phone-originated `.pointEvent` to Watch so Watch's `TennisMatchEngine` replays it identically.
    private func sendPointEventToWatch(_ event: WatchPointEvent) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        guard let data = try? WatchSyncMessage.pointEvent(event).encodeJSONData() else {
            return
        }

        if session.isReachable {
            session.sendMessage(
                ["payload": data],
                replyHandler: nil,
                errorHandler: { _ in
                    WCSession.default.transferUserInfo(["payload": data])
                }
            )
        } else {
            session.transferUserInfo(["payload": data])
        }
    }

    // MARK: - Incoming Message Processing

    private func updateConnectionStatus(
        isPaired: Bool,
        isWatchAppInstalled: Bool,
        isReachable: Bool
    ) {
        if !isPaired {
            connectionStatus = .notPaired
        } else if !isWatchAppInstalled {
            connectionStatus = .watchAppNotInstalled
        } else if isReachable {
            connectionStatus = .reachable
            pushCurrentStateToWatch()
            sendClockPingToWatch()
        } else {
            connectionStatus = .standby
        }
    }

    private func handleIncomingPayloadData(_ data: Data, receiveTime: TimeInterval) {
        guard let message = try? WatchSyncMessage.decodeJSONData(data) else {
            return
        }

        lastSyncDate = Date()

        switch message {
        case let .pointEvent(event):
            ingestPointEvent(event, originatedFromWatch: true)
            pushCurrentStateToWatch()

        case let .matchStateSync(statePayload):
            // If Watch initiated a fresh match while iPhone is idle, adopt its config & matchID cleanly.
            if statePayload.matchID != matchEngine.matchID && currentMatchEvents.isEmpty {
                matchEngine = TennisMatchEngine(matchID: statePayload.matchID, config: statePayload.config)
                scoreSnapshot = statePayload.snapshot
                lastProcessedWatchSequenceNumber = 0
            }

        case let .clockPing(ping):
            // Fallback handler if Watch sent clockPing without expecting replyHandler.
            let pong = ClockPongPayload(
                pingID: ping.pingID,
                watchSendTime: ping.watchSendTime,
                phoneReceiveTime: receiveTime,
                phoneSendTime: Date().timeIntervalSince1970
            )
            if WCSession.isSupported(),
               WCSession.default.isReachable,
               let pongData = try? WatchSyncMessage.clockPong(pong).encodeJSONData()
            {
                WCSession.default.sendMessage(["payload": pongData], replyHandler: nil, errorHandler: nil)
            }

        case let .clockPong(pong):
            if clockEstimator.recordPhoneInitiatedPong(pong, phoneReceiveTime: receiveTime) != nil {
                onClockOffsetUpdated?(clockEstimator.estimatedOffsetSeconds)
            }
        }
    }

    private func ingestPointEvent(_ event: WatchPointEvent, originatedFromWatch: Bool) {
        // Align matchID if Watch started tapping before iPhone pressed Record, or keep current match.
        let normalizedEvent: WatchPointEvent
        if event.matchID != matchEngine.matchID && currentMatchEvents.isEmpty {
            matchEngine = TennisMatchEngine(matchID: event.matchID, config: matchEngine.config)
            normalizedEvent = event
        } else if event.matchID != matchEngine.matchID {
            // Re-anchor stray event onto active iPhone match session.
            normalizedEvent = WatchPointEvent(
                id: event.id,
                matchID: matchEngine.matchID,
                winner: event.winner,
                watchTimestamp: event.watchTimestamp,
                monotonicUptime: event.monotonicUptime,
                sequenceNumber: max(nextLocalSequenceNumber, event.sequenceNumber),
                isUndo: event.isUndo
            )
        } else {
            normalizedEvent = event
        }

        let inserted = offlineQueue.enqueue(normalizedEvent)
        guard inserted else { return }

        offlineQueue.markDelivered(id: normalizedEvent.id)
        nextLocalSequenceNumber = max(nextLocalSequenceNumber, normalizedEvent.sequenceNumber + 1)
        if originatedFromWatch {
            lastProcessedWatchSequenceNumber = max(lastProcessedWatchSequenceNumber, event.sequenceNumber)
        }

        // Deterministically replay all match events so out-of-order Bluetooth flushes reconcile identically.
        let updatedSnapshot = matchEngine.replay(watchEvents: currentMatchEvents)
        scoreSnapshot = updatedSnapshot
        receivedEventsCount = currentMatchEvents.count
        lastSyncDate = Date()

        onEventReconciled?(normalizedEvent, updatedSnapshot)
    }
}

// MARK: - Swift 6 Concurrency-Safe WCSessionDelegate Proxy

private final class WatchSessionDelegateProxy: NSObject, WCSessionDelegate, @unchecked Sendable {
    private let onStateChange: @Sendable (Bool, Bool, Bool) -> Void
    private let onIncomingMessageData: @Sendable (Data, TimeInterval) -> Void

    init(
        onStateChange: @escaping @Sendable (Bool, Bool, Bool) -> Void,
        onIncomingMessageData: @escaping @Sendable (Data, TimeInterval) -> Void
    ) {
        self.onStateChange = onStateChange
        self.onIncomingMessageData = onIncomingMessageData
        super.init()
    }

    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        onStateChange(session.isPaired, session.isWatchAppInstalled, session.isReachable)
    }

    func sessionDidBecomeInactive(_ session: WCSession) {
        onStateChange(session.isPaired, session.isWatchAppInstalled, false)
    }

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        onStateChange(session.isPaired, session.isWatchAppInstalled, session.isReachable)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let receiveTime = Date().timeIntervalSince1970
        if let data = message["payload"] as? Data {
            onIncomingMessageData(data, receiveTime)
        }
    }

    func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        let receiveTime = Date().timeIntervalSince1970
        guard let data = message["payload"] as? Data,
              let decoded = try? WatchSyncMessage.decodeJSONData(data)
        else {
            replyHandler(["ack": false])
            return
        }

        switch decoded {
        case let .clockPing(ping):
            // Immediate synchronous reply minimizes Bluetooth RTT error in Watch ClockOffsetEstimator.
            let pong = ClockPongPayload(
                pingID: ping.pingID,
                watchSendTime: ping.watchSendTime,
                phoneReceiveTime: receiveTime,
                phoneSendTime: Date().timeIntervalSince1970
            )
            if let pongData = try? WatchSyncMessage.clockPong(pong).encodeJSONData() {
                replyHandler(["payload": pongData, "ack": true])
            } else {
                replyHandler(["ack": false])
            }

        case .pointEvent:
            onIncomingMessageData(data, receiveTime)
            replyHandler(["ack": true])

        case .matchStateSync, .clockPong:
            onIncomingMessageData(data, receiveTime)
            replyHandler(["ack": true])
        }
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let receiveTime = Date().timeIntervalSince1970
        if let data = userInfo["payload"] as? Data {
            onIncomingMessageData(data, receiveTime)
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let receiveTime = Date().timeIntervalSince1970
        if let data = applicationContext["payload"] as? Data {
            onIncomingMessageData(data, receiveTime)
        }
    }
}
