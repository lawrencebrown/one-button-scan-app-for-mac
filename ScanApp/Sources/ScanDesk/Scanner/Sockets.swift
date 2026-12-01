import Darwin
import Foundation

struct SocketError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

/// Minimal blocking TCP connection (used from background threads only).
final class TCPConnection {
    let fd: Int32

    init(fd: Int32) { self.fd = fd }

    convenience init(host: String, port: UInt16, timeout: Double = 30) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError("socket() failed") }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            close(fd); throw SocketError("bad address \(host)")
        }
        // Non-blocking connect with a timeout, then back to blocking.
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 && errno != EINPROGRESS {
            close(fd); throw SocketError("can't connect to \(host):\(port)")
        }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        if poll(&pfd, 1, Int32(timeout * 1000)) != 1 {
            close(fd); throw SocketError("timed out connecting to \(host):\(port)")
        }
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        if err != 0 { close(fd); throw SocketError("can't connect to \(host):\(port)") }
        _ = fcntl(fd, F_SETFL, flags)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        self.init(fd: fd)
        setTimeout(timeout)
    }

    deinit { close(fd) }

    func setTimeout(_ seconds: Double) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    func send(_ data: [UInt8]) throws {
        var off = 0
        while off < data.count {
            let n = data.withUnsafeBufferPointer { Darwin.send(fd, $0.baseAddress! + off, data.count - off, 0) }
            if n <= 0 { throw SocketError("connection lost while sending") }
            off += n
        }
    }

    func recv(exactly count: Int) throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: count)
        var off = 0
        while off < count {
            let n = buf.withUnsafeMutableBufferPointer { Darwin.recv(fd, $0.baseAddress! + off, count - off, 0) }
            if n == 0 { throw SocketError("scanner closed the connection") }
            if n < 0 { throw SocketError(errno == EAGAIN ? "scanner stopped answering" : "connection error") }
            off += n
        }
        return buf
    }

    func recvSome(max: Int = 65536) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: max)
        let n = buf.withUnsafeMutableBufferPointer { Darwin.recv(fd, $0.baseAddress!, max, 0) }
        return n > 0 ? Array(buf[0..<n]) : nil
    }

    /// True if data is waiting within `seconds`.
    func readable(within seconds: Double) -> Bool {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return poll(&pfd, 1, Int32(seconds * 1000)) == 1
    }

    func shutdownWrite() { Darwin.shutdown(fd, SHUT_WR) }
}

enum Net {
    /// The Mac's address on the route to `host`.
    static func localAddress(towards host: String) -> String? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(9).bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return nil }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard ok else { return nil }
        var local = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(fd, $0, &len) }
        }
        return ipString(local.sin_addr)
    }

    static func ipString(_ a: in_addr) -> String {
        var a = a
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &a, &buf, socklen_t(INET_ADDRSTRLEN))
        return String(cString: buf)
    }

    /// Resolve a host name (mDNS .local works) to an IPv4 address.
    static func resolve(_ host: String) -> String? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM,
                             ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let r = res else { return nil }
        defer { freeaddrinfo(res) }
        return r.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { ipString($0.pointee.sin_addr) }
    }
}

extension Array where Element == UInt8 {
    static func be16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    static func be32(_ v: Int) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }
    func be16(at i: Int) -> Int { Int(self[i]) << 8 | Int(self[i + 1]) }
    func be32(at i: Int) -> Int {
        Int(self[i]) << 24 | Int(self[i + 1]) << 16 | Int(self[i + 2]) << 8 | Int(self[i + 3])
    }
    var ascii: String { String(decoding: self.map { ($0 >= 32 && $0 < 127) ? $0 : 46 }, as: UTF8.self) }
    func contains(_ s: String) -> Bool {
        let n = Array(s.utf8)
        guard n.count <= count, !n.isEmpty else { return false }
        for i in 0...(count - n.count) where self[i] == n[0] {
            if Array(self[i..<(i + n.count)]) == n { return true }
        }
        return false
    }
}
