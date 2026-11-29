import SandglassCore
import Foundation

/// Downloaded block lists in every format they come in, and the compact set they become.
func runDomainListTests() {
    testPlainAndWildcardLines()
    testHostsFiles()
    testAdblockRules()
    testCommentsAndFileNoise()
    testDomainValidation()
    testExactAndParentMatching()
    testBareTLDEntries()
    testSetsMergeAndDeduplicate()
    testTheHashIsStable()
    testAMillionEntries()
}

private func testPlainAndWildcardLines() {
    let parsed = DomainList.parse("example.com\n*.ads.example.net\nTracker.Example.ORG.\n")
    expectEqual(parsed.blocked, ["example.com", "ads.example.net", "tracker.example.org"], "plain, wildcard, uppercase with a trailing dot")
    expectEqual(parsed.rejectedLineCount, 0, "nothing rejected")
}

private func testHostsFiles() {
    let text = """
    127.0.0.1 localhost
    127.0.0.1 localhost.localdomain
    255.255.255.255 broadcasthost
    ::1 localhost ip6-localhost ip6-loopback
    fe80::1%lo0 localhost
    0.0.0.0 0.0.0.0
    0.0.0.0 ads.example.com
    127.0.0.1\tone.example.com two.example.com   # two on one line
    0.0.0.0 local
    0.0.0.0 not_a_domain
    """
    let parsed = DomainList.parse(text)
    expectEqual(parsed.blocked, ["ads.example.com", "one.example.com", "two.example.com"], "hosts entries, tabs and several names per line")
    expectEqual(parsed.rejectedLineCount, 1, "only the line with nothing usable is rejected; loopback names are skipped silently")
}

private func testAdblockRules() {
    let text = """
    [Adblock Plus 2.0]
    ! Title: test
    ||ads.example.com^
    ||tracker.example.net
    ||empty-options.example.org^$
    @@||allowed.example.com^
    ||thirdparty.example.com^$third-party
    ||example.com/banner.js
    ||ads*.example.com^
    """
    let parsed = DomainList.parse(text)
    expectEqual(parsed.blocked, ["ads.example.com", "tracker.example.net", "empty-options.example.org"], "network rules become blocks")
    expectEqual(parsed.allowed, ["allowed.example.com"], "@@ rules become allows")
    expectEqual(parsed.rejectedLineCount, 3, "options, paths and wildcards are rejected")
}

private func testCommentsAndFileNoise() {
    let text = "\u{FEFF}# a hosts comment\r\n! an adblock comment\r\n\r\n   \r\nexample.com # inline\r\n  spaced.example.com  \r\n"
    let parsed = DomainList.parse(text)
    expectEqual(parsed.blocked, ["example.com", "spaced.example.com"], "BOM, CRLF, blank lines, comments and inline comments")
    expectEqual(parsed.rejectedLineCount, 0, "comments are not rejections")
    expectEqual(DomainList.parse("").blocked, [], "an empty list")
    expectEqual(DomainList.parse("a.com").blocked, ["a.com"], "a last line without a newline")
}

private func testDomainValidation() {
    let valid = ["xn--bcher-kva.example", "_dmarc.example.com", "a-b.example.com", "1password.com", "a.b"]
    for domain in valid { expectEqual(DomainList.normalizedDomain(domain), domain, "\(domain) is a domain") }
    let invalid = [
        "localhost", "192.168.0.1", "-bad.example.com", "bad-.example.com", "a..b", ".a.com",
        "exa mple.com", "ex!ample.com", "über.example", String(repeating: "a", count: 64) + ".com",
        Array(repeating: "abcdefghi", count: 26).joined(separator: "."), "", ".",
    ]
    for domain in invalid { expectNil(DomainList.normalizedDomain(domain), "\(domain.prefix(40)) is not a domain") }
    expectEqual(DomainList.normalizedDomain("EXAMPLE.com."), "example.com", "lowercased, trailing dot dropped")
}

private func testExactAndParentMatching() {
    let set = DomainSet(["example.com", "Ads.Tracker.NET."])
    expect(set.contains(exactly: "example.com"), "exact entry")
    expect(!set.contains(exactly: "www.example.com"), "exact means exact")
    expect(set.matches("example.com"), "the entry itself matches")
    expect(set.matches("a.b.example.com"), "any subdomain matches")
    expect(set.matches("WWW.EXAMPLE.COM."), "case and a trailing dot do not matter")
    expect(!set.matches("notexample.com"), "a name that merely ends the same does not")
    expect(!set.matches("example.com.evil.net"), "nor one that merely contains it")
    expect(set.matches("x.ads.tracker.net"), "entries are normalised too")
    expect(!set.matches("tracker.net"), "a parent of an entry is not blocked")
    expect(!DomainSet.empty.matches("example.com"), "the empty set matches nothing")
    expect(!set.matches(""), "the root matches nothing")
}

private func testBareTLDEntries() {
    let set = DomainSet(["com", "co.uk"])
    expect(!set.matches("example.com"), "the walk up never reaches a bare TLD")
    expect(set.matches("com"), "an exact query for it still matches")
    expect(set.matches("bbc.co.uk"), "a two-label suffix is an ordinary entry")
}

private func testSetsMergeAndDeduplicate() {
    let a = DomainSet(["a.com", "b.com", "a.com"])
    expectEqual(a.count, 2, "duplicates count once")
    let b = DomainSet(["b.com", "c.com"])
    let c = DomainSet(["d.com"])
    let merged = DomainSet(merging: [a, b, c])
    expectEqual(merged.count, 4, "the union of three sets")
    expectEqual(merged, DomainSet(["a.com", "b.com", "c.com", "d.com"]), "equals the set built at once")
    expectEqual(a.union(b), DomainSet(["a.com", "b.com", "c.com"]), "union of two")
    expectEqual(DomainSet(merging: []).count, 0, "merging nothing")
    expectEqual(merged.hashes, merged.hashes.sorted(), "the storage stays sorted")
    expectEqual(DomainSet(sortedUniqueHashes: merged.hashes), merged, "and round-trips through storage")
}

private func testTheHashIsStable() {
    // FNV-1a 64 of "example.com"; changing it would invalidate every stored set.
    expectEqual(DomainSet.stableHash("example.com"), 0x5768_4663_4E27_14C6, "the hash is FNV-1a 64")
    expectEqual(DomainSet.stableHash("EXAMPLE.COM."), DomainSet.stableHash("example.com"), "after normalising")
}

private func testAMillionEntries() {
    let started = Date()
    let domains = (0..<1_000_000).map { "host\($0).list\($0 % 977).example" }
    let set = DomainSet(domains)
    let built = Date()
    var hits = 0
    for index in 0..<100_000 {
        if set.matches("www.host\(index * 7).list\((index * 7) % 977).example") { hits += 1 }
        if set.matches("miss\(index).example") { hits += 1_000_000 }
    }
    let finished = Date()
    print(String(
        format: "   1M-entry set: built in %.2f s, 200k lookups in %.2f s",
        built.timeIntervalSince(started), finished.timeIntervalSince(built)
    ))
    expectEqual(set.count, 1_000_000, "a million distinct entries")
    expectEqual(hits, 100_000, "every subdomain of an entry hits, no miss does")
    expect(finished.timeIntervalSince(started) < 10, "building and looking up stay well under ten seconds")
    let parseStart = Date()
    let text = domains.prefix(200_000).map { "0.0.0.0 \($0)" }.joined(separator: "\n")
    let parsed = DomainList.parse(text)
    print(String(format: "   200k-line hosts file parsed in %.2f s", Date().timeIntervalSince(parseStart)))
    expectEqual(parsed.blocked.count, 200_000, "a 200k-line hosts file parses completely")
}
