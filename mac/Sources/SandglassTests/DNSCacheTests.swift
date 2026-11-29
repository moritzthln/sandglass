import SandglassCore
import Foundation

/// Answers kept for their TTL, handed back re-timed, and evicted when the cache is full.
func runDNSCacheTests() {
    testAnAnswerIsServedUntilItExpires()
    testTTLsAreClampedOnTheWayIn()
    testNegativeAnswersUseTheSOA()
    testFailuresAreNotCached()
    testKeysSeparateTypeAndIgnoreCase()
    testAFullCacheEvictsExpiredThenOldest()
    testABackwardsClockExpires()
}

private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func answer(_ name: String, ttl: UInt32, id: UInt16 = 0x7777, type: UInt16 = DNSRecordType.a) -> DNSResponse {
    DNSResponse(bytes: craftedResponse(
        id: id, question: name, type: type,
        answers: [rr(pointerToQuestion, type: DNSRecordType.a, ttl: ttl, rdata: [10, 1, 2, 3])]
    ))!
}

private func testAnAnswerIsServedUntilItExpires() {
    var cache = DNSCache()
    let query = dnsQuery("example.com", id: 0x0101)
    expectNil(cache.lookup(query, now: start), "an empty cache has nothing")
    cache.store(answer("example.com", ttl: 600), for: query, now: start)
    let later = dnsQuery("example.com", id: 0x0202)
    guard let bytes = cache.lookup(later, now: start.addingTimeInterval(100.7)),
          let served = DNSResponse(bytes: bytes) else { return failTest("a fresh entry is served") }
    expectEqual(served.id, 0x0202, "with the asking query's id")
    expectEqual(served.ttls, [500], "and the TTL reduced by the whole seconds elapsed")
    expectEqual(served.answers.first?.data, .ipv4([10, 1, 2, 3]), "the answer itself unchanged")
    let almost = cache.lookup(later, now: start.addingTimeInterval(599.5)).flatMap { DNSResponse(bytes: $0) }
    expectEqual(almost?.ttls, [1], "the last second still serves, at TTL 1")
    expectNil(cache.lookup(later, now: start.addingTimeInterval(600)), "expired at its TTL")
}

private func testTTLsAreClampedOnTheWayIn() {
    var cache = DNSCache()
    let short = dnsQuery("cdn.example.com")
    cache.store(answer("cdn.example.com", ttl: 20), for: short, now: start)
    let served = cache.lookup(short, now: start.addingTimeInterval(200)).flatMap { DNSResponse(bytes: $0) }
    expectEqual(served?.ttls, [100], "a 20 s TTL is held for the 300 s floor")
    let long = dnsQuery("static.example.com")
    cache.store(answer("static.example.com", ttl: 1_000_000), for: long, now: start)
    expect(cache.lookup(long, now: start.addingTimeInterval(86_399)) != nil, "a huge TTL lives one day")
    expectNil(cache.lookup(long, now: start.addingTimeInterval(86_400)), "and no longer")
    var strict = DNSCache(minimumTTL: 10)
    strict.store(answer("cdn.example.com", ttl: 20), for: short, now: start)
    expectNil(strict.lookup(short, now: start.addingTimeInterval(20)), "the floor is configurable")
}

private func testNegativeAnswersUseTheSOA() {
    var cache = DNSCache()
    let query = dnsQuery("missing.example.com")
    let nx = DNSResponse(bytes: craftedResponse(rcode: 3, question: "missing.example.com", authority: [soaRecord(ttl: 7200, minimum: 10)]))!
    cache.store(nx, for: query, now: start)
    expect(cache.lookup(query, now: start.addingTimeInterval(59)) != nil, "an SOA minimum of 10 s is raised to 60")
    expectNil(cache.lookup(query, now: start.addingTimeInterval(60)), "and expires there")
    let long = DNSResponse(bytes: craftedResponse(rcode: 3, question: "missing.example.com", authority: [soaRecord(ttl: 86_400, minimum: 86_400)]))!
    cache.store(long, for: query, now: start)
    expectNil(cache.lookup(query, now: start.addingTimeInterval(3600)), "a day-long negative TTL is capped at an hour")
    let bare = DNSResponse(bytes: craftedResponse(rcode: 3, question: "missing.example.com"))!
    cache.store(bare, for: query, now: start)
    expect(cache.lookup(query, now: start.addingTimeInterval(299)) != nil, "without an SOA, 300 s")
    expectNil(cache.lookup(query, now: start.addingTimeInterval(300)), "and no more")
    let served = cache.lookup(query, now: start.addingTimeInterval(1)).flatMap { DNSResponse(bytes: $0) }
    expectEqual(served?.responseCode, DNSResponseCode.nameError, "it is served as NXDOMAIN")
}

private func testFailuresAreNotCached() {
    var cache = DNSCache()
    let query = dnsQuery("flaky.example.com")
    cache.store(DNSResponse(bytes: craftedResponse(rcode: 2, question: "flaky.example.com"))!, for: query, now: start)
    expectNil(cache.lookup(query, now: start), "SERVFAIL is never cached")
    cache.store(DNSResponse(bytes: craftedResponse(rcode: 5, question: "flaky.example.com"))!, for: query, now: start)
    expectNil(cache.lookup(query, now: start), "nor REFUSED")
    cache.store(DNSResponse.nxdomain(for: query).truncated(forUDPLimit: 0), for: query, now: start)
    expectNil(cache.lookup(query, now: start), "nor a truncated answer")
    expectEqual(cache.count, 0, "nothing was stored")
}

private func testKeysSeparateTypeAndIgnoreCase() {
    var cache = DNSCache()
    cache.store(answer("example.com", ttl: 600), for: dnsQuery("Example.COM"), now: start)
    expect(cache.lookup(dnsQuery("example.com"), now: start) != nil, "the name's case does not matter")
    expectNil(cache.lookup(dnsQuery("example.com", type: DNSRecordType.aaaa), now: start), "another type is another entry")
    expectEqual(DNSCacheKey(dnsQuery("A.com")), DNSCacheKey(name: "a.com", type: 1, qclass: 1), "the key is name, type, class")
    cache.removeAll()
    expectEqual(cache.count, 0, "removeAll empties it")
}

private func testAFullCacheEvictsExpiredThenOldest() {
    var cache = DNSCache(capacity: 10)
    for index in 0..<5 {
        cache.store(answer("old\(index).com", ttl: 300), for: dnsQuery("old\(index).com"), now: start)
    }
    for index in 0..<5 {
        cache.store(answer("new\(index).com", ttl: 3000), for: dnsQuery("new\(index).com"), now: start.addingTimeInterval(Double(10 + index)))
    }
    expectEqual(cache.count, 10, "full")
    cache.store(answer("x.com", ttl: 3000), for: dnsQuery("x.com"), now: start.addingTimeInterval(400))
    expectEqual(cache.count, 6, "the five expired entries went first")
    for index in 0..<4 {
        cache.store(answer("y\(index).com", ttl: 3000), for: dnsQuery("y\(index).com"), now: start.addingTimeInterval(500))
    }
    cache.store(answer("z.com", ttl: 3000), for: dnsQuery("z.com"), now: start.addingTimeInterval(600))
    expectEqual(cache.count, 10, "with nothing expired, room is made for one")
    expectNil(cache.lookup(dnsQuery("new0.com"), now: start.addingTimeInterval(600)), "by dropping the oldest")
    expect(cache.lookup(dnsQuery("new1.com"), now: start.addingTimeInterval(600)) != nil, "and only it")
    expect(cache.lookup(dnsQuery("z.com"), now: start.addingTimeInterval(600)) != nil, "the new entry is in")
    cache.store(answer("z.com", ttl: 3000), for: dnsQuery("z.com"), now: start.addingTimeInterval(601))
    expectEqual(cache.count, 10, "replacing an entry needs no room")
}

private func testABackwardsClockExpires() {
    var cache = DNSCache()
    let query = dnsQuery("example.com")
    cache.store(answer("example.com", ttl: 600), for: query, now: start)
    expectNil(cache.lookup(query, now: start.addingTimeInterval(-5)), "an age below zero is unknown, so expired")
}
