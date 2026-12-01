import Foundation

/// Allowing a domain in the DNS filter without the passcode, for work: a scraping service, a
/// developer tool, a site a list caught by mistake. Asked for from outside the app with
/// `scripts/sandglass-allow`, which leaves a request file the app picks up within seconds.
///
/// It takes effect at once, so what it may allow is fixed here and not decided in the moment.
/// Refused, whatever is asked:
///
/// - anything the adult or gambling lists block, or that would unblock something they block
///   further down (allowing `example.com` allows every name under it);
/// - the bypass guard's encrypted-DNS and Private Relay names, which would switch the filter off
///   for whatever uses them;
/// - the search engines and YouTube hosts SafeSearch rewrites, since an allow outranks it;
/// - the user's own blocked domains, and the domains of their app groups;
/// - names too broad to mean one service: a single label, or a two-label public suffix such as
///   `co.uk`.
///
/// Every domain allowed this way is also written to `DNSFilterSettings.allowedWithoutCode`, so it
/// is listed apart in Settings and whoever holds the passcode sees it.
public enum QuickAllow {
    /// List ids whose blocks are never undone this way.
    public static let protectedLists = ["oisd-nsfw", "hagezi-nsfw", "hagezi-gambling"]

    public enum Refusal: Error, Equatable, Sendable {
        case notADomain
        case tooBroad
        case alreadyAllowed
        case protectedList
        case bypassGuard
        case safeSearch
        case ownBlock
        case group(String)

        public var sentence: String {
            switch self {
            case .notADomain: return "That is not a domain."
            case .tooBroad: return "Too broad: name one site, such as example.com."
            case .alreadyAllowed: return "Already allowed."
            case .protectedList: return "On the adult or gambling lists, or covers something they block. Only with the passcode."
            case .bypassGuard: return "An encrypted-DNS or Private Relay name that would switch the filter off. Only with the passcode."
            case .safeSearch: return "A search engine or YouTube host SafeSearch looks after. Only with the passcode."
            case .ownBlock: return "You blocked this domain yourself. Only with the passcode."
            case .group(let name): return "Part of the group \(name). Only with the passcode."
            }
        }
    }

    /// Second-level labels that make `<label>.<country>` a public suffix rather than a site.
    private static let suffixLabels: Set<String> = [
        "co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go", "gob", "nic", "mil",
    ]

    /// The domain to allow, or why not. `groupDomains` are the user's domain targets with the name
    /// of their group; `protectedListsCover` answers whether the protected lists block the name or
    /// anything under it.
    public static func check(
        _ raw: String, settings: DNSFilterSettings, groupDomains: [(domain: String, group: String)],
        protectedListsCover: (String) -> Bool
    ) -> Result<String, Refusal> {
        guard let domain = normalized(raw) else { return .failure(.notADomain) }
        let labels = domain.split(separator: ".")
        if labels.count < 2 { return .failure(.tooBroad) }
        if labels.count == 2, suffixLabels.contains(String(labels[0])) { return .failure(.tooBroad) }
        if settings.allowedDomains.map(DNSFilterSettings.normalized).contains(domain) {
            return .failure(.alreadyAllowed)
        }
        if DNSFilterPolicy.bypassGuardDomains.contains(where: { related($0, domain) }) {
            return .failure(.bypassGuard)
        }
        if coversSafeSearch(domain) { return .failure(.safeSearch) }
        if settings.blockedDomains.map(DNSFilterSettings.normalized).contains(where: { related($0, domain) }) {
            return .failure(.ownBlock)
        }
        if let hit = groupDomains.first(where: { related(DNSFilterSettings.normalized($0.domain), domain) }) {
            return .failure(.group(hit.group))
        }
        if protectedListsCover(domain) { return .failure(.protectedList) }
        return .success(domain)
    }

    /// Whether a block list blocks `domain`, a name above it, or anything under it.
    public static func covers(_ domain: String, blocked: DomainSet, entries: [String]) -> Bool {
        if blocked.matches(domain) { return true }
        let suffix = "." + domain
        return entries.contains { $0.hasSuffix(suffix) }
    }

    /// `a` and `b` are the same name, or one lies under the other.
    static func related(_ a: String, _ b: String) -> Bool {
        a == b || a.hasSuffix("." + b) || b.hasSuffix("." + a)
    }

    /// A host SafeSearch rewrites is this domain or lies under it.
    static func coversSafeSearch(_ domain: String) -> Bool {
        let probes = [domain, "www." + domain, "m." + domain, "start." + domain, "html." + domain]
        if probes.contains(where: { SafeSearch.target(for: $0, youTube: .strict) != nil }) { return true }
        return ["youtubei.googleapis.com", "youtube.googleapis.com", "www.youtube-nocookie.com"]
            .contains { related($0, domain) }
    }

    /// `https://www.Example.com/path` → `www.example.com`; `nil` for anything that is not a
    /// host name.
    public static func normalized(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let range = text.range(of: "://") { text = String(text[range.upperBound...]) }
        if let slash = text.firstIndex(where: { "/?#".contains($0) }) { text = String(text[..<slash]) }
        if let colon = text.firstIndex(of: ":") { text = String(text[..<colon]) }
        text = DNSFilterSettings.normalized(text)
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-.")
        guard !text.isEmpty, text.count <= 253, text.allSatisfy(allowed.contains),
              !text.hasPrefix("."), !text.contains("..")
        else { return nil }
        return text
    }
}

/// What `scripts/sandglass-allow` leaves for the app, and what the app answers.
public struct QuickAllowRequest: Codable, Equatable, Sendable {
    public var id: String
    public var domain: String

    public init(id: String = UUID().uuidString, domain: String) {
        self.id = id
        self.domain = domain
    }

    public static let fileName = "quick-allow-request.json"
}

public struct QuickAllowResult: Codable, Equatable, Sendable {
    public var id: String
    public var domain: String
    public var allowed: Bool
    public var message: String

    public init(id: String, domain: String, allowed: Bool, message: String) {
        self.id = id
        self.domain = domain
        self.allowed = allowed
        self.message = message
    }

    public static let fileName = "quick-allow-result.json"
}
