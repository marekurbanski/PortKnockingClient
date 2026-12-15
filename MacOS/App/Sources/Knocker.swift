import Darwin
import Foundation

/// Sends the UDP packets of a connection, one by one, with a pause between them.
enum Knocker {
    struct KnockError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Blocking - call it off the main thread.
    /// `progress` gets (packet number, total) after every packet.
    static func knock(_ conn: Connection, progress: ((Int, Int) -> Void)? = nil) throws {
        var resolved: [String: sockaddr_storage] = [:]
        for (i, k) in conn.knocks.enumerated() {
            let host = k.host ?? conn.host
            var addr: sockaddr_storage
            if let cached = resolved[host] {
                addr = cached
            } else {
                addr = try resolve(host)
                resolved[host] = addr
            }
            try send(k.text, to: &addr, port: k.port, host: host)
            progress?(i + 1, conn.knocks.count)
            if i < conn.knocks.count - 1, conn.delayMs > 0 {
                usleep(useconds_t(conn.delayMs) * 1000)
            }
        }
    }

    /// Host name or IPv4/IPv6 address -> socket address (IPv4 preferred).
    static func resolve(_ host: String) throws -> sockaddr_storage {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_protocol = IPPROTO_UDP
        var result: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, nil, &hints, &result)
        guard rc == 0, let first = result else {
            throw KnockError(message: "Can't find the address of '\(host)': " + String(cString: gai_strerror(rc)))
        }
        defer { freeaddrinfo(result) }
        var pick = first
        var p: UnsafeMutablePointer<addrinfo>? = first
        while let cur = p {
            if cur.pointee.ai_family == AF_INET { pick = cur; break }
            p = cur.pointee.ai_next
        }
        var storage = sockaddr_storage()
        memcpy(&storage, pick.pointee.ai_addr, Int(pick.pointee.ai_addrlen))
        return storage
    }

    private static func send(_ text: String, to addr: inout sockaddr_storage, port: UInt16, host: String) throws {
        let family = Int32(addr.ss_family)
        let length: socklen_t
        if family == AF_INET {
            withUnsafeMutableBytes(of: &addr) { raw in
                raw.baseAddress!.assumingMemoryBound(to: sockaddr_in.self).pointee.sin_port = port.bigEndian
            }
            length = socklen_t(MemoryLayout<sockaddr_in>.size)
        } else {
            withUnsafeMutableBytes(of: &addr) { raw in
                raw.baseAddress!.assumingMemoryBound(to: sockaddr_in6.self).pointee.sin6_port = port.bigEndian
            }
            length = socklen_t(MemoryLayout<sockaddr_in6>.size)
        }

        let fd = socket(family, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw KnockError(message: "Can't open a UDP socket: " + String(cString: strerror(errno))) }
        defer { close(fd) }

        let payload = Array(text.utf8)
        let sent = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                payload.withUnsafeBytes { buf in sendto(fd, buf.baseAddress, buf.count, 0, sa, length) }
            }
        }
        if sent < 0 {
            let err = errno
            var msg = "Couldn't send to \(host):\(port): " + String(cString: strerror(err))
            if err == EHOSTUNREACH || err == EPERM {
                msg += "\n\nIf the router is in your local network, allow PortKnocker in "
                     + "System Settings > Privacy & Security > Local Network."
            }
            throw KnockError(message: msg)
        }
    }
}
