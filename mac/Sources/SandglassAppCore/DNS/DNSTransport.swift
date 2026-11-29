import Foundation
import SandglassCore

/// How a lookup leaves the Mac: DNS-over-HTTPS to the chosen upstream, or — for the upstream's
/// own address, and as a fallback — plain DNS to that operator's fixed addresses.
public protocol DNSTransporting: Sendable {
    /// Posts a wire-format query to the DNS-over-HTTPS address and answers the wire response.
    func overHTTPS(_ query: Data, url: String) async throws -> Data
    /// Sends a wire-format query over UDP to one of the addresses, in order, and answers the
    /// first response.
    func plain(_ query: Data, servers: [String]) async throws -> Data
}

public enum DNSTransportError: Error, Equatable {
    case badAddress
    case status(Int)
    case noAnswer
}

public final class DNSTransport: DNSTransporting, @unchecked Sendable {
    // `@unchecked` because `URLSession` is thread-safe but not marked `Sendable` in this SDK.
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        configuration.httpMaximumConnectionsPerHost = 4
        // Nothing about a lookup is worth keeping on disk, and a proxy in the system settings
        // must not see the names either.
        configuration.urlCache = nil
        configuration.connectionProxyDictionary = [:]
        session = URLSession(configuration: configuration)
    }

    public func overHTTPS(_ query: Data, url: String) async throws -> Data {
        guard let address = URL(string: url), address.scheme == "https" else {
            throw DNSTransportError.badAddress
        }
        var request = URLRequest(url: address)
        request.httpMethod = "POST"
        request.setValue("application/dns-message", forHTTPHeaderField: "Content-Type")
        request.setValue("application/dns-message", forHTTPHeaderField: "Accept")
        request.httpBody = query
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, data.count >= 12 else { throw DNSTransportError.status(status) }
        return data
    }

    public func plain(_ query: Data, servers: [String]) async throws -> Data {
        try await Task.detached {
            for server in servers {
                if let answer = Self.udpExchange(query, server: server, timeout: 2) { return answer }
            }
            throw DNSTransportError.noAnswer
        }.value
    }

    /// One UDP exchange with a timeout, on a blocking socket: small, short and off the main
    /// thread, which is all a fallback needs. Only IPv4 addresses are used here.
    static func udpExchange(_ query: Data, server: String, timeout: Int) -> Data? {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(53).bigEndian
        guard inet_pton(AF_INET, server, &address.sin_addr) == 1 else { return nil }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }
        let sent = query.withUnsafeBytes { send(fd, $0.baseAddress, query.count, 0) }
        guard sent == query.count else { return nil }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let received = recv(fd, &buffer, buffer.count, 0)
        guard received >= 12 else { return nil }
        // Only an answer to this question counts: same id as the query.
        guard buffer[0] == query[query.startIndex], buffer[1] == query[query.startIndex + 1]
        else { return nil }
        return Data(buffer[0..<received])
    }
}
