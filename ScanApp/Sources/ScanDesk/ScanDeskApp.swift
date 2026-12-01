import AppKit
import SwiftUI

@main
struct ScanDeskApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent().environmentObject(model)
        } label: {
            Image(systemName: menuIcon)
        }
        .menuBarExtraStyle(.window)

    }

    private var menuIcon: String {
        switch model.state {
        case .scanning, .waitingForScanner, .saving: return "doc.viewfinder.fill"
        case .failed: return "exclamationmark.triangle"
        case .idle: return "doc.viewfinder"
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static let showWindow = Notification.Name("eu.lawrencebrown.ScanDesk.showWindow")

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Developer check: ScanDesk --process <page.jpg>... <folder>
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--process"), args.count > i + 2 {
            var profile = Profile(name: "Test")
            profile.folder = args.last!
            let raw = args[(i + 1)..<(args.count - 1)].compactMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
                .map { RawPage(jpeg: $0, back: false) }
            do {
                let r = try AppModel.save(raw: raw, profile: profile, scannedAt: Date(), incomplete: false)
                print("saved \(r.url.path) pages=\(r.pages) skipped=\(r.skipped)")
            } catch { print("failed: \(error)") }
            exit(0)
        }
        // One copy only: if ScanDesk is already running, show its window and quit.
        let me = ProcessInfo.processInfo.processIdentifier
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != me }) {
            if !CommandLine.arguments.contains("--background") {
                DistributedNotificationCenter.default().postNotificationName(Self.showWindow, object: nil, deliverImmediately: true)
            }
            exit(0)
        }
        DistributedNotificationCenter.default().addObserver(forName: Self.showWindow, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MainWindowController.shared.show() }
        }
        NSApp.setActivationPolicy(.accessory)
        // Must keep running in the background to answer the scanner's button.
        ProcessInfo.processInfo.disableAutomaticTermination("listening for the scan button")
        ProcessInfo.processInfo.disableSuddenTermination()
        Task { @MainActor in
            // First launch: start at login, so the scanner's button always works.
            if !UserDefaults.standard.bool(forKey: "loginSetUp") {
                UserDefaults.standard.set(true, forKey: "loginSetUp")
                if !CommandLine.arguments.contains("--background") { AppModel.shared.setStartsAtLogin(true) }
            }
            AppModel.shared.start()
            // Show the window on start unless launched quietly at login.
            if !CommandLine.arguments.contains("--background") { MainWindowController.shared.show() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening the app again (Finder, Spotlight, Dock) shows the main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainWindowController.shared.show()
        return true
    }
}

/// The main window, managed in AppKit so it can be opened from anywhere
/// (menu bar, relaunching the app, first start).
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    static let shared = MainWindowController()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "ScanDesk"
            w.contentViewController = NSHostingController(
                rootView: MainWindow().environmentObject(AppModel.shared).frame(minWidth: 760, minHeight: 480))
            w.setContentSize(NSSize(width: 900, height: 600))
            w.isReleasedWhenClosed = false
            w.setFrameAutosaveName("ScanDeskMain")
            w.center()
            w.delegate = self
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}
