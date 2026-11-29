import Foundation

/// Record type numbers (RFC 1035 §3.2.2 and later RFCs) the filter refers to by name.
public enum DNSRecordType {
    public static let a: UInt16 = 1
    public static let ns: UInt16 = 2
    public static let cname: UInt16 = 5
    public static let soa: UInt16 = 6
    public static let ptr: UInt16 = 12
    public static let mx: UInt16 = 15
    public static let txt: UInt16 = 16
    public static let aaaa: UInt16 = 28
    public static let srv: UInt16 = 33
    public static let opt: UInt16 = 41
    public static let svcb: UInt16 = 64
    public static let https: UInt16 = 65
    public static let any: UInt16 = 255
}

/// Response codes (RFC 1035 §4.1.1). Only the four header bits; extended codes carried in an
/// OPT record are not read, because nothing the filter decides depends on them.
public enum DNSResponseCode {
    public static let noError: UInt8 = 0
    public static let formatError: UInt8 = 1
    public static let serverFailure: UInt8 = 2
    public static let nameError: UInt8 = 3
    public static let notImplemented: UInt8 = 4
    public static let refused: UInt8 = 5
}

/// The class almost every query asks for (Internet).
public let dnsClassIN: UInt16 = 1

/// One standard query, as a client on the Mac sent it.
///
/// Only the shape the filter can act on is accepted: a query (QR=0), the standard opcode, and
/// exactly one question. Anything else (notify, update, status, several questions) is not
/// something a stub resolver sends, and refusing to parse it means the server never acts on
/// a packet it does not understand.
public struct DNSQuery: Sendable, Equatable {
    public let id: UInt16
    /// Lowercased, without the trailing dot; the root is `""`.
    public let name: String
    public let type: UInt16
    public let qclass: UInt16
    public let recursionDesired: Bool
    /// The UDP payload size from an OPT record in the additional section, when the client
    /// sent one (RFC 6891). `nil` means a plain RFC 1035 client limited to 512 bytes.
    public let ednsUDPSize: Int?
    /// The question exactly as sent (name in its original case, uncompressed, then type and
    /// class), so answers echo it byte for byte. Resolvers that randomise the case of the name
    /// (the "0x20" trick) check that echo.
    public let questionWire: [UInt8]

    public init?(bytes: [UInt8]) {
        guard bytes.count >= DNSWire.headerLength,
              let id = DNSWire.u16(bytes, 0), let flags = DNSWire.u16(bytes, 2),
              let qdCount = DNSWire.u16(bytes, 4), let anCount = DNSWire.u16(bytes, 6),
              let nsCount = DNSWire.u16(bytes, 8), let arCount = DNSWire.u16(bytes, 10)
        else { return nil }
        guard flags & 0x8000 == 0, (flags >> 11) & 0xF == 0, qdCount == 1 else { return nil }
        guard let (labels, nameEnd) = DNSWire.readName(bytes, at: DNSWire.headerLength),
              let name = DNSWire.nameString(labels),
              let type = DNSWire.u16(bytes, nameEnd), let qclass = DNSWire.u16(bytes, nameEnd + 2)
        else { return nil }
        // Walk the remaining sections to find an OPT record. A query normally has no answer or
        // authority records, but skipping them keeps the walk honest if one does.
        var position = nameEnd + 4
        for _ in 0..<(Int(anCount) + Int(nsCount)) {
            guard let record = DNSWire.readRecord(bytes, at: position) else { return nil }
            position = record.rdataEnd
        }
        var ednsUDPSize: Int?
        for _ in 0..<Int(arCount) {
            guard let record = DNSWire.readRecord(bytes, at: position) else { return nil }
            if record.type == DNSRecordType.opt { ednsUDPSize = Int(record.qclass) }
            position = record.rdataEnd
        }
        var question = DNSWire.encodeLabels(labels)
        DNSWire.append16(type, to: &question)
        DNSWire.append16(qclass, to: &question)
        self.id = id
        self.name = name
        self.type = type
        self.qclass = qclass
        self.recursionDesired = flags & 0x0100 != 0
        self.ednsUDPSize = ednsUDPSize
        self.questionWire = question
    }

    /// The most a UDP answer to this query may carry: 512 bytes without EDNS (RFC 1035
    /// §4.2.1), else the client's advertised size, never below 512 (RFC 6891 §6.2.3) and capped
    /// at 4096 so a large claim cannot invite fragmented datagrams.
    public var udpResponseLimit: Int {
        guard let size = ednsUDPSize else { return 512 }
        return min(max(size, 512), 4096)
    }

    /// Encodes a standard query, for asking the upstream (the SafeSearch target, say) and for
    /// tests. `nil` when `name` is not a valid DNS name.
    public static func encode(
        id: UInt16, name: String, type: UInt16, qclass: UInt16 = dnsClassIN,
        recursionDesired: Bool = true, ednsUDPSize: Int? = nil
    ) -> [UInt8]? {
        guard let encodedName = DNSWire.encodeName(name) else { return nil }
        var out: [UInt8] = []
        DNSWire.append16(id, to: &out)
        DNSWire.append16(recursionDesired ? 0x0100 : 0, to: &out)
        DNSWire.append16(1, to: &out)
        DNSWire.append16(0, to: &out)
        DNSWire.append16(0, to: &out)
        DNSWire.append16(ednsUDPSize == nil ? 0 : 1, to: &out)
        out.append(contentsOf: encodedName)
        DNSWire.append16(type, to: &out)
        DNSWire.append16(qclass, to: &out)
        if let size = ednsUDPSize {
            out.append(0)  // root owner name
            DNSWire.append16(DNSRecordType.opt, to: &out)
            DNSWire.append16(UInt16(clamping: size), to: &out)
            DNSWire.append32(0, to: &out)  // extended rcode, version, flags
            DNSWire.append16(0, to: &out)  // no options
        }
        return out
    }
}

/// The data of an answer record the filter reads.
public enum DNSRecordData: Sendable, Equatable {
    /// Four address bytes.
    case ipv4([UInt8])
    /// Sixteen address bytes.
    case ipv6([UInt8])
    /// The decompressed target name, lowercased.
    case cname(String)
}

/// One decoded A, AAAA or CNAME answer record.
public struct DNSRecord: Sendable, Equatable {
    /// The owner name, decompressed and lowercased.
    public let name: String
    public let type: UInt16
    public let qclass: UInt16
    public var ttl: UInt32
    public let data: DNSRecordData

    public init(name: String, type: UInt16, qclass: UInt16 = dnsClassIN, ttl: UInt32, data: DNSRecordData) {
        self.name = name
        self.type = type
        self.qclass = qclass
        self.ttl = ttl
        self.data = data
    }

    /// Uncompressed wire form; `nil` when a name does not encode.
    func encoded() -> [UInt8]? {
        guard let owner = DNSWire.encodeName(name) else { return nil }
        let rdata: [UInt8]
        switch data {
        case .ipv4(let bytes), .ipv6(let bytes): rdata = bytes
        case .cname(let target):
            guard let encoded = DNSWire.encodeName(target) else { return nil }
            rdata = encoded
        }
        var out = owner
        DNSWire.append16(type, to: &out)
        DNSWire.append16(qclass, to: &out)
        DNSWire.append32(ttl, to: &out)
        DNSWire.append16(UInt16(rdata.count), to: &out)
        out.append(contentsOf: rdata)
        return out
    }
}
