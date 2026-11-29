import Foundation

/// Responses the server makes itself, without asking anyone.
extension DNSResponse {
    /// REFUSED: the server will not answer this.
    public static func refused(for query: DNSQuery) -> DNSResponse {
        bare(for: query, responseCode: DNSResponseCode.refused)
    }

    /// NXDOMAIN: the name does not exist. This is what a blocked name gets, and what the
    /// canary domains (Private Relay, Firefox) must get for their fallback to engage.
    public static func nxdomain(for query: DNSQuery) -> DNSResponse {
        bare(for: query, responseCode: DNSResponseCode.nameError)
    }

    /// SERVFAIL: the upstream could not be reached or answered nonsense.
    public static func servfail(for query: DNSQuery) -> DNSResponse {
        bare(for: query, responseCode: DNSResponseCode.serverFailure)
    }

    /// The answer to a query whose name SafeSearch maps to `target` (`www.google.de` to
    /// `forcesafesearch.google.com`), built from the upstream's answer for `target`.
    ///
    /// The client asked about the original name, so the question stays the original and the
    /// answer leads with a CNAME from it to the target, followed by the upstream's records.
    /// Those are re-encoded with plain names: their compression pointers referred to offsets in
    /// the upstream packet, which mean nothing in this one. The response code is the
    /// upstream's, so a failed lookup of the target fails here too rather than looking empty.
    public static func safeSearchAnswer(for query: DNSQuery, target: String, upstream: DNSResponse) -> DNSResponse {
        let carried = upstream.answers.compactMap { $0.encoded() }
        let cnameTTL = upstream.answers.map(\.ttl).min() ?? upstream.minimumTTL ?? 300
        let cname = DNSRecord(
            name: query.name, type: DNSRecordType.cname, qclass: query.qclass, ttl: cnameTTL,
            data: .cname(target)
        ).encoded()
        var records: [[UInt8]] = []
        if let cname { records.append(cname) }
        records.append(contentsOf: carried)
        var out = header(for: query, responseCode: upstream.responseCode, answerCount: records.count)
        out.append(contentsOf: query.questionWire)
        for record in records { out.append(contentsOf: record) }
        return DNSResponse(built: out)
    }

    private static func bare(for query: DNSQuery, responseCode: UInt8) -> DNSResponse {
        var out = header(for: query, responseCode: responseCode, answerCount: 0)
        out.append(contentsOf: query.questionWire)
        return DNSResponse(built: out)
    }

    /// QR=1, opcode 0, RD copied from the query, RA=1 (this server does recurse, through its
    /// upstream), one question.
    private static func header(for query: DNSQuery, responseCode: UInt8, answerCount: Int) -> [UInt8] {
        var flags: UInt16 = 0x8000 | 0x0080 | UInt16(responseCode & 0x0F)
        if query.recursionDesired { flags |= 0x0100 }
        var out: [UInt8] = []
        DNSWire.append16(query.id, to: &out)
        DNSWire.append16(flags, to: &out)
        DNSWire.append16(1, to: &out)
        DNSWire.append16(UInt16(clamping: answerCount), to: &out)
        DNSWire.append16(0, to: &out)
        DNSWire.append16(0, to: &out)
        return out
    }
}
