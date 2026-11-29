import Foundation

/// What a cached answer is filed under.
public struct DNSCacheKey: Hashable, Sendable {
    public let name: String
    public let type: UInt16
    public let qclass: UInt16

    public init(name: String, type: UInt16, qclass: UInt16) {
        self.name = name.lowercased()
        self.type = type
        self.qclass = qclass
    }

    public init(_ query: DNSQuery) {
        self.init(name: query.name, type: query.type, qclass: query.qclass)
    }
}

/// Recent upstream answers, so most queries never leave the Mac.
///
/// A value type owned by the one actor that runs the server, so it needs no locks. Time is
/// passed in rather than read here, which keeps expiry deterministic under test and lets the
/// server use whichever clock it trusts.
///
/// TTL policy:
/// - Positive answers live for their smallest TTL clamped to `minimumTTL...maximumTTL`. The
///   floor (300 s by default) trades a little freshness for far fewer upstream requests: CDNs
///   hand out TTLs of 20 to 60 seconds that would otherwise send nearly every page load out.
/// - Negative answers (NXDOMAIN, NODATA) live for the RFC 2308 SOA value clamped to 60...3600,
///   or 300 s without an SOA.
/// - SERVFAIL, REFUSED and other failures are not cached: they are usually transient, and a
///   cached failure would outlast its cause. Truncated answers are not cached either.
public struct DNSCache: Sendable {
    public let capacity: Int
    public let minimumTTL: UInt32
    public let maximumTTL: UInt32

    private struct Entry: Sendable {
        /// ID zeroed; TTLs already clamped to what the entry lives for.
        let response: DNSResponse
        let insertedAt: Date
        let ttl: UInt32
    }

    private var entries: [DNSCacheKey: Entry] = [:]

    public init(capacity: Int = 20_000, minimumTTL: UInt32 = 300, maximumTTL: UInt32 = 86_400) {
        self.capacity = max(1, capacity)
        self.minimumTTL = min(minimumTTL, maximumTTL)
        self.maximumTTL = maximumTTL
    }

    public var count: Int { entries.count }

    public mutating func removeAll() { entries.removeAll() }

    /// Keeps `response` as the answer to `query`, if it is the kind of answer worth keeping.
    public mutating func store(_ response: DNSResponse, for query: DNSQuery, now: Date) {
        guard !response.isTruncated,
              response.responseCode == DNSResponseCode.noError || response.responseCode == DNSResponseCode.nameError
        else { return }
        let key = DNSCacheKey(query)
        let ttl: UInt32
        let stored: DNSResponse
        if response.isNegative {
            ttl = response.soaNegativeTTL.map { min(max($0, 60), 3600) } ?? 300
            stored = response.withTTLsClamped(min: min(60, ttl), max: ttl)
        } else {
            ttl = min(max(response.minimumTTL ?? minimumTTL, minimumTTL), maximumTTL)
            stored = response.withTTLsClamped(min: ttl, max: maximumTTL)
        }
        if entries[key] == nil, entries.count >= capacity { makeRoom(now: now) }
        entries[key] = Entry(response: stored.withID(0), insertedAt: now, ttl: ttl)
    }

    /// The cached answer to `query` as it should go out now: the query's ID, TTLs reduced by
    /// the time spent in the cache (never below 1). `nil` when there is none or it expired.
    ///
    /// A `now` before the entry was stored means the clock went backwards; the entry's age is
    /// then unknown, so it counts as expired rather than living on for an unknown time.
    public func lookup(_ query: DNSQuery, now: Date) -> [UInt8]? {
        guard let entry = entries[DNSCacheKey(query)] else { return nil }
        let elapsed = now.timeIntervalSince(entry.insertedAt)
        guard elapsed >= 0, elapsed < Double(entry.ttl) else { return nil }
        return entry.response.withTTLsDecremented(by: UInt32(elapsed)).withID(query.id).bytes
    }

    /// Frees space for one more entry: expired entries first, and if that is not enough the
    /// oldest tenth, so a flood of unique names costs one sort per few thousand inserts rather
    /// than a scan per insert.
    private mutating func makeRoom(now: Date) {
        entries = entries.filter { _, entry in
            let elapsed = now.timeIntervalSince(entry.insertedAt)
            return elapsed >= 0 && elapsed < Double(entry.ttl)
        }
        guard entries.count >= capacity else { return }
        let dropCount = max(1, capacity / 10)
        let oldest = entries.sorted { $0.value.insertedAt < $1.value.insertedAt }.prefix(dropCount)
        for (key, _) in oldest { entries.removeValue(forKey: key) }
    }
}
