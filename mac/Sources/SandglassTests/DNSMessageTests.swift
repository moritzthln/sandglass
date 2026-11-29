import SandglassCore
import Foundation

/// The DNS wire format: queries in, responses re-timed and rebuilt, nothing a hostile packet
/// can crash or hang.
func runDNSMessageTests() {
    testAHandWrittenQueryIsRead()
    testEDNSSizesBecomeTheUDPLimit()
    testQueriesTheFilterCannotActOnAreRejected()
    testMalformedNamesAreRejectedWithoutLooping()
    testRandomBytesNeverCrash()
    testACompressedResponseIsRead()
    testTTLsAreRewrittenInPlace()
    testTheMinimumTTLFollowsRFC2308()
    testBuiltRefusalsEchoTheQuestion()
    testAnOversizedResponseIsTruncatedForUDP()
    testTheSafeSearchAnswerLeadsWithACNAME()
}

// MARK: - Packet helpers (shared with the cache tests)

/// A query as a client would send it, parsed back.
func dnsQuery(_ name: String, type: UInt16 = DNSRecordType.a, id: UInt16 = 0x1234, edns: Int? = nil) -> DNSQuery {
    DNSQuery(bytes: DNSQuery.encode(id: id, name: name, type: type, ednsUDPSize: edns)!)!
}

func wireName(_ name: String) -> [UInt8] {
    var out: [UInt8] = []
    for label in name.split(separator: ".") {
        out.append(UInt8(label.utf8.count))
        out.append(contentsOf: label.utf8)
    }
    return out + [0]
}

func be16(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
func be32(_ value: UInt32) -> [UInt8] { [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)] }

/// One resource record; `owner` is raw wire bytes, so a test can pass a pointer like `[0xC0, 0x0C]`.
func rr(_ owner: [UInt8], type: UInt16, ttl: UInt32, rdata: [UInt8], qclass: UInt16 = 1) -> [UInt8] {
    owner + be16(type) + be16(qclass) + be32(ttl) + be16(UInt16(rdata.count)) + rdata
}

/// A response with one question at offset 12, so `[0xC0, 0x0C]` points at the question name.
func craftedResponse(
    id: UInt16 = 0x2222, rcode: UInt8 = 0, question: String, type: UInt16 = DNSRecordType.a,
    answers: [[UInt8]] = [], authority: [[UInt8]] = [], additional: [[UInt8]] = []
) -> [UInt8] {
    var out = be16(id) + be16(0x8180 | UInt16(rcode)) + be16(1)
    out += be16(UInt16(answers.count)) + be16(UInt16(authority.count)) + be16(UInt16(additional.count))
    out += wireName(question) + be16(type) + be16(1)
    for record in answers + authority + additional { out += record }
    return out
}

let pointerToQuestion: [UInt8] = [0xC0, 0x0C]

/// Concatenation without one long `+` chain, which the type checker gives up on.
func joined(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }

/// An SOA record with the given TTL and MINIMUM, names compressed against the question.
func soaRecord(ttl: UInt32, minimum: UInt32) -> [UInt8] {
    let rdata = joined(
        [3], Array("ns1".utf8), pointerToQuestion, [4], Array("host".utf8), pointerToQuestion,
        be32(2026), be32(7200), be32(3600), be32(1_209_600), be32(minimum)
    )
    return rr(pointerToQuestion, type: DNSRecordType.soa, ttl: ttl, rdata: rdata)
}

/// SplitMix64: deterministic, so a fuzz failure reproduces.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - Queries

private func testAHandWrittenQueryIsRead() {
    let bytes = joined(
        [0xAB, 0xCD, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0],
        [3], Array("WWW".utf8), [7], Array("Example".utf8), [3], Array("COM".utf8), [0],
        [0, 28, 0, 1]
    )
    guard let query = DNSQuery(bytes: bytes) else { return failTest("a plain query parses") }
    expectEqual(query.id, 0xABCD, "the id is read")
    expectEqual(query.name, "www.example.com", "the name is lowercased, without a trailing dot")
    expectEqual(query.type, DNSRecordType.aaaa, "the type is read")
    expectEqual(query.qclass, 1, "the class is read")
    expect(query.recursionDesired, "RD is read")
    expectNil(query.ednsUDPSize, "no OPT record, no EDNS size")
    expectEqual(query.questionWire, Array(bytes[12...]), "the question is kept as sent, case and all")
    let root = DNSQuery(bytes: [0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 1])
    expectEqual(root?.name, "", "the root is the empty name")
    expectEqual(root?.recursionDesired, false, "RD off is read as off")
    expectEqual(dnsQuery("Mixed.Case.Org.").name, "mixed.case.org", "the encoder takes a trailing dot")
}

private func testEDNSSizesBecomeTheUDPLimit() {
    expectEqual(dnsQuery("a.com").udpResponseLimit, 512, "without EDNS the classic 512 bytes")
    expectEqual(dnsQuery("a.com", edns: 1232).ednsUDPSize, 1232, "the OPT record's class is the size")
    expectEqual(dnsQuery("a.com", edns: 1232).udpResponseLimit, 1232, "and it is the limit")
    expectEqual(dnsQuery("a.com", edns: 100).udpResponseLimit, 512, "never below 512")
    expectEqual(dnsQuery("a.com", edns: 65000).udpResponseLimit, 4096, "never above 4096")
}

private func testQueriesTheFilterCannotActOnAreRejected() {
    guard let valid = DNSQuery.encode(id: 7, name: "example.com", type: DNSRecordType.a) else {
        return failTest("the encoder builds a query")
    }
    expect(DNSQuery(bytes: valid) != nil, "the untouched query parses")
    var response = valid; response[2] |= 0x80
    expectNil(DNSQuery(bytes: response), "a response is not a query")
    var notify = valid; notify[2] |= 0x20
    expectNil(DNSQuery(bytes: notify), "opcode NOTIFY is not a standard query")
    var noQuestion = valid; noQuestion[5] = 0
    expectNil(DNSQuery(bytes: noQuestion), "no question")
    var twoQuestions = valid; twoQuestions[5] = 2
    expectNil(DNSQuery(bytes: twoQuestions), "two questions")
    expectNil(DNSQuery(bytes: Array(valid.prefix(11))), "a short header")
    expectNil(DNSQuery(bytes: Array(valid.dropLast(2))), "the class cut off")
    var phantomAdditional = valid; phantomAdditional[11] = 1
    expectNil(DNSQuery(bytes: phantomAdditional), "an additional record that is not there")
    expectNil(DNSQuery.encode(id: 1, name: "a..b", type: 1), "the encoder refuses an empty label")
    expectNil(DNSQuery.encode(id: 1, name: String(repeating: "a", count: 64) + ".com", type: 1), "and a 64-byte label")
}

private func testMalformedNamesAreRejectedWithoutLooping() {
    let header: [UInt8] = [0, 1, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]
    let tail: [UInt8] = [0, 1, 0, 1]
    expectNil(DNSQuery(bytes: header + [0xC0, 0x0C] + tail), "a pointer to itself")
    expectNil(DNSQuery(bytes: header + [1, 0x61, 0xC0, 0x0C] + tail), "a pointer back to its own start")
    expectNil(DNSQuery(bytes: header + [0xC0, 0x20] + tail + Array(repeating: 0, count: 40)), "a pointer forward")
    expectNil(DNSQuery(bytes: header + [0x40, 0x61] + tail), "the extended label type")
    expectNil(DNSQuery(bytes: header + [0x80, 0x61] + tail), "the reserved label type")
    expectNil(DNSQuery(bytes: header + [5, 0x61, 0x62]), "a label running off the end")
    expectNil(DNSQuery(bytes: header + [3, 0x61, 0x2E, 0x62, 0] + tail), "a label containing a dot")
    let long = (0..<5).flatMap { _ in [63] + Array(repeating: UInt8(ascii: "a"), count: 63) }
    expectNil(DNSQuery(bytes: header + long + [0] + tail), "a name over 255 bytes")
    // A response whose answer name points at a second pointer that points back at the first.
    var cycle = craftedResponse(question: "a.com")
    let first = cycle.count
    cycle += joined([0xC0, UInt8(first + 2), 0xC0, UInt8(first)], be16(1), be16(1), be32(60), be16(4), [1, 2, 3, 4])
    cycle[7] = 1
    expectNil(DNSResponse(bytes: cycle), "a two-pointer cycle, which needs a forward pointer")
    // A chain of honest backward pointers, each to the one before, stops at the hop cap.
    expectEqual(pointerChainResponse(hops: 30)?.answers.first?.name, "a.com", "thirty hops still resolve")
    expectNil(pointerChainResponse(hops: 100), "a hundred hops are refused")
}

private func testRandomBytesNeverCrash() {
    var random = SeededRandom(state: 2026)
    var parsed = 0
    for _ in 0..<20_000 {
        let length = Int.random(in: 0...80, using: &random)
        let bytes = (0..<length).map { _ in UInt8.random(in: 0...255, using: &random) }
        if DNSQuery(bytes: bytes) != nil { parsed += 1 }
        if let response = DNSResponse(bytes: bytes) {
            _ = response.withTTLsDecremented(by: 5).truncated(forUDPLimit: 40).minimumTTL
        }
    }
    let template = craftedResponse(
        question: "www.example.com",
        answers: [rr(pointerToQuestion, type: DNSRecordType.cname, ttl: 60, rdata: [3] + Array("cdn".utf8) + pointerToQuestion)],
        authority: [soaRecord(ttl: 300, minimum: 60)]
    )
    for _ in 0..<20_000 {
        var bytes = template
        for _ in 0..<Int.random(in: 1...4, using: &random) {
            bytes[Int.random(in: 0..<bytes.count, using: &random)] = UInt8.random(in: 0...255, using: &random)
        }
        if Bool.random(using: &random) { bytes = Array(bytes.prefix(Int.random(in: 0...bytes.count, using: &random))) }
        _ = DNSQuery(bytes: bytes)
        if let response = DNSResponse(bytes: bytes) {
            _ = response.withTTLsClamped(min: 1, max: 10).answers
        }
    }
    expect(parsed < 20_000, "40,000 random and mutated packets parse or fail without trapping")
}

/// A TXT record whose data is a chain of pointers, each to the previous, the first to the
/// question; then an A record owned by the last link.
private func pointerChainResponse(hops: Int) -> DNSResponse? {
    var bytes = craftedResponse(question: "a.com")
    bytes[7] = 2
    let rdataStart = bytes.count + 12
    var chain: [UInt8] = []
    var previous = 12
    for index in 0..<hops {
        chain += [0xC0 | UInt8(previous >> 8), UInt8(previous & 0xFF)]
        previous = rdataStart + 2 * index
    }
    bytes += rr(pointerToQuestion, type: DNSRecordType.txt, ttl: 60, rdata: chain)
    bytes += rr([0xC0 | UInt8(previous >> 8), UInt8(previous & 0xFF)], type: DNSRecordType.a, ttl: 60, rdata: [1, 2, 3, 4])
    return DNSResponse(bytes: bytes)
}

// MARK: - Responses

private func testACompressedResponseIsRead() {
    // www.example.com CNAME cdn.example.com (compressed against the question), then an A for it.
    let cnameData: [UInt8] = [3] + Array("cdn".utf8) + [0xC0, 16]
    let bytes = craftedResponse(
        id: 0x4242, question: "www.example.com",
        answers: [
            rr(pointerToQuestion, type: DNSRecordType.cname, ttl: 120, rdata: cnameData),
            rr([0xC0, 45], type: DNSRecordType.a, ttl: 30, rdata: [93, 184, 216, 34]),
        ]
    )
    guard let response = DNSResponse(bytes: bytes) else { return failTest("a compressed response parses") }
    expectEqual(response.id, 0x4242, "the id is read")
    expectEqual(response.responseCode, DNSResponseCode.noError, "NOERROR")
    expectEqual(response.ttls, [120, 30], "both TTLs are read")
    expectEqual(response.answers, [
        DNSRecord(name: "www.example.com", type: DNSRecordType.cname, ttl: 120, data: .cname("cdn.example.com")),
        DNSRecord(name: "cdn.example.com", type: DNSRecordType.a, ttl: 30, data: .ipv4([93, 184, 216, 34])),
    ], "names are decompressed, including a pointer into the CNAME's data")
    expectNil(DNSResponse(bytes: Array(bytes.dropLast())), "an A record one byte short is malformed")
    var query = bytes; query[2] &= 0x7F
    expectNil(DNSResponse(bytes: query), "a query is not a response")
}

private func testTTLsAreRewrittenInPlace() {
    let opt: [UInt8] = [0] + be16(DNSRecordType.opt) + be16(1232) + be32(0x0000_8000) + be16(0)
    let bytes = craftedResponse(
        question: "example.com",
        answers: [rr(pointerToQuestion, type: DNSRecordType.a, ttl: 30, rdata: [1, 2, 3, 4]),
                  rr(pointerToQuestion, type: DNSRecordType.a, ttl: 90_000, rdata: [1, 2, 3, 5])],
        additional: [opt]
    )
    guard let response = DNSResponse(bytes: bytes) else { return failTest("a response with OPT parses") }
    let clamped = response.withTTLsClamped(min: 300, max: 86_400)
    expectEqual(clamped.ttls, [300, 86_400], "TTLs are clamped")
    expectEqual(DNSResponse(bytes: clamped.bytes)?.ttls, [300, 86_400], "in the bytes, not just the struct")
    expectEqual(clamped.answers.map(\.ttl), [300, 86_400], "and in the decoded answers")
    expectEqual(Array(clamped.bytes.suffix(6).prefix(4)), be32(0x0000_8000), "the OPT flags are not a TTL and stay")
    expectEqual(response.withTTLsDecremented(by: 50).ttls, [1, 89_950], "decremented, never below 1")
    expectEqual(response.withID(0xBEEF).id, 0xBEEF, "the id is set")
    expectEqual(Array(response.withID(0xBEEF).bytes[2...]), Array(bytes[2...]), "and nothing else changes")
}

private func testTheMinimumTTLFollowsRFC2308() {
    let positive = DNSResponse(bytes: craftedResponse(
        question: "a.com",
        answers: [rr(pointerToQuestion, type: DNSRecordType.a, ttl: 600, rdata: [1, 1, 1, 1])],
        authority: [rr(pointerToQuestion, type: DNSRecordType.ns, ttl: 200, rdata: pointerToQuestion)]
    ))
    expectEqual(positive?.minimumTTL, 200, "the smallest TTL across answers and authority")
    expectEqual(positive?.isNegative, false, "an answer is not negative")
    let nxdomain = DNSResponse(bytes: craftedResponse(rcode: 3, question: "nope.com", authority: [soaRecord(ttl: 900, minimum: 60)]))
    expectEqual(nxdomain?.isNegative, true, "NXDOMAIN is negative")
    expectEqual(nxdomain?.minimumTTL, 60, "min(SOA TTL, SOA MINIMUM)")
    let nodata = DNSResponse(bytes: craftedResponse(question: "a.com", type: DNSRecordType.aaaa, authority: [soaRecord(ttl: 45, minimum: 3600)]))
    expectEqual(nodata?.isNegative, true, "NOERROR without answers is NODATA")
    expectEqual(nodata?.minimumTTL, 45, "the SOA's own TTL when it is smaller")
    expectNil(DNSResponse(bytes: craftedResponse(rcode: 3, question: "x.com"))?.minimumTTL, "no records, no TTL")
}

private func testBuiltRefusalsEchoTheQuestion() {
    let query = dnsQuery("Blocked.Example.com", type: DNSRecordType.aaaa, id: 0x0F0F)
    let builders: [(DNSResponse, UInt8, String)] = [
        (.refused(for: query), DNSResponseCode.refused, "REFUSED"),
        (.nxdomain(for: query), DNSResponseCode.nameError, "NXDOMAIN"),
        (.servfail(for: query), DNSResponseCode.serverFailure, "SERVFAIL"),
    ]
    for (built, code, label) in builders {
        guard let parsed = DNSResponse(bytes: built.bytes) else { failTest("\(label) parses"); continue }
        expectEqual(parsed.responseCode, code, "\(label) carries its code")
        expectEqual(parsed.id, 0x0F0F, "\(label) echoes the id")
        expectEqual(built.bytes[2] & 0x81, 0x81, "\(label) has QR and RD set")
        expectEqual(built.bytes[3] & 0x80, 0x80, "\(label) has RA set")
        expectEqual(Array(built.bytes[12...]), query.questionWire, "\(label) echoes the question")
        expect(parsed.answers.isEmpty, "\(label) has no answers")
    }
    let noRD = DNSQuery(bytes: DNSQuery.encode(id: 1, name: "a.com", type: 1, recursionDesired: false) ?? [])
    if let noRD { expectEqual(DNSResponse.nxdomain(for: noRD).bytes[2] & 0x01, 0, "RD is copied, not forced") }
}

private func testAnOversizedResponseIsTruncatedForUDP() {
    let answers = (0..<40).map { rr(pointerToQuestion, type: DNSRecordType.a, ttl: 60, rdata: [10, 0, 0, UInt8($0)]) }
    guard let big = DNSResponse(bytes: craftedResponse(question: "many.example.com", answers: answers)) else {
        return failTest("a big response parses")
    }
    expect(big.bytes.count > 512, "the fixture is over 512 bytes")
    let small = big.truncated(forUDPLimit: dnsQuery("many.example.com").udpResponseLimit)
    expect(small.isTruncated, "TC is set")
    expectEqual(small.bytes.count, 12 + wireName("many.example.com").count + 4, "header and question only")
    expect(small.answers.isEmpty && small.ttls.isEmpty, "no records")
    expectEqual(small.id, big.id, "the id stays")
    let fits = big.truncated(forUDPLimit: dnsQuery("many.example.com", edns: 4096).udpResponseLimit)
    expectEqual(fits, big, "an EDNS client that takes it gets it whole")
}

private func testTheSafeSearchAnswerLeadsWithACNAME() {
    let query = dnsQuery("www.google.de", id: 0x5151)
    let upstreamBytes = craftedResponse(
        question: "forcesafesearch.google.com",
        answers: [rr(pointerToQuestion, type: DNSRecordType.a, ttl: 240, rdata: [216, 239, 38, 120])]
    )
    guard let upstream = DNSResponse(bytes: upstreamBytes) else { return failTest("the upstream answer parses") }
    let built = DNSResponse.safeSearchAnswer(for: query, target: "forcesafesearch.google.com", upstream: upstream)
    guard let decoded = DNSResponse(bytes: built.bytes) else { return failTest("the rebuilt answer parses") }
    expectEqual(decoded.id, 0x5151, "the client's id")
    expectEqual(Array(decoded.bytes[12..<(12 + query.questionWire.count)]), query.questionWire, "the client's question")
    expectEqual(decoded.answers, [
        DNSRecord(name: "www.google.de", type: DNSRecordType.cname, ttl: 240, data: .cname("forcesafesearch.google.com")),
        DNSRecord(name: "forcesafesearch.google.com", type: DNSRecordType.a, ttl: 240, data: .ipv4([216, 239, 38, 120])),
    ], "a CNAME to the target, then the upstream's record with its name written out")
    expect(!decoded.bytes.contains(0xC0), "no compression pointers survive from the upstream packet")
    let failed = DNSResponse(bytes: craftedResponse(rcode: 2, question: "forcesafesearch.google.com"))
    if let failed {
        let answer = DNSResponse.safeSearchAnswer(for: query, target: "forcesafesearch.google.com", upstream: failed)
        expectEqual(answer.responseCode, DNSResponseCode.serverFailure, "the upstream's failure is passed on")
    } else {
        failTest("the failed upstream answer parses")
    }
}
