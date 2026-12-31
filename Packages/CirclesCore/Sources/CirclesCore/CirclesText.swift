import Foundation

/// Resources live in the host app. Swift package tests run without an app bundle.
public enum CirclesText {
    public static func pictures(_ count: Int) -> String {
        String.localizedStringWithFormat(
            NSLocalizedString("%lld pictures", value: count == 1 ? "%lld picture" : "%lld pictures",
                              comment: "Pictures in a journey"), Int64(count))
    }

    public static func points(_ count: Int) -> String {
        String.localizedStringWithFormat(
            NSLocalizedString("%lld points", value: count == 1 ? "%lld point" : "%lld points",
                              comment: "Guess the emoji score"), Int64(count))
    }

    public static func unopened(_ count: Int) -> String {
        let fallback = count == 1 ? "%lld picture could not be opened." : "%lld pictures could not be opened."
        return String.localizedStringWithFormat(
            NSLocalizedString("%lld pictures could not be opened.", value: fallback,
                              comment: "Items that failed to import"), Int64(count))
    }

    public static func position(_ current: Int, _ total: Int) -> String {
        String.localizedStringWithFormat(
            NSLocalizedString("%1$@ of %2$@", comment: "Current position, then total"),
            current.formatted(), total.formatted())
    }

    public static func seconds(_ duration: Double) -> String {
        Duration.seconds(Int(duration.rounded())).formatted(.units(allowed: [.seconds], width: .wide))
    }
}
