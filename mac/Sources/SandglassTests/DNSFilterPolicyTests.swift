import SandglassCore
import Foundation

/// The order in which the filter's rules decide one name.
func runDNSFilterPolicyTests() {
    testNothingMatchedForwards()
    testTheUpstreamAlwaysResolves()
    testCustomEntriesOutrankEverything()
    testTheBypassGuardBlocksResolversAndCanaries()
    testSafeSearchRewritesBeforeTheLists()
    testListExceptionsBeatListBlocks()
    testPrivateNamesStayOnTheMac()
}

private let lists = DNSFilterPolicy(
    listBlocked: DomainSet(["adult.example", "google.de", "cdn.example"]),
    listAllowed: DomainSet(["safe.cdn.example"])
)

private func testNothingMatchedForwards() {
    expectEqual(DNSFilterPolicy().decide("example.com"), DNSFilterDecision(.forward, nil), "an empty policy forwards")
    expectEqual(lists.decide("example.com"), DNSFilterDecision(.forward, nil), "an unlisted name forwards")
    expectEqual(DNSFilterPolicy().decide(""), DNSFilterDecision(.forward, nil), "the root forwards")
}

private func testTheUpstreamAlwaysResolves() {
    let policy = DNSFilterPolicy(
        customBlocked: DomainSet(["cloudflare-dns.com"]), upstreamHosts: ["Cloudflare-DNS.com."]
    )
    expectEqual(policy.decide("cloudflare-dns.com"), DNSFilterDecision(.forwardUpstreamHost, .upstreamHost), "over a custom block and the guard")
    expectEqual(policy.decide("mozilla.cloudflare-dns.com"), DNSFilterDecision(.block, .customBlock), "only the exact host")
}

private func testCustomEntriesOutrankEverything() {
    var policy = lists
    policy.customAllowed = DomainSet(["adult.example", "dns.google"])
    policy.customBlocked = DomainSet(["example.org", "adult.example"])
    expectEqual(policy.decide("www.adult.example"), DNSFilterDecision(.forward, .customAllow), "a custom allow beats a list and a custom block")
    expectEqual(policy.decide("dns.google"), DNSFilterDecision(.forward, .customAllow), "and the bypass guard")
    expectEqual(policy.decide("a.example.org"), DNSFilterDecision(.block, .customBlock), "a custom block")
    policy.safeSearch = true
    policy.customBlocked = DomainSet(["bing.com"])
    expectEqual(policy.decide("www.bing.com"), DNSFilterDecision(.block, .customBlock), "a custom block beats SafeSearch")
}

private func testTheBypassGuardBlocksResolversAndCanaries() {
    let policy = DNSFilterPolicy()
    for name in ["mask.icloud.com", "mask-h2.icloud.com", "use-application-dns.net", "dns.google", "doh.pub", "dns.nextdns.io"] {
        expectEqual(policy.decide(name), DNSFilterDecision(.block, .bypassGuard), "\(name) is guarded")
    }
    expectEqual(policy.decide("abc123.dns.nextdns.io"), DNSFilterDecision(.block, .bypassGuard), "subdomains too")
    expectEqual(policy.decide("icloud.com"), DNSFilterDecision(.forward, nil), "iCloud itself is not")
    expectEqual(policy.decide("google"), DNSFilterDecision(.answerLocally(.nxdomain), .private), "nor is a bare TLD, which is private anyway")
    expect(DNSFilterPolicy.bypassGuardDomains.allSatisfy { DomainList.normalizedDomain($0) == $0 }, "every guard entry is a valid, normalised domain")
}

private func testSafeSearchRewritesBeforeTheLists() {
    var policy = lists
    expectEqual(policy.decide("www.google.de"), DNSFilterDecision(.block, .list), "off: the list's block covers it")
    expectEqual(policy.decide("google.de"), DNSFilterDecision(.block, .list), "off: a list block applies")
    policy.safeSearch = true
    expectEqual(policy.decide("google.de"), DNSFilterDecision(.rewrite("forcesafesearch.google.com"), .safeSearch), "on: the rewrite comes first")
    expectEqual(policy.decide("www.youtube.com"), DNSFilterDecision(.forward, nil), "YouTube follows its own setting")
    policy.youTube = .strict
    expectEqual(policy.decide("www.youtube.com"), DNSFilterDecision(.rewrite("restrict.youtube.com"), .safeSearch), "and is rewritten when set")
}

private func testListExceptionsBeatListBlocks() {
    expectEqual(lists.decide("img.cdn.example"), DNSFilterDecision(.block, .list), "a list block covers subdomains")
    expectEqual(lists.decide("a.safe.cdn.example"), DNSFilterDecision(.forward, .listAllow), "an @@ exception carves one out")
}

private func testPrivateNamesStayOnTheMac() {
    let local = DNSFilterDecision(.answerLocally(.nxdomain), .private)
    let privateNames = [
        "printer.local", "Mac-Mini.LOCAL.", "router", "wpad",
        "1.0.168.192.in-addr.arpa", "168.192.in-addr.arpa", "5.4.3.10.in-addr.arpa", "10.in-addr.arpa",
        "1.0.0.127.in-addr.arpa", "1.1.16.172.in-addr.arpa", "9.9.31.172.in-addr.arpa",
        "1.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.ip6.arpa",
        "b.a.9.8.7.6.5.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.8.e.f.ip6.arpa",
        "1.2.3.4.d.f.ip6.arpa", "c.f.ip6.arpa",
    ]
    for name in privateNames { expectEqual(lists.decide(name), local, "\(name.prefix(40)) is answered here") }
    let publicNames = [
        "8.8.8.8.in-addr.arpa", "1.1.32.172.in-addr.arpa", "1.1.15.172.in-addr.arpa", "192.in-addr.arpa",
        "1.1.169.192.in-addr.arpa", "8.8.8.8.0.6.8.4.1.0.0.2.ip6.arpa", "0.c.e.f.ip6.arpa",
        "2.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.ip6.arpa", "localdomain.example",
    ]
    for name in publicNames { expectEqual(lists.decide(name).reason, nil, "\(name.prefix(40)) goes upstream") }
}
