import Foundation

/// The DNS filter as the user set it up: whether it runs, which lists it blocks, what it does
/// about SafeSearch, and where the lookups it lets through are sent.
///
/// **Off unless switched on.** Sandglass is a blocker that works on apps and on browser tabs; the
/// DNS filter is a second layer for whoever wants one, and it is the only part of the app that
/// touches the Mac's network settings. A file written before it existed has it off, which is also
/// what a fresh install gets.
///
/// Part of the configuration rather than the state for the reason the settings lock is: these
/// are decisions the user made. Held by the same locks as every other setting — switching it off,
/// unticking a list, allowing a domain or changing where lookups go is the way out, so a running
/// lock refuses it; switching it on, ticking a list or blocking a domain always goes through. See
/// `EditDirection.dnsFilterHolds`.
public struct DNSFilterSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Catalogue ids of the downloaded lists to block — see `DNSBlocklist.catalogue`. Ids the
    /// catalogue no longer knows are kept as written and ignored, so a list that is retired in a
    /// later release does not quietly loosen the file's direction check.
    public var lists: [String]
    /// Lists of the user's own, as addresses. Downloaded and read like the catalogue's.
    public var customListURLs: [String]
    /// Domains blocked on top of every list, subdomains included.
    public var blockedDomains: [String]
    /// Domains never blocked, whatever the lists say. Subdomains included.
    public var allowedDomains: [String]
    /// Those of `allowedDomains` added without the passcode, through `QuickAllow`, so Settings can
    /// list them apart.
    public var allowedWithoutCode: [String]
    /// Google, Bing and DuckDuckGo answer with their safe search only.
    public var safeSearch: Bool
    /// YouTube's Restricted Mode, which hides a good deal of ordinary video as well; off unless
    /// chosen.
    public var youTube: YouTubeRestriction
    /// Where the lookups the filter lets through are answered.
    public var upstream: DNSUpstream

    /// What a fresh "on" starts with: the two adult-content lists and the guard against routing
    /// around the filter — the reason most people switch this on at all.
    public static let defaultLists = ["oisd-nsfw", "hagezi-nsfw", "hagezi-bypass"]

    public init(
        enabled: Bool = false,
        lists: [String] = DNSFilterSettings.defaultLists,
        customListURLs: [String] = [],
        blockedDomains: [String] = [],
        allowedDomains: [String] = [],
        allowedWithoutCode: [String] = [],
        safeSearch: Bool = true,
        youTube: YouTubeRestriction = .off,
        upstream: DNSUpstream = .cloudflareFamily
    ) {
        self.enabled = enabled
        self.lists = lists
        self.customListURLs = customListURLs
        self.blockedDomains = blockedDomains
        self.allowedDomains = allowedDomains
        self.allowedWithoutCode = allowedWithoutCode
        self.safeSearch = safeSearch
        self.youTube = youTube
        self.upstream = upstream
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, lists, customListURLs, blockedDomains, allowedDomains, allowedWithoutCode
        case safeSearch, youTube
        case upstream
    }

    /// Every key is optional on the way in, so a file written by a build that knew fewer of them
    /// reads as that build meant it plus today's defaults for the rest.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fresh = DNSFilterSettings()
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? fresh.enabled
        lists = try container.decodeIfPresent([String].self, forKey: .lists) ?? fresh.lists
        customListURLs = try container.decodeIfPresent([String].self, forKey: .customListURLs) ?? []
        blockedDomains = try container.decodeIfPresent([String].self, forKey: .blockedDomains) ?? []
        allowedDomains = try container.decodeIfPresent([String].self, forKey: .allowedDomains) ?? []
        allowedWithoutCode = try container.decodeIfPresent([String].self, forKey: .allowedWithoutCode) ?? []
        safeSearch = try container.decodeIfPresent(Bool.self, forKey: .safeSearch) ?? fresh.safeSearch
        // An unknown spelling from a later build is read as the strictest this build knows,
        // rather than failing the whole file.
        youTube = (try? container.decodeIfPresent(YouTubeRestriction.self, forKey: .youTube))
            .flatMap { $0 } ?? (container.contains(.youTube) ? .strict : fresh.youTube)
        upstream = (try? container.decodeIfPresent(DNSUpstream.self, forKey: .upstream))
            .flatMap { $0 } ?? fresh.upstream
    }

    /// The domains as the filter compares them: trimmed, lowercased, without a leading `*.` or a
    /// trailing dot, empties dropped.
    public static func normalized(_ domain: String) -> String {
        var value = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("*.") { value.removeFirst(2) }
        while value.hasSuffix(".") { value.removeLast() }
        return value
    }
}

/// Where the filter sends what it does not answer itself. Always over DNS-over-HTTPS, so the
/// network the Mac is on sees neither the names nor the answers.
public enum DNSUpstream: Codable, Equatable, Hashable, Sendable {
    /// Cloudflare's family resolver, which blocks malware and adult content on its own as well —
    /// a second net under the lists. The default.
    case cloudflareFamily
    case cloudflare
    case quad9
    /// A NextDNS profile, by its id — so its lists, logs and settings apply too. Only what the
    /// cache does not answer is sent, which is what keeps a free profile under its monthly cap.
    case nextDNS(id: String)
    /// Any DNS-over-HTTPS address.
    case custom(url: String)

    /// The address lookups are posted to.
    public var url: String {
        switch self {
        case .cloudflareFamily: return "https://family.cloudflare-dns.com/dns-query"
        case .cloudflare: return "https://cloudflare-dns.com/dns-query"
        case .quad9: return "https://dns.quad9.net/dns-query"
        case .nextDNS(let id):
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            return "https://dns.nextdns.io/" + trimmed
        case .custom(let url): return url.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// The upstream's host name, which the filter must always be able to resolve for itself.
    public var host: String? {
        URLComponents(string: url)?.host?.lowercased()
    }

    /// Plain-DNS addresses the upstream's own host name is looked up at, and the fallback when
    /// DNS-over-HTTPS fails. The same operator's, so a fallback filters what the upstream would.
    public var bootstrapAddresses: [String] {
        switch self {
        case .cloudflareFamily: return ["1.1.1.3", "1.0.0.3"]
        case .cloudflare: return ["1.1.1.1", "1.0.0.1"]
        case .quad9: return ["9.9.9.9", "149.112.112.112"]
        case .nextDNS: return ["45.90.28.0", "45.90.30.0"]
        case .custom: return ["1.1.1.3", "1.0.0.3"]
        }
    }

    public var displayName: String {
        switch self {
        case .cloudflareFamily: return "Cloudflare for Families"
        case .cloudflare: return "Cloudflare"
        case .quad9: return "Quad9"
        case .nextDNS: return "NextDNS"
        case .custom: return "Custom"
        }
    }

    /// Whether the address can be used at all: https, with a host.
    public var isUsable: Bool {
        guard let components = URLComponents(string: url), components.scheme == "https",
              let host = components.host, !host.isEmpty else { return false }
        if case .nextDNS(let id) = self {
            return !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && id.allSatisfy { $0.isLetter || $0.isNumber }
        }
        return true
    }

    private enum CodingKeys: String, CodingKey { case kind, id, url }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .cloudflareFamily: try container.encode("cloudflareFamily", forKey: .kind)
        case .cloudflare: try container.encode("cloudflare", forKey: .kind)
        case .quad9: try container.encode("quad9", forKey: .kind)
        case .nextDNS(let id):
            try container.encode("nextDNS", forKey: .kind)
            try container.encode(id, forKey: .id)
        case .custom(let url):
            try container.encode("custom", forKey: .kind)
            try container.encode(url, forKey: .url)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .kind) {
        case "cloudflareFamily": self = .cloudflareFamily
        case "cloudflare": self = .cloudflare
        case "quad9": self = .quad9
        case "nextDNS": self = .nextDNS(id: try container.decode(String.self, forKey: .id))
        case "custom": self = .custom(url: try container.decode(String.self, forKey: .url))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind, in: container, debugDescription: "unknown upstream"
            )
        }
    }
}

/// One downloadable list the filter offers. The catalogue is the app's; which of them are
/// ticked is the user's — `DNSFilterSettings.lists`.
public struct DNSBlocklist: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let summary: String
    public let url: String

    /// Open lists, maintained daily by their authors, the same ones NextDNS and AdGuard offer.
    /// Downloaded straight from their authors — nothing passes through anybody else.
    public static let catalogue: [DNSBlocklist] = [
        DNSBlocklist(
            id: "oisd-nsfw", name: "Adult content (OISD NSFW)",
            summary: "Porn and other adult sites. The largest adult list there is.",
            url: "https://nsfw.oisd.nl/domainswild2"
        ),
        DNSBlocklist(
            id: "hagezi-nsfw", name: "Adult content (HaGeZi NSFW)",
            summary: "A second adult list, built differently — what one misses the other catches.",
            url: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/nsfw-onlydomains.txt"
        ),
        DNSBlocklist(
            id: "hagezi-bypass", name: "Ways around the filter",
            summary: "Encrypted DNS services, VPNs, proxies and Tor entry points that would route around this filter.",
            url: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/doh-vpn-proxy-bypass-onlydomains.txt"
        ),
        DNSBlocklist(
            id: "hagezi-gambling", name: "Gambling",
            summary: "Betting, casino and lottery sites.",
            url: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/gambling-onlydomains.txt"
        ),
        DNSBlocklist(
            id: "hagezi-pro", name: "Ads and trackers (HaGeZi Pro)",
            summary: "Advertising, tracking and telemetry. Occasionally breaks a site.",
            url: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/pro-onlydomains.txt"
        ),
        DNSBlocklist(
            id: "hagezi-tif", name: "Threats (HaGeZi TIF)",
            summary: "Malware, phishing, scams and crypto-jacking.",
            url: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/tif-onlydomains.txt"
        ),
    ]

    public static func entry(id: String) -> DNSBlocklist? {
        catalogue.first { $0.id == id }
    }
}

extension YouTubeRestriction {
    /// Off, moderate, strict — the order a direction check compares them in.
    public var strictness: Int {
        switch self {
        case .off: return 0
        case .moderate: return 1
        case .strict: return 2
        }
    }
}
