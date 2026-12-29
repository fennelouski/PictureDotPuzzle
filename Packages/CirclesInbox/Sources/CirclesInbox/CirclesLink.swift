import Foundation

/// Builds and strictly parses the app's `circles://` links.
public enum CirclesLink {
    /// The app's custom URL scheme.
    public static let scheme = "circles"
    /// Longest web link accepted, in UTF-8 bytes.
    public static let maxLinkLength = 2048

    /// Opens the app on whatever is waiting in the shared inbox (`circles://inbox`).
    public static let inbox = URL(string: "circles://inbox")!

    /// What a valid link asks the app to do.
    public enum Action: Equatable, Sendable {
        /// Show the items waiting in the shared inbox.
        case openInbox
        /// Download this http or https URL and use it as the picture.
        case importRemote(URL)
        /// Start the photo pack with this id.
        case play(pack: String)
    }

    /// A link asking the app to import a remote picture (`circles://open?url=<percent-encoded>`).
    public static func importLink(_ remote: URL) -> URL {
        let value = remote.absoluteString.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        return URL(string: "\(scheme)://open?url=\(value)") ?? inbox
    }

    /// Reads a link, returning nil for anything that is not exactly one of the known forms.
    public static func parse(_ url: URL) -> Action? {
        guard url.absoluteString.utf8.count <= 4 * maxLinkLength,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == scheme,
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/"
        else { return nil }
        let query = parts.queryItems ?? []
        switch parts.host?.lowercased() {
        case "inbox":
            return query.isEmpty ? .openInbox : nil
        case "open":
            // Strict parsing: a decoded value holding spaces, newlines or other invalid characters is refused.
            guard query.count == 1, query[0].name == "url", let value = query[0].value,
                  let remote = URL(string: value, encodingInvalidCharacters: false),
                  isWebLink(remote)
            else { return nil }
            return .importRemote(remote)
        case "play":
            guard query.count == 1, query[0].name == "pack", let pack = query[0].value,
                  (1...40).contains(pack.count), pack.allSatisfy(packCharacters.contains)
            else { return nil }
            return .play(pack: pack)
        default:
            return nil
        }
    }

    /// True for an http or https URL with a host that is no longer than `maxLinkLength`.
    public static func isWebLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.user == nil, parts.password == nil,
              let host = url.host(percentEncoded: false), !host.isEmpty,
              host.rangeOfCharacter(from: forbiddenInHost) == nil
        else { return false }
        return url.absoluteString.utf8.count <= maxLinkLength
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
    private static let packCharacters = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
    /// No reachable host holds these, but a percent-encoded one can decode to them and mislead whoever reads it.
    private static let forbiddenInHost = CharacterSet.whitespacesAndNewlines
        .union(.controlCharacters)
        .union(CharacterSet(charactersIn: "/\\?#@%"))
}
