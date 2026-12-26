import Foundation
import Observation
import OpenRallyCore
import WatchConnectivity
import WatchKit

/// Persisted lightweight match session metadata stored alongside `offline_queue.json`.
private struct PersistedWatchSessionMetadata: Codable, Sendable {
    var matchID: UUID
    var config: TennisScoringConfig
    var sequenceNumber: Int
}

/// Manages local tennis match scoring, atomic offline queue persistence,
/// NTP-style clock offset estimation, and dual-channel `WCSession` delivery.
@MainActor
@Observable
final class WatchSessionManager: NSObject {
    // MARK: - Wire Keys

    nonisolated static let payloadKey = "payload"
    nonisolated static let eventIDKey = "eventID"
    nonisolated static let ackKey = "ack"

    // MARK: - Observable State

    private(set) var matchID: UUID
    private(set) var scoringConfig: TennisScoringConfig
    private(set) var snapshot: ScoreSnapshot
    private(set) var isSessionActivated: Bool = false
    private(set) var isPhoneReachable: Bool = false
    private(set) var pendingEventCount: Int = 0
    private(set) var totalQueuedEventCount: Int = 0
    private(set) var estimatedClockOffsetSeconds: Double = 0.0
    private(set) var clockSampleCount: Int = 0
    private(set) var lastSyncDate: Date?
    private(set) var lastStatusNote: String = "Ready"

    /// Simulator-friendly toggle to force offline queueing and verify reconnect flushing.
    var simulateOfflineMode: Bool = false {
        didSet {
            guard oldValue != simulateOfflineMode else { return }
            if simulateOfflineMode {
                lastStatusNote = "Simulated offline"
            } else {
                lastStatusNote = "Reconnecting..."
                flushPendingEvents()
                sendClockPing()
            }
        }
    }

    // MARK: - Derived Connection State

    var isEffectivelyReachable: Bool {
        !simulateOfflineMode && isSessionActivated && isPhoneReachable
    }

    var estimatedClockOffsetMilliseconds: Int {
        Int((estimatedClockOffsetSeconds * 1000.0).rounded())
    }

    var hasClockSyncSample: Bool {
        clockSampleCount > 0
    }

    // MARK: - Core Engines & Persistence

    private var engine: TennisMatchEngine
    private var offlineQueue: OfflineEventQueue
    private var clockEstimator: ClockOffsetEstimator
    private var sequenceNumber: Int = 0
    private var inFlightTransferIDs: Set<UUID> = []

    private let queueFileURL: URL
    private let metadataFileURL: URL

    // MARK: - Initialization

    override init() {
        let appSupportURL = Self.applicationSupportDirectory()
        self.queueFileURL = appSupportURL.appendingPathComponent("offline_queue.json", isDirectory: false)
        self.metadataFileURL = appSupportURL.appendingPathComponent("match_session.json", isDirectory: false)

        let loadedQueue = Self.loadJSON(OfflineEventQueue.self, from: queueFileURL) ?? OfflineEventQueue()
        let loadedMeta = Self.loadJSON(PersistedWatchSessionMetadata.self, from: metadataFileURL)

        let resolvedMatchID = loadedMeta?.matchID ?? UUID()
        let resolvedConfig = loadedMeta?.config ?? .standardBestOfThree
        var restoredEngine = TennisMatchEngine(matchID: resolvedMatchID, config: resolvedConfig)

        let matchEvents = loadedQueue.allEvents.filter { $0.matchID == resolvedMatchID }
        if !matchEvents.isEmpty {
            _ = restoredEngine.replay(watchEvents: matchEvents)
        }

        let maxSeqFromQueue = matchEvents.map(\.sequenceNumber).max() ?? 0
        let resolvedSeq = max(loadedMeta?.sequenceNumber ?? 0, maxSeqFromQueue)

        self.matchID = resolvedMatchID
        self.scoringConfig = resolvedConfig
        self.engine = restoredEngine
        self.snapshot = restoredEngine.snapshot
        self.offlineQueue = loadedQueue
        self.clockEstimator = ClockOffsetEstimator()
        self.sequenceNumber = resolvedSeq
        self.pendingEventCount = loadedQueue.pendingCount
        self.totalQueuedEventCount = loadedQueue.totalCount

        super.init()
    }

    // MARK: - Session Activation

    func activate() {
        guard WCSession.isSupported() else {
            lastStatusNote = "WCSession unsupported"
            return
        }

        let session = WCSession.default
        if session.delegate == nil {
            session.delegate = self
        }
        if session.activationState != .activated {
            session.activate()
        } else {
            isSessionActivated = true
            isPhoneReachable = session.isReachable
            if let contextData = Self.extractPayloadData(from: session.receivedApplicationContext) {
                handleIncomingPayloadData(contextData, receiveTime: Date().timeIntervalSince1970)
            }
            if isEffectivelyReachable {
                sendClockPing()
                flushPendingEvents()
            }
        }
    }

    /// Periodic clock-sync loop designed to run inside a SwiftUI `.task` modifier.
    func runPeriodicClockSyncLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { break }
            if isEffectivelyReachable {
                sendClockPing()
            }
        }
    }

    // MARK: - Scoring Actions (Offline-First, Zero-Latency)

    func scorePoint(for side: PlayerSide) {
        guard !engine.isMatchComplete else { return }

        let previousCompletedSets = engine.state.completedSets.count
        let previousTotalGames = engine.state.currentSet.meGames + engine.state.currentSet.opponentGames

        let updated = engine.scorePoint(for: side)
        snapshot = updated

        let wonGameOrSetOrMatch = updated.winner != nil
            || updated.completedSets.count > previousCompletedSets
            || (updated.currentSetMeGames + updated.currentSetOpponentGames) > previousTotalGames

        WKInterfaceDevice.current().play(wonGameOrSetOrMatch ? .success : .click)

        sequenceNumber += 1
        let event = WatchPointEvent(
            matchID: matchID,
            winner: side,
            watchTimestamp: Date().timeIntervalSince1970,
            monotonicUptime: ProcessInfo.processInfo.systemUptime,
            sequenceNumber: sequenceNumber,
            isUndo: false
        )

        enqueueAndDeliver(event)
    }

    func undoLastPoint() {
        guard engine.canUndo else { return }

        let lastWinner = engine.pointHistory.last ?? .me
        guard let updated = engine.undo() else { return }
        snapshot = updated

        WKInterfaceDevice.current().play(.directionDown)

        sequenceNumber += 1
        let event = WatchPointEvent(
            matchID: matchID,
            winner: lastWinner,
            watchTimestamp: Date().timeIntervalSince1970,
            monotonicUptime: ProcessInfo.processInfo.systemUptime,
            sequenceNumber: sequenceNumber,
            isUndo: true
        )

        enqueueAndDeliver(event)
    }

    func startNewMatch(config: TennisScoringConfig) {
        let newMatchID = UUID()
        engine = TennisMatchEngine(matchID: newMatchID, config: config)
        matchID = newMatchID
        scoringConfig = config
        snapshot = engine.snapshot
        sequenceNumber = 0
        offlineQueue.pruneDelivered(keepingRecent: 0)
        syncQueueCounters()
        persistState()

        WKInterfaceDevice.current().play(.start)

        let payload = WatchMatchStatePayload(
            matchID: newMatchID,
            config: config,
            snapshot: snapshot,
            lastProcessedSequenceNumber: 0,
            phoneTimestamp: Date().timeIntervalSince1970
        )
        broadcastMatchStateSync(payload)
    }

    // MARK: - Manual Sync & Clock Ping

    func pingAndSyncNow() {
        WKInterfaceDevice.current().play(.click)

        if simulateOfflineMode {
            lastStatusNote = "Offline sim active (\(pendingEventCount) queued)"
            return
        }

        if WCSession.isSupported() {
            let session = WCSession.default
            isSessionActivated = session.activationState == .activated
            isPhoneReachable = session.isReachable
        }

        sendClockPing()
        flushPendingEvents()
    }

    func sendClockPing() {
        guard !simulateOfflineMode,
              WCSession.isSupported(),
              WCSession.default.activationState == .activated,
              WCSession.default.isReachable
        else {
            return
        }

        let ping = ClockPingPayload(watchSendTime: Date().timeIntervalSince1970)
        guard let data = try? WatchSyncMessage.clockPing(ping).encodeJSONData() else {
            return
        }

        WCSession.default.sendMessage(
            [Self.payloadKey: data],
            replyHandler: { [weak self] reply in
                let receiveTime = Date().timeIntervalSince1970
                let replyData = Self.extractPayloadData(from: reply)
                Task { @MainActor [weak self] in
                    guard let self, let replyData else { return }
                    self.handleIncomingPayloadData(replyData, receiveTime: receiveTime)
                }
            },
            errorHandler: { [weak self] error in
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    self?.lastStatusNote = "Ping failed: \(message)"
                }
            }
        )
    }

    func flushPendingEvents() {
        guard !simulateOfflineMode else { return }
        let pending = offlineQueue.pendingEvents
        guard !pending.isEmpty else {
            if isEffectivelyReachable {
                lastStatusNote = "All events synced"
            }
            return
        }

        for event in pending {
            deliverEvent(event)
        }
    }

    // MARK: - Delivery Pipeline

    private func enqueueAndDeliver(_ event: WatchPointEvent) {
        offlineQueue.enqueue(event)
        syncQueueCounters()
        persistState()
        deliverEvent(event)
    }

    private func deliverEvent(_ event: WatchPointEvent) {
        guard !simulateOfflineMode else {
            lastStatusNote = "Queued offline (\(pendingEventCount))"
            return
        }

        guard WCSession.isSupported() else {
            lastStatusNote = "Queued locally (\(pendingEventCount))"
            return
        }

        let session = WCSession.default
        guard session.activationState == .activated else {
            lastStatusNote = "Waiting for session (\(pendingEventCount))"
            return
        }

        guard let encoded = try? WatchSyncMessage.pointEvent(event).encodeJSONData() else {
            return
        }

        if session.isReachable {
            let eventID = event.id
            session.sendMessage(
                [Self.payloadKey: encoded],
                replyHandler: { [weak self] reply in
                    let receiveTime = Date().timeIntervalSince1970
                    let isAcknowledged = (reply[Self.ackKey] as? Bool) != false
                    let replyData = Self.extractPayloadData(from: reply)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if isAcknowledged {
                            self.markEventDelivered(eventID)
                            if let replyData {
                                self.handleIncomingPayloadData(replyData, receiveTime: receiveTime)
                            }
                        } else {
                            self.queueBackgroundTransfer(event: event, encodedData: encoded)
                        }
                    }
                },
                errorHandler: { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.queueBackgroundTransfer(event: event, encodedData: encoded)
                    }
                }
            )
        } else {
            queueBackgroundTransfer(event: event, encodedData: encoded)
        }
    }

    private func queueBackgroundTransfer(event: WatchPointEvent, encodedData: Data) {
        guard !inFlightTransferIDs.contains(event.id) else {
            lastStatusNote = "Queued for reconnect (\(pendingEventCount))"
            return
        }
        inFlightTransferIDs.insert(event.id)
        WCSession.default.transferUserInfo([
            Self.payloadKey: encodedData,
            Self.eventIDKey: event.id.uuidString,
        ])
        lastStatusNote = "Queued for reconnect (\(pendingEventCount))"
    }

    private func broadcastMatchStateSync(_ payload: WatchMatchStatePayload) {
        guard !simulateOfflineMode,
              WCSession.isSupported(),
              WCSession.default.activationState == .activated,
              let encoded = try? WatchSyncMessage.matchStateSync(payload).encodeJSONData()
        else {
            return
        }

        let session = WCSession.default
        if session.isReachable {
            session.sendMessage(
                [Self.payloadKey: encoded],
                replyHandler: { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.lastSyncDate = Date()
                        self?.lastStatusNote = "Match synced"
                    }
                },
                errorHandler: { _ in
                    WCSession.default.transferUserInfo([Self.payloadKey: encoded])
                }
            )
        } else {
            session.transferUserInfo([Self.payloadKey: encoded])
        }
    }

    private func markEventDelivered(_ id: UUID) {
        inFlightTransferIDs.remove(id)
        offlineQueue.markDelivered(id: id)
        syncQueueCounters()
        lastSyncDate = Date()
        lastStatusNote = pendingEventCount == 0 ? "Live synced" : "Syncing (\(pendingEventCount) left)"
        persistState()
    }

    // MARK: - Incoming Message Handling

    private func handleActivation(isActivated: Bool, isReachable: Bool, errorDescription: String?) {
        isSessionActivated = isActivated
        isPhoneReachable = isReachable

        if let errorDescription {
            lastStatusNote = "Session error: \(errorDescription)"
            return
        }

        if isEffectivelyReachable {
            lastStatusNote = "Connected"
            sendClockPing()
            flushPendingEvents()
        } else if isActivated {
            lastStatusNote = pendingEventCount > 0
                ? "Offline queue (\(pendingEventCount))"
                : "Standby (offline-ready)"
        }
    }

    private func handleReachabilityChange(_ reachable: Bool) {
        isPhoneReachable = reachable
        if isEffectivelyReachable {
            lastStatusNote = "iPhone reachable"
            sendClockPing()
            flushPendingEvents()
        } else if !simulateOfflineMode {
            lastStatusNote = pendingEventCount > 0
                ? "Offline queueing (\(pendingEventCount))"
                : "iPhone out of range"
        }
    }

    private func handleUserInfoTransferCompletion(eventID: UUID?, succeeded: Bool) {
        if let eventID {
            inFlightTransferIDs.remove(eventID)
            if succeeded {
                markEventDelivered(eventID)
            }
        } else if succeeded {
            lastSyncDate = Date()
        }
    }

    private func handleIncomingPayloadData(_ data: Data, receiveTime: TimeInterval) {
        guard let message = try? WatchSyncMessage.decodeJSONData(data) else {
            return
        }

        switch message {
        case let .clockPong(pong):
            if clockEstimator.recordPong(pong, watchReceiveTime: receiveTime) != nil {
                estimatedClockOffsetSeconds = clockEstimator.estimatedOffsetSeconds
                clockSampleCount = clockEstimator.sampleCount
                lastSyncDate = Date()
                lastStatusNote = "Clock synced (\(estimatedClockOffsetMilliseconds) ms)"
            }

        case let .clockPing(ping):
            // Reply if the companion phone initiates a clock ping.
            guard !simulateOfflineMode,
                  WCSession.isSupported(),
                  WCSession.default.activationState == .activated
            else {
                return
            }
            let pong = ClockPongPayload(
                pingID: ping.pingID,
                watchSendTime: ping.watchSendTime,
                phoneReceiveTime: receiveTime,
                phoneSendTime: Date().timeIntervalSince1970
            )
            if let encoded = try? WatchSyncMessage.clockPong(pong).encodeJSONData(),
               WCSession.default.isReachable
            {
                WCSession.default.sendMessage([Self.payloadKey: encoded], replyHandler: nil, errorHandler: nil)
            }

        case let .matchStateSync(statePayload):
            applyIncomingMatchState(statePayload)

        case let .pointEvent(remoteEvent):
            guard remoteEvent.matchID == matchID else { return }
            if offlineQueue.enqueue(remoteEvent) {
                offlineQueue.markDelivered(id: remoteEvent.id)
                sequenceNumber = max(sequenceNumber, remoteEvent.sequenceNumber)
                let matchEvents = offlineQueue.allEvents.filter { $0.matchID == matchID }
                snapshot = engine.replay(watchEvents: matchEvents)
                syncQueueCounters()
                persistState()
            }
        }
    }

    private func applyIncomingMatchState(_ payload: WatchMatchStatePayload) {
        // Mark any locally queued events up to iPhone's processed watermark as delivered.
        let ackedIDs = offlineQueue.pendingEvents
            .filter { $0.matchID == payload.matchID && $0.sequenceNumber <= payload.lastProcessedSequenceNumber }
            .map(\.id)
        if !ackedIDs.isEmpty {
            offlineQueue.markDelivered(ids: ackedIDs)
            for id in ackedIDs {
                inFlightTransferIDs.remove(id)
            }
        }

        if payload.matchID != matchID {
            matchID = payload.matchID
            scoringConfig = payload.config
            engine = TennisMatchEngine(matchID: payload.matchID, config: payload.config)
            sequenceNumber = payload.lastProcessedSequenceNumber
            let existingEvents = offlineQueue.allEvents.filter { $0.matchID == payload.matchID }
            if existingEvents.isEmpty {
                snapshot = payload.snapshot
            } else {
                snapshot = engine.replay(watchEvents: existingEvents)
            }
        } else {
            scoringConfig = payload.config
            sequenceNumber = max(sequenceNumber, payload.lastProcessedSequenceNumber)
            if offlineQueue.pendingEvents.filter({ $0.matchID == payload.matchID }).isEmpty {
                snapshot = payload.snapshot
            }
        }

        syncQueueCounters()
        lastSyncDate = Date()
        lastStatusNote = "State synced"
        persistState()
    }

    // MARK: - Persistence Helpers

    private func syncQueueCounters() {
        pendingEventCount = offlineQueue.pendingCount
        totalQueuedEventCount = offlineQueue.totalCount
    }

    private func persistState() {
        Self.saveJSONAtomically(offlineQueue, to: queueFileURL)
        let metadata = PersistedWatchSessionMetadata(
            matchID: matchID,
            config: scoringConfig,
            sequenceNumber: sequenceNumber
        )
        Self.saveJSONAtomically(metadata, to: metadataFileURL)
    }

    private static func applicationSupportDirectory() -> URL {
        let fm = FileManager.default
        let baseURL = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        if !fm.fileExists(atPath: baseURL.path) {
            try? fm.createDirectory(at: baseURL, withIntermediateDirectories: true)
        }
        return baseURL
    }

    private static func saveJSONAtomically<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func loadJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    nonisolated static func extractPayloadData(from dictionary: [String: Any]) -> Data? {
        if let data = dictionary[payloadKey] as? Data {
            return data
        }
        if let data = dictionary["openrally_sync_payload"] as? Data {
            return data
        }
        if let data = dictionary["data"] as? Data {
            return data
        }
        return nil
    }
}

// MARK: - WCSessionDelegate (nonisolated for Swift 6 strict concurrency)

extension WatchSessionManager: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        let isActivated = activationState == .activated
        let isReachable = session.isReachable
        let errorDescription = error?.localizedDescription
        let contextData = Self.extractPayloadData(from: session.receivedApplicationContext)
        let receiveTime = Date().timeIntervalSince1970
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.handleActivation(
                isActivated: isActivated,
                isReachable: isReachable,
                errorDescription: errorDescription
            )
            if let contextData {
                self.handleIncomingPayloadData(contextData, receiveTime: receiveTime)
            }
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        let receiveTime = Date().timeIntervalSince1970
        guard let data = Self.extractPayloadData(from: applicationContext) else { return }
        Task { @MainActor [weak self] in
            self?.handleIncomingPayloadData(data, receiveTime: receiveTime)
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let isReachable = session.isReachable
        Task { @MainActor [weak self] in
            self?.handleReachabilityChange(isReachable)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let receiveTime = Date().timeIntervalSince1970
        guard let data = Self.extractPayloadData(from: message) else { return }
        Task { @MainActor [weak self] in
            self?.handleIncomingPayloadData(data, receiveTime: receiveTime)
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        let receiveTime = Date().timeIntervalSince1970
        guard let data = Self.extractPayloadData(from: message) else {
            replyHandler([Self.ackKey: false])
            return
        }

        if let decoded = try? WatchSyncMessage.decodeJSONData(data),
           case let .clockPing(ping) = decoded
        {
            let pong = ClockPongPayload(
                pingID: ping.pingID,
                watchSendTime: ping.watchSendTime,
                phoneReceiveTime: receiveTime,
                phoneSendTime: Date().timeIntervalSince1970
            )
            if let pongData = try? WatchSyncMessage.clockPong(pong).encodeJSONData() {
                replyHandler([
                    Self.payloadKey: pongData,
                    Self.ackKey: true,
                ])
            } else {
                replyHandler([Self.ackKey: false])
            }
            return
        }

        replyHandler([Self.ackKey: true])
        Task { @MainActor [weak self] in
            self?.handleIncomingPayloadData(data, receiveTime: receiveTime)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let receiveTime = Date().timeIntervalSince1970
        guard let data = Self.extractPayloadData(from: userInfo) else { return }
        Task { @MainActor [weak self] in
            self?.handleIncomingPayloadData(data, receiveTime: receiveTime)
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didFinish userInfoTransfer: WCSessionUserInfoTransfer,
        error: (any Error)?
    ) {
        let succeeded = (error == nil)
        let explicitID = (userInfoTransfer.userInfo[Self.eventIDKey] as? String).flatMap(UUID.init(uuidString:))
        var resolvedID = explicitID
        if resolvedID == nil,
           let data = Self.extractPayloadData(from: userInfoTransfer.userInfo),
           let decoded = try? WatchSyncMessage.decodeJSONData(data),
           case let .pointEvent(event) = decoded
        {
            resolvedID = event.id
        }

        let deliveredID = resolvedID
        Task { @MainActor [weak self] in
            self?.handleUserInfoTransferCompletion(eventID: deliveredID, succeeded: succeeded)
        }
    }
}
