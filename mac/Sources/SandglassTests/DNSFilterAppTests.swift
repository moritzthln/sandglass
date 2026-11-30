import Foundation
import SandglassAppCore
import SandglassCore

/// The DNS filter as the app runs it: the resolver answering queries, the guard noticing a
/// bypass, the lock holding the ways out, and the engine holding every group while bypassed.
func runDNSFilterAppTests() {
    testABlockedNameNeverLeavesTheMac()
    testAnAllowedNameIsForwardedAndThenCached()
    testFilteringOffPassesEverythingThrough()
    testSafeSearchAnswersWithTheSafeAddress()
    testAFailedHTTPSLookupFallsBackToPlainDNS()
    testSomethingThatIsNotAQueryGetsNoAnswer()
    testTheGuardArmsOnlyOnceTheMacPointsHere()
    testTheGuardHoldsWhenDNSGoesElsewhere()
    testTheGuardHoldsWhenTheProfileIsRemoved()
    testTheCanaryIsAnsweredHereAndNowhereElse()
    testTheGuardHoldsWhenLookupsGoElsewhere()
    testTheCanaryTrackerNeedsSeveralMissesInARow()
    testAVPNResolverThatForwardsHereIsNoBypass()
    testSwitchingOffLeavesTheFilterReleasing()
    testTheLockHoldsTheWaysOut()
    testOldConfigsDecodeWithTheFilterOff()
    testTheBrowserProfileSwitchesOffBrowserDNS()
    testABypassedFilterBlocksEveryGroup()
}

// MARK: - Resolver

/// An upstream that answers every name with 10.0.0.1, and remembers what it was asked.
private final class FakeUpstream: DNSTransporting, @unchecked Sendable {
    private let lock = NSLock()
    private var _httpsNames: [String] = []
    private var _plainNames: [String] = []
    var failHTTPS = false

    var httpsNames: [String] { lock.withLock { _httpsNames } }
    var plainNames: [String] { lock.withLock { _plainNames } }

    func overHTTPS(_ query: Data, url: String) async throws -> Data {
        guard let parsed = DNSQuery(bytes: [UInt8](query)) else { throw DNSTransportError.noAnswer }
        lock.withLock { _httpsNames.append(parsed.name) }
        if failHTTPS { throw DNSTransportError.status(500) }
        return answer(to: parsed)
    }

    func plain(_ query: Data, servers: [String]) async throws -> Data {
        guard let parsed = DNSQuery(bytes: [UInt8](query)) else { throw DNSTransportError.noAnswer }
        lock.withLock { _plainNames.append(parsed.name) }
        return answer(to: parsed)
    }

    private func answer(to query: DNSQuery) -> Data {
        Data(craftedResponse(
            id: query.id, question: query.name, type: query.type,
            answers: [rr(pointerToQuestion, type: DNSRecordType.a, ttl: 600, rdata: [10, 0, 0, 1])]
        ))
    }
}

private final class BlockingBox<T>: @unchecked Sendable { var value: T? }

/// Runs an async body to completion from the synchronous test harness.
private func blocking<T>(_ body: @escaping () async -> T) -> T {
    let done = DispatchSemaphore(value: 0)
    let box = BlockingBox<T>()
    Task.detached {
        box.value = await body()
        done.signal()
    }
    done.wait()
    return box.value!
}

private func resolver(filtering: Bool = true, upstream: FakeUpstream, safeSearch: Bool = false) -> DNSResolver {
    let policy = DNSFilterPolicy(
        listBlocked: DomainSet(["pornhub.com", "xvideos.com"]),
        safeSearch: safeSearch,
        upstreamHosts: ["family.cloudflare-dns.com"]
    )
    return DNSResolver(
        rules: .init(filtering: filtering, policy: policy, upstream: .cloudflareFamily),
        transport: upstream
    )
}

private func ask(_ resolver: DNSResolver, _ name: String, id: UInt16 = 0x4242) -> DNSResponse? {
    let query = Data(DNSQuery.encode(id: id, name: name, type: DNSRecordType.a)!)
    return blocking { await resolver.answer(query, overUDP: true) }.flatMap { DNSResponse(bytes: [UInt8]($0)) }
}

private func testABlockedNameNeverLeavesTheMac() {
    let upstream = FakeUpstream()
    let filter = resolver(upstream: upstream)
    expectEqual(ask(filter, "pornhub.com")?.responseCode, DNSResponseCode.nameError, "a listed name gets NXDOMAIN")
    expectEqual(ask(filter, "www.pornhub.com")?.responseCode, DNSResponseCode.nameError, "and so does its subdomain")
    expectEqual(ask(filter, "dns.google")?.responseCode, DNSResponseCode.nameError, "a public DoH name is a way around")
    expectEqual(upstream.httpsNames + upstream.plainNames, [], "none of them is asked upstream")
    expectEqual(blocking { await filter.snapshot() }.blocked, 3, "all three are counted as blocked")
}

private func testAnAllowedNameIsForwardedAndThenCached() {
    let upstream = FakeUpstream()
    let filter = resolver(upstream: upstream)
    let first = ask(filter, "example.com", id: 0x0101)
    expectEqual(first?.responseCode, DNSResponseCode.noError, "an unlisted name is answered")
    expectEqual(first?.id, 0x0101, "under the asking query's id")
    expectEqual(first?.answers.first?.data, .ipv4([10, 0, 0, 1]), "with the upstream's address")
    let second = ask(filter, "example.com", id: 0x0202)
    expectEqual(second?.id, 0x0202, "the second answer carries its own query's id")
    expectEqual(upstream.httpsNames, ["example.com"], "and comes from memory, not the upstream")
    expectEqual(blocking { await filter.snapshot() }.fromCache, 1, "counted as served from memory")
}

private func testFilteringOffPassesEverythingThrough() {
    let upstream = FakeUpstream()
    let filter = resolver(filtering: false, upstream: upstream)
    expectEqual(ask(filter, "pornhub.com")?.responseCode, DNSResponseCode.noError, "off, nothing is blocked")
    expectEqual(upstream.httpsNames, ["pornhub.com"], "it is simply forwarded")
}

private func testSafeSearchAnswersWithTheSafeAddress() {
    let upstream = FakeUpstream()
    let filter = resolver(upstream: upstream, safeSearch: true)
    let answer = ask(filter, "www.google.com")
    expectEqual(answer?.responseCode, DNSResponseCode.noError, "Google is answered")
    expectEqual(answer?.answers.first?.data, .cname("forcesafesearch.google.com"), "by way of its safe address")
    expectEqual(upstream.httpsNames, ["forcesafesearch.google.com"], "which is what was looked up")
}

private func testAFailedHTTPSLookupFallsBackToPlainDNS() {
    let upstream = FakeUpstream()
    upstream.failHTTPS = true
    let filter = resolver(upstream: upstream)
    expectEqual(ask(filter, "example.org")?.responseCode, DNSResponseCode.noError, "still answered")
    expectEqual(upstream.plainNames, ["example.org"], "over plain DNS to the same operator")
    expectEqual(
        ask(filter, "family.cloudflare-dns.com")?.responseCode, DNSResponseCode.noError,
        "the upstream's own name resolves for the filter itself"
    )
}

private func testSomethingThatIsNotAQueryGetsNoAnswer() {
    let filter = resolver(upstream: FakeUpstream())
    let nothing = blocking { await filter.answer(Data([1, 2, 3]), overUDP: true) }
    expectNil(nothing, "three bytes are not a query and get no answer")
}

// MARK: - Guard

private let wifi = ["192.168.1.1"]
private let here = [MacSystemDNS.filterAddress]

private func testTheGuardArmsOnlyOnceTheMacPointsHere() {
    let fresh = DNSFilterRecord()
    expectEqual(
        DNSGuard.status(enabled: true, record: fresh, servers: wifi, profileInstalled: false), .needsSetup,
        "on but never set up is not a bypass"
    )
    let armed = DNSGuard.advancing(fresh, enabled: true, servers: here, profileInstalled: false)
    expect(armed.armed, "seeing the Mac point here arms it")
    expectEqual(
        DNSGuard.status(enabled: true, record: armed, servers: here, profileInstalled: false), .active,
        "and it is active"
    )
    expectEqual(
        DNSGuard.status(enabled: true, record: armed, servers: nil, profileInstalled: false), .active,
        "no network at all holds nothing"
    )
    expect(!DNSGuard.pointsAtFilter(here + ["1.1.1.1"]), "a second outside server next to it is a way around")
}

private func testTheGuardHoldsWhenDNSGoesElsewhere() {
    let armed = DNSFilterRecord(armed: true)
    let status = DNSGuard.status(enabled: true, record: armed, servers: wifi, profileInstalled: false)
    expectEqual(status, .bypassed(.dnsChanged(servers: wifi)), "DNS pointed elsewhere is a bypass")
    expect(status.holdsGroups, "which holds every group")
}

private func testTheGuardHoldsWhenTheProfileIsRemoved() {
    let seen = DNSGuard.advancing(DNSFilterRecord(armed: true), enabled: true, servers: here, profileInstalled: true)
    expect(seen.profileSeen, "an installed profile is noted")
    let status = DNSGuard.status(enabled: true, record: seen, servers: here, profileInstalled: false)
    expectEqual(status, .bypassed(.profileRemoved), "and its removal is a bypass")
}

private func testSwitchingOffLeavesTheFilterReleasing() {
    let armed = DNSFilterRecord(armed: true, profileSeen: true)
    expectEqual(
        DNSGuard.status(enabled: false, record: armed, servers: here, profileInstalled: false), .releasing,
        "off while the Mac still points here is releasing, not a bypass"
    )
    expectEqual(
        DNSGuard.status(enabled: false, record: armed, servers: wifi, profileInstalled: false), .off,
        "and off once the DNS is given back"
    )
    let forgotten = DNSGuard.advancing(armed, enabled: false, servers: wifi, profileInstalled: false)
    expect(!forgotten.armed && !forgotten.profileSeen, "switching off forgets both")
}

// MARK: - Lock direction

private func testTheLockHoldsTheWaysOut() {
    var base = Config(version: 1, targets: [], groupSettings: [:])
    base.dnsFilter = DNSFilterSettings(enabled: true, blockedDomains: ["reddit.com"])
    func loosens(_ change: (inout DNSFilterSettings) -> Void) -> Bool {
        var edited = base
        change(&edited.dnsFilter)
        return EditDirection.loosensGlobals(from: base, to: edited)
    }
    expect(loosens { $0.enabled = false }, "switching it off is a way out")
    expect(loosens { $0.lists.removeAll { $0 == "oisd-nsfw" } }, "unticking a list is a way out")
    expect(loosens { $0.allowedDomains = ["pornhub.com"] }, "allowing a domain is a way out")
    expect(loosens { $0.blockedDomains = [] }, "removing a block is a way out")
    expect(loosens { $0.safeSearch = false }, "switching SafeSearch off is a way out")
    expect(loosens { $0.upstream = .cloudflare }, "changing where lookups go is a way out")
    expect(!loosens { $0.lists.append("hagezi-gambling") }, "ticking a list is free")
    expect(!loosens { $0.blockedDomains.append("x.com") }, "blocking a domain is free")
    expect(!loosens { $0.youTube = .strict }, "a stricter YouTube is free")
    var off = base
    off.dnsFilter.enabled = false
    var tidied = off
    tidied.dnsFilter.lists = []
    expect(!EditDirection.loosensGlobals(from: off, to: tidied), "a filter that is off loosens nothing")
    var on = off
    on.dnsFilter.enabled = true
    expect(!EditDirection.loosensGlobals(from: off, to: on), "switching it on is free")
}

// MARK: - Config and profile

private func testOldConfigsDecodeWithTheFilterOff() {
    let encoded = try? JSONEncoder().encode(Config(version: 1, targets: [], groupSettings: [:]))
    guard let encoded, var object = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
        return failTest("a config encodes")
    }
    object["dnsFilter"] = nil
    guard let old = try? JSONSerialization.data(withJSONObject: object),
          let decoded = try? JSONDecoder().decode(Config.self, from: old)
    else { return failTest("a config from before the filter decodes") }
    expectEqual(decoded.dnsFilter, DNSFilterSettings(), "with the filter off and at its defaults")
    expect(!decoded.dnsFilter.enabled, "off")

    var withFilter = decoded
    withFilter.dnsFilter = DNSFilterSettings(enabled: true, upstream: .nextDNS(id: "abc123"))
    let round = (try? JSONEncoder().encode(withFilter)).flatMap { try? JSONDecoder().decode(Config.self, from: $0) }
    expectEqual(round?.dnsFilter, withFilter.dnsFilter, "the filter's settings survive a round trip")
    expectEqual(DNSUpstream.nextDNS(id: "abc123").url, "https://dns.nextdns.io/abc123", "a NextDNS profile's address")
    expect(!DNSUpstream.nextDNS(id: "abc/../x").isUsable, "a NextDNS id with a path in it is refused")
}

private func testTheBrowserProfileSwitchesOffBrowserDNS() {
    guard let data = try? BrowserPolicyProfile.document(),
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let payloads = plist["PayloadContent"] as? [[String: Any]]
    else { return failTest("the profile is a readable property list") }
    expectEqual(plist["PayloadIdentifier"] as? String, BrowserPolicyProfile.identifier, "under its identifier")
    let chrome = payloads.first { $0["PayloadType"] as? String == "com.google.Chrome" }
    expectEqual(chrome?["DnsOverHttpsMode"] as? String, "off", "Chrome's own encrypted DNS is off")
    let firefox = payloads.first { $0["PayloadType"] as? String == "org.mozilla.firefox" }
    let doh = firefox?["DNSOverHTTPS"] as? [String: Bool]
    expectEqual(doh, ["Enabled": false, "Locked": true], "Firefox's is off and locked")
    expectEqual(
        try? BrowserPolicyProfile.document(), data, "the same document every time, so a reinstall replaces it"
    )
}

// MARK: - Engine

private func testABypassedFilterBlocksEveryGroup() {
    let clock = FakeClock(august(10, 12))
    let (engine, target) = makeEngine(clock: clock)
    let before = engine.decision(targetID: target.id)
    engine.dnsFilterBypassed = true
    guard case .blocked(reason: .dnsFilterBypassed, _) = engine.decision(targetID: target.id) else {
        return failTest("a bypassed filter blocks the group")
    }
    engine.dnsFilterBypassed = false
    expectEqual(engine.decision(targetID: target.id), before, "and lets go the moment it is back")
}

// MARK: - Canary

private func testTheCanaryIsAnsweredHereAndNowhereElse() {
    for filtering in [true, false] {
        let upstream = FakeUpstream()
        let filter = resolver(filtering: filtering, upstream: upstream)
        let name = DNSCanary.freshName()
        let response = ask(filter, name)
        expectEqual(response?.responseCode, DNSResponseCode.noError, "the canary gets an answer (filtering \(filtering))")
        expectEqual(response?.answers.first?.data, .ipv4(DNSCanary.address), "with the filter's own address")
        expectEqual(response?.answers.first?.ttl, 0, "never cached on the way")
        expectEqual(upstream.httpsNames + upstream.plainNames, [], "and it never leaves the Mac")
    }
    expect(DNSCanary.freshName() != DNSCanary.freshName(), "every check asks a name never asked before")
    expect(!DNSCanary.isCanary("sandglass-filter.com"), "a lookalike is not a canary")
}

private func testTheGuardHoldsWhenLookupsGoElsewhere() {
    let armed = DNSFilterRecord(armed: true)
    let status = DNSGuard.status(
        enabled: true, record: armed, servers: here, profileInstalled: false, lookupsReachFilter: false
    )
    expectEqual(status, .bypassed(.lookupsGoElsewhere), "settings pointing here while lookups go elsewhere is a bypass")
    expect(status.holdsGroups, "which holds every group")
    expectEqual(
        DNSGuard.status(enabled: true, record: DNSFilterRecord(), servers: wifi, profileInstalled: false, lookupsReachFilter: false),
        .needsSetup, "before setup nothing is held"
    )
}

private func testTheCanaryTrackerNeedsSeveralMissesInARow() {
    var tracker = DNSCanaryTracker()
    expect(tracker.lookupsReachFilter, "a fresh start holds nothing")
    tracker.record([])
    tracker.record(["1.2.3.4"])
    expect(tracker.lookupsReachFilter, "two misses are not enough: a Mac waking up misses a few")
    expectEqual(tracker.interval, DNSCanaryTracker.waryInterval, "but it checks more often")
    tracker.record([])
    expect(!tracker.lookupsReachFilter, "three in a row say lookups go elsewhere")
    tracker.record([DNSCanary.addressString])
    expect(tracker.lookupsReachFilter, "one answer from the filter clears it")
    expectEqual(tracker.interval, DNSCanaryTracker.calmInterval, "and the checks calm down")
}

private func testAVPNResolverThatForwardsHereIsNoBypass() {
    let armed = DNSFilterRecord(armed: true)
    let vpn = ["100.64.0.2"]
    var tracker = DNSCanaryTracker()
    expect(!tracker.vouches(for: vpn), "nothing is vouched for before a check")
    expectEqual(
        DNSGuard.status(
            enabled: true, record: armed, servers: vpn, profileInstalled: false,
            lookupsVouched: tracker.vouches(for: vpn)
        ),
        .bypassed(.dnsChanged(servers: vpn)), "a new resolver holds at once, until a check proves it"
    )
    expectEqual(tracker.interval, DNSCanaryTracker.waryInterval, "and the check comes soon")

    tracker.record([DNSCanary.addressString], servers: vpn)
    expectEqual(
        DNSGuard.status(
            enabled: true, record: armed, servers: vpn, profileInstalled: false,
            lookupsVouched: tracker.vouches(for: vpn)
        ),
        .active, "a VPN resolver the filter answers through is no bypass"
    )
    expect(!tracker.vouches(for: wifi), "the answer vouches only for the servers it was seen with")

    tracker.record([], servers: vpn)
    expect(!tracker.vouches(for: vpn), "one miss is enough to stop vouching")
    expectEqual(
        DNSGuard.status(
            enabled: true, record: armed, servers: vpn, profileInstalled: false,
            lookupsVouched: tracker.vouches(for: vpn)
        ),
        .bypassed(.dnsChanged(servers: vpn)), "so a resolver that stops forwarding holds again"
    )
}
