import Foundation

/// Epson ESC/I-2 over plain TCP 1865, as the ES-C320W speaks it.
///
/// IS packets: "IS" + type(2) + 00 0C + u32 payload length + 00 00 + payload.
/// 0x2000 passthru payload: u32 command size, u32 reply size, command bytes.
/// Commands are 12 bytes "NAMEx<7 hex>", replies a 64-byte header whose hex
/// says how many more bytes follow (fetched with an empty passthru).
enum ScanError: LocalizedError {
    case notReady(String), noPaper, jammed, doubleFeed, coverOpen, cancelled, failed(String)
    var errorDescription: String? {
        switch self {
        case .notReady: return "The scanner is busy."
        case .noPaper: return "No paper in the feeder."
        case .jammed: return "Paper jam — clear it and scan again."
        case .doubleFeed: return "Double feed — reload the pages and scan again."
        case .coverOpen: return "The scanner's cover is open."
        case .cancelled: return "Cancelled on the scanner."
        case .failed(let s): return s
        }
    }
}

struct ScanRequest {
    var dpi = 300
    var duplex = true
    var jpegQuality = 90
}

struct RawPage {
    var jpeg: Data
    var back: Bool
}

final class ESCI2Session {
    static let port: UInt16 = 1865
    private let conn: TCPConnection

    init(host: String, timeout: Double = 30) throws {
        conn = try TCPConnection(host: host, port: Self.port, timeout: timeout)
    }

    // MARK: IS framing

    func sendPacket(_ type: Int, _ payload: [UInt8] = []) throws {
        var p: [UInt8] = [0x49, 0x53]
        p.append(UInt8((type >> 8) & 0xFF))
        p.append(UInt8(type & 0xFF))
        p += [0x00, 0x0C]
        p += [UInt8].be32(payload.count)
        p += [0, 0]
        p += payload
        try conn.send(p)
    }

    func recvPacket() throws -> (type: Int, payload: [UInt8]) {
        let h = try conn.recv(exactly: 12)
        guard h[0] == 0x49, h[1] == 0x53 else { throw ScanError.failed("Unexpected reply from the scanner") }
        let n = h.be32(at: 6)
        guard n <= 64 << 20 else { throw ScanError.failed("Unexpected reply from the scanner") }
        return (h.be16(at: 2), n > 0 ? try conn.recv(exactly: n) : [])
    }

    func passthru(_ data: [UInt8], replySize: Int) throws {
        try sendPacket(0x2000, .be32(data.count) + .be32(replySize) + data)
    }

    func xfer(_ data: [UInt8], replySize: Int) throws -> [UInt8] {
        try passthru(data, replySize: replySize)
        return try recvPacket().payload
    }

    // MARK: session control

    /// This model greets only after the client speaks, so lock first and skip
    /// the 0x8000 welcome.
    func lock(seconds: Int = 30) throws {
        try sendPacket(0x2100, [0x01, 0xA0, 0x04] + .be32(seconds))
        var r = try recvPacket()
        if r.type == 0x8000 { r = try recvPacket() }
        guard r.type == 0xA100, r.payload.first == 0x06 else {
            throw ScanError.notReady("lock refused")
        }
    }

    func unlock() {
        try? sendPacket(0x2101)
        conn.setTimeout(2)
        _ = try? recvPacket()
    }

    /// One 0x2300 job-control request (JOBW / JOBR) in its own locked session.
    func job(_ command: [UInt8], replySize: Int) throws -> [UInt8] {
        try lock()
        defer { unlock() }
        try sendPacket(0x2300, .be32(command.count) + .be32(replySize) + command)
        let r = try recvPacket()
        guard r.type == 0xA300 else { throw ScanError.failed("job request refused") }
        return r.payload
    }

    // MARK: ESC/I-2 commands

    func enterCommandMode() throws {
        let r = try xfer([0x1C, 0x58], replySize: 1)  // FS X
        guard r.first == 0x06 else { throw ScanError.notReady("command mode refused") }
    }

    /// Returns the reply's header tokens (bytes 12..<64) and its data block.
    func command(_ name: String, _ params: [UInt8] = []) throws -> (header: [UInt8], data: [UInt8]) {
        let head = Array(name.padding(toLength: 4, withPad: " ", startingAt: 0).utf8)
            + Array(String(format: "x%07x", params.count).utf8)
        let reply: [UInt8]
        if params.isEmpty {
            reply = try xfer(head, replySize: 64)
        } else {
            try passthru(head, replySize: 0)
            if conn.readable(within: 1) {  // some firmware acks the header
                let ack = try recvPacket()
                if !ack.payload.isEmpty { throw ScanError.failed("unexpected reply to \(name)") }
            }
            reply = try xfer(params, replySize: 64)
        }
        guard reply.count >= 12, reply[4] == 0x78 else { throw ScanError.failed("odd reply to \(name)") }
        let more = Int(String(decoding: reply[5..<12], as: UTF8.self), radix: 16) ?? 0
        guard more <= 64 << 20 else { throw ScanError.failed("odd reply to \(name)") }
        var data: [UInt8] = []
        while data.count < more {
            data += try xfer([], replySize: more - data.count)
        }
        return (Array(reply[12..<min(64, reply.count)]), data)
    }

    // MARK: scanning

    /// Scans everything in the feeder. `onPage` is called as each side arrives.
    static func scan(host: String, _ req: ScanRequest, onPage: (RawPage) -> Void) throws {
        let s = try ESCI2Session(host: host)
        try s.lock()
        defer { s.unlock() }
        try s.enterCommandMode()
        _ = try s.command("INFO")
        _ = try s.command("CAPA")

        let deadline = Date().addingTimeInterval(20)
        while true {
            let st = try s.command("STAT")
            let all = st.header + st.data
            if all.contains("PE") && all.contains("#ERR") { throw ScanError.noPaper }
            if all.contains("#nrd") && Date() < deadline { Thread.sleep(forTimeInterval: 0.5); continue }
            break
        }

        let dpi = [200, 300, 600].contains(req.dpi) ? req.dpi : 300
        let w = Int(8.5 * Double(dpi)), h = Int(15.5 * Double(dpi))  // whole feeder area
        var para = "#ADF" + (req.duplex ? "DPLX" : "")
        para += "#COLC024#FMTJPG " + String(format: "#JPGd%03d", min(100, max(1, req.jpegQuality)))
        para += "#GMMUG18" + String(format: "#RSMd%03d#RSSd%03d", dpi, dpi) + "#BSZi1048576"
        para += String(format: "#ACQi%07di%07di%07di%07d", 0, 0, w, h) + "#PAGd000"
        let p = try s.command("PARA", Array(para.utf8))
        guard p.header.contains("#parOK") else { throw ScanError.failed("The scanner rejected the scan settings") }
        let t = try s.command("TRDT")
        if t.header.contains("#nrd") { throw ScanError.notReady(t.header.ascii) }
        try checkErrors(t.header)

        var current: [UInt8] = []
        var back = false
        while true {
            let r = try s.command("IMG ")
            current += r.data
            if r.header.contains("#typIMGB") { back = true } else if r.header.contains("#typIMGA") { back = false }
            try checkErrors(r.header)
            if r.header.contains("#atnCAN") { throw ScanError.cancelled }
            if r.header.contains("#pen") {
                onPage(RawPage(jpeg: Data(current), back: back))
                current = []
            }
            if r.header.contains("#lftd000") { break }
            if r.data.isEmpty && r.header.contains("#nrd") { Thread.sleep(forTimeInterval: 0.1) }
        }
        _ = try? s.command("FIN ")
    }

    private static func checkErrors(_ h: [UInt8]) throws {
        guard h.contains("#err") || h.contains("#ERR") else { return }
        if h.contains("PE") { throw ScanError.noPaper }
        if h.contains("PJ") { throw ScanError.jammed }
        if h.contains("DFED") { throw ScanError.doubleFeed }
        if h.contains("OPN") { throw ScanError.coverOpen }
        throw ScanError.failed("Scanner error: \(h.ascii.trimmingCharacters(in: CharacterSet(charactersIn: "#-. ")))")
    }

    /// Scans, retrying while the scanner is still reserved after a button press.
    static func scanWhenFree(host: String, _ req: ScanRequest, onPage: (RawPage) -> Void) throws {
        for attempt in 0..<40 {
            do {
                try scan(host: host, req, onPage: onPage)
                return
            } catch ScanError.notReady {
                if attempt == 39 { break }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        throw ScanError.notReady("still busy")
    }

    /// Cheap reachability check on the scanner's web port (leaves 1865 alone,
    /// where half-open sessions can upset the scanner).
    /// Requires a real HTTP reply: a network's sleep proxy can accept the
    /// connection for a scanner that is off.
    static func isReachable(host: String) -> Bool {
        guard let c = try? TCPConnection(host: host, port: 80, timeout: 3) else { return false }
        c.setTimeout(3)
        guard (try? c.send(Array("HEAD / HTTP/1.0\r\nHost: \(host)\r\n\r\n".utf8))) != nil,
              let reply = c.recvSome(max: 64) else { return false }
        return reply.count >= 5 && Array(reply[0..<5]) == Array("HTTP/".utf8)
    }
}
