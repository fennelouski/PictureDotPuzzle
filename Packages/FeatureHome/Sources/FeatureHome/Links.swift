import Foundation

/// The first web link in a piece of pasted or dropped text.
func firstWebLink(in text: String) -> URL? {
    let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    let matches = detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
    return matches.lazy.compactMap(\.url).first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
}
