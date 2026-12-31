import Foundation

/// One emoji the guessing game can ask about.
public struct EmojiEntry: Sendable, Hashable, Codable {
    public let emoji: String
    public let name: String
    public let category: String

    /// Keep the original name and category stable for seeded play and equality.
    public var localizedName: String {
        NSLocalizedString("emoji." + emoji, value: name, comment: "Emoji answer and VoiceOver name")
    }

    public init(emoji: String, name: String, category: String) {
        self.emoji = emoji
        self.name = name
        self.category = category
    }
}

/// Emoji and names for the guessing game. Unicode 13 or earlier, no flags, skin tones or people.
public enum EmojiBank {
    /// Category ids in display order.
    public static let categories: [String] = source.map(\.category)

    /// Every entry, grouped by category. Reordering or adding entries changes what a seed or a day produces.
    public static let all: [EmojiEntry] = source.flatMap { category, items in
        pairs(items).map { EmojiEntry(emoji: $0.0, name: $0.1, category: category) }
    }

    /// One round of the game: the answer for `index` plus `choices` shuffled options that include it.
    /// Deterministic for a seed. Answers do not repeat until the whole bank has been used.
    /// Distractors are distinct and share the answer's category.
    public static func round(seed: UInt64, index: Int, choices: Int = 4) -> (answer: EmojiEntry, options: [EmojiEntry]) {
        let index = max(0, index)
        // Each pass through the bank gets its own order.
        var order = SplitMix64(seed: seed &+ UInt64(index / all.count) &* 0x9E37_79B9_7F4A_7C15)
        let answer = order.shuffled(all)[index % all.count]
        var rng = SplitMix64(seed: seed ^ (UInt64(index) &+ 1) &* 0xD1B5_4A32_D192_ED03)
        let others = rng.shuffled(all.filter { $0.category == answer.category && $0 != answer })
        return (answer, rng.shuffled([answer] + others.prefix(max(0, choices - 1))))
    }

    /// The five entries of the day, each from a different category. Everyone whose local date matches gets
    /// the same five. Only the calendar's time zone is used, so non-Gregorian calendars agree too.
    public static func daily(date: Date, calendar: Calendar) -> [EmojiEntry] {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let day = gregorian.dateComponents([.year, .month, .day], from: date)
        var rng = SplitMix64(seed: UInt64(bitPattern: Int64((day.year ?? 0) &* 10_000 &+ (day.month ?? 0) &* 100 &+ (day.day ?? 0))))
        var used = Set<String>(), picks: [EmojiEntry] = []
        for entry in rng.shuffled(all) where picks.count < 5 && used.insert(entry.category).inserted {
            picks.append(entry)
        }
        return picks
    }

    /// Splits "emoji Name|emoji Name" into pairs.
    static func pairs(_ list: String) -> [(String, String)] {
        list.split(separator: "|").compactMap { item in
            let parts = item.split(separator: " ", maxSplits: 1)
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }
    }

    private static let source: [(category: String, items: String)] = [
        ("animals", "🐶 Dog|🐱 Cat|🐭 Mouse|🐹 Hamster|🐰 Rabbit|🦊 Fox|🐻 Bear|🐼 Panda|🐨 Koala|🐯 Tiger|🦁 Lion|🐮 Cow|🐷 Pig|🐸 Frog|🐵 Monkey|🐔 Chicken|🐧 Penguin|🦆 Duck|🦉 Owl|🦜 Parrot|🦩 Flamingo|🦋 Butterfly|🐝 Bee|🐞 Ladybug|🐢 Turtle|🐙 Octopus|🐠 Tropical fish|🐬 Dolphin|🐳 Whale|🦈 Shark|🐘 Elephant|🦒 Giraffe|🦓 Zebra|🦔 Hedgehog|🦥 Sloth|🦦 Otter|🐌 Snail|🦀 Crab"),
        ("food", "🍎 Apple|🍐 Pear|🍊 Orange|🍋 Lemon|🍌 Banana|🍉 Watermelon|🍇 Grapes|🍓 Strawberry|🍒 Cherries|🍑 Peach|🍍 Pineapple|🥝 Kiwi|🥑 Avocado|🍅 Tomato|🥕 Carrot|🌽 Corn|🥦 Broccoli|🍞 Bread|🧀 Cheese|🥚 Egg|🥞 Pancakes|🍔 Burger|🍟 Fries|🍕 Pizza|🌭 Hot dog|🌮 Taco|🍣 Sushi|🍩 Doughnut|🍪 Cookie|🎂 Birthday cake|🧁 Cupcake|🍦 Ice cream|🍫 Chocolate bar|🍿 Popcorn|🥨 Pretzel|🥥 Coconut|🥭 Mango"),
        ("nature", "🌵 Cactus|🌲 Evergreen tree|🌳 Leafy tree|🌴 Palm tree|🌱 Seedling|🌿 Herb|🍀 Four-leaf clover|🍁 Maple leaf|🍂 Fallen leaves|🌷 Tulip|🌹 Rose|🌻 Sunflower|🌸 Cherry blossom|🌼 Daisy|🌺 Hibiscus|💐 Bouquet|🍄 Mushroom|🌰 Chestnut|🐚 Seashell|🌊 Wave|🌋 Volcano|🏔️ Snowy mountain|🏝️ Desert island|🔥 Fire|💧 Droplet|🌙 Crescent moon|🌕 Full moon|⭐ Star|🌍 Earth|🪐 Ringed planet"),
        ("objects", "⌚ Watch|📱 Phone|💻 Laptop|⌨️ Keyboard|📷 Camera|📺 Television|📻 Radio|⏰ Alarm clock|💡 Light bulb|🔦 Flashlight|🕯️ Candle|📚 Books|✏️ Pencil|✂️ Scissors|📎 Paperclip|🔑 Key|🔒 Lock|🔨 Hammer|🧲 Magnet|🔭 Telescope|🔬 Microscope|🎁 Gift|🎈 Balloon|🎸 Guitar|🎹 Piano keys|🥁 Drum|🎺 Trumpet|🎻 Violin|🎧 Headphones|👑 Crown|💎 Gem|🧸 Teddy bear|🧩 Puzzle piece|🎲 Dice|☎️ Telephone|🧭 Compass|👓 Glasses|🎒 Backpack|🔔 Bell|🎩 Top hat"),
        ("travel", "🚗 Car|🚕 Taxi|🚌 Bus|🏎️ Race car|🚓 Police car|🚑 Ambulance|🚒 Fire engine|🚚 Delivery truck|🚜 Tractor|🚲 Bicycle|🛵 Scooter|🏍️ Motorcycle|🚂 Steam train|🚇 Subway|🚁 Helicopter|✈️ Airplane|🚀 Rocket|🛸 Flying saucer|⛵ Sailboat|🚤 Speedboat|🚢 Ship|⚓ Anchor|🗺️ World map|🧳 Suitcase|🗽 Statue of Liberty|🗼 Tokyo Tower|🏰 Castle|🎡 Ferris wheel|🎢 Roller coaster|⛺ Tent|🚦 Traffic light|⛽ Fuel pump|🛶 Canoe|🚠 Cable car"),
        ("sports", "⚽ Soccer ball|🏀 Basketball|🏈 Football|⚾ Baseball|🥎 Softball|🎾 Tennis ball|🏐 Volleyball|🏉 Rugby ball|🥏 Flying disc|🎱 Pool ball|🏓 Ping pong|🏸 Badminton|🏒 Ice hockey|🏑 Field hockey|🥍 Lacrosse|🏏 Cricket|⛳ Golf flag|🏹 Bow and arrow|🎣 Fishing rod|🥊 Boxing glove|🥋 Martial arts uniform|⛸️ Ice skate|🎿 Skis|🛷 Sled|🥌 Curling stone|🎯 Bullseye|🏆 Trophy|🥇 Gold medal|🎳 Bowling|🛹 Skateboard|🥅 Goal net"),
        ("weather", "☀️ Sun|⛅ Sun behind cloud|☁️ Cloud|🌧️ Rain cloud|⛈️ Thunderstorm|🌩️ Lightning cloud|🌨️ Snow cloud|🌦️ Sun and rain|❄️ Snowflake|⛄ Snowman|🌈 Rainbow|🌪️ Tornado|🌫️ Fog|☔ Umbrella in rain|⚡ Lightning bolt|🌡️ Thermometer|🌀 Cyclone|🌬️ Wind face|☂️ Umbrella|💨 Gust of wind|🌂 Closed umbrella"),
    ]
}
