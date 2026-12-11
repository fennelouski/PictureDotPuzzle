import CirclesContent
import XCTest
@testable import FeatureGuess

final class GuessGameTests: XCTestCase {
    private let a = EmojiEntry(emoji: "🐶", name: "Dog", category: "animals")
    private let b = EmojiEntry(emoji: "🐱", name: "Cat", category: "animals")

    func testSplitsCostFourDownToTheFloor() {
        var round = GuessRound(answer: a, options: [a, b])
        XCTAssertEqual(round.potential, 1000)
        round.split(10)
        XCTAssertEqual(round.potential, 960)
        round.split(10_000)
        XCTAssertEqual(round.potential, 100)
    }

    func testWrongGuessCosts150DownToZeroAndCountsOnce() {
        var round = GuessRound(answer: a, options: [a, b])
        XCTAssertFalse(round.guess(b))
        XCTAssertFalse(round.guess(b))
        XCTAssertEqual(round.potential, 850)
        round.split(10_000)
        XCTAssertEqual(round.potential, 0)
    }

    func testRightGuessLocksTheScore() {
        var round = GuessRound(answer: a, options: [a, b])
        round.split(25)
        XCTAssertTrue(round.guess(a))
        round.split(50)
        round.guess(b)
        XCTAssertEqual(round.earned, 900)
        XCTAssertEqual(round.potential, 900)
    }

    func testGameTotalsAndEnds() {
        var game = GuessGame.quick(seed: 7)
        XCTAssertEqual(game.rounds.count, 5)
        game.split(5)
        XCTAssertTrue(game.guess(game.current.answer))
        game.advance()
        game.advance() // skipped round scores nothing
        XCTAssertEqual(game.total, 980)
        for _ in 0..<5 { game.advance() }
        XCTAssertTrue(game.isOver)
        XCTAssertEqual(game.index, 5)
    }

    func testDailyIsDeterministicWithFourSameCategoryOptions() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let game = GuessGame.daily(date: date, calendar: calendar)
        XCTAssertEqual(game, GuessGame.daily(date: date.addingTimeInterval(60), calendar: calendar))
        XCTAssertNotEqual(game.rounds.map(\.answer), GuessGame.daily(date: date.addingTimeInterval(86_400 * 3), calendar: calendar).rounds.map(\.answer))
        XCTAssertEqual(game.rounds.count, 5)
        for round in game.rounds {
            XCTAssertEqual(Set(round.options).count, 4)
            XCTAssertTrue(round.options.contains(round.answer))
            XCTAssertTrue(round.options.allSatisfy { $0.category == round.answer.category })
        }
    }

    func testQuickPlayIsDeterministicPerSeed() {
        XCTAssertEqual(GuessGame.quick(seed: 42), GuessGame.quick(seed: 42))
        XCTAssertNotEqual(GuessGame.quick(seed: 42).rounds.map(\.answer), GuessGame.quick(seed: 43).rounds.map(\.answer))
    }
}
