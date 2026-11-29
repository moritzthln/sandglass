import Foundation
import SandglassCore

/// The thinking half of the DNS filter: one query in, one answer out.
///
/// Each query is decided by `DNSFilterPolicy` — blocked, rewritten to SafeSearch, answered
/// locally, or let through — and what is let through is answered from the cache where it can be,
/// so the upstream sees as little as possible. An actor, because the server hands it queries
/// from many tasks at once and the cache and the counters are its own.
public actor DNSResolver {
    /// What the filter has done since launch, for the settings page.
    public struct Counters: Equatable, Sendable {
        public var queries = 0
        public var blocked = 0
        public var fromCache = 0
        public var upstream = 0
        public var failed = 0

        public init() {}
    }

    /// Everything a decision needs, rebuilt whenever the settings or a list change.
    public struct Rules: Sendable {
        public var filtering: Bool
        public var policy: DNSFilterPolicy
        public var upstream: DNSUpstream

        public init(filtering: Bool, policy: DNSFilterPolicy, upstream: DNSUpstream) {
            self.filtering = filtering
            self.policy = policy
            self.upstream = upstream
        }
    }

    private let transport: DNSTransporting
    private var rules: Rules
    private var cache = DNSCache()
    private(set) var counters = Counters()
    private let clock: @Sendable () -> Date

    public init(
        rules: Rules, transport: DNSTransporting, clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.rules = rules
        self.transport = transport
        self.clock = clock
    }

    /// New rules take effect on the next query. The cache is emptied when what is filtered or
    /// where it goes changed, so an answer allowed under the old rules is not served under the new.
    public func update(_ new: Rules) {
        rules = new
        cache = DNSCache()
    }

    public func snapshot() -> Counters { counters }

    /// The answer to one wire-format query, or nil for something that is not a query at all —
    /// which the server then simply does not answer.
    public func answer(_ data: Data, overUDP: Bool) async -> Data? {
        let raw = [UInt8](data)
        guard let query = DNSQuery(bytes: raw) else { return nil }
        counters.queries += 1
        var response = await respond(to: query, raw: raw)
        if overUDP { response = response.truncated(forUDPLimit: query.udpResponseLimit) }
        return Data(response.bytes)
    }

    private func respond(to query: DNSQuery, raw: [UInt8]) async -> DNSResponse {
        // Answered whether filtering or not: the app's check that lookups really reach here.
        if DNSCanary.isCanary(query.name) { return .canaryAnswer(for: query) }
        guard rules.filtering else { return await forward(query, raw: raw) }
        switch rules.policy.decide(query.name).action {
        case .forwardUpstreamHost:
            return await bootstrap(query, raw: raw)
        case .forward:
            return await forward(query, raw: raw)
        case .block:
            counters.blocked += 1
            return .nxdomain(for: query)
        case .answerLocally:
            return .nxdomain(for: query)
        case .rewrite(let target):
            return await safeSearch(query, target: target)
        }
    }

    /// Through the cache, then the upstream over HTTPS, then the operator's plain addresses.
    private func forward(_ query: DNSQuery, raw: [UInt8]) async -> DNSResponse {
        let now = clock()
        if let cached = cache.lookup(query, now: now), let response = DNSResponse(bytes: cached) {
            counters.fromCache += 1
            return response
        }
        guard let fetched = await fetch(raw, query: query) else {
            counters.failed += 1
            return .servfail(for: query)
        }
        cache.store(fetched, for: query, now: now)
        return fetched.withID(query.id)
    }

    private func fetch(_ raw: [UInt8], query: DNSQuery) async -> DNSResponse? {
        counters.upstream += 1
        let upstream = rules.upstream
        // RFC 8484 asks for id zero over HTTPS, so caches along the way can share answers.
        if let bytes = try? await transport.overHTTPS(Data(Self.withID(raw, 0)), url: upstream.url),
           let response = DNSResponse(bytes: [UInt8](bytes)) {
            return response
        }
        return await plain(raw, servers: upstream.bootstrapAddresses)
    }

    /// A plain query with a fresh id, and only an answer carrying that id back.
    private func plain(_ raw: [UInt8], servers: [String]) async -> DNSResponse? {
        let id = Self.randomID()
        guard let bytes = try? await transport.plain(Data(Self.withID(raw, id)), servers: servers),
              let response = DNSResponse(bytes: [UInt8](bytes)), response.id == id
        else { return nil }
        return response
    }

    /// The upstream's own name, looked up at its operator's plain addresses — the one lookup
    /// that cannot go over HTTPS, because HTTPS needs its answer first.
    private func bootstrap(_ query: DNSQuery, raw: [UInt8]) async -> DNSResponse {
        let now = clock()
        if let cached = cache.lookup(query, now: now), let response = DNSResponse(bytes: cached) {
            return response
        }
        guard let answer = await plain(raw, servers: rules.upstream.bootstrapAddresses) else {
            counters.failed += 1
            return .servfail(for: query)
        }
        cache.store(answer, for: query, now: now)
        return answer.withID(query.id)
    }

    /// The search engine's safe address in place of its own: the target is looked up, and the
    /// answer is given under the name that was asked, with the CNAME that says why.
    private func safeSearch(_ query: DNSQuery, target: String) async -> DNSResponse {
        guard let raw = DNSQuery.encode(id: 0, name: target, type: query.type, qclass: query.qclass),
              let targetQuery = DNSQuery(bytes: raw)
        else { return .servfail(for: query) }
        let upstreamAnswer = await forward(targetQuery, raw: raw)
        return .safeSearchAnswer(for: query, target: target, upstream: upstreamAnswer)
    }

    private static func withID(_ raw: [UInt8], _ id: UInt16) -> [UInt8] {
        guard raw.count >= 2 else { return raw }
        var out = raw
        out[0] = UInt8(id >> 8)
        out[1] = UInt8(id & 0xFF)
        return out
    }

    /// A fresh id for a plain query, so a spoofed answer has to guess it. The system generator
    /// is the cryptographic one on Apple platforms.
    private static func randomID() -> UInt16 {
        UInt16.random(in: .min ... .max)
    }
}
