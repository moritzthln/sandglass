import Foundation

/// One line of the debt ledger: a password skipped for money, or money handed over.
///
/// The ledger is what "Open without the password" costs. Nothing is charged anywhere: the line
/// says what is owed to whoever holds the password, and they are paid by hand.
public struct DebtEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// A group's password was skipped for its price.
        case bypass
        /// The holder of the password marked this much as paid.
        case settled
    }

    public var id: String
    public var ts: Date
    public var kind: Kind
    /// The group a bypass opened; `nil` for a payment.
    public var groupID: String?
    /// What the group was called at the time, so the history still reads after a rename.
    public var groupName: String?
    public var euros: Int

    public init(
        id: String = UUID().uuidString, ts: Date, kind: Kind, groupID: String? = nil,
        groupName: String? = nil, euros: Int
    ) {
        self.id = id
        self.ts = ts
        self.kind = kind
        self.groupID = groupID
        self.groupName = groupName
        self.euros = euros
    }
}

/// Everything the ledger file holds, read back.
public struct DebtLedger: Equatable, Sendable {
    public static let fileName = "debts.jsonl"

    public var entries: [DebtEntry]
    /// Lines that could not be read. Counted rather than dropped quietly: a ledger that lost a
    /// line would show less than is owed, and the screen says so instead.
    public var unreadableLines: Int

    public init(entries: [DebtEntry] = [], unreadableLines: Int = 0) {
        self.entries = entries
        self.unreadableLines = unreadableLines
    }

    /// Bypasses minus payments. Never below zero: paying ahead buys no free bypasses later.
    public var balance: Int {
        var owed = 0
        for entry in entries.sorted(by: { $0.ts < $1.ts }) {
            switch entry.kind {
            case .bypass: owed += entry.euros
            case .settled: owed = max(0, owed - entry.euros)
            }
        }
        return owed
    }

    /// Everything ever charged, paid or not.
    public var totalCharged: Int {
        entries.filter { $0.kind == .bypass }.reduce(0) { $0 + $1.euros }
    }

    /// Reads the file's lines, one entry each. A line this build cannot read is counted.
    public static func parse(_ data: Data) -> DebtLedger {
        var ledger = DebtLedger()
        for line in data.split(separator: 0x0A) where !line.allSatisfy({ $0 == 0x20 || $0 == 0x0D }) {
            if let entry = try? SandglassJSON.decoder.decode(DebtEntry.self, from: Data(line)) {
                ledger.entries.append(entry)
            } else {
                ledger.unreadableLines += 1
            }
        }
        return ledger
    }
}

/// The ledger file in Sandglass's directory: appended to, never rewritten.
///
/// **Writing fails loudly.** An entry is written and flushed to disk before the open it pays
/// for, and a write that fails opens nothing — a bypass that was not written down would be free.
public struct DebtBook: Sendable {
    public let url: URL

    public init(directory: URL) {
        url = directory.appendingPathComponent(DebtLedger.fileName)
    }

    public func load() -> DebtLedger {
        guard let data = try? Data(contentsOf: url) else { return DebtLedger() }
        return DebtLedger.parse(data)
    }

    public func append(_ entry: DebtEntry) throws {
        var line = try SandglassJSON.compactEncoder.encode(entry)
        line.append(0x0A)
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            guard fm.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
        try handle.synchronize()
    }
}
