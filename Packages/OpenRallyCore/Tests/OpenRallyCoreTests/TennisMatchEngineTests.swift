import Foundation
import Testing
@testable import OpenRallyCore

@Suite("TennisMatchEngine")
struct TennisMatchEngineTests {
    @Test("Standard game progression, deuce/ad loop, and server rotation")
    func standardDeuceAndServerRotation() {
        var engine = TennisMatchEngine(config: .standardBestOfThree)
        #expect(engine.snapshot.server == .me)
        #expect(engine.snapshot.mePointDisplay == "0")
        #expect(engine.snapshot.opponentPointDisplay == "0")

        // 15-0, 30-0, 40-0
        engine.scorePoint(for: .me)
        #expect(engine.snapshot.gameScoreString == "15-0")
        engine.scorePoint(for: .me)
        #expect(engine.snapshot.gameScoreString == "30-0")
        engine.scorePoint(for: .me)
        #expect(engine.snapshot.gameScoreString == "40-0")

        // Opponent fights back to Deuce (40-40)
        engine.scorePoint(for: .opponent)
        engine.scorePoint(for: .opponent)
        engine.scorePoint(for: .opponent)
        #expect(engine.snapshot.isDeuce)
        #expect(engine.snapshot.gameScoreString == "DEUCE")

        // Ad-Me -> back to Deuce -> Ad-Opp -> Opponent breaks serve
        engine.scorePoint(for: .me)
        #expect(engine.snapshot.mePointDisplay == "AD")
        #expect(engine.snapshot.opponentPointDisplay == "40")

        engine.scorePoint(for: .opponent)
        #expect(engine.snapshot.isDeuce)

        engine.scorePoint(for: .opponent)
        #expect(engine.snapshot.opponentPointDisplay == "AD")

        let afterBreak = engine.scorePoint(for: .opponent)
        #expect(afterBreak.currentSetMeGames == 0)
        #expect(afterBreak.currentSetOpponentGames == 1)
        #expect(afterBreak.mePointDisplay == "0")
        #expect(afterBreak.opponentPointDisplay == "0")
        #expect(afterBreak.server == .opponent)
    }

    @Test("No-Ad sudden death point at 40-40")
    func noAdSuddenDeath() {
        let config = TennisScoringConfig(
            setsToWin: 1,
            useAdvantageScoring: false,
            initialServer: .me
        )
        var engine = TennisMatchEngine(config: config)

        for _ in 0..<3 { engine.scorePoint(for: .me) }
        for _ in 0..<3 { engine.scorePoint(for: .opponent) }

        #expect(engine.snapshot.isSuddenDeathPoint)
        #expect(engine.snapshot.gameScoreString == "DECIDING PT")

        let afterDeciding = engine.scorePoint(for: .me)
        #expect(afterDeciding.currentSetMeGames == 1)
        #expect(afterDeciding.currentSetOpponentGames == 0)
        #expect(afterDeciding.server == .opponent)
    }

    @Test("6-6 tiebreak with ITF server rotation, win-by-2, and next-set server swap")
    func tiebreakAndServerRotation() {
        var engine = TennisMatchEngine(config: .standardBestOfThree)

        func winGame(_ side: PlayerSide) {
            for _ in 0..<4 {
                engine.scorePoint(for: side)
            }
        }

        // Alternate holds to 6-6 (12 games played, so server returns to .me to start tiebreak).
        for _ in 0..<6 {
            winGame(.me)
            winGame(.opponent)
        }

        #expect(engine.snapshot.currentSetMeGames == 6)
        #expect(engine.snapshot.currentSetOpponentGames == 6)
        #expect(engine.snapshot.isInTiebreak)
        #expect(engine.snapshot.server == .me) // Point 1 server

        // Point 1 -> server switches to opponent for points 2 & 3
        engine.scorePoint(for: .me) // 1-0
        #expect(engine.snapshot.server == .opponent)
        engine.scorePoint(for: .opponent) // 1-1
        #expect(engine.snapshot.server == .opponent)

        // After 3rd point -> switches back to .me for points 4 & 5
        engine.scorePoint(for: .me) // 2-1
        #expect(engine.snapshot.server == .me)
        engine.scorePoint(for: .opponent) // 2-2
        #expect(engine.snapshot.server == .me)

        // After 5th point -> switches to .opponent
        engine.scorePoint(for: .me) // 3-2
        #expect(engine.snapshot.server == .opponent)

        // Push to 6-6 in tiebreak (win-by-2 required)
        for _ in 0..<3 { engine.scorePoint(for: .me) } // 6-2
        for _ in 0..<4 { engine.scorePoint(for: .opponent) } // 6-6
        #expect(engine.snapshot.isInTiebreak)
        #expect(engine.snapshot.gameScoreString == "TB 6-6")

        // 7-6 still active, 8-6 wins the set 7-6(6)
        engine.scorePoint(for: .me) // 7-6
        #expect(engine.snapshot.isInTiebreak)

        let afterSet = engine.scorePoint(for: .me) // 8-6
        #expect(!afterSet.isInTiebreak)
        #expect(afterSet.meSetsWon == 1)
        #expect(afterSet.completedSets.count == 1)
        #expect(afterSet.completedSets[0].meGames == 7)
        #expect(afterSet.completedSets[0].opponentGames == 6)
        #expect(afterSet.completedSets[0].formatted == "7-6(6)")
        // Receiver at start of tiebreak (.opponent) must serve first in set 2.
        #expect(afterSet.server == .opponent)
    }

    @Test("Final set 10-point match tiebreak and multi-step undo across match completion")
    func finalSetMatchTiebreakAndUndo() {
        var engine = TennisMatchEngine(config: .noAdBestOfThree)

        func winSet(_ side: PlayerSide) {
            for _ in 0..<24 {
                engine.scorePoint(for: side)
            }
        }

        winSet(.me)       // 1-0 sets
        winSet(.opponent) // 1-1 sets -> enters 10-pt match tiebreak!

        #expect(engine.snapshot.isInTiebreak)
        #expect(engine.snapshot.isMatchTiebreak)
        #expect(engine.snapshot.compactWatchLine.contains("MTB 0-0"))

        for _ in 0..<9 { engine.scorePoint(for: .me) }
        #expect(!engine.isMatchComplete)

        let winningSnapshot = engine.scorePoint(for: .me) // 10-0
        #expect(engine.isMatchComplete)
        #expect(winningSnapshot.winner == .me)
        #expect(winningSnapshot.meSetsWon == 2)

        // Scoring after completion is a no-op.
        let countBefore = winningSnapshot.totalPointsPlayed
        let afterExtra = engine.scorePoint(for: .opponent)
        #expect(afterExtra.totalPointsPlayed == countBefore)

        // Multi-step undo reverts match completion cleanly back into tiebreak!
        let undone1 = engine.undo()
        #expect(undone1 != nil)
        #expect(undone1?.winner == nil)
        #expect(undone1?.isMatchTiebreak == true)
        #expect(undone1?.mePointDisplay == "9")

        // Undo back to start of match
        while engine.canUndo {
            _ = engine.undo()
        }
        #expect(engine.snapshot.totalPointsPlayed == 0)
        #expect(engine.snapshot.meSetsWon == 0)
        #expect(engine.snapshot.opponentSetsWon == 0)
        #expect(engine.undo() == nil)
    }
}
