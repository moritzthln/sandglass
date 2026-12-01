import Foundation
import SandglassCore

/// What may be allowed without the passcode, and what never is.
func runQuickAllowTests() {
    testAWorkDomainIsAllowed()
    testAddressesAreReducedToTheirHost()
    testBroadNamesAreRefused()
    testTheProtectedListsAreRefused()
    testTheFilterItselfIsNotGivenAway()
    testOwnBlocksAndGroupsAreRefused()
}

private let settings = DNSFilterSettings(enabled: true, blockedDomains: ["reddit.com"], allowedDomains: ["github.com"])
private let groups: [(domain: String, group: String)] = [("netflix.com", "Netflix & Amazon")]
private let nsfwEntries = ["badsite.com", "cdn.adult.example.org"]

private func check(_ raw: String) -> Result<String, QuickAllow.Refusal> {
    let blocked = DomainSet(nsfwEntries)
    return QuickAllow.check(raw, settings: settings, groupDomains: groups) {
        QuickAllow.covers($0, blocked: blocked, entries: nsfwEntries)
    }
}

private func testAWorkDomainIsAllowed() {
    expectEqual(check("zenrows.com"), .success("zenrows.com"), "a work tool passes")
    expectEqual(check("app.zenrows.com"), .success("app.zenrows.com"), "and so does one of its hosts")
    expectEqual(check("github.com"), .failure(.alreadyAllowed), "what is allowed already is said so")
}

private func testAddressesAreReducedToTheirHost() {
    expectEqual(check("https://www.ZenRows.com/register?x=1"), .success("www.zenrows.com"), "an address is its host")
    expectEqual(check("zenrows.com:443"), .success("zenrows.com"), "a port is dropped")
    expectEqual(check("not a domain"), .failure(.notADomain), "anything else is refused")
}

private func testBroadNamesAreRefused() {
    expectEqual(check("com"), .failure(.tooBroad), "a top-level domain would allow everything under it")
    expectEqual(check("co.uk"), .failure(.tooBroad), "and so would a public suffix")
}

private func testTheProtectedListsAreRefused() {
    expectEqual(check("badsite.com"), .failure(.protectedList), "a listed adult site")
    expectEqual(check("www.badsite.com"), .failure(.protectedList), "or a name under one")
    expectEqual(check("example.org"), .failure(.protectedList), "or a parent that would let a listed name through")
    expect(QuickAllow.protectedLists.contains("hagezi-gambling"), "gambling is protected too")
    expect(!QuickAllow.protectedLists.contains("hagezi-bypass"), "the proxy list is not: work tools live there")
}

private func testTheFilterItselfIsNotGivenAway() {
    expectEqual(check("dns.google"), .failure(.bypassGuard), "an encrypted-DNS name")
    expectEqual(check("cloudflare-dns.com"), .failure(.bypassGuard), "or the parent of several")
    expectEqual(check("icloud.com"), .failure(.bypassGuard), "Private Relay lives under icloud.com")
    expectEqual(check("google.com"), .failure(.bypassGuard), "dns.google.com lives under google.com")
    expectEqual(check("bing.com"), .failure(.safeSearch), "a search engine SafeSearch rewrites")
    expectEqual(check("youtube.com"), .failure(.safeSearch), "and YouTube")
}

private func testOwnBlocksAndGroupsAreRefused() {
    expectEqual(check("old.reddit.com"), .failure(.ownBlock), "a name under your own block")
    expectEqual(check("netflix.com"), .failure(.group("Netflix & Amazon")), "a group's domain")
}
