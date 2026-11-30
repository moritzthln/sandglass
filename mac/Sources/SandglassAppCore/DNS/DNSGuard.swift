import Foundation
import SandglassCore

/// What the DNS filter knows about itself that is not a setting: whether the Mac's DNS was ever
/// pointed at it, what each network service used before, and whether the browser profile was
/// seen installed. Kept in its own small file next to the settings — see `DNSFilterRecordStore`.
public struct DNSFilterRecord: Codable, Equatable, Sendable {
    /// The Mac's DNS went through the filter at least once since it was switched on. Only from
    /// then on is DNS going elsewhere a bypass: before it, the filter simply was not set up yet.
    public var armed: Bool
    /// What each network service used before the filter, to give back when it is switched off.
    public var previousServers: [String: [String]]
    /// The browser profile was seen installed while the filter was on. From then on, its going
    /// missing is a bypass too.
    public var profileSeen: Bool

    public init(armed: Bool = false, previousServers: [String: [String]] = [:], profileSeen: Bool = false) {
        self.armed = armed
        self.previousServers = previousServers
        self.profileSeen = profileSeen
    }
}

/// Where the filter stands this second, worked out from the setting, the record and what the
/// system shows. Pure, so every combination can be tested; the app asks it once a tick.
public enum DNSGuardStatus: Equatable, Sendable {
    /// Switched off and nothing of it left in the system.
    case off
    /// Switched on, but the Mac's DNS has not been pointed at it yet — the one step that needs
    /// the Mac password. Nothing is held: the filter was never running, so nothing was bypassed.
    case needsSetup
    /// Running, and the Mac's DNS goes through it.
    case active
    /// Switched on, set up, and the Mac's DNS now goes somewhere else — or the browser profile
    /// that keeps browsers on it was removed. Every group is held until it is put back.
    case bypassed(DNSBypass)
    /// Switched off, but the Mac's DNS still points at the filter, which keeps answering without
    /// filtering until the DNS is given back.
    case releasing

    public var holdsGroups: Bool {
        if case .bypassed = self { return true }
        return false
    }
}

public enum DNSBypass: Equatable, Sendable {
    /// The Mac's DNS no longer points at the filter: changed by hand, by a VPN, or a new network
    /// service that came up with its own.
    case dnsChanged(servers: [String])
    /// The browser profile that switches off the browsers' own encrypted DNS was removed.
    case profileRemoved
    /// The settings point at the filter, but lookups never reach it: an encrypted DNS profile,
    /// a VPN's DNS proxy or a DNS app takes them first. Seen by the canary check.
    case lookupsGoElsewhere
}

public enum DNSGuard {
    /// Whether the Mac's resolver sends everything to the filter. Loopback only: a second,
    /// outside address next to it would be a way around.
    public static func pointsAtFilter(_ servers: [String]) -> Bool {
        !servers.isEmpty && servers.allSatisfy { $0 == MacSystemDNS.filterAddress || $0 == "::1" }
    }

    /// `lookupsReachFilter` is the canary check's verdict: false only after several misses in a
    /// row, so a moment after waking or switching networks never holds anything.
    ///
    /// `lookupsVouched` says the filter answered the canary with exactly these servers in place:
    /// a VPN's own resolver that forwards to the filter. Only that lets other servers pass; a
    /// fresh change holds at once until a check proves it.
    public static func status(
        enabled: Bool, record: DNSFilterRecord, servers: [String]?, profileInstalled: Bool,
        lookupsReachFilter: Bool = true, lookupsVouched: Bool = false
    ) -> DNSGuardStatus {
        let pointed = servers.map(pointsAtFilter)
        guard enabled else {
            return pointed == true ? .releasing : .off
        }
        // No network at all reads as "nothing to say": there is nothing to route around, and a
        // Mac waking up with Wi-Fi off must not hold every group.
        guard let servers, let pointed else { return record.armed ? .active : .needsSetup }
        guard record.armed else { return pointed ? .active : .needsSetup }
        if !pointed, !lookupsVouched { return .bypassed(.dnsChanged(servers: servers)) }
        if !lookupsReachFilter { return .bypassed(.lookupsGoElsewhere) }
        if record.profileSeen, !profileInstalled { return .bypassed(.profileRemoved) }
        return .active
    }

    /// The record after this second: arming once the DNS is seen pointed at the filter while it
    /// is on, noting the profile once it is seen, and forgetting both once it is switched off.
    public static func advancing(
        _ record: DNSFilterRecord, enabled: Bool, servers: [String]?, profileInstalled: Bool
    ) -> DNSFilterRecord {
        var next = record
        guard enabled else {
            next.armed = false
            next.profileSeen = false
            return next
        }
        if let servers, pointsAtFilter(servers) { next.armed = true }
        if next.armed, profileInstalled { next.profileSeen = true }
        return next
    }
}

/// The record's file, `dns-filter.json` beside the settings. Small, rewritten only when it
/// changes, and read once at launch.
public struct DNSFilterRecordStore: Sendable {
    public let url: URL

    public init(directory: URL) {
        url = directory.appendingPathComponent("dns-filter.json")
    }

    public func load() -> DNSFilterRecord {
        guard let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(DNSFilterRecord.self, from: data)
        else { return DNSFilterRecord() }
        return record
    }

    public func save(_ record: DNSFilterRecord) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(record) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
    }
}
