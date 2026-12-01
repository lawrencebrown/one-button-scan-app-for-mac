import Darwin
import Foundation

/// Answers the ES-C320W's scan button (Epson "NetScanMonitor" push scan).
///
/// A press multicasts an SLPv2 attribute request for service:NetScanMonitor-agent
/// on UDP 2968. We answer with the client name stored in the scanner (read over
/// SNMP) and our address; the scanner then sends SOAP requests to TCP 2968.
/// We write a job (JOBW) before answering JobList. This model never follows
/// with PushScan; it gives up with ScanEnd about 8 s later and only then lets
/// us scan, so `onPress` fires at ScanEnd (or at PushScan if one ever comes).
final class ButtonListener {
    static let port: UInt16 = 2968
    static let group = "239.255.255.253"
    static let clientNameOID = "1.3.6.1.4.1.1248.1.1.3.1.10.2.5.0"
    static let namespace = "http://schema.epson.net/EpsonNet/Scan/2004/pushscan"
    static let jobWrite: [UInt8] = hex("4a4f425700000000000000000000000000000000011a18000000000a"
                                       + "0000440075006d006d00790003000000020000020100")

    let scannerIP: String
    let localIP: String          // the Mac's address when the listener started
    let clientName: String
    var onPress: (() -> Void)?
    var onEvent: ((String) -> Void)?

    private var seen: [Int: Date] = [:]
    private var pending = false
    private var stopped = false
    private var sockets: [Int32] = []
    private let lock = NSLock()

    /// Requests are small; anything larger is not from a scanner.
    static let maxRequestBytes = 64 * 1024

    init(scannerIP: String, clientName: String) throws {
        self.scannerIP = scannerIP
        guard let ip = Net.localAddress(towards: scannerIP) else { throw SocketError("no route to the scanner") }
        self.localIP = ip
        self.clientName = clientName
    }

    static func readClientName(scannerIP: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/snmpget")
        p.arguments = ["-v1", "-c", "epson", "-t", "2", "-Ovq", scannerIP, clientNameOID]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return s.isEmpty ? nil : s
    }

    func start() throws {
        let udp = try bindSocket(type: SOCK_DGRAM)
        var mreq = ip_mreq()
        inet_pton(AF_INET, Self.group, &mreq.imr_multiaddr)
        inet_pton(AF_INET, localIP, &mreq.imr_interface)
        guard setsockopt(udp, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, socklen_t(MemoryLayout<ip_mreq>.size)) == 0 else {
            close(udp); throw SocketError("can't join the scanner's multicast group")
        }
        let tcp = try bindSocket(type: SOCK_STREAM)
        guard listen(tcp, 5) == 0 else { close(tcp); throw SocketError("can't listen on port 2968") }
        sockets = [udp, tcp]
        Thread.detachNewThread { [weak self] in self?.udpLoop(udp) }
        Thread.detachNewThread { [weak self] in self?.tcpLoop(tcp) }
    }

    /// Stops listening and frees the port (the loops notice within a second).
    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    /// Waits up to a second for `fd` to be readable; false once stopped.
    private func waitReadable(_ fd: Int32) -> Bool? {
        if isStopped { return nil }
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return poll(&pfd, 1, 1000) == 1
    }

    private func bindSocket(type: Int32) throws -> Int32 {
        let fd = socket(AF_INET, type, 0)
        guard fd >= 0 else { throw SocketError("socket() failed") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        // UDP may share the port with other multicast listeners; TCP must not,
        // so a second copy of ScanDesk fails here instead of splitting requests.
        if type == SOCK_DGRAM { setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size)) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Self.port.bigEndian
        addr.sin_addr.s_addr = INADDR_ANY
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc == 0 else { close(fd); throw SocketError("port 2968 is in use (is another scan service running?)") }
        return fd
    }

    // MARK: SLP

    private func udpLoop(_ fd: Int32) {
        defer { close(fd) }
        var buf = [UInt8](repeating: 0, count: 2048)
        while let ready = waitReadable(fd) {
            guard ready else { continue }
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { fp in
                fp.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            guard n > 0 else { continue }
            guard Net.ipString(from.sin_addr) == scannerIP else { continue }
            let data = Array(buf[0..<n])
            guard let req = Self.parseAttrRequest(data) else { continue }
            lock.lock()
            let now = Date()
            seen = seen.filter { now.timeIntervalSince($0.value) < 60 }
            let fresh = seen[req.xid] == nil
            if fresh { seen[req.xid] = now }
            lock.unlock()
            guard fresh else { continue }

            // Our address now, in case the Mac's network changed since start.
            let ip = Net.localAddress(towards: scannerIP) ?? localIP
            let values = ["Ver": "3.0", "ClientName": clientName, "IPAddress": ip,
                          "EventPort": "\(Self.port)", "Group": "0"]
            let tags = req.tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let attrs = (tags.isEmpty ? ["Ver", "ClientName", "IPAddress", "EventPort", "Group"] : tags)
                .map { "(\($0)=\(values[$0] ?? ""))" }.joined(separator: ",")
            let reply = Self.attrReply(xid: req.xid, attrs: attrs)
            let out = socket(AF_INET, SOCK_DGRAM, 0)
            var to = from
            to.sin_port = Self.port.bigEndian
            _ = withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(out, reply, reply.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            close(out)
            onEvent?("Button pressed")
        }
    }

    static func parseAttrRequest(_ d: [UInt8]) -> (xid: Int, scope: String, tags: String)? {
        guard d.count >= 16, d[0] == 2, d[1] == 6 else { return nil }
        let xid = d.be16(at: 10)
        var p = 14 + d.be16(at: 12)
        func field() -> String? {
            guard p + 2 <= d.count else { return nil }
            let n = d.be16(at: p)
            guard p + 2 + n <= d.count else { return nil }
            defer { p += 2 + n }
            return String(decoding: d[(p + 2)..<(p + 2 + n)], as: UTF8.self)
        }
        guard field() != nil, let url = field(), let scope = field(), let tags = field(),
              url.contains("NetScanMonitor") else { return nil }
        return (xid, scope, tags)
    }

    static func attrReply(xid: Int, attrs: String) -> [UInt8] {
        let body = Array(attrs.utf8)
        let total = 16 + 2 + 2 + body.count + 1
        var out: [UInt8] = [2, 7, UInt8((total >> 16) & 0xFF), UInt8((total >> 8) & 0xFF), UInt8(total & 0xFF)]
        out += [0, 0, 0, 0, 0]          // flags, next-extension offset
        out += [UInt8].be16(xid)
        out += [0, 2, 0x65, 0x6E]       // language "en"
        out += [0, 0]                   // error code
        out += [UInt8].be16(body.count)
        out += body
        out.append(0)                   // no authentication blocks
        return out
    }

    // MARK: SOAP

    private func tcpLoop(_ fd: Int32) {
        defer { close(fd) }
        while let ready = waitReadable(fd) {
            guard ready else { continue }
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let c = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(fd, $0, &len) }
            }
            guard c >= 0 else { continue }
            let conn = TCPConnection(fd: c)
            guard Net.ipString(from.sin_addr) == scannerIP else { continue }
            Thread.detachNewThread { [weak self] in self?.handle(conn) }
        }
    }

    private func handle(_ conn: TCPConnection) {
        conn.setTimeout(15)
        guard let (head, body) = Self.readRequest(conn) else { return }
        let uid = Self.header("x-uid", in: head) ?? "1"
        let version = Self.header("x-protocol-version", in: head) ?? "2.00"
        let kind = ["JobList", "PushScan", "ScanEnd"].first { body.range(of: "<(\\w+:)?\($0)[\\s>]", options: .regularExpression) != nil } ?? "PushScan"
        let caps = Self.matches("<(?:\\w+:)?CapabilityIn>([^<>&]{0,128})<", in: body)

        if kind == "JobList" { _ = try? ESCI2Session(host: scannerIP, timeout: 5).job(Self.jobWrite, replySize: 0) }
        if kind == "PushScan" && !body.contains("PushScanIDIn") {
            _ = try? ESCI2Session(host: scannerIP, timeout: 5).job(Array("JOBR".utf8), replySize: 8)
        }
        try? conn.send(Self.response(uid: uid, version: version, kind: kind, capabilities: kind == "JobList" ? caps : []))
        conn.shutdownWrite()

        lock.lock()
        var fire = false
        switch kind {
        case "JobList": pending = true
        case "PushScan": pending = false; fire = true
        case "ScanEnd": fire = pending; pending = false
        default: break
        }
        lock.unlock()
        if fire { onPress?() }
    }

    static func response(uid: String, version: String, kind: String, capabilities: [String]) -> [UInt8] {
        let caps = capabilities.map { "      <CapabilityOut>\($0)</CapabilityOut>\r\n" }.joined()
        let body = "<?xml version=\"1.0\" ?>\r\n<s:Envelope xmlns:s=\"http://www.w3.org/2003/05/soap-envelope\">\r\n  <s:Body>\r\n"
            + "    <p:\(kind)Response xmlns:p=\"\(namespace)\">\r\n      <StatusOut>OK</StatusOut>\r\n\(caps)"
            + "    </p:\(kind)Response>\r\n  </s:Body>\r\n</s:Envelope>\r\n"
        let b = Array(body.utf8)
        let head = "HTTP/1.0 200 OK\r\nServer : Epson Net Scan Monitor/2.0\r\nContent-Type : application/octet-stream\r\n"
            + "Content-Length : \(b.count)\r\nx-protocol-name : Epson Network Service Protocol\r\n"
            + "x-protocol-version : \(version)\r\nx-uid : \(uid)\r\nx-status : 0001\r\n\r\n"
        return Array(head.utf8) + b
    }

    static func readRequest(_ conn: TCPConnection) -> (String, String)? {
        var data: [UInt8] = []
        let sep: [UInt8] = [13, 10, 13, 10]
        var headEnd: Int?
        while headEnd == nil {
            guard data.count < maxRequestBytes, let chunk = conn.recvSome() else { return nil }
            let from = max(0, data.count - 3)
            data += chunk
            if data.count >= 4 {
                for i in from...(data.count - 4) where Array(data[i..<(i + 4)]) == sep { headEnd = i; break }
            }
        }
        let head = String(decoding: data[0..<headEnd!], as: UTF8.self)
        var body = Array(data[(headEnd! + 4)...])
        let need = min(maxRequestBytes, max(0, Int(header("Content-Length", in: head) ?? "0") ?? 0))
        while body.count < need, let chunk = conn.recvSome() { body += chunk }
        return (head, String(decoding: body, as: UTF8.self))
    }

    static func header(_ name: String, in head: String) -> String? {
        matches("(?i)\(name)\\s*:\\s*(\\S+)", in: head).first
    }

    static func matches(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap {
            Range($0.range(at: 1), in: s).map { String(s[$0]) }
        }
    }
}

func hex(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}
