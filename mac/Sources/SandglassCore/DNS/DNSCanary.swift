import Foundation

/// The filter's way of checking that the Mac's own resolver really asks it.
///
/// Pointing the network services at the filter is not enough: an encrypted DNS profile, a VPN's
/// DNS proxy or a DNS app can sit above them and send every lookup somewhere else while the
/// settings still read 127.0.0.1. So the app looks up a fresh name under a suffix only the filter
/// answers, through the system resolver like any other app would. The filter answers it with
/// `address`; anything else — no answer, NXDOMAIN, another address — means something between the
/// apps and the filter took the lookup.
public enum DNSCanary {
    /// A top-level name that does not exist anywhere else, so no other resolver can answer it
    /// with the filter's address.
    public static let suffix = "check.sandglass-filter"
    /// TEST-NET-1: never a real host, so nothing else hands it out by accident.
    public static let address: [UInt8] = [192, 0, 2, 53]
    public static var addressString: String { address.map(String.init).joined(separator: ".") }

    /// A name never asked before, so no cache on the way can answer it.
    public static func freshName() -> String {
        "c" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") + "." + suffix
    }

    public static func isCanary(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered == suffix || lowered.hasSuffix("." + suffix)
    }
}

extension DNSResponse {
    /// The filter's answer to a canary name: its address for an A query, an empty answer for
    /// anything else, never cached (TTL 0).
    public static func canaryAnswer(for query: DNSQuery) -> DNSResponse {
        var records: [[UInt8]] = []
        if query.type == DNSRecordType.a,
           let record = DNSRecord(
               name: query.name, type: DNSRecordType.a, qclass: query.qclass, ttl: 0,
               data: .ipv4(DNSCanary.address)
           ).encoded()
        {
            records.append(record)
        }
        var out = header(for: query, responseCode: 0, answerCount: records.count)
        out.append(contentsOf: query.questionWire)
        for record in records { out.append(contentsOf: record) }
        return DNSResponse(built: out)
    }
}
