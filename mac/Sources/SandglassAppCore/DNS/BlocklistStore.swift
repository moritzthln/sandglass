import Foundation
import SandglassCore

/// The downloaded lists on disk: fetched from their authors, kept as they came, refreshed once a
/// day, and read from disk at launch so the filter blocks from its first second without waiting
/// for the network.
public actor BlocklistStore {
    /// One list to keep: an id for its file, and where it comes from.
    public struct Source: Equatable, Sendable {
        public let id: String
        public let url: String

        public init(id: String, url: String) {
            self.id = id
            self.url = url
        }
    }

    /// What is known about one list right now, for the settings page.
    public struct Entry: Equatable, Sendable {
        public var domains: Int
        public var updatedAt: Date?
        public var problem: String?
    }

    public static let refreshInterval: TimeInterval = 24 * 60 * 60
    /// A list larger than this is not a blocklist anyone meant to add; it is refused rather than
    /// read into memory.
    public static let maximumBytes = 64 * 1024 * 1024

    private let directory: URL
    private let session: URLSession
    private(set) var entries: [String: Entry] = [:]

    public init(directory: URL) {
        self.directory = directory.appendingPathComponent("DNS/lists", isDirectory: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        session = URLSession(configuration: configuration)
    }

    /// The sources a setting asks for: the ticked catalogue lists, then the user's own by
    /// address, each under a stable id.
    public static func sources(for settings: DNSFilterSettings) -> [Source] {
        let catalogue = settings.lists.compactMap(DNSBlocklist.entry(id:)).map {
            Source(id: $0.id, url: $0.url)
        }
        let custom = settings.customListURLs.map { url in
            Source(id: customID(for: url), url: url)
        }
        return catalogue + custom
    }

    /// `custom-` and a short, stable hash of the address — a file name that says where it came
    /// from without being the address.
    public static func customID(for url: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in url.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return "custom-" + String(hash, radix: 16)
    }

    private func file(for source: Source) -> URL {
        directory.appendingPathComponent(source.id + ".txt")
    }

    /// The text kept for a list, or nil when it has never been downloaded.
    public func cachedText(for source: Source) -> String? {
        guard let data = try? Data(contentsOf: file(for: source)) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public func modificationDate(for source: Source) -> Date? {
        let values = try? file(for: source).resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate
    }

    /// Whether a list is due: never fetched, or fetched longer ago than a day.
    public func isDue(_ source: Source, now: Date) -> Bool {
        guard let fetched = modificationDate(for: source) else { return true }
        return now.timeIntervalSince(fetched) >= Self.refreshInterval
    }

    /// Downloads one list and keeps it. Answers the text, or throws and keeps what was there —
    /// a failed refresh never empties a list that was blocking.
    public func download(_ source: Source) async throws -> String {
        guard let url = URL(string: source.url), url.scheme == "https" else {
            throw BlocklistError.badAddress
        }
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw BlocklistError.status(status) }
        guard data.count <= Self.maximumBytes else { throw BlocklistError.tooLarge }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file(for: source), options: .atomic)
        return String(decoding: data, as: UTF8.self)
    }

    public func record(_ id: String, _ entry: Entry) {
        entries[id] = entry
    }

    public func entry(_ id: String) -> Entry? { entries[id] }

    /// Removes the files of lists no setting asks for any more.
    public func prune(keeping sources: [Source]) {
        let keep = Set(sources.map { $0.id + ".txt" })
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in files where !keep.contains(name) && name.hasSuffix(".txt") {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            entries[String(name.dropLast(4))] = nil
        }
    }
}

public enum BlocklistError: Error, Equatable, LocalizedError {
    case badAddress
    case status(Int)
    case tooLarge

    public var errorDescription: String? {
        switch self {
        case .badAddress: return "Not an https address."
        case .status(let code): return "The server answered \(code)."
        case .tooLarge: return "Larger than 64 MB."
        }
    }
}
