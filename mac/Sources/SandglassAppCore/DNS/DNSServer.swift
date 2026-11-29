import Foundation
import Network

/// The listening half of the DNS filter: port 53 on this Mac, UDP and TCP, answering only the
/// Mac itself.
///
/// **No administrator needed.** macOS lets an ordinary process take a port below 1024 as long as
/// it listens on every address rather than on one, so that is what this does — and then refuses
/// every packet that does not come from loopback, so nothing on the network the Mac is on can use
/// it as a resolver. The Mac's own resolver, pointed at 127.0.0.1, is the only client it serves.
public final class DNSServer: @unchecked Sendable {
    /// Answers one query. `overUDP` tells the handler to keep the answer within what a UDP
    /// client can take, truncating if it must, so the client asks again over TCP.
    public typealias Handler = @Sendable (_ query: Data, _ overUDP: Bool) async -> Data?

    private let handler: Handler
    private let queue = DispatchQueue(label: "sandglass.dns.server")
    private var udpSocket: Int32 = -1
    private var udpSource: DispatchSourceRead?
    private var tcpListener: NWListener?
    // Guarded by `queue`.

    public static let port: UInt16 = 53

    public init(handler: @escaping Handler) {
        self.handler = handler
    }

    deinit { stop() }

    /// Starts listening. Throws when the port is taken or refused — the one failure the app
    /// shows, because a Mac pointed at a filter that is not listening has no DNS at all.
    public func start() throws {
        try queue.sync {
            guard udpSocket < 0 else { return }
            let fd = try Self.boundUDPSocket(port: Self.port)
            udpSocket = fd
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.readDatagram() }
            source.setCancelHandler { close(fd) }
            source.resume()
            udpSource = source
            do {
                tcpListener = try startTCP()
            } catch {
                // UDP is what resolvers use; TCP only carries answers too long for it. A filter
                // without TCP still filters, so its failure is not the whole filter's.
                tcpListener = nil
            }
        }
    }

    public func stop() {
        queue.sync {
            udpSource?.cancel()
            udpSource = nil
            udpSocket = -1
            tcpListener?.cancel()
            tcpListener = nil
        }
    }

    public var isRunning: Bool { queue.sync { udpSocket >= 0 } }

    // MARK: - UDP

    private static func boundUDPSocket(port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw POSIXError(.init(rawValue: code) ?? .EADDRINUSE)
        }
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        return fd
    }

    /// Drains every datagram waiting, since one read event can stand for several.
    private func readDatagram() {
        while readOneDatagram() {}
    }

    private func readOneDatagram() -> Bool {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var from = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let fd = udpSocket
        let count = withUnsafeMutablePointer(to: &from) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                recvfrom(fd, &buffer, buffer.count, 0, $0, &length)
            }
        }
        guard count >= 0 else { return false }   // EAGAIN: nothing left
        guard count >= 12, Self.isLoopback(from) else { return true }
        let query = Data(buffer[0..<count])
        let handler = handler
        let reply = from
        Task {
            guard let answer = await handler(query, true) else { return }
            self.queue.async { self.send(answer, to: reply) }
        }
        return true
    }

    private func send(_ answer: Data, to address: sockaddr_in) {
        guard udpSocket >= 0 else { return }
        var address = address
        let fd = udpSocket
        _ = answer.withUnsafeBytes { bytes in
            withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes.baseAddress, answer.count, 0, $0,
                           socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    static func isLoopback(_ address: sockaddr_in) -> Bool {
        // 127.0.0.0/8, in network byte order.
        (UInt32(bigEndian: address.sin_addr.s_addr) >> 24) == 127
    }

    // MARK: - TCP

    private func startTCP() throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: Self.port)!)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            guard Self.isLoopback(connection.endpoint) else { connection.cancel(); return }
            connection.start(queue: self.queue)
            self.readTCP(on: connection)
        }
        listener.start(queue: queue)
        return listener
    }

    static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return address.isLoopback
        case .ipv6(let address): return address.isLoopback
        default: return false
        }
    }

    /// One length-prefixed message after another until the client closes, as RFC 7766 has it.
    private func readTCP(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 2, maximumLength: 2) { [weak self] head, _, done, error in
            guard let self, let head, head.count == 2, error == nil, !done else {
                connection.cancel()
                return
            }
            let length = Int(head[head.startIndex]) << 8 | Int(head[head.startIndex + 1])
            guard length >= 12 else { connection.cancel(); return }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, error in
                guard let body, body.count == length, error == nil else {
                    connection.cancel()
                    return
                }
                let handler = self.handler
                Task {
                    guard let answer = await handler(body, false), answer.count <= 65_535 else {
                        connection.cancel()
                        return
                    }
                    var framed = Data([UInt8(answer.count >> 8), UInt8(answer.count & 0xff)])
                    framed.append(answer)
                    connection.send(content: framed, completion: .contentProcessed { _ in
                        self.readTCP(on: connection)
                    })
                }
            }
        }
    }
}
