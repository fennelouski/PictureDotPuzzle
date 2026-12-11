import CirclesContent
import Foundation

/// One emoji to name. Pure score rules, no UI.
public struct GuessRound: Equatable, Sendable {
    public static let startScore = 1000
    public static let splitCost = 4
    /// Splitting alone never takes a round below this.
    public static let splitFloor = 100
    public static let wrongCost = 150

    public let answer: EmojiEntry
    public let options: [EmojiEntry]
    public private(set) var splits = 0
    public private(set) var wrong: [EmojiEntry] = []
    /// The points locked in by the right guess. Nil until then.
    public private(set) var earned: Int?

    public init(answer: EmojiEntry, options: [EmojiEntry]) {
        self.answer = answer
        self.options = options
    }

    public var isSolved: Bool { earned != nil }

    /// What a right guess would score now.
    public var potential: Int {
        max(0, max(Self.splitFloor, Self.startScore - Self.splitCost * splits) - Self.wrongCost * wrong.count)
    }

    public mutating func split(_ count: Int = 1) {
        if !isSolved { splits += max(0, count) }
    }

    /// True when `entry` is the answer. A solved round and a repeated wrong guess change nothing.
    @discardableResult
    public mutating func guess(_ entry: EmojiEntry) -> Bool {
        guard !isSolved, !wrong.contains(entry) else { return false }
        if entry == answer {
            earned = potential
            return true
        }
        wrong.append(entry)
        return false
    }
}

/// Five rounds and a running total.
public struct GuessGame: Equatable, Sendable {
    public enum Mode: Sendable { case daily, quick }

    public static let roundCount = 5

    public let mode: Mode
    public private(set) var rounds: [GuessRound]
    public private(set) var index = 0

    /// The same five emoji and options for everyone on that local date.
    public static func daily(date: Date, calendar: Calendar) -> GuessGame {
        GuessGame(mode: .daily, rounds: EmojiBank.daily(date: date, calendar: calendar).map {
            GuessRound(answer: $0, options: options(for: $0))
        })
    }

    public static func quick(seed: UInt64) -> GuessGame {
        GuessGame(mode: .quick, rounds: (0..<roundCount).map {
            let round = EmojiBank.round(seed: seed, index: $0)
            return GuessRound(answer: round.answer, options: round.options)
        })
    }

    public var current: GuessRound { rounds[min(index, rounds.count - 1)] }
    public var isOver: Bool { index >= rounds.count }
    public var total: Int { rounds.reduce(0) { $0 + ($1.earned ?? 0) } }

    public mutating func split(_ count: Int) {
        if !isOver { rounds[index].split(count) }
    }

    @discardableResult
    public mutating func guess(_ entry: EmojiEntry) -> Bool {
        isOver ? false : rounds[index].guess(entry)
    }

    /// Moves to the next round. An unsolved round stays at no points.
    public mutating func advance() {
        if !isOver { index += 1 }
    }

    /// The answer plus three others from its category, in an order fixed by the answer alone.
    /// Own shuffle, not the standard library's, so the result never changes with the OS.
    static func options(for answer: EmojiEntry) -> [EmojiEntry] {
        var state = answer.emoji.unicodeScalars.reduce(UInt64(0xCBF2_9CE4_8422_2325)) { ($0 ^ UInt64($1.value)) &* 0x100_0000_01B3 }
        func shuffled(_ items: [EmojiEntry]) -> [EmojiEntry] {
            var items = items
            for i in stride(from: items.count - 1, to: 0, by: -1) {
                // SplitMix64
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                items.swapAt(i, Int((z ^ (z >> 31)) % UInt64(i + 1)))
            }
            return items
        }
        let others = shuffled(EmojiBank.all.filter { $0.category == answer.category && $0 != answer })
        return shuffled([answer] + others.prefix(3))
    }
}
