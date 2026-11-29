import Foundation

/// What a downloaded list said: the domains it blocks, the domains it explicitly allows
/// (adblock `@@` exceptions), and how many lines carried something that was not understood.
public struct DomainListContents: Sendable, Equatable {
    public var blocked: [String]
    public var allowed: [String]
    /// Lines that were neither blank, nor a comment, nor a usable entry: a path rule, an
    /// adblock rule with options, an IP, a malformed name. Shown so a list in an unsupported
    /// format is noticed instead of silently blocking nothing.
    public var rejectedLineCount: Int

    public init(blocked: [String] = [], allowed: [String] = [], rejectedLineCount: Int = 0) {
        self.blocked = blocked
        self.allowed = allowed
        self.rejectedLineCount = rejectedLineCount
    }
}

/// Reads the formats public block lists are published in.
///
/// One parser takes all of them, line by line, because the popular lists mix them freely and
/// a user pasting a URL should not have to know which one it is:
///
/// - plain domains, `example.com`, optionally `*.example.com` (the same thing here, since every
///   entry covers its subdomains anyway);
/// - hosts files, `0.0.0.0 example.com` or `127.0.0.1 a.com b.com`, skipping the loopback names
///   every hosts file starts with;
/// - adblock network rules, `||example.com^` blocks and `@@||example.com^` allows. Rules with
///   `$` options are about request types or third-party contexts that DNS cannot see, so
///   applying them to the whole domain would block more than the list meant; they are rejected.
public enum DomainList {
    private static let hostsNamesToSkip: Set<String> = [
        "localhost", "localhost.localdomain", "local", "broadcasthost", "0.0.0.0",
        "ip6-localhost", "ip6-loopback", "ip6-localnet", "ip6-mcastprefix",
        "ip6-allnodes", "ip6-allrouters", "ip6-allhosts",
    ]

    public static func parse(_ text: String) -> DomainListContents {
        var contents = DomainListContents()
        var text = text
        text.withUTF8 { buffer in
            var start = 0
            if buffer.count >= 3, buffer[0] == 0xEF, buffer[1] == 0xBB, buffer[2] == 0xBF { start = 3 }
            var lineStart = start
            for index in start...buffer.count where index == buffer.count || buffer[index] == 0x0A {
                parseLine(Array(buffer[lineStart..<index]), into: &contents)
                lineStart = index + 1
            }
        }
        return contents
    }

    private static func parseLine(_ raw: [UInt8], into contents: inout DomainListContents) {
        let line = trimmed(raw[...])
        guard let first = line.first else { return }
        // `#` and `!` start comments in hosts and adblock files; `[Adblock Plus 2.0]` is a header.
        if first == UInt8(ascii: "#") || first == UInt8(ascii: "!") || first == UInt8(ascii: "[") { return }
        if line.starts(with: Array("@@||".utf8)) {
            if let domain = adblockDomain(line.dropFirst(4)) { contents.allowed.append(domain) } else { contents.rejectedLineCount += 1 }
            return
        }
        if line.starts(with: Array("||".utf8)) {
            if let domain = adblockDomain(line.dropFirst(2)) { contents.blocked.append(domain) } else { contents.rejectedLineCount += 1 }
            return
        }
        var body = line
        if let hash = body.firstIndex(of: UInt8(ascii: "#")) { body = trimmed(body[body.startIndex..<hash]) }
        let tokens = body.split(whereSeparator: { $0 == 0x20 || $0 == 0x09 })
        guard !tokens.isEmpty else { return }
        if tokens.count == 1 {
            var token = tokens[0]
            if token.starts(with: Array("*.".utf8)) { token = token.dropFirst(2) }
            if let domain = normalizedDomain(token) { contents.blocked.append(domain) } else { contents.rejectedLineCount += 1 }
            return
        }
        guard isAddress(tokens[0]) else { contents.rejectedLineCount += 1; return }
        var foundAny = false
        var rejectedAny = false
        for token in tokens.dropFirst() {
            if hostsNamesToSkip.contains(String(decoding: token.map(DNSWire.lowercased), as: UTF8.self)) { continue }
            if let domain = normalizedDomain(token) { contents.blocked.append(domain); foundAny = true } else { rejectedAny = true }
        }
        if rejectedAny && !foundAny { contents.rejectedLineCount += 1 }
    }

    /// The domain of `example.com^` (what follows `||`), or `nil` for anything with options,
    /// a path, or a wildcard. A `$` with nothing after it is harmless and allowed.
    private static func adblockDomain(_ rest: ArraySlice<UInt8>) -> String? {
        var rest = rest
        if let dollar = rest.firstIndex(of: UInt8(ascii: "$")) {
            guard dollar == rest.index(before: rest.endIndex) else { return nil }
            rest = rest[rest.startIndex..<dollar]
        }
        if let caret = rest.firstIndex(of: UInt8(ascii: "^")) {
            guard caret == rest.index(before: rest.endIndex) else { return nil }
            rest = rest[rest.startIndex..<caret]
        }
        return normalizedDomain(rest)
    }

    /// The first token of a hosts line: an IPv4 address (digits and dots) or anything with a
    /// colon (IPv6). Loose on purpose: the names after it are what gets validated.
    private static func isAddress(_ token: ArraySlice<UInt8>) -> Bool {
        token.contains(UInt8(ascii: ":"))
            || (token.contains(UInt8(ascii: ".")) && token.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || $0 == DNSWire.dot })
    }

    private static func trimmed(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        let isSpace: (UInt8) -> Bool = { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D || $0 == 0x0B || $0 == 0x0C }
        guard let first = bytes.firstIndex(where: { !isSpace($0) }),
              let last = bytes.lastIndex(where: { !isSpace($0) }) else { return bytes[bytes.startIndex..<bytes.startIndex] }
        return bytes[first...last]
    }

    /// A block-list entry as the filter stores it, or `nil` when it is not a domain.
    ///
    /// Lowercased, trailing dot removed. Labels are 1 to 63 bytes of `a-z`, `0-9`, `-` (not at
    /// either end) and `_`, which is not valid in hostnames but appears in real lists for
    /// service names and is harmless to match. At least two labels: a bare TLD on a list is
    /// almost always a mistake and would block a whole country. The last label may not be all
    /// digits, which rejects IPv4 addresses (DNS never asks about those).
    public static func normalizedDomain<C: Collection>(_ text: C) -> String? where C.Element == UInt8 {
        var bytes = text.map(DNSWire.lowercased)
        if bytes.last == DNSWire.dot { bytes.removeLast() }
        guard (1...253).contains(bytes.count) else { return nil }
        let labels = bytes.split(separator: DNSWire.dot, omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return nil }
        for label in labels {
            guard (1...63).contains(label.count),
                  label.first != UInt8(ascii: "-"), label.last != UInt8(ascii: "-"),
                  label.allSatisfy(isNameByte) else { return nil }
        }
        if let last = labels.last, last.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func normalizedDomain(_ text: String) -> String? { normalizedDomain(Array(text.utf8)) }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39) || byte == 0x2D || byte == 0x5F
    }
}

/// A set of domains small enough to hold several million entries.
///
/// Each domain is stored only as a 64-bit FNV-1a hash of its lowercased bytes, in one sorted
/// array: eight bytes per entry instead of a String's forty or more, binary search instead of
/// hashing, and nothing for the allocator to fragment. FNV-1a is used rather than `Hasher`
/// because `Hasher` is seeded per process, and these sets are worth caching between launches.
///
/// The price is a false positive when two domains hash alike. With a few million entries
/// against 2⁶⁴ values that is roughly one in a trillion per lookup — far below the error rate
/// of the lists themselves.
public struct DomainSet: Sendable, Equatable {
    /// Sorted, without duplicates.
    public let hashes: [UInt64]

    public static let empty = DomainSet(sortedUniqueHashes: [])

    /// Builds the set from domains as written; they are lowercased and lose a trailing dot,
    /// but are otherwise taken as given (run list text through `DomainList.parse` first).
    public init<S: Sequence>(_ domains: S) where S.Element == String {
        var hashes = domains.map(Self.stableHash)
        hashes.sort()
        self.init(sortedUniqueHashes: Self.deduplicated(hashes))
    }

    /// The union of several sets, by merging their sorted arrays in linear passes.
    public init(merging sets: [DomainSet]) {
        var level = sets.map(\.hashes)
        while level.count > 1 {
            var next: [[UInt64]] = []
            for index in stride(from: 0, to: level.count, by: 2) {
                next.append(index + 1 < level.count ? Self.merge(level[index], level[index + 1]) : level[index])
            }
            level = next
        }
        self.init(sortedUniqueHashes: level.first ?? [])
    }

    /// Takes hashes that are already sorted and unique, as from a stored copy of `hashes`.
    public init(sortedUniqueHashes: [UInt64]) {
        self.hashes = sortedUniqueHashes
    }

    public var count: Int { hashes.count }
    public var isEmpty: Bool { hashes.isEmpty }

    public func union(_ other: DomainSet) -> DomainSet {
        DomainSet(sortedUniqueHashes: Self.merge(hashes, other.hashes))
    }

    /// Whether this exact name is in the set.
    public func contains(exactly name: String) -> Bool {
        var name = name
        return name.withUTF8 { buffer in
            let end = buffer.last == DNSWire.dot ? buffer.count - 1 : buffer.count
            return containsHash(Self.hash(buffer, from: 0, to: end))
        }
    }

    /// Whether the name or one of its parent domains is in the set: `a.b.example.com` matches
    /// an entry `example.com`, `notexample.com` does not.
    ///
    /// The walk up stops before the last label, so an entry `com` never swallows every `.com`
    /// name; it still matches a query for `com` itself.
    public func matches(_ name: String) -> Bool {
        guard !hashes.isEmpty else { return false }
        var name = name
        return name.withUTF8 { buffer in
            let end = buffer.last == DNSWire.dot ? buffer.count - 1 : buffer.count
            if containsHash(Self.hash(buffer, from: 0, to: end)) { return true }
            var lastDot = end - 1
            while lastDot >= 0, buffer[lastDot] != DNSWire.dot { lastDot -= 1 }
            guard lastDot > 0 else { return false }
            for index in 0..<lastDot where buffer[index] == DNSWire.dot {
                if containsHash(Self.hash(buffer, from: index + 1, to: end)) { return true }
            }
            return false
        }
    }

    private func containsHash(_ value: UInt64) -> Bool {
        var low = 0
        var high = hashes.count
        while low < high {
            let middle = (low + high) / 2
            if hashes[middle] < value { low = middle + 1 } else { high = middle }
        }
        return low < hashes.count && hashes[low] == value
    }

    /// FNV-1a 64 over the ASCII-lowercased UTF-8 bytes, without a trailing dot. Stable across
    /// launches and machines, so stored sets stay valid.
    public static func stableHash(_ name: String) -> UInt64 {
        var name = name
        return name.withUTF8 { buffer in
            hash(buffer, from: 0, to: buffer.last == DNSWire.dot ? buffer.count - 1 : buffer.count)
        }
    }

    private static func hash(_ buffer: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int) -> UInt64 {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        var index = start
        while index < end {
            value ^= UInt64(DNSWire.lowercased(buffer[index]))
            value = value &* 0x0000_0100_0000_01B3
            index += 1
        }
        return value
    }

    private static func deduplicated(_ sorted: [UInt64]) -> [UInt64] {
        var out: [UInt64] = []
        out.reserveCapacity(sorted.count)
        for value in sorted where out.last != value { out.append(value) }
        return out
    }

    private static func merge(_ left: [UInt64], _ right: [UInt64]) -> [UInt64] {
        var out: [UInt64] = []
        out.reserveCapacity(left.count + right.count)
        var i = 0
        var j = 0
        while i < left.count || j < right.count {
            let value: UInt64
            if j == right.count || (i < left.count && left[i] <= right[j]) {
                value = left[i]; i += 1
            } else {
                value = right[j]; j += 1
            }
            if out.last != value { out.append(value) }
        }
        return out
    }
}
