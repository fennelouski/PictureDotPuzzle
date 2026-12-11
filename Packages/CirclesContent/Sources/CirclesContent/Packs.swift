import CoreGraphics
import Foundation

/// One picture in a journey: an emoji or a built-in artwork.
public struct PackItem: Sendable, Hashable, Identifiable, Codable {
    /// Where the picture comes from.
    public enum Kind: Sendable, Hashable, Codable {
        /// An emoji string, drawn on an automatic backdrop.
        case emoji(String)
        /// A `SampleArt` id.
        case sample(String)
    }

    /// Stable and content-based ("emoji:🦜", "sample:sunset"), so the same picture has the same id in every pack.
    public let id: String
    public let title: String
    public let kind: Kind

    public init(id: String, title: String, kind: Kind) {
        self.id = id
        self.title = title
        self.kind = kind
    }
}

/// A themed chain of pictures for journey mode.
public struct JourneyPack: Sendable, Hashable, Identifiable, Codable {
    public let id: String
    public let title: String
    public let subtitle: String
    /// SF Symbol name.
    public let symbolName: String
    public let items: [PackItem]

    public init(id: String, title: String, subtitle: String, symbolName: String, items: [PackItem]) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.items = items
    }
}

/// The journeys that ship with the app.
public enum BuiltInPacks {
    public static let all: [JourneyPack] = [
        pack("animal-parade", "Animal parade", "Ten friendly faces", "pawprint.fill",
             "🦁 Lion|🐘 Elephant|🦒 Giraffe|🦓 Zebra|🐼 Panda|🦊 Fox|🐧 Penguin|🦜 Parrot|🐢 Turtle|🐙 Octopus"),
        pack("fruit-stand", "Fruit stand", "Fresh and colorful", "carrot.fill",
             "🍎 Apple|🍊 Orange|🍋 Lemon|🍌 Banana|🍉 Watermelon|🍇 Grapes|🍓 Strawberry|🍒 Cherries|🍍 Pineapple|🥝 Kiwi"),
        pack("deep-space", "Deep space", "Rockets, moons and a ringed planet", "moon.stars.fill",
             "🚀 Rocket|🛸 Flying saucer|🪐 Ringed planet|🌍 Earth|🌕 Full moon|⭐ Star|☄️ Comet|🌌 Milky Way|sample:planet"),
        pack("weather-report", "Weather report", "Sun, storms and snow", "cloud.sun.fill",
             "☀️ Sun|⛅ Sun behind cloud|🌧️ Rain cloud|⛈️ Thunderstorm|🌈 Rainbow|❄️ Snowflake|🌪️ Tornado|⛄ Snowman|sample:rainbow"),
        pack("garden", "Garden", "Flowers and their visitors", "leaf.fill",
             "🌷 Tulip|🌻 Sunflower|🌹 Rose|🌸 Cherry blossom|🍄 Mushroom|🦋 Butterfly|🐝 Bee|🐞 Ladybug|🌱 Seedling|sample:flower"),
        pack("on-the-road", "On the road", "Wheels, wings and sails", "car.fill",
             "🚗 Car|🚌 Bus|🚲 Bicycle|🚂 Steam train|✈️ Airplane|⛵ Sailboat|🚁 Helicopter|🏍️ Motorcycle|sample:balloon"),
        pack("game-night", "Game night", "Roll, aim and play", "gamecontroller.fill",
             "🎲 Dice|🧩 Puzzle piece|🎯 Bullseye|🎮 Game controller|🕹️ Joystick|♟️ Chess pawn|🃏 Joker|🎳 Bowling|🎱 Pool ball"),
        pack("color-fields", "Color fields", "Abstract art drawn in code", "paintpalette.fill",
             "sample:rings|sample:terrazzo|sample:bubbles|sample:opart|sample:aurora|sample:sunset|sample:ridges|sample:waves"),
        pack("snack-time", "Snack time", "Pizza, popcorn and sweets", "fork.knife",
             "🍕 Pizza|🍔 Burger|🌮 Taco|🍩 Doughnut|🍪 Cookie|🍦 Ice cream|🍿 Popcorn|🥨 Pretzel|🧁 Cupcake"),
        pack("under-the-sea", "Under the sea", "Fins, shells and waves", "water.waves",
             "🐙 Octopus|🐠 Tropical fish|🐬 Dolphin|🐳 Whale|🦈 Shark|🦀 Crab|🐚 Seashell|🌊 Wave|sample:waves"),
        pack("music-box", "Music box", "Six instruments", "music.note",
             "🎸 Guitar|🎹 Piano keys|🥁 Drum|🎺 Trumpet|🎻 Violin|🎧 Headphones"),
        pack("great-outdoors", "Great outdoors", "Peaks, pines and campfires", "mountain.2.fill",
             "🏔️ Snowy mountain|🌲 Evergreen tree|⛺ Tent|🔥 Fire|🌵 Cactus|🌋 Volcano|sample:sunset|sample:ridges|sample:aurora"),
    ]

    /// Renders an item: emoji on an automatic backdrop, or the sample artwork. Nil for an unknown sample id.
    public static func image(for item: PackItem, pixelSize: CGSize) -> CGImage? {
        switch item.kind {
        case let .emoji(emoji): return EmojiRenderer.render(emoji: emoji, pixelSize: pixelSize, backdrop: .auto)
        case let .sample(id): return SampleArt.artwork(id: id)?.render(pixelSize: pixelSize)
        }
    }

    /// Builds a pack from "emoji Name" and "sample:id" entries separated by "|".
    private static func pack(_ id: String, _ title: String, _ subtitle: String, _ symbol: String, _ items: String) -> JourneyPack {
        JourneyPack(id: id, title: title, subtitle: subtitle, symbolName: symbol, items: items.split(separator: "|").map { entry in
            if entry.hasPrefix("sample:") {
                let sample = String(entry.dropFirst("sample:".count))
                return PackItem(id: String(entry), title: SampleArt.artwork(id: sample)?.title ?? sample, kind: .sample(sample))
            }
            let parts = entry.split(separator: " ", maxSplits: 1)
            return PackItem(id: "emoji:\(parts[0])", title: String(parts.last ?? ""), kind: .emoji(String(parts[0])))
        })
    }
}
