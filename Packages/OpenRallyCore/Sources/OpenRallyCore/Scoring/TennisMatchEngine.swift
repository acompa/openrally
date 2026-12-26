import Foundation

/// Recorded points from a completed tiebreak.
public struct TiebreakScore: Codable, Sendable, Hashable {
    public var mePoints: Int
    public var opponentPoints: Int
    public var targetPoints: Int
    public var isMatchTiebreak: Bool

    public init(
        mePoints: Int,
        opponentPoints: Int,
        targetPoints: Int,
        isMatchTiebreak: Bool = false
    ) {
        self.mePoints = mePoints
        self.opponentPoints = opponentPoints
        self.targetPoints = targetPoints
        self.isMatchTiebreak = isMatchTiebreak
    }

    public func points(for side: PlayerSide) -> Int {
        side == .me ? mePoints : opponentPoints
    }
}

/// Games won by each side in a single set (with optional tiebreak points).
public struct SetScore: Codable, Sendable, Hashable {
    public var meGames: Int
    public var opponentGames: Int
    public var tiebreakScore: TiebreakScore?

    public init(
        meGames: Int = 0,
        opponentGames: Int = 0,
        tiebreakScore: TiebreakScore? = nil
    ) {
        self.meGames = meGames
        self.opponentGames = opponentGames
        self.tiebreakScore = tiebreakScore
    }

    public func games(for side: PlayerSide) -> Int {
        side == .me ? meGames : opponentGames
    }

    public var winner: PlayerSide? {
        if let tiebreakScore {
            if tiebreakScore.mePoints > tiebreakScore.opponentPoints {
                return .me
            } else if tiebreakScore.opponentPoints > tiebreakScore.mePoints {
                return .opponent
            }
        }
        if meGames >= 6 && meGames - opponentGames >= 2 {
            return .me
        }
        if opponentGames >= 6 && opponentGames - meGames >= 2 {
            return .opponent
        }
        return nil
    }

    public var formatted: String {
        if let tb = tiebreakScore {
            if tb.isMatchTiebreak {
                return "[\(tb.mePoints)-\(tb.opponentPoints)]"
            }
            let loserPoints = min(tb.mePoints, tb.opponentPoints)
            return "\(meGames)-\(opponentGames)(\(loserPoints))"
        }
        return "\(meGames)-\(opponentGames)"
    }
}

/// Full immutable state of a tennis match at a specific point in time.
public struct TennisMatchState: Codable, Sendable, Hashable {
    public var completedSets: [SetScore]
    public var currentSet: SetScore
    public var mePoints: Int
    public var opponentPoints: Int
    public var isInTiebreak: Bool
    public var isMatchTiebreak: Bool
    public var activeTiebreakFormat: TiebreakFormat?
    public var currentServer: PlayerSide
    public var tiebreakInitialServer: PlayerSide?
    public var winner: PlayerSide?
    public var pointIndex: Int

    public init(
        completedSets: [SetScore] = [],
        currentSet: SetScore = SetScore(),
        mePoints: Int = 0,
        opponentPoints: Int = 0,
        isInTiebreak: Bool = false,
        isMatchTiebreak: Bool = false,
        activeTiebreakFormat: TiebreakFormat? = nil,
        currentServer: PlayerSide = .me,
        tiebreakInitialServer: PlayerSide? = nil,
        winner: PlayerSide? = nil,
        pointIndex: Int = 0
    ) {
        self.completedSets = completedSets
        self.currentSet = currentSet
        self.mePoints = mePoints
        self.opponentPoints = opponentPoints
        self.isInTiebreak = isInTiebreak
        self.isMatchTiebreak = isMatchTiebreak
        self.activeTiebreakFormat = activeTiebreakFormat
        self.currentServer = currentServer
        self.tiebreakInitialServer = tiebreakInitialServer
        self.winner = winner
        self.pointIndex = pointIndex
    }

    public var isComplete: Bool {
        winner != nil
    }

    public func setsWon(by side: PlayerSide) -> Int {
        completedSets.reduce(into: 0) { count, set in
            if set.winner == side {
                count += 1
            }
        }
    }
}

/// Formatted, presentation-ready snapshot shared between iPhone overlay and Apple Watch UI.
public struct ScoreSnapshot: Codable, Sendable, Hashable {
    public let meSetsWon: Int
    public let opponentSetsWon: Int
    public let completedSets: [SetScore]
    public let currentSetMeGames: Int
    public let currentSetOpponentGames: Int
    public let mePointDisplay: String
    public let opponentPointDisplay: String
    public let isInTiebreak: Bool
    public let isMatchTiebreak: Bool
    public let isDeuce: Bool
    public let isSuddenDeathPoint: Bool
    public let server: PlayerSide
    public let winner: PlayerSide?
    public let totalPointsPlayed: Int
    public let canUndo: Bool

    public init(
        meSetsWon: Int,
        opponentSetsWon: Int,
        completedSets: [SetScore],
        currentSetMeGames: Int,
        currentSetOpponentGames: Int,
        mePointDisplay: String,
        opponentPointDisplay: String,
        isInTiebreak: Bool,
        isMatchTiebreak: Bool,
        isDeuce: Bool,
        isSuddenDeathPoint: Bool,
        server: PlayerSide,
        winner: PlayerSide?,
        totalPointsPlayed: Int,
        canUndo: Bool
    ) {
        self.meSetsWon = meSetsWon
        self.opponentSetsWon = opponentSetsWon
        self.completedSets = completedSets
        self.currentSetMeGames = currentSetMeGames
        self.currentSetOpponentGames = currentSetOpponentGames
        self.mePointDisplay = mePointDisplay
        self.opponentPointDisplay = opponentPointDisplay
        self.isInTiebreak = isInTiebreak
        self.isMatchTiebreak = isMatchTiebreak
        self.isDeuce = isDeuce
        self.isSuddenDeathPoint = isSuddenDeathPoint
        self.server = server
        self.winner = winner
        self.totalPointsPlayed = totalPointsPlayed
        self.canUndo = canUndo
    }

    /// Space-separated set scores including the active set (if match is still in progress).
    public var setHistoryString: String {
        var parts = completedSets.map(\.formatted)
        if winner == nil && !isMatchTiebreak {
            parts.append("\(currentSetMeGames)-\(currentSetOpponentGames)")
        }
        return parts.joined(separator: " ")
    }

    /// Formatted point string for the current game or tiebreak (e.g., `"30-15"`, `"DEUCE"`, `"TB 5-4"`).
    public var gameScoreString: String {
        if let winner {
            return "\(winner.shortLabel) WINS"
        }
        if isInTiebreak {
            let prefix = isMatchTiebreak ? "MTB" : "TB"
            return "\(prefix) \(mePointDisplay)-\(opponentPointDisplay)"
        }
        if isSuddenDeathPoint {
            return "DECIDING PT"
        }
        if isDeuce {
            return "DEUCE"
        }
        return "\(mePointDisplay)-\(opponentPointDisplay)"
    }

    /// Glanceable single-line score string for Apple Watch complications and headers.
    public var compactWatchLine: String {
        if let winner {
            return "\(winner.shortLabel) \(setHistoryString)"
        }
        if isMatchTiebreak {
            return "\(meSetsWon)-\(opponentSetsWon) · MTB \(mePointDisplay)-\(opponentPointDisplay)"
        }
        if isInTiebreak {
            return "\(currentSetMeGames)-\(currentSetOpponentGames) · TB \(mePointDisplay)-\(opponentPointDisplay)"
        }
        return "\(currentSetMeGames)-\(currentSetOpponentGames) · \(mePointDisplay)-\(opponentPointDisplay)"
    }

    /// Broadcast-style scoreline for iPhone review player overlay.
    public var broadcastOverlayLine: String {
        let meServe = server == .me && winner == nil ? "•" : ""
        let oppServe = server == .opponent && winner == nil ? "•" : ""
        return "ME\(meServe) \(meSetsWon) (\(currentSetMeGames)) \(mePointDisplay)  |  OPP\(oppServe) \(opponentSetsWon) (\(currentSetOpponentGames)) \(opponentPointDisplay)"
    }
}

/// Deterministic tennis match scoring state machine with full immutable undo history.
public struct TennisMatchEngine: Codable, Sendable, Hashable {
    public let matchID: UUID
    public let config: TennisScoringConfig
    public private(set) var state: TennisMatchState
    public private(set) var history: [TennisMatchState]
    public private(set) var pointHistory: [PlayerSide]

    public init(
        matchID: UUID = UUID(),
        config: TennisScoringConfig = .standardBestOfThree
    ) {
        self.matchID = matchID
        self.config = config
        self.state = TennisMatchState(currentServer: config.initialServer)
        self.history = []
        self.pointHistory = []
    }

    public var canUndo: Bool {
        !history.isEmpty
    }

    public var isMatchComplete: Bool {
        state.isComplete
    }

    /// Formats the current match state into a presentation snapshot.
    public var snapshot: ScoreSnapshot {
        let meSets = state.setsWon(by: .me)
        let oppSets = state.setsWon(by: .opponent)

        let (meDisp, oppDisp, isDeuce, isSuddenDeath) = formatPoints(
            mePoints: state.mePoints,
            opponentPoints: state.opponentPoints,
            isInTiebreak: state.isInTiebreak
        )

        return ScoreSnapshot(
            meSetsWon: meSets,
            opponentSetsWon: oppSets,
            completedSets: state.completedSets,
            currentSetMeGames: state.currentSet.meGames,
            currentSetOpponentGames: state.currentSet.opponentGames,
            mePointDisplay: meDisp,
            opponentPointDisplay: oppDisp,
            isInTiebreak: state.isInTiebreak,
            isMatchTiebreak: state.isMatchTiebreak,
            isDeuce: isDeuce,
            isSuddenDeathPoint: isSuddenDeath,
            server: state.currentServer,
            winner: state.winner,
            totalPointsPlayed: state.pointIndex,
            canUndo: canUndo
        )
    }

    /// Awards a point to `winner`, advancing games, sets, tiebreaks, and server rotation.
    @discardableResult
    public mutating func scorePoint(for winner: PlayerSide) -> ScoreSnapshot {
        guard !state.isComplete else {
            return snapshot
        }

        history.append(state)
        pointHistory.append(winner)

        state.pointIndex += 1
        if winner == .me {
            state.mePoints += 1
        } else {
            state.opponentPoints += 1
        }

        if state.isInTiebreak {
            advanceTiebreak(pointWinner: winner)
        } else {
            advanceStandardGame(pointWinner: winner)
        }

        return snapshot
    }

    /// Reverts the last scored point. Returns `nil` when at the start of the match.
    @discardableResult
    public mutating func undo() -> ScoreSnapshot? {
        guard let previous = history.popLast() else {
            return nil
        }
        _ = pointHistory.popLast()
        state = previous
        return snapshot
    }

    /// Resets the match back to 0-0 with the original configuration.
    public mutating func reset() {
        state = TennisMatchState(currentServer: config.initialServer)
        history.removeAll()
        pointHistory.removeAll()
    }

    /// Replays an ordered list of Watch point events (including undo markers) from a clean state.
    @discardableResult
    public mutating func replay(watchEvents: [WatchPointEvent]) -> ScoreSnapshot {
        reset()
        let ordered = watchEvents
            .filter { $0.matchID == matchID }
            .sorted { lhs, rhs in
                if lhs.sequenceNumber != rhs.sequenceNumber {
                    return lhs.sequenceNumber < rhs.sequenceNumber
                }
                if lhs.watchTimestamp != rhs.watchTimestamp {
                    return lhs.watchTimestamp < rhs.watchTimestamp
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        for event in ordered {
            if event.isUndo {
                _ = undo()
            } else {
                _ = scorePoint(for: event.winner)
            }
        }
        return snapshot
    }

    // MARK: - Private Transition Helpers

    private mutating func advanceStandardGame(pointWinner: PlayerSide) {
        let winnerPts = pointWinner == .me ? state.mePoints : state.opponentPoints
        let loserPts = pointWinner == .me ? state.opponentPoints : state.mePoints

        let gameWon: Bool
        if config.useAdvantageScoring {
            gameWon = winnerPts >= 4 && (winnerPts - loserPts) >= 2
        } else {
            // No-Ad sudden death: 4th point always wins (including at 3-3 / 40-40).
            gameWon = winnerPts >= 4
        }

        guard gameWon else {
            return
        }

        state.mePoints = 0
        state.opponentPoints = 0

        if pointWinner == .me {
            state.currentSet.meGames += 1
        } else {
            state.currentSet.opponentGames += 1
        }

        // Standard server rotation after every completed game.
        state.currentServer = state.currentServer.other

        let winnerGames = state.currentSet.games(for: pointWinner)
        let loserGames = state.currentSet.games(for: pointWinner.other)

        if winnerGames >= 6 && (winnerGames - loserGames) >= 2 {
            completeCurrentSet(winner: pointWinner, tiebreakScore: nil)
        } else if state.currentSet.meGames == 6 && state.currentSet.opponentGames == 6 {
            let format = isDecidingSet ? config.finalSetTiebreak : config.standardSetTiebreak
            beginTiebreak(format: format, isMatchTiebreak: false)
        }
    }

    private mutating func advanceTiebreak(pointWinner: PlayerSide) {
        let format = state.activeTiebreakFormat ?? .sevenPoint
        let winnerPts = pointWinner == .me ? state.mePoints : state.opponentPoints
        let loserPts = pointWinner == .me ? state.opponentPoints : state.mePoints

        if winnerPts >= format.targetPoints && (winnerPts - loserPts) >= format.minimumLead {
            let tbScore = TiebreakScore(
                mePoints: state.mePoints,
                opponentPoints: state.opponentPoints,
                targetPoints: format.targetPoints,
                isMatchTiebreak: state.isMatchTiebreak
            )
            if pointWinner == .me {
                state.currentSet.meGames += 1
            } else {
                state.currentSet.opponentGames += 1
            }

            // ITF rule: player who received first in the tiebreak serves first in the next set.
            let nextSetServer = (state.tiebreakInitialServer ?? state.currentServer).other
            state.mePoints = 0
            state.opponentPoints = 0
            state.isInTiebreak = false
            state.isMatchTiebreak = false
            state.activeTiebreakFormat = nil
            state.tiebreakInitialServer = nil
            state.currentServer = nextSetServer

            completeCurrentSet(winner: pointWinner, tiebreakScore: tbScore)
            return
        }

        // ITF tiebreak server rotation:
        // Point 1: initial server (0 points played)
        // Points 2-3: other (1-2 points played)
        // Points 4-5: initial server (3-4 points played), etc.
        let totalTiebreakPoints = state.mePoints + state.opponentPoints
        let tbStart = state.tiebreakInitialServer ?? state.currentServer
        let flips = (totalTiebreakPoints + 1) / 2
        state.currentServer = flips.isMultiple(of: 2) ? tbStart : tbStart.other
    }

    private mutating func beginTiebreak(format: TiebreakFormat, isMatchTiebreak: Bool) {
        state.isInTiebreak = true
        state.isMatchTiebreak = isMatchTiebreak
        state.activeTiebreakFormat = format
        state.tiebreakInitialServer = state.currentServer
        state.mePoints = 0
        state.opponentPoints = 0
    }

    private mutating func completeCurrentSet(winner: PlayerSide, tiebreakScore: TiebreakScore?) {
        var finishedSet = state.currentSet
        finishedSet.tiebreakScore = tiebreakScore
        state.completedSets.append(finishedSet)
        state.currentSet = SetScore()

        if state.setsWon(by: winner) >= config.setsToWin {
            state.winner = winner
            return
        }

        // If entering a deciding set configured as a match tiebreak (e.g., 10-pt super-tiebreak):
        if isDecidingSet && config.finalSetIsMatchTiebreak {
            beginTiebreak(format: config.finalSetTiebreak, isMatchTiebreak: true)
        }
    }

    private var isDecidingSet: Bool {
        config.setsToWin > 1
            && state.setsWon(by: .me) == config.setsToWin - 1
            && state.setsWon(by: .opponent) == config.setsToWin - 1
    }

    private func formatPoints(
        mePoints: Int,
        opponentPoints: Int,
        isInTiebreak: Bool
    ) -> (me: String, opponent: String, isDeuce: Bool, isSuddenDeath: Bool) {
        if isInTiebreak {
            return ("\(mePoints)", "\(opponentPoints)", false, false)
        }

        if mePoints >= 3 && opponentPoints >= 3 {
            if mePoints == opponentPoints {
                if config.useAdvantageScoring {
                    return ("40", "40", true, false)
                } else {
                    return ("40", "40", true, true)
                }
            }
            if mePoints > opponentPoints {
                return ("AD", "40", false, false)
            } else {
                return ("40", "AD", false, false)
            }
        }

        return (standardLabel(mePoints), standardLabel(opponentPoints), false, false)
    }

    private func standardLabel(_ points: Int) -> String {
        switch points {
        case 0: return "0"
        case 1: return "15"
        case 2: return "30"
        default: return "40"
        }
    }
}
