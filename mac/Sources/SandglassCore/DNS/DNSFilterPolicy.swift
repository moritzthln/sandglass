import Foundation

/// An answer the server gives without asking anyone.
public enum DNSLocalAnswer: Sendable, Equatable {
    case nxdomain
}

/// What to do with one query.
public enum DNSFilterAction: Sendable, Equatable {
    /// Ask the upstream (through the cache).
    case forward
    /// The name is the upstream's own host: resolve it so the filter can reach its upstream.
    /// The server must not send this over DNS-over-HTTPS, which needs the name first.
    case forwardUpstreamHost
    /// Answer NXDOMAIN.
    case block
    /// Resolve this name instead and answer with a CNAME to it (SafeSearch).
    case rewrite(String)
    /// Answer here; the question is about the local network and has no business upstream.
    case answerLocally(DNSLocalAnswer)
}

/// Which rule decided, for a future "why was this blocked" view.
public enum DNSFilterReason: String, Sendable, Equatable {
    case upstreamHost, customAllow, customBlock, bypassGuard, safeSearch, listAllow, list
    case `private`
}

public struct DNSFilterDecision: Sendable, Equatable {
    public let action: DNSFilterAction
    /// `nil` when nothing matched and the name was simply forwarded.
    public let reason: DNSFilterReason?

    public init(_ action: DNSFilterAction, _ reason: DNSFilterReason?) {
        self.action = action
        self.reason = reason
    }
}

/// The decision for one query name.
///
/// The steps are read in order and the first that applies decides:
///
/// 0. **Private names** (`.local`, single labels, reverse lookups of private and loopback
///    ranges) are answered NXDOMAIN here. They describe this network, and sending them to a
///    public upstream leaks the network's layout for no answer.
/// 1. **The upstream's own hostnames** always resolve, whatever any list says, or the filter
///    would cut itself off from the server it forwards to.
/// 2. **Custom allow**, then 3. **custom block**: what the user typed is the most deliberate
///    statement there is, so it outranks everything below, and an allow outranks a block so
///    one exception can be carved out of a broad entry.
/// 4. **The bypass guard**, which a custom allow can override (a user who allows `dns.google`
///    on purpose gets it) but no list can. Without it a browser's built-in DNS-over-HTTPS or
///    iCloud Private Relay would route around the filter entirely.
/// 5. **SafeSearch** before the lists, so a list that blocks a search engine outright does not
///    stop its safe host from being served instead; the target itself is never on a list.
/// 6. **List allow** (`@@` lines), then 7. **list block**: a list's exceptions are part of that
///    list's meaning, so they apply across all downloaded lists.
/// 8. Everything else is forwarded.
public struct DNSFilterPolicy: Sendable {
    public var customAllowed: DomainSet
    public var customBlocked: DomainSet
    public var listBlocked: DomainSet
    public var listAllowed: DomainSet
    public var safeSearch: Bool
    public var youTube: YouTubeRestriction
    /// Lowercased, without trailing dots.
    public var upstreamHosts: Set<String>

    public init(
        customAllowed: DomainSet = .empty, customBlocked: DomainSet = .empty,
        listBlocked: DomainSet = .empty, listAllowed: DomainSet = .empty,
        safeSearch: Bool = false, youTube: YouTubeRestriction = .off, upstreamHosts: Set<String> = []
    ) {
        self.customAllowed = customAllowed
        self.customBlocked = customBlocked
        self.listBlocked = listBlocked
        self.listAllowed = listAllowed
        self.safeSearch = safeSearch
        self.youTube = youTube
        self.upstreamHosts = Set(upstreamHosts.map(Self.normalized))
    }

    /// Names that would let traffic skip the filter, blocked whenever the filter is on.
    ///
    /// - `mask.icloud.com`, `mask-h2.icloud.com`, `mask-api.icloud.com`: iCloud Private Relay.
    ///   Apple documents that a network answering these with NXDOMAIN makes devices fall back
    ///   to the network's DNS, which is what lets the filter see the queries at all.
    /// - `use-application-dns.net`: Firefox's canary domain. NXDOMAIN turns off Firefox's
    ///   automatic DNS-over-HTTPS (a user who enabled it by hand is caught by the list below).
    /// - Well-known public DNS-over-HTTPS and DNS-over-TLS endpoints. Browsers and apps that
    ///   bring their own resolver find them by name; with the name unresolvable they fall back
    ///   to the system resolver, which is this server. An app with a hard-coded IP still gets
    ///   past it, which only a firewall could stop.
    public static let bypassGuardDomains: [String] = [
        "mask.icloud.com", "mask-h2.icloud.com", "mask-api.icloud.com",
        "use-application-dns.net",
        "dns.google", "dns.google.com", "dns64.dns.google",
        "cloudflare-dns.com", "mozilla.cloudflare-dns.com", "chrome.cloudflare-dns.com",
        "1dot1dot1dot1.cloudflare-dns.com", "one.one.one.one",
        "family.cloudflare-dns.com", "security.cloudflare-dns.com",
        "dns.quad9.net", "dns9.quad9.net", "dns10.quad9.net", "dns11.quad9.net",
        "doh.opendns.com", "doh.familyshield.opendns.com",
        "dns.adguard.com", "dns.adguard-dns.com", "family.adguard-dns.com", "unfiltered.adguard-dns.com",
        "dns.nextdns.io", "doh.cleanbrowsing.org", "doh.mullvad.net", "dns.mullvad.net",
        "freedns.controld.com", "dns.controld.com", "doh.dns.sb", "dns.alidns.com", "doh.pub",
        "dns.switch.ch", "doh.libredns.gr",
    ]

    private static let bypassGuard = DomainSet(bypassGuardDomains)

    public func decide(_ name: String) -> DNSFilterDecision {
        let name = Self.normalized(name)
        if Self.isPrivate(name) { return DNSFilterDecision(.answerLocally(.nxdomain), .private) }
        if upstreamHosts.contains(name) { return DNSFilterDecision(.forwardUpstreamHost, .upstreamHost) }
        if customAllowed.matches(name) { return DNSFilterDecision(.forward, .customAllow) }
        if customBlocked.matches(name) { return DNSFilterDecision(.block, .customBlock) }
        if Self.bypassGuard.matches(name) { return DNSFilterDecision(.block, .bypassGuard) }
        if safeSearch, let target = SafeSearch.target(for: name, youTube: youTube) {
            return DNSFilterDecision(.rewrite(target), .safeSearch)
        }
        if listAllowed.matches(name) { return DNSFilterDecision(.forward, .listAllow) }
        if listBlocked.matches(name) { return DNSFilterDecision(.block, .list) }
        return DNSFilterDecision(.forward, nil)
    }

    private static func normalized(_ name: String) -> String {
        var name = name.lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        return name
    }

    /// Names about this network rather than the internet. The root (`""`) is not one of them.
    static func isPrivate(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        if labels.count == 1 || labels.last == "local" { return true }
        if name.hasSuffix(".in-addr.arpa") { return isPrivateIPv4Reverse(labels.dropLast(2)) }
        if name.hasSuffix(".ip6.arpa") { return isPrivateIPv6Reverse(labels.dropLast(2)) }
        return false
    }

    /// `d.c.b.a.in-addr.arpa` for 10/8, 127/8, 172.16/12 and 192.168/16. A partial name such
    /// as `10.in-addr.arpa` is the zone of the whole range and private too; `192.in-addr.arpa`
    /// alone is not, since most of 192/8 is public.
    private static func isPrivateIPv4Reverse(_ labels: ArraySlice<Substring>) -> Bool {
        let octets = labels.reversed().map { Int($0) }
        guard let first = octets.first ?? nil else { return false }
        let second: Int? = octets.count > 1 ? octets[1] : nil
        switch first {
        case 10, 127: return true
        case 172: return second.map { (16...31).contains($0) } ?? false
        case 192: return second == 168
        default: return false
        }
    }

    /// Nibble names under `ip6.arpa` for fc00::/7 (unique local), fe80::/10 (link local) and
    /// ::1 (loopback). The most significant nibble is the label next to `ip6.arpa`.
    private static func isPrivateIPv6Reverse(_ labels: ArraySlice<Substring>) -> Bool {
        let nibbles = labels.reversed().map { $0.count == 1 ? Int($0, radix: 16) : nil }
        guard !nibbles.isEmpty, nibbles.allSatisfy({ $0 != nil }) else { return false }
        let values = nibbles.compactMap { $0 }
        if values.count == 32, values.dropLast().allSatisfy({ $0 == 0 }), values.last == 1 { return true }
        guard values[0] == 0xF, values.count >= 2 else { return false }
        if values[1] == 0xC || values[1] == 0xD { return true }
        return values[1] == 0xE && values.count >= 3 && (0x8...0xB).contains(values[2])
    }
}
