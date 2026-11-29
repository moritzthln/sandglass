import Foundation
import SystemConfiguration

/// The Mac's own DNS settings: what it resolves with right now, and the one privileged step the
/// DNS filter needs — pointing every network service at the filter, and back.
///
/// **No daemon.** The filter itself runs inside the app as an ordinary process (see
/// `DNSServer`); the only thing that needs an administrator is changing which DNS server each
/// network service uses, which `networksetup` does and the user approves with their Mac password
/// in the system's own dialog. Sandglass never sees that password.
public protocol SystemDNSControlling: Sendable {
    /// The addresses the Mac's resolver sends lookups to right now, or `nil` when there is no
    /// network at all — which nothing can route around, so it is never read as a bypass.
    func currentServers() -> [String]?
    /// Points every network service at the filter and answers what each one used before, as
    /// manually set addresses (empty for "whatever the network hands out").
    func pointAtFilter() async throws -> [String: [String]]
    /// Gives every network service back what it had before the filter, or the network's own
    /// DNS where nothing was recorded.
    func restore(_ previous: [String: [String]]) async throws
}

public enum SystemDNSError: Error, Equatable, LocalizedError {
    case cancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled: return "The Mac password was not entered, so nothing was changed."
        case .failed(let detail): return "macOS refused the change: \(detail)"
        }
    }
}

public struct MacSystemDNS: SystemDNSControlling {
    /// The address the filter answers on.
    public static let filterAddress = "127.0.0.1"

    public init() {}

    public func currentServers() -> [String]? {
        guard let store = SCDynamicStoreCreate(nil, "Sandglass" as CFString, nil, nil),
              let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString)
                as? [String: Any],
              let servers = value["ServerAddresses"] as? [String], !servers.isEmpty
        else { return nil }
        return servers
    }

    public func pointAtFilter() async throws -> [String: [String]] {
        let services = try Self.networkServices()
        var previous: [String: [String]] = [:]
        for service in services {
            let servers = try Self.manualServers(of: service)
            // A service already pointed at the filter has nothing of its own worth keeping.
            previous[service] = servers == [Self.filterAddress] ? [] : servers
        }
        let commands = services.map {
            "/usr/sbin/networksetup -setdnsservers \(Self.shellQuoted($0)) \(Self.filterAddress)"
        }
        try await Self.runAsAdministrator(commands + [Self.flushCommand])
        return previous
    }

    public func restore(_ previous: [String: [String]]) async throws {
        let services = try Self.networkServices()
        let commands = services.map { service -> String in
            let servers = previous[service] ?? []
            let value = servers.isEmpty ? "Empty" : servers.map(Self.shellQuoted).joined(separator: " ")
            return "/usr/sbin/networksetup -setdnsservers \(Self.shellQuoted(service)) \(value)"
        }
        try await Self.runAsAdministrator(commands + [Self.flushCommand])
    }

    private static let flushCommand =
        "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder"

    // MARK: - networksetup

    /// Every enabled network service. The first line of the listing is a note, and a disabled
    /// service is marked with a leading asterisk — it is skipped, and set when it is switched on
    /// and the guard notices the DNS moved.
    static func networkServices() throws -> [String] {
        let output = try run("/usr/sbin/networksetup", ["-listallnetworkservices"])
        return parseServices(output)
    }

    static func parseServices(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).dropFirst().map(String.init)
            .filter { !$0.hasPrefix("*") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    static func manualServers(of service: String) throws -> [String] {
        parseServers(try run("/usr/sbin/networksetup", ["-getdnsservers", service]))
    }

    /// `networksetup` says "There aren't any DNS Servers set on Wi-Fi." for none, and one
    /// address per line otherwise.
    static func parseServers(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { line in
            !line.isEmpty && line.allSatisfy { $0.isHexDigit || $0 == "." || $0 == ":" }
        }
    }

    /// Single-quoted for `/bin/sh`, with any single quote inside closed, escaped and reopened.
    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The shell commands, run once as administrator through the system's own password dialog.
    /// The script is handed to `osascript` as an argument, never through a shell, so only the
    /// quoting above stands between a service name and the command line — and service names
    /// come from `networksetup` itself.
    static func runAsAdministrator(_ commands: [String]) async throws {
        try await runAsAdministrator(
            commands, prompt: "Sandglass wants to send this Mac's DNS through its filter."
        )
    }

    /// The same, for another privileged step with its own sentence in the dialog.
    static func runAsAdministrator(_ commands: [String], prompt: String) async throws {
        let shell = commands.joined(separator: " && ")
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges "
            + "with prompt \"\(prompt)\""
        try await Task.detached {
            do {
                _ = try run("/usr/bin/osascript", ["-e", script])
            } catch SystemDNSError.failed(let detail) where detail.contains("-128") {
                throw SystemDNSError.cancelled
            }
        }.value
    }

    @discardableResult
    static func run(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let output = out.fileHandleForReading.readDataToEndOfFile()
        let error = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(decoding: error, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw SystemDNSError.failed(detail.isEmpty ? "exit \(process.terminationStatus)" : detail)
        }
        return String(decoding: output, as: UTF8.self)
    }
}
