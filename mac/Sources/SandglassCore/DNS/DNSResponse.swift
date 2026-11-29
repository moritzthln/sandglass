import Foundation

/// A DNS response, read just far enough to cache it, re-time it and pass it on.
///
/// The bytes are kept as they came and edited in place (ID, TTLs, flags), so whatever the
/// upstream sent that the filter does not understand (DNSSEC records, options, other types)
/// reaches the client unchanged.
public struct DNSResponse: Sendable, Equatable {
    public private(set) var bytes: [UInt8]
    private var records: [Entry]
    private var questionEnd: Int

    /// One resource record whose TTL is a real TTL, that is every record except OPT, whose
    /// "TTL" field carries EDNS flags.
    private struct Entry: Sendable, Equatable {
        enum Section: Sendable, Equatable { case answer, authority, additional }
        let section: Section
        let type: UInt16
        let ttlOffset: Int
        var ttl: UInt32
        /// Set for A, AAAA and CNAME records in the answer section.
        var decoded: DNSRecord?
        /// RFC 2308 §5: `min(SOA TTL, SOA MINIMUM)`, set for SOA records in the authority section.
        var negativeTTL: UInt32?
    }

    /// Parses a response. `nil` for a query (QR=0), a short header, or any record that runs
    /// past the end of the packet or holds an unreadable name.
    public init?(bytes: [UInt8]) {
        guard bytes.count >= DNSWire.headerLength,
              let flags = DNSWire.u16(bytes, 2), flags & 0x8000 != 0,
              let qdCount = DNSWire.u16(bytes, 4), let anCount = DNSWire.u16(bytes, 6),
              let nsCount = DNSWire.u16(bytes, 8), let arCount = DNSWire.u16(bytes, 10),
              let questionEnd = DNSWire.skipQuestions(bytes, count: Int(qdCount), from: DNSWire.headerLength)
        else { return nil }
        var position = questionEnd
        var records: [Entry] = []
        let sections: [(Entry.Section, Int)] = [
            (.answer, Int(anCount)), (.authority, Int(nsCount)), (.additional, Int(arCount)),
        ]
        for (section, count) in sections {
            for _ in 0..<count {
                guard let header = DNSWire.readRecord(bytes, at: position),
                      let entry = Self.entry(header, in: section, bytes: bytes) else { return nil }
                position = header.rdataEnd
                if header.type != DNSRecordType.opt { records.append(entry) }
            }
        }
        self.bytes = bytes
        self.records = records
        self.questionEnd = questionEnd
    }

    private static func entry(_ header: DNSWire.RecordHeader, in section: Entry.Section, bytes: [UInt8]) -> Entry? {
        var entry = Entry(section: section, type: header.type, ttlOffset: header.ttlOffset, ttl: header.ttl)
        let length = header.rdataEnd - header.rdataStart
        switch (section, header.type) {
        case (.answer, DNSRecordType.a), (.answer, DNSRecordType.aaaa), (.answer, DNSRecordType.cname):
            guard let name = DNSWire.nameString(header.labels) else { return nil }
            let data: DNSRecordData
            if header.type == DNSRecordType.cname {
                guard let (labels, end) = DNSWire.readName(bytes, at: header.rdataStart), end <= header.rdataEnd,
                      let target = DNSWire.nameString(labels) else { return nil }
                data = .cname(target)
            } else {
                guard length == (header.type == DNSRecordType.a ? 4 : 16) else { return nil }
                let address = Array(bytes[header.rdataStart..<header.rdataEnd])
                data = header.type == DNSRecordType.a ? .ipv4(address) : .ipv6(address)
            }
            entry.decoded = DNSRecord(name: name, type: header.type, qclass: header.qclass, ttl: header.ttl, data: data)
        case (.authority, DNSRecordType.soa):
            // MINIMUM is the last of the five fixed fields after the two names, so it sits in
            // the last four bytes of the data whatever the names compressed to.
            guard length >= 22, let minimum = DNSWire.u32(bytes, header.rdataEnd - 4) else { return nil }
            entry.negativeTTL = min(header.ttl, minimum)
        default:
            break
        }
        return entry
    }

    /// Used for packets this file built itself, which always parse. The fallback only keeps the
    /// type total: a builder bug then shows up as a response without records, never a crash.
    init(built bytes: [UInt8]) {
        if let parsed = DNSResponse(bytes: bytes) {
            self = parsed
        } else {
            self.bytes = bytes
            self.records = []
            self.questionEnd = min(bytes.count, DNSWire.headerLength)
        }
    }

    public var id: UInt16 { DNSWire.u16(bytes, 0) ?? 0 }
    public var responseCode: UInt8 { UInt8((DNSWire.u16(bytes, 2) ?? 0) & 0x000F) }
    public var isTruncated: Bool { (DNSWire.u16(bytes, 2) ?? 0) & 0x0200 != 0 }

    /// The A, AAAA and CNAME records of the answer section, in order.
    public var answers: [DNSRecord] { records.compactMap(\.decoded) }

    /// The TTL of every answer and authority record, in order.
    public var ttls: [UInt32] { records.filter { $0.section != .additional }.map(\.ttl) }

    /// No data for the question: NXDOMAIN, or NOERROR with an empty answer section (NODATA).
    public var isNegative: Bool {
        responseCode == DNSResponseCode.nameError
            || (responseCode == DNSResponseCode.noError && !records.contains { $0.section == .answer })
    }

    /// How long this response may be reused.
    ///
    /// For a negative answer with an SOA in the authority section, the RFC 2308 value
    /// `min(SOA TTL, SOA MINIMUM)`; otherwise the smallest TTL across the answer and authority
    /// sections. `nil` when there are no such records.
    public var minimumTTL: UInt32? {
        if isNegative, let soa = records.compactMap(\.negativeTTL).min() { return soa }
        return ttls.min()
    }

    /// The SOA-derived negative TTL, when the authority section carries an SOA.
    public var soaNegativeTTL: UInt32? { records.compactMap(\.negativeTTL).min() }

    public func withID(_ id: UInt16) -> DNSResponse {
        var copy = self
        DNSWire.set16(id, in: &copy.bytes, at: 0)
        return copy
    }

    /// Every TTL forced into `min...max`. Additional records are re-timed too: glue that
    /// outlived its answer would be just as stale.
    public func withTTLsClamped(min lower: UInt32, max upper: UInt32) -> DNSResponse {
        let upper = Swift.max(lower, upper)
        return withTTLs { Swift.min(Swift.max($0, lower), upper) }
    }

    /// Every TTL reduced by `seconds`, never below 1: a zero TTL tells some clients not to use
    /// the answer at all, and the cache only hands out entries that are still valid.
    public func withTTLsDecremented(by seconds: UInt32) -> DNSResponse {
        withTTLs { $0 > seconds ? Swift.max($0 - seconds, 1) : 1 }
    }

    private func withTTLs(_ transform: (UInt32) -> UInt32) -> DNSResponse {
        var copy = self
        for index in copy.records.indices {
            let ttl = transform(copy.records[index].ttl)
            copy.records[index].ttl = ttl
            copy.records[index].decoded?.ttl = ttl
            DNSWire.set32(ttl, in: &copy.bytes, at: copy.records[index].ttlOffset)
        }
        return copy
    }

    /// The response as it may go out over UDP to a client that accepts `limit` bytes: itself
    /// when it fits, else the header and question with TC=1 and no records, which tells the
    /// client to ask again over TCP (RFC 1035 §4.2.1, RFC 7766).
    public func truncated(forUDPLimit limit: Int) -> DNSResponse {
        guard bytes.count > limit else { return self }
        var out = Array(bytes[0..<questionEnd])
        DNSWire.set16((DNSWire.u16(out, 2) ?? 0) | 0x0200, in: &out, at: 2)
        for countOffset in [6, 8, 10] { DNSWire.set16(0, in: &out, at: countOffset) }
        return DNSResponse(built: out)
    }
}
