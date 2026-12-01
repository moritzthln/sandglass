import Foundation
import Observation
import SandglassCore

/// The DNS filter as the app runs it: the server, the resolver behind it, the lists, the Mac's
/// DNS settings and the guard that notices when they are routed around.
///
/// Owned by `AppState`, which asks `tick(settings:)` once a second and holds every group while
/// the answer says the filter was bypassed. The settings page reads `snapshot` and calls the two
/// actions that need the Mac password — `pointMacAtFilter()` and `giveMacItsDNSBack()`.
@MainActor
@Observable
public final class DNSFilterController {
    /// Everything the settings page shows about the filter.
    public struct Snapshot: Equatable, Sendable {
        public var status: DNSGuardStatus = .off
        public var serverRunning = false
        public var serverProblem: String?
        public var actionProblem: String?
        public var working = false
        public var profileInstalled = false
        public var counters = DNSResolver.Counters()
        public var lists: [String: BlocklistStore.Entry] = [:]
        public var blockedDomainCount = 0
        public var loadingLists = false
    }

    public private(set) var snapshot = Snapshot()

    @ObservationIgnored public let directory: URL
    @ObservationIgnored private let system: SystemDNSControlling
    @ObservationIgnored private let resolver: DNSResolver
    @ObservationIgnored private let server: DNSServer
    @ObservationIgnored private let lists: BlocklistStore
    @ObservationIgnored private let recordStore: DNSFilterRecordStore
    @ObservationIgnored private var record: DNSFilterRecord
    @ObservationIgnored private var applied: DNSFilterSettings?
    @ObservationIgnored private var listSets: [String: ParsedList] = [:]
    @ObservationIgnored private var mergeTask: Task<Void, Never>?

    /// One downloaded list, parsed into the sets the policy looks names up in.
    private struct ParsedList: Sendable {
        let blocked: DomainSet
        let allowed: DomainSet
    }
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private let lookup: SystemLookingUp
    @ObservationIgnored private var canary = DNSCanaryTracker()
    @ObservationIgnored private var canaryInFlight = false

    public init(
        directory: URL,
        system: SystemDNSControlling = MacSystemDNS(),
        transport: DNSTransporting = DNSTransport(),
        lookup: SystemLookingUp = SystemResolverLookup()
    ) {
        self.directory = directory
        self.lookup = lookup
        self.system = system
        lists = BlocklistStore(directory: directory)
        recordStore = DNSFilterRecordStore(directory: directory)
        // A profile offered before the app last stopped may hold a removal password; it has had
        // all the time it needed.
        BrowserPolicyProfile.removeOffer(in: directory, now: .distantFuture)
        record = recordStore.load()
        let resolver = DNSResolver(
            rules: .init(
                filtering: false, policy: DNSFilterPolicy(), upstream: .cloudflareFamily
            ),
            transport: transport
        )
        self.resolver = resolver
        server = DNSServer { query, overUDP in await resolver.answer(query, overUDP: overUDP) }
    }

    // MARK: - Once a second

    /// Brings the filter in line with the settings and answers where it stands. Cheap: the
    /// system's DNS is one dictionary read, the profile is checked every five seconds, the lists
    /// every hour.
    @discardableResult
    public func tick(settings: DNSFilterSettings) -> DNSGuardStatus {
        if settings != applied { apply(settings) }
        ticks += 1
        let servers = system.currentServers()
        if ticks % 5 == 1 {
            snapshot.profileInstalled = BrowserPolicyProfile.isInstalled()
            BrowserPolicyProfile.removeOffer(in: directory)
        }
        if ticks % 3600 == 0, settings.enabled { refreshListsIfDue(settings) }
        let next = DNSGuard.advancing(
            record, enabled: settings.enabled, servers: servers,
            profileInstalled: snapshot.profileInstalled
        )
        if next != record {
            record = next
            recordStore.save(record)
        }
        checkLookupsReachFilter(settings: settings, servers: servers)
        let status = DNSGuard.status(
            enabled: settings.enabled, record: record, servers: servers,
            profileInstalled: snapshot.profileInstalled,
            lookupsReachFilter: canary.lookupsReachFilter,
            lookupsVouched: servers.map(canary.vouches(for:)) ?? false
        )
        keepServer(running: settings.enabled || status == .releasing || pointsHere(servers))
        if snapshot.status != status { snapshot.status = status }
        if ticks % 2 == 0 { Task { await refreshCounters() } }
        return status
    }

    /// While the filter is on, set up and answering, asks the system resolver for a canary name
    /// now and then — see `DNSCanary`. Also while the Mac's DNS points elsewhere: a VPN resolver
    /// that forwards here is told apart from a real bypass only this way. With no network or no
    /// filter running there is nothing to check, and the count starts over.
    private func checkLookupsReachFilter(settings: DNSFilterSettings, servers: [String]?) {
        guard settings.enabled, record.armed, let servers, server.isRunning else {
            canary.reset()
            return
        }
        guard !canaryInFlight, ticks % canary.interval == 3 % canary.interval else { return }
        canaryInFlight = true
        let lookup = lookup
        Task { [weak self] in
            let addresses = await lookup.addresses(of: DNSCanary.freshName())
            self?.canary.record(addresses, servers: servers)
            self?.canaryInFlight = false
        }
    }

    private func pointsHere(_ servers: [String]?) -> Bool {
        servers.map(DNSGuard.pointsAtFilter) ?? false
    }

    /// The server runs whenever the Mac's DNS points at it — filtering while the filter is on,
    /// passing everything through while it is being switched off — because a Mac pointed at a
    /// port nobody answers has no internet at all.
    private func keepServer(running: Bool) {
        if running, !server.isRunning {
            do {
                try server.start()
                snapshot.serverRunning = true
                snapshot.serverProblem = nil
            } catch {
                snapshot.serverRunning = false
                snapshot.serverProblem = "The filter could not take port 53: "
                    + error.localizedDescription
            }
        } else if !running, server.isRunning {
            server.stop()
            snapshot.serverRunning = false
        }
    }

    private func refreshCounters() async {
        let counters = await resolver.snapshot()
        if snapshot.counters != counters { snapshot.counters = counters }
    }

    /// Whether the adult and gambling lists block `domain`, a name above it or anything under
    /// it — `QuickAllow`'s one question that needs the lists. Read from the downloaded files
    /// whether or not they are ticked, off the main thread: a few megabytes, asked rarely.
    public func protectedListsCover(_ domain: String) async -> Bool {
        let store = lists
        var texts: [String] = []
        for id in QuickAllow.protectedLists {
            guard let entry = DNSBlocklist.entry(id: id) else { continue }
            if let text = await store.cachedText(for: .init(id: entry.id, url: entry.url)) {
                texts.append(text)
            }
        }
        let found = texts
        return await Task.detached(priority: .userInitiated) {
            found.contains { text in
                let blocked = DomainList.parse(text).blocked
                return QuickAllow.covers(domain, blocked: DomainSet(blocked), entries: blocked)
            }
        }.value
    }

    // MARK: - Settings

    private func apply(_ settings: DNSFilterSettings) {
        let previous = applied
        applied = settings
        pushRules(settings)
        let sources = BlocklistStore.sources(for: settings)
        if previous.map(BlocklistStore.sources(for:)) != sources || listSets.isEmpty {
            loadLists(sources, refresh: settings.enabled)
        }
    }

    /// Merges the wanted lists off the main thread — a few million hashes take a moment — and
    /// hands the result to the resolver. A newer push cancels an older one still merging.
    private func pushRules(_ settings: DNSFilterSettings) {
        let wanted = BlocklistStore.sources(for: settings).compactMap { listSets[$0.id] }
        let resolver = resolver
        mergeTask?.cancel()
        mergeTask = Task { [weak self] in
            let policy = await Task.detached(priority: .utility) {
                DNSFilterPolicy(
                    customAllowed: DomainSet(settings.allowedDomains.map(DNSFilterSettings.normalized)),
                    customBlocked: DomainSet(settings.blockedDomains.map(DNSFilterSettings.normalized)),
                    listBlocked: DomainSet(merging: wanted.map(\.blocked)),
                    listAllowed: DomainSet(merging: wanted.map(\.allowed)),
                    safeSearch: settings.safeSearch,
                    youTube: settings.youTube,
                    upstreamHosts: Set([settings.upstream.host].compactMap { $0 })
                )
            }.value
            guard !Task.isCancelled else { return }
            self?.snapshot.blockedDomainCount = policy.listBlocked.count
            await resolver.update(.init(
                filtering: settings.enabled, policy: policy, upstream: settings.upstream
            ))
        }
    }

    // MARK: - Lists

    /// Reads every list from disk at once, then downloads the ones that are due. Each finished
    /// list is pushed to the resolver as it lands, so a slow download holds up nothing else.
    private func loadLists(_ sources: [BlocklistStore.Source], refresh: Bool) {
        loadTask?.cancel()
        snapshot.loadingLists = true
        let store = lists
        loadTask = Task { [weak self] in
            for source in sources {
                if let text = await store.cachedText(for: source) {
                    let date = await store.modificationDate(for: source)
                    await self?.adopt(source, text: text, updatedAt: date, problem: nil)
                }
            }
            if refresh {
                for source in sources where await store.isDue(source, now: Date()) {
                    if Task.isCancelled { break }
                    await self?.download(source)
                }
            }
            await store.prune(keeping: sources)
            self?.snapshot.loadingLists = false
        }
    }

    private func refreshListsIfDue(_ settings: DNSFilterSettings) {
        loadLists(BlocklistStore.sources(for: settings), refresh: true)
    }

    private func download(_ source: BlocklistStore.Source) async {
        do {
            let text = try await lists.download(source)
            await adopt(source, text: text, updatedAt: Date(), problem: nil)
        } catch {
            var entry = snapshot.lists[source.id] ?? .init(domains: 0, updatedAt: nil, problem: nil)
            entry.problem = "Could not download: " + error.localizedDescription
            snapshot.lists[source.id] = entry
        }
    }

    /// Parses off the main thread — a list can run to a million lines — and swaps it in.
    private func adopt(_ source: BlocklistStore.Source, text: String, updatedAt: Date?, problem: String?) async {
        let parsed = await Task.detached(priority: .utility) {
            let contents = DomainList.parse(text)
            return ParsedList(blocked: DomainSet(contents.blocked), allowed: DomainSet(contents.allowed))
        }.value
        listSets[source.id] = parsed
        snapshot.lists[source.id] = .init(
            domains: parsed.blocked.count, updatedAt: updatedAt, problem: problem
        )
        if let applied { pushRules(applied) }
    }

    // MARK: - The two steps that need the Mac password

    /// Points every network service at the filter. Answers nil when it went through, or the
    /// sentence to show. What each service used before is kept, so switching the filter off can
    /// give it back — and a repair after a new service appeared keeps what the first run saved.
    public func pointMacAtFilter() async -> String? {
        snapshot.working = true
        defer { snapshot.working = false }
        // The server first: the moment the Mac points here, something has to answer.
        keepServer(running: true)
        do {
            let previous = try await system.pointAtFilter()
            for (service, servers) in previous where record.previousServers[service] == nil {
                record.previousServers[service] = servers
            }
            recordStore.save(record)
            snapshot.actionProblem = nil
            return nil
        } catch {
            let message = error.localizedDescription
            snapshot.actionProblem = message
            return message
        }
    }

    /// Gives every network service back what it used before the filter.
    public func giveMacItsDNSBack() async -> String? {
        snapshot.working = true
        defer { snapshot.working = false }
        do {
            try await system.restore(record.previousServers)
            record.previousServers = [:]
            recordStore.save(record)
            snapshot.actionProblem = nil
            return nil
        } catch {
            let message = error.localizedDescription
            snapshot.actionProblem = message
            return message
        }
    }

    /// Writes the browser profile, locked with `removalPassword` if one is given, and answers
    /// where it is, for the app to open.
    public func browserProfileFile(removalPassword: String? = nil) throws -> URL {
        try BrowserPolicyProfile.offerForInstall(in: directory, removalPassword: removalPassword)
    }
}
