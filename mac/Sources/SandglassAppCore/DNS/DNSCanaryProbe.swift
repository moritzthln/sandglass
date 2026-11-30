import Darwin
import Foundation
import SandglassCore

/// Looks a name up the way every other app on the Mac does, through the system resolver.
public protocol SystemLookingUp: Sendable {
    /// The IPv4 addresses the system resolver hands back, empty when it finds none.
    func addresses(of name: String) async -> [String]
}

/// `getaddrinfo`, run off the main thread and given up on after a few seconds: a resolver that
/// does not answer at all is as much a miss as one that answers wrong.
public struct SystemResolverLookup: SystemLookingUp {
    public var timeout: Duration

    public init(timeout: Duration = .seconds(8)) {
        self.timeout = timeout
    }

    public func addresses(of name: String) async -> [String] {
        await withTaskGroup(of: [String].self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async {
                        continuation.resume(returning: Self.blockingLookup(name))
                    }
                }
            }
            group.addTask { [timeout] in
                try? await Task.sleep(for: timeout)
                return []
            }
            let first = await group.next() ?? []
            group.cancelAll()
            return first
        }
    }

    private static func blockingLookup(_ name: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(first) }
        var found: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            if entry.pointee.ai_family == AF_INET, let address = entry.pointee.ai_addr {
                address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
                    var raw = pointer.pointee.sin_addr
                    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &raw, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                        found.append(String(cString: buffer))
                    }
                }
            }
            cursor = entry.pointee.ai_next
        }
        return found
    }
}

/// Counts canary misses in a row. One answer from the filter clears them; only several misses
/// in a row say lookups go elsewhere, so a Mac just waking or changing networks holds nothing.
///
/// It also remembers which DNS servers the Mac had when the filter last answered. A VPN that puts
/// its own resolver in front and forwards to the filter (NordVPN with custom DNS 127.0.0.1) is
/// no bypass, but only an answer seen with exactly those servers says so.
public struct DNSCanaryTracker: Equatable, Sendable {
    public static let missesToHold = 3
    /// Seconds between checks while all is well, and while misses are piling up or holding.
    public static let calmInterval = 30
    public static let waryInterval = 10

    public private(set) var misses = 0
    /// The servers the Mac had when the filter last answered the canary; `nil` after a miss.
    public private(set) var answeredWith: [String]?

    public init() {}

    public var lookupsReachFilter: Bool { misses < Self.missesToHold }
    public var interval: Int {
        misses == 0 && answeredWith != nil ? Self.calmInterval : Self.waryInterval
    }

    /// Whether the last check, made with exactly these servers, was answered by the filter.
    public func vouches(for servers: [String]) -> Bool { answeredWith == servers }

    /// `servers` are the Mac's DNS servers when the check was asked.
    public mutating func record(_ addresses: [String], servers: [String] = []) {
        if addresses.contains(DNSCanary.addressString) {
            misses = 0
            answeredWith = servers
        } else {
            misses += 1
            answeredWith = nil
        }
    }

    public mutating func reset() {
        misses = 0
        answeredWith = nil
    }
}
