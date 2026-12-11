import Foundation

/// The App Group shared by the app and its share extension.
public enum CirclesAppGroup {
    /// The group identifier both targets list in their entitlements.
    public static let identifier = "group.com.nathanfennel.circlestothemax"
}

/// One thing waiting for the app: an image file in the inbox folder, or a web link.
public struct InboxItem: Codable, Sendable, Identifiable, Equatable {
    /// What the item carries.
    public enum Kind: Codable, Sendable, Equatable {
        /// An image stored in the inbox folder under this file name. Read it with `SharedInbox.data(for:)`.
        case image(filename: String)
        /// An http or https link for the app to download.
        case link(URL)
    }

    /// Unique per item. Also names the item's files.
    public let id: UUID
    /// When the item was added.
    public let date: Date
    /// The image or link.
    public let kind: Kind

    /// Makes an item. `SharedInbox.add` is the normal way to get one.
    public init(id: UUID = UUID(), date: Date = Date(), kind: Kind) {
        self.id = id
        self.date = date
        self.kind = kind
    }
}

/// Why `SharedInbox.add` refused an item.
public enum InboxError: Error, Equatable, Sendable {
    /// The image data was empty.
    case emptyImage
    /// The image is over `SharedInbox.maxImageBytes`.
    case imageTooLarge
    /// The link is not a usable http or https URL.
    case unsupportedLink
}

/// A folder of pending items that the share extension writes and the app reads.
///
/// Each item is its own image file plus a small JSON sidecar, both written atomically,
/// so two processes never share an index they could corrupt.
public struct SharedInbox: Sendable {
    /// Largest image accepted, in bytes.
    public static let maxImageBytes = 60 * 1024 * 1024
    /// Most items kept. Adding more drops the oldest.
    public static let maxItems = 50

    /// The folder holding the item files. Created on first add.
    public let directory: URL

    /// Uses `directory` as the inbox folder.
    public init(directory: URL) {
        self.directory = directory
    }

    /// The inbox in the App Group container, or nil when the container is unavailable.
    public static func appGroup() -> SharedInbox? {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: CirclesAppGroup.identifier
        ) else { return nil }
        let inbox = SharedInbox(directory: container.appendingPathComponent("Inbox", isDirectory: true))
        // A Mac or the Simulator can return a URL without the entitlement, so prove it is writable.
        do { try inbox.createDirectory() } catch { return nil }
        return inbox
    }

    /// The inbox in this process's own Application Support, for when the App Group is not provisioned.
    public static func fallback() -> SharedInbox {
        let manager = FileManager.default
        var base = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? manager.temporaryDirectory
        #if os(macOS) || targetEnvironment(macCatalyst)
        // An unsandboxed Mac process shares Application Support with every other app.
        base.appendPathComponent(Bundle.main.bundleIdentifier ?? "CirclesInbox", isDirectory: true)
        #endif
        return SharedInbox(directory: base.appendingPathComponent("Inbox", isDirectory: true))
    }

    /// The App Group inbox when available, otherwise the fallback.
    public static func preferred() -> SharedInbox {
        appGroup() ?? fallback()
    }

    /// Stores image bytes as they are. The extension is reduced to at most 5 letters or digits.
    @discardableResult
    public func add(imageData: Data, fileExtension: String) throws -> InboxItem {
        guard !imageData.isEmpty else { throw InboxError.emptyImage }
        guard imageData.count <= Self.maxImageBytes else { throw InboxError.imageTooLarge }
        let id = UUID()
        let filename = "\(id.uuidString).\(Self.sanitizedExtension(fileExtension))"
        try createDirectory()
        try imageData.write(to: directory.appendingPathComponent(filename), options: .atomic)
        return try store(InboxItem(id: id, kind: .image(filename: filename)))
    }

    /// Stores an http or https link.
    @discardableResult
    public func add(link: URL) throws -> InboxItem {
        guard CirclesLink.isWebLink(link) else { throw InboxError.unsupportedLink }
        try createDirectory()
        // Absolute, because that is how the sidecar encodes it: the returned item then equals the one read back.
        return try store(InboxItem(kind: .link(link.absoluteURL)))
    }

    /// Every valid item, oldest first.
    public func pending() -> [InboxItem] {
        fileNames().compactMap(item(named:)).sorted {
            ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString)
        }
    }

    /// The bytes of an image item. Nil for links and for missing or oversized files.
    public func data(for item: InboxItem) -> Data? {
        guard let url = imageURL(for: item),
              // Mapped, so the size check costs no memory and a big photo is paged in on demand.
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              !data.isEmpty, data.count <= Self.maxImageBytes
        else { return nil }
        return data
    }

    /// Deletes an item and its image file.
    public func remove(_ item: InboxItem) {
        let manager = FileManager.default
        try? manager.removeItem(at: directory.appendingPathComponent(Self.sidecarName(item.id)))
        if let image = imageURL(for: item) { try? manager.removeItem(at: image) }
    }

    /// Deletes everything in the inbox folder.
    public func removeAll() {
        for name in fileNames() {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// Deletes items older than `seconds`, plus stray files of that age (orphaned images, corrupt sidecars).
    public func prune(olderThan seconds: TimeInterval = 7 * 24 * 3600, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-seconds)
        var kept = Set<String>()
        for item in pending() {
            if item.date < cutoff {
                remove(item)
            } else {
                kept.insert(Self.sidecarName(item.id))
                if case .image(let filename) = item.kind { kept.insert(filename) }
            }
        }
        // Strays are judged by file age so an add in progress in the other process is left alone.
        for name in fileNames() where !kept.contains(name) {
            let url = directory.appendingPathComponent(name)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if (modified ?? .distantPast) < cutoff { try? FileManager.default.removeItem(at: url) }
        }
    }

    // MARK: - Files

    /// Longer than any sanitized image extension, so a sidecar can never collide with an image.
    private static let sidecarExtension = "inboxitem"
    private static let maxSidecarBytes = 16 * 1024

    private static func sidecarName(_ id: UUID) -> String {
        "\(id.uuidString).\(sidecarExtension)"
    }

    /// Lowercase ASCII letters and digits only, at most 5, or "img" when nothing is left.
    static func sanitizedExtension(_ raw: String) -> String {
        let clean = raw.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(5)
        return clean.isEmpty ? "img" : String(clean)
    }

    private func createDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func fileNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    /// Writes the sidecar that makes an item visible, then enforces the item cap.
    private func store(_ item: InboxItem) throws -> InboxItem {
        do {
            let sidecar = directory.appendingPathComponent(Self.sidecarName(item.id))
            try JSONEncoder().encode(item).write(to: sidecar, options: .atomic)
        } catch {
            remove(item) // never leave an image behind without its sidecar
            throw error
        }
        // The new item is never the one dropped, even if the clock moved back and it sorts as the oldest.
        for oldest in pending().filter({ $0.id != item.id }).dropLast(Self.maxItems - 1) { remove(oldest) }
        return item
    }

    /// Decodes one sidecar, rejecting anything `add` could not have written.
    private func item(named name: String) -> InboxItem? {
        guard name.hasSuffix("." + Self.sidecarExtension),
              let data = try? Data(contentsOf: directory.appendingPathComponent(name), options: .mappedIfSafe),
              data.count <= Self.maxSidecarBytes,
              let item = try? JSONDecoder().decode(InboxItem.self, from: data),
              name == Self.sidecarName(item.id)
        else { return nil }
        switch item.kind {
        case .image: return imageURL(for: item) == nil ? nil : item
        case .link(let url): return CirclesLink.isWebLink(url) ? item : nil
        }
    }

    /// The image file of an item, or nil unless its name is exactly `<id>.<sanitized extension>`.
    /// This is what keeps a forged file name from reaching outside the inbox folder.
    private func imageURL(for item: InboxItem) -> URL? {
        guard case .image(let filename) = item.kind else { return nil }
        let prefix = item.id.uuidString + "."
        guard filename.hasPrefix(prefix) else { return nil }
        let fileExtension = String(filename.dropFirst(prefix.count))
        guard fileExtension == Self.sanitizedExtension(fileExtension) else { return nil }
        return directory.appendingPathComponent(filename)
    }
}
