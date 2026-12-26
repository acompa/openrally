import Foundation

/// Identifies which side won a point, game, set, or match.
public enum PlayerSide: String, Codable, Sendable, CaseIterable, Hashable {
    case me
    case opponent

    public var other: PlayerSide {
        switch self {
        case .me:
            return .opponent
        case .opponent:
            return .me
        }
    }

    public var displayName: String {
        switch self {
        case .me:
            return "Me"
        case .opponent:
            return "Opponent"
        }
    }

    public var shortLabel: String {
        switch self {
        case .me:
            return "ME"
        case .opponent:
            return "OPP"
        }
    }
}

/// Extensible rule-set contract so additional racket sports can be added beyond tennis v1.
public protocol MatchRules: Sendable {
    var sportIdentifier: String { get }
    var setsToWin: Int { get }
    var initialServer: PlayerSide { get }
}

/// Supported tiebreak lengths in tennis.
public enum TiebreakFormat: String, Codable, Sendable, CaseIterable, Hashable {
    case sevenPoint = "7pt"
    case tenPoint = "10pt"

    public var targetPoints: Int {
        switch self {
        case .sevenPoint:
            return 7
        case .tenPoint:
            return 10
        }
    }

    public var minimumLead: Int {
        2
    }
}

/// Configuration for a tennis match.
public struct TennisScoringConfig: MatchRules, Codable, Sendable, Hashable {
    public let sportIdentifier: String
    public let setsToWin: Int
    public let useAdvantageScoring: Bool
    public let standardSetTiebreak: TiebreakFormat
    public let finalSetTiebreak: TiebreakFormat
    /// When `true`, if sets are tied at `setsToWin - 1`, the deciding set is played directly as a
    /// match tiebreak of `finalSetTiebreak` length (e.g., 10-point USTA super-tiebreak).
    /// When `false`, the deciding set is played normally to 6-6, then resolved by `finalSetTiebreak`.
    public let finalSetIsMatchTiebreak: Bool
    public let initialServer: PlayerSide

    public init(
        setsToWin: Int = 2,
        useAdvantageScoring: Bool = true,
        standardSetTiebreak: TiebreakFormat = .sevenPoint,
        finalSetTiebreak: TiebreakFormat = .sevenPoint,
        finalSetIsMatchTiebreak: Bool = false,
        initialServer: PlayerSide = .me
    ) {
        self.sportIdentifier = "tennis"
        self.setsToWin = min(max(setsToWin, 1), 3)
        self.useAdvantageScoring = useAdvantageScoring
        self.standardSetTiebreak = standardSetTiebreak
        self.finalSetTiebreak = finalSetTiebreak
        self.finalSetIsMatchTiebreak = finalSetIsMatchTiebreak
        self.initialServer = initialServer
    }

    public static let standardBestOfThree = TennisScoringConfig(
        setsToWin: 2,
        useAdvantageScoring: true,
        standardSetTiebreak: .sevenPoint,
        finalSetTiebreak: .sevenPoint,
        finalSetIsMatchTiebreak: false,
        initialServer: .me
    )

    public static let singleSet = TennisScoringConfig(
        setsToWin: 1,
        useAdvantageScoring: true,
        standardSetTiebreak: .sevenPoint,
        finalSetTiebreak: .sevenPoint,
        finalSetIsMatchTiebreak: false,
        initialServer: .me
    )

    public static let noAdBestOfThree = TennisScoringConfig(
        setsToWin: 2,
        useAdvantageScoring: false,
        standardSetTiebreak: .sevenPoint,
        finalSetTiebreak: .tenPoint,
        finalSetIsMatchTiebreak: true,
        initialServer: .me
    )

    public static let bestOfFive = TennisScoringConfig(
        setsToWin: 3,
        useAdvantageScoring: true,
        standardSetTiebreak: .sevenPoint,
        finalSetTiebreak: .tenPoint,
        finalSetIsMatchTiebreak: false,
        initialServer: .me
    )
}
