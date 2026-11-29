import Foundation

/// How strictly YouTube's Restricted Mode is enforced through DNS.
public enum YouTubeRestriction: String, Codable, Sendable, CaseIterable {
    case off, moderate, strict
}

/// The DNS side of SafeSearch: names whose answers are swapped for the search engine's
/// own "safe" host, which serves the same site with filtering forced on.
///
/// This is the mechanism the engines document for schools and networks (Google's
/// `forcesafesearch.google.com`, Bing's `strict.bing.com`, DuckDuckGo's `safe.duckduckgo.com`,
/// YouTube's `restrict.youtube.com`): the browser still talks TLS to the real name, and the
/// safe host holds a certificate for it.
public enum SafeSearch {
    public static let googleTarget = "forcesafesearch.google.com"
    public static let bingTarget = "strict.bing.com"
    public static let duckDuckGoTarget = "safe.duckduckgo.com"
    public static let youTubeStrictTarget = "restrict.youtube.com"
    public static let youTubeModerateTarget = "restrictmoderate.youtube.com"

    private static let bingHosts: Set<String> = ["bing.com", "www.bing.com"]
    private static let duckDuckGoHosts: Set<String> = [
        "duckduckgo.com", "www.duckduckgo.com", "start.duckduckgo.com", "html.duckduckgo.com",
    ]
    /// Only the hosts the page and the apps load videos through. `youtubei.googleapis.com` is
    /// what the apps and the site's own scripts call, so leaving it out would leave the
    /// recommendations unfiltered.
    private static let youTubeHosts: Set<String> = [
        "www.youtube.com", "youtube.com", "m.youtube.com",
        "youtubei.googleapis.com", "youtube.googleapis.com", "www.youtube-nocookie.com",
    ]

    /// The name to resolve instead of `name`, or `nil` to leave it alone. `name` is expected
    /// lowercased without a trailing dot, as `DNSQuery.name` is.
    public static func target(for name: String, youTube: YouTubeRestriction) -> String? {
        let target: String?
        if isGoogleSearchHost(name) {
            target = googleTarget
        } else if bingHosts.contains(name) {
            target = bingTarget
        } else if duckDuckGoHosts.contains(name) {
            target = duckDuckGoTarget
        } else if youTubeHosts.contains(name) {
            switch youTube {
            case .off: target = nil
            case .moderate: target = youTubeModerateTarget
            case .strict: target = youTubeStrictTarget
            }
        } else {
            target = nil
        }
        return target == name ? nil : target
    }

    /// `google.<tld>` or `www.google.<tld>` on one of Google's country domains.
    ///
    /// Only the search front doors: `mail.google.com` and `docs.google.com` are different
    /// services that the safe host does not serve. The country part is matched by shape (one
    /// label of two or three letters, or `com.`/`co.` and a two-letter code) rather than by a
    /// list of Google's ~190 domains, which changes; the shape alone already rules out
    /// look-alikes such as `www.google.co.evil.com`.
    static func isGoogleSearchHost(_ name: String) -> Bool {
        var labels = name.split(separator: ".", omittingEmptySubsequences: false)
        if labels.first == "www" { labels.removeFirst() }
        guard labels.first == "google" else { return false }
        let country = labels.dropFirst()
        func letters(_ label: Substring, _ counts: ClosedRange<Int>) -> Bool {
            counts.contains(label.count) && label.allSatisfy { $0 >= "a" && $0 <= "z" }
        }
        switch country.count {
        case 1: return letters(country[country.startIndex], 2...3)
        case 2:
            let second = country[country.startIndex], code = country[country.index(after: country.startIndex)]
            return (second == "com" || second == "co") && letters(code, 2...2)
        default: return false
        }
    }
}
