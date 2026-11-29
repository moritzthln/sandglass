import SandglassCore
import Foundation

/// Search engines' front doors are swapped for their safe hosts, and nothing else is.
func runSafeSearchTests() {
    testGoogleCountryDomains()
    testGoogleLookAlikesAndOtherServices()
    testBingAndDuckDuckGo()
    testYouTubeFollowsItsSetting()
    testTargetsAreNeverRewritten()
}

private func testGoogleCountryDomains() {
    let hosts = [
        "google.com", "www.google.com", "google.de", "www.google.de", "www.google.fr", "google.cat",
        "www.google.com.au", "google.co.uk", "www.google.co.jp", "google.com.br",
    ]
    for host in hosts {
        expectEqual(SafeSearch.target(for: host, youTube: .off), "forcesafesearch.google.com", "\(host) is Google search")
    }
}

private func testGoogleLookAlikesAndOtherServices() {
    let hosts = [
        "mail.google.com", "docs.google.com", "www.google.co.evil.com", "google.com.evil.net",
        "notgoogle.com", "www.notgoogle.com", "google", "www.google", "google.c0m", "google.abcd",
        "www.www.google.com", "google.org.uk", "google.co.ukk", "images.google.de",
    ]
    for host in hosts { expectNil(SafeSearch.target(for: host, youTube: .strict), "\(host) is left alone") }
}

private func testBingAndDuckDuckGo() {
    expectEqual(SafeSearch.target(for: "bing.com", youTube: .off), "strict.bing.com", "Bing")
    expectEqual(SafeSearch.target(for: "www.bing.com", youTube: .off), "strict.bing.com", "www.bing.com")
    expectNil(SafeSearch.target(for: "api.bing.com", youTube: .off), "other Bing hosts stay")
    for host in ["duckduckgo.com", "www.duckduckgo.com", "start.duckduckgo.com", "html.duckduckgo.com"] {
        expectEqual(SafeSearch.target(for: host, youTube: .off), "safe.duckduckgo.com", "\(host) is DuckDuckGo search")
    }
    expectNil(SafeSearch.target(for: "links.duckduckgo.com", youTube: .off), "other DuckDuckGo hosts stay")
}

private func testYouTubeFollowsItsSetting() {
    let hosts = [
        "www.youtube.com", "youtube.com", "m.youtube.com", "youtubei.googleapis.com",
        "youtube.googleapis.com", "www.youtube-nocookie.com",
    ]
    for host in hosts {
        expectNil(SafeSearch.target(for: host, youTube: .off), "\(host) untouched when off")
        expectEqual(SafeSearch.target(for: host, youTube: .strict), "restrict.youtube.com", "\(host) strict")
        expectEqual(SafeSearch.target(for: host, youTube: .moderate), "restrictmoderate.youtube.com", "\(host) moderate")
    }
    expectNil(SafeSearch.target(for: "music.youtube.com", youTube: .strict), "other YouTube hosts stay")
    expectEqual(YouTubeRestriction(rawValue: "moderate"), .moderate, "the setting is stored by name")
}

private func testTargetsAreNeverRewritten() {
    let targets = [
        "forcesafesearch.google.com", "strict.bing.com", "safe.duckduckgo.com",
        "restrict.youtube.com", "restrictmoderate.youtube.com",
    ]
    for target in targets { expectNil(SafeSearch.target(for: target, youTube: .strict), "\(target) resolves as itself") }
}
