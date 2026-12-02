import AppKit
import Foundation
import ServiceManagement
import UserNotifications

enum ScanState: Equatable {
    case idle, waitingForScanner, scanning(pages: Int), saving, failed(String)

    var label: String {
        switch self {
        case .idle: return "Ready"
        case .waitingForScanner: return "Starting scan…"
        case .scanning(let n): return n == 0 ? "Scanning…" : "Scanning… \(n) side\(n == 1 ? "" : "s")"
        case .saving: return "Saving…"
        case .failed(let m): return m
        }
    }
    var busy: Bool {
        switch self {
        case .waitingForScanner, .scanning, .saving: return true
        default: return false
        }
    }
}

struct LogLine: Identifiable, Hashable {
    let id = UUID()
    let date = Date()
    let text: String
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var profiles: [Profile] { didSet { Storage.save(profiles, "profiles.json") } }
    @Published var activeProfileID: UUID { didSet { UserDefaults.standard.set(activeProfileID.uuidString, forKey: "activeProfile") } }
    @Published var recent: [ScanRecord] { didSet { Storage.save(recent, "recent.json") } }
    @Published var state: ScanState = .idle
    @Published var log: [LogLine] = []
    @Published var scannerHost: String { didSet { UserDefaults.standard.set(scannerHost, forKey: "scannerHost") } }
    @Published var scannerIP: String?
    @Published var scannerOnline = false
    @Published var buttonReady = false
    @Published var clientName: String?
    @Published var notify: Bool { didSet { UserDefaults.standard.set(notify, forKey: "notify") } }
    /// Only one Mac should answer the scanner's button; turn this off on the others.
    @Published var answerButton: Bool {
        didSet {
            UserDefaults.standard.set(answerButton, forKey: "answerButton")
            stopListener()
            if answerButton { startListener() } else { addLog("Not answering the scanner's button on this Mac") }
        }
    }

    private var listener: ButtonListener?
    private var connecting = false

    /// Status line for the toolbar and menu: the scan state, or why scanning isn't possible.
    var statusText: String {
        if state == .idle && !scannerOnline { return "Scanner offline" }
        return state.label
    }

    var activeProfile: Profile {
        profiles.first { $0.id == activeProfileID } ?? profiles.first ?? Profile(name: "Documents")
    }

    private init() {
        let loaded = Storage.load([Profile].self, "profiles.json") ?? Profile.defaults
        profiles = loaded.isEmpty ? Profile.defaults : loaded
        let saved = UserDefaults.standard.string(forKey: "activeProfile").flatMap(UUID.init(uuidString:))
        activeProfileID = saved ?? loaded.first?.id ?? Profile.defaults[0].id
        recent = (Storage.load([ScanRecord].self, "recent.json") ?? []).filter { FileManager.default.fileExists(atPath: $0.path) }
        scannerHost = UserDefaults.standard.string(forKey: "scannerHost") ?? ""   // empty: find with Bonjour
        notify = UserDefaults.standard.object(forKey: "notify") as? Bool ?? true
        answerButton = UserDefaults.standard.object(forKey: "answerButton") as? Bool ?? true
        if !profiles.contains(where: { $0.id == activeProfileID }) { activeProfileID = profiles[0].id }
    }

    // MARK: startup

    func start() {
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        connect()
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in AppModel.shared.checkOnline() }
        }
    }

    /// Finds the scanner (Bonjour unless a host is set), checks it, and
    /// (re)starts the button listener if its address or ours changed.
    func connect() {
        guard !connecting else { return }
        connecting = true
        let host = scannerHost.trimmingCharacters(in: .whitespaces)
        Task {
            // Bonjour first; a sleeping scanner may not answer it, so fall back
            // to the address where it was last found.
            var candidates = [host]
            if host.isEmpty {
                candidates = [await ScannerDiscovery.find() ?? ""]
                candidates += [UserDefaults.standard.string(forKey: "lastScannerHost") ?? "",
                               UserDefaults.standard.string(forKey: "lastScannerIP") ?? ""]
            }
            let names = candidates.filter { !$0.isEmpty }
            let found: (ip: String, online: Bool, client: String?)? = await Task.detached {
                for name in names {
                    guard let ip = Net.resolve(name), ESCI2Session.isReachable(host: ip) else { continue }
                    return (ip, true, ButtonListener.readClientName(scannerIP: ip))
                }
                return nil
            }.value
            let target = names.first ?? ""
            if let found, host.isEmpty {
                if let n = names.first, n != found.ip, Net.resolve(n) == found.ip {
                    UserDefaults.standard.set(n, forKey: "lastScannerHost")
                }
                UserDefaults.standard.set(found.ip, forKey: "lastScannerIP")
            }
            connecting = false
            guard let found, found.online else {
                if scannerOnline || scannerIP == nil { addLog(host.isEmpty ? "No scanner found on the network; retrying every 30 s" : "Scanner \(host) not found; retrying every 30 s") }
                scannerOnline = false
                return
            }
            if found.ip != scannerIP || !scannerOnline { addLog("Scanner found at \(found.ip)\(target != found.ip ? " (\(target))" : "")") }
            if found.ip != scannerIP || found.client != clientName { stopListener() }
            scannerIP = found.ip
            clientName = found.client
            scannerOnline = true
            startListener()
        }
    }

    /// Every 30 s: notice the scanner going away or coming back, a new scanner
    /// address (DHCP) or a new Mac address (another network).
    private func checkOnline() {
        guard !state.busy else { return }
        guard let ip = scannerIP, scannerOnline else { connect(); return }
        Task {
            let (online, local) = await Task.detached {
                (ESCI2Session.isReachable(host: ip), Net.localAddress(towards: ip))
            }.value
            if !online {
                addLog("Scanner went offline")
                scannerOnline = false
                connect()
            } else if let l = listener, let local, local != l.localIP {
                addLog("This Mac's network address changed; restarting the button listener")
                stopListener()
                startListener()
            } else if listener == nil && answerButton {
                connect()
            }
        }
    }

    private func stopListener() {
        listener?.stop()
        listener = nil
        buttonReady = false
    }

    private func startListener() {
        guard answerButton, listener == nil, let ip = scannerIP else { return }
        guard let name = clientName else {
            addLog("The scanner has no paired computer name, so its button can't be answered. Scan Now still works.")
            return
        }
        do {
            let l = try ButtonListener(scannerIP: ip, clientName: name)
            l.onEvent = { text in Task { @MainActor in AppModel.shared.buttonPressed(text) } }
            l.onPress = { Task { @MainActor in AppModel.shared.scan(trigger: "button") } }
            try l.start()
            listener = l
            buttonReady = true
            addLog("Ready: press the scanner's button, or use Scan Now")
        } catch {
            addLog("Button unavailable: \(error)")
        }
    }

    // MARK: start at login

    /// Runs ScanDesk in the background at login (and restarts it if it crashes),
    /// using the launch agent inside the app bundle.
    static let loginAgent = SMAppService.agent(plistName: "eu.lawrencebrown.ScanDesk.agent.plist")

    var startsAtLogin: Bool { Self.loginAgent.status == .enabled }

    func setStartsAtLogin(_ on: Bool) {
        do {
            if on { try Self.loginAgent.register() } else { try Self.loginAgent.unregister() }
            addLog(on ? "Will start at login" : "Won't start at login")
        } catch {
            addLog("Couldn't change start at login: \(error.localizedDescription)")
        }
        objectWillChange.send()
    }

    private func buttonPressed(_ text: String) {
        addLog(text)
        if !state.busy { state = .waitingForScanner }
    }

    // MARK: scanning

    func scan(trigger: String) {
        if case .scanning = state { return }
        if state == .saving { return }
        guard let ip = scannerIP else { state = .failed("Scanner not found"); return }
        let profile = activeProfile
        state = .scanning(pages: 0)
        addLog("Scanning with “\(profile.name)” (\(trigger))")
        let started = Date()

        Task.detached(priority: .userInitiated) {
            var collected: [RawPage] = []
            var caught: Error?
            do {
                let req = ScanRequest(dpi: profile.resolution, duplex: profile.doubleSided, jpegQuality: 95)
                try ESCI2Session.scanWhenFree(host: ip, req) { page in
                    collected.append(page)
                    let n = collected.count
                    Task { @MainActor in AppModel.shared.state = .scanning(pages: n) }
                }
            } catch { caught = error }
            let raw = collected
            let scanError = caught

            await MainActor.run { AppModel.shared.state = raw.isEmpty ? .idle : .saving }
            guard !raw.isEmpty else {
                let msg = (scanError as? LocalizedError)?.errorDescription ?? "\(scanError.map { "\($0)" } ?? "No pages")"
                await MainActor.run { AppModel.shared.finishFailed(msg) }
                return
            }
            do {
                let result = try Self.save(raw: raw, profile: profile, scannedAt: started, incomplete: scanError != nil)
                await MainActor.run { AppModel.shared.finishSaved(result, profile: profile, error: scanError) }
            } catch {
                await MainActor.run { AppModel.shared.finishFailed("Couldn't save: \(error.localizedDescription)") }
            }
        }
    }

    struct SaveResult { var url: URL; var pages: Int; var skipped: Int }

    nonisolated static func save(raw: [RawPage], profile: Profile, scannedAt: Date, incomplete: Bool) throws -> SaveResult {
        // One page at a time, keeping only the compressed result, so a long
        // 600 dpi batch doesn't hold every full-size bitmap in memory.
        var pages: [ProcessedPage] = []
        var lines: [[TextLine]] = []
        let wantText = profile.searchable || profile.autoName
        for r in raw {
            autoreleasepool {
                guard let p = PageProcessing.process(r, profile: profile) else { return }
                if wantText { lines.append(OCR.recognise(p.ocrImage)) }
                pages.append(p.compacted())
            }
        }
        guard !pages.isEmpty else { throw ScanError.failed("every page was blank") }
        let text: [[TextLine]]? = wantText ? lines : nil
        var name = profile.autoName ? Naming.suggestedName(from: text?.first ?? [], scannedAt: scannedAt)
                                    : Naming.timestampName(scannedAt)
        if incomplete { name += " (incomplete)" }

        let folder = profile.folderURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try PDFBuilder.write(pages, text: profile.searchable ? text : nil, title: name, to: tmp)
        let dest = Naming.uniqueURL(folder: folder, name: name)
        try FileManager.default.moveItem(at: tmp, to: dest)   // whole file at once, for sync tools
        return SaveResult(url: dest, pages: pages.count, skipped: raw.count - pages.count)
    }

    private func finishSaved(_ r: SaveResult, profile: Profile, error: Error?) {
        let pages = "\(r.pages) page\(r.pages == 1 ? "" : "s")" + (r.skipped > 0 ? ", \(r.skipped) blank skipped" : "")
        recent.insert(ScanRecord(path: r.url.path, date: Date(), pages: r.pages, profileName: profile.name), at: 0)
        if recent.count > 100 { recent.removeLast(recent.count - 100) }
        if let error {
            let why = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            addLog("Saved \(r.url.lastPathComponent) (\(pages)) — stopped early: \(why)")
            post("Scan stopped early", "Saved \(pages) to \(r.url.lastPathComponent). \(why)")
            state = .failed("Stopped early: \(why)")
        } else {
            addLog("Saved \(r.url.lastPathComponent) (\(pages))")
            post("Scan saved", "\(r.url.lastPathComponent) — \(pages)")
            state = .idle
        }
        if profile.revealInFinder { NSWorkspace.shared.activateFileViewerSelecting([r.url]) }
    }

    private func finishFailed(_ msg: String) {
        addLog("Scan failed: \(msg)")
        post("Scan failed", msg)
        state = .failed(msg)
    }

    // MARK: helpers

    func addLog(_ text: String) {
        log.append(LogLine(text: text))
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    private func post(_ title: String, _ body: String) {
        guard notify, Bundle.main.bundleIdentifier != nil else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    func addProfile() {
        var p = activeProfile
        p.id = UUID()
        p.name = "New profile"
        profiles.append(p)
    }

    func deleteProfile(_ id: UUID) {
        guard profiles.count > 1 else { return }
        profiles.removeAll { $0.id == id }
        if activeProfileID == id { activeProfileID = profiles[0].id }
    }

    func forget(_ record: ScanRecord) { recent.removeAll { $0.id == record.id } }
}
