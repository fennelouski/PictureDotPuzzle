import CoreText
import Foundation

/// Run in a separate process per language so Foundation loads each real .lproj.
@main enum LocalizationSmoke {
    static func main() throws {
        let language = CommandLine.arguments[1]
        let app = Bundle.main
        let ext = Bundle(path: CommandLine.arguments[2])!
        func check(_ okay: Bool, _ detail: String) {
            if !okay {
                FileHandle.standardError.write(Data("error: \(language) · \(detail)\n".utf8))
                exit(1)
            }
        }
        let locales = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3]))
        let matrix = try JSONSerialization.jsonObject(with: locales) as! [String: Any]
        let storeLanguages = matrix["storeToApp"] as! [String: String]
        for (tag, expected) in storeLanguages where expected == language {
            let matches = Bundle.preferredLocalizations(from: app.localizations, forPreferences: [tag])
            check(matches.first == expected, "\(tag) maps to \(matches) instead of \(expected)")
        }
        for bundle in [app, ext] {
            check(bundle.preferredLocalizations.first == language,
                  "Foundation chose \(bundle.preferredLocalizations) in \(bundle.bundleURL.lastPathComponent)")
            for name in ["Localizable", "InfoPlist"] {
                let path = bundle.resourceURL!.appendingPathComponent("\(language).lproj/\(name).strings")
                let data = try Data(contentsOf: path)
                let pairs = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: String]
                for (key, expected) in pairs {
                    let found = bundle.localizedString(forKey: key, value: "MISSING", table: name)
                    check(found == expected, "\(name) lookup failed for \(key)")
                }
            }
        }
        // A compact 320-point window, at the default type size. Leave space
        // for control padding and gutters. Actual device QA also checks AX sizes.
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 17, language as CFString)!
        func width(_ key: String) -> Double {
            let text = app.localizedString(forKey: key, value: nil, table: nil)
            let line = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font
            ])
            return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(line), nil, nil, nil)
        }
        for (title, action) in [("Share", "Done"), ("Settings", "Done"), ("Camera", "Close"),
                                ("Link", "Cancel"), ("Emoji", "Cancel"), ("Video", "Cancel")] {
            let total = width(title) + width(action)
            check(total <= 256, "\(title) and \(action) occupy \(total) points")
        }
        for key in ["Play", "Continue", "Finish", "Export", "Next picture"] {
            check(width(key) <= 240, "\(key) exceeds the primary action width")
        }
        for n in [0, 1, 2, 3, 4, 5, 10, 11, 12, 20, 21, 22, 101, 102, 103, 1_000_000] {
            let values = [
                CirclesText.pictures(n), CirclesText.points(n), CirclesText.unopened(n),
                String.localizedStringWithFormat(NSLocalizedString("Found %lld faces", comment: ""), Int64(n)),
                String.localizedStringWithFormat(NSLocalizedString("%lld years ago today", comment: ""), Int64(n))
            ]
            for text in values {
                check(!text.isEmpty && !text.contains("%") && !text.contains("(null)"), "Plural \(n) · \(text)")
                if n > 2 || !["he", "ar"].contains(language) {
                    let digits = text.compactMap { $0.wholeNumberValue }.map(String.init).joined()
                    check(digits == String(n), "Lost count \(n) in \(text)")
                }
            }
        }
        let position = CirclesText.position(3, 17)
        check(position.contains(3.formatted()) && position.contains(17.formatted()), position)
        let title = "🍎 100% %@"
        let message = String.localizedStringWithFormat(
            NSLocalizedString("%@ and its saved reveal will be removed from Circles.", comment: ""), title)
        check(message.contains(title), "Picture title was changed")
        let coords = String.localizedStringWithFormat(
            NSLocalizedString("%1$@° %2$@, %3$@° %4$@", comment: ""), "12", "A", "34", "B")
        check(["12", "A", "34", "B"].allSatisfy(coords.contains), coords)
        if language == "ar" { check(CirclesText.pictures(2) == "صورتان", "Dual") }
        if language == "ru" { check(CirclesText.points(21).hasSuffix("очко"), "Singular after 21") }
        if language == "sl" { check(CirclesText.points(102).hasSuffix("točki"), "Dual after 102") }
        print("PASS \(language) · \(String(localized: "Play")) · \(position) · \(CirclesText.pictures(2))")
    }
}
