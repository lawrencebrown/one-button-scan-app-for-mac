import AppKit
import PDFKit
import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable {
    case scans = "Scans", profiles = "Profiles", activity = "Scanner & Activity"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .scans: return "doc.on.doc"
        case .profiles: return "slider.horizontal.3"
        case .activity: return "scanner"
        }
    }
}

struct MainWindow: View {
    @EnvironmentObject var model: AppModel
    @State private var section: SidebarItem? = .scans

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $section) { s in
                Label(s.rawValue, systemImage: s.icon).tag(s)
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            switch section ?? .scans {
            case .scans: ScansView()
            case .profiles: ProfilesView()
            case .activity: ActivityView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .status) {
                HStack(spacing: 6) {
                    StatusDot(model: model)
                    Text(model.statusText).lineLimit(1)
                }
            }
            ToolbarItem {
                Picker("Profile", selection: $model.activeProfileID) {
                    ForEach(model.profiles) { Text($0.name).tag($0.id) }
                }
                .frame(width: 160)
            }
            ToolbarItem {
                Button {
                    model.scan(trigger: "Scan Now")
                } label: {
                    Label("Scan Now", systemImage: "doc.viewfinder")
                }
                .disabled(model.state.busy || model.scannerIP == nil)
            }
        }
    }
}

// MARK: - Scans

struct ScansView: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: ScanRecord.ID?

    var body: some View {
        if model.recent.isEmpty {
            ContentUnavailableView("No scans yet", systemImage: "doc.viewfinder",
                                   description: Text("Load paper and press the scanner's button, or click Scan Now."))
        } else {
            HSplitView {
                List(model.recent, selection: $selection) { r in
                    HStack(spacing: 10) {
                        Thumbnail(url: r.url).frame(width: 36, height: 48)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.url.deletingPathExtension().lastPathComponent).lineLimit(1)
                            Text("\(r.pages) page\(r.pages == 1 ? "" : "s") · \(r.profileName) · \(r.date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag(r.id)
                    .contextMenu {
                        Button("Open") { NSWorkspace.shared.open(r.url) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.url]) }
                        Divider()
                        Button("Remove from List") { model.forget(r) }
                    }
                }
                .frame(minWidth: 260, idealWidth: 320, maxHeight: .infinity)

                Group {
                    if let r = model.recent.first(where: { $0.id == selection }) {
                        VStack(spacing: 0) {
                            PDFPreview(url: r.url)
                            HStack {
                                Text(r.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                Spacer()
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.url]) }
                                Button("Open") { NSWorkspace.shared.open(r.url) }
                            }
                            .padding(8)
                        }
                    } else {
                        ContentUnavailableView("Select a scan", systemImage: "doc.richtext")
                    }
                }
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { if selection == nil { selection = model.recent.first?.id } }
        }
    }
}

struct Thumbnail: View {
    let url: URL
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fit) }
            else { Image(systemName: "doc").foregroundStyle(.secondary) }
        }
        .task(id: url) {
            image = PDFDocument(url: url)?.page(at: 0)?.thumbnail(of: CGSize(width: 72, height: 96), for: .mediaBox)
        }
    }
}

struct PDFPreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) {
        if v.document?.documentURL != url { v.document = PDFDocument(url: url) }
    }
}

// MARK: - Profiles

struct ProfilesView: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: UUID?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(model.profiles, selection: $selection) { p in
                    HStack {
                        Text(p.name)
                        Spacer()
                        if p.id == model.activeProfileID {
                            Text("Active").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag(p.id)
                }
                HStack(spacing: 4) {
                    Button { model.addProfile(); selection = model.profiles.last?.id } label: { Image(systemName: "plus") }
                    Button {
                        if let s = selection { model.deleteProfile(s); selection = model.profiles.first?.id }
                    } label: { Image(systemName: "minus") }
                    .disabled(selection == nil || model.profiles.count < 2)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(8)
            }
            .frame(minWidth: 180, idealWidth: 200, maxWidth: 260, maxHeight: .infinity)

            if let i = model.profiles.firstIndex(where: { $0.id == selection }) {
                ProfileEditor(profile: $model.profiles[i])
                    .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Select a profile", systemImage: "slider.horizontal.3")
                    .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { selection = selection ?? model.activeProfileID }
    }
}

struct ProfileEditor: View {
    @EnvironmentObject var model: AppModel
    @Binding var profile: Profile

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $profile.name)
                if profile.id != model.activeProfileID {
                    Button("Use This Profile") { model.activeProfileID = profile.id }
                } else {
                    Text("This profile is used for the scanner's button and Scan Now.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Quality") {
                Picker("Resolution", selection: $profile.resolution) {
                    Text("200 dpi — small files").tag(200)
                    Text("300 dpi — documents").tag(300)
                    Text("600 dpi — fine detail").tag(600)
                }
                Picker("Colour", selection: $profile.colour) {
                    ForEach(ColourMode.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Scan both sides", isOn: $profile.doubleSided)
                Toggle("Skip blank pages", isOn: $profile.skipBlankPages)
                Toggle("Trim empty space below short pages", isOn: $profile.trimBottom)
                Picker("Rotate pages", selection: $profile.rotate) {
                    Text("Don't rotate").tag(0)
                    Text("90° clockwise").tag(90)
                    Text("180° (upside down)").tag(180)
                    Text("90° anticlockwise").tag(270)
                }
                if profile.colour != .blackAndWhite {
                    LabeledContent("Image quality") {
                        HStack {
                            Slider(value: Binding(get: { Double(profile.jpegQuality) },
                                                  set: { profile.jpegQuality = Int($0) }), in: 40...100, step: 5)
                            Text("\(profile.jpegQuality)").monospacedDigit().frame(width: 30)
                        }
                    }
                }
            }

            Section("Saving") {
                LabeledContent("Folder") {
                    HStack {
                        Text(profile.folder).lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { chooseFolder() }
                    }
                }
                Text("For Google Drive, choose a folder inside Google Drive (installed with Google Drive for desktop).")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Make PDFs searchable (text recognition)", isOn: $profile.searchable)
                Toggle("Name files from the document's date and heading", isOn: $profile.autoName)
                Toggle("Show in Finder after saving", isOn: $profile.revealInFinder)
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = profile.folderURL
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            profile.folder = (url.path as NSString).abbreviatingWithTildeInPath
        }
    }
}

// MARK: - Scanner & activity

struct ActivityView: View {
    @EnvironmentObject var model: AppModel
    @State private var host = ""

    var body: some View {
        Form {
            Section("Scanner") {
                LabeledContent("Status", value: model.scannerOnline ? "Online" : "Offline")
                LabeledContent("Address", value: model.scannerIP ?? "—")
                LabeledContent("Scan button", value: model.buttonReady ? "Ready (paired as \(model.clientName ?? "?"))" : "Not available")
                HStack {
                    TextField("Network name or IP", text: $host, prompt: Text("Automatic"))
                    Button("Reconnect") {
                        model.scannerHost = host.trimmingCharacters(in: .whitespaces)
                        model.connect()
                    }
                }
                Text("Leave empty to find the scanner automatically.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("This Mac") {
                Toggle("Answer the scanner's button on this Mac", isOn: $model.answerButton)
                Text("If ScanDesk runs on more than one Mac, turn this on for only one of them.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Start at login", isOn: Binding(get: { model.startsAtLogin },
                                                       set: { model.setStartsAtLogin($0) }))
                Toggle("Show notifications", isOn: $model.notify)
            }
            Section("Activity") {
                ForEach(model.log.reversed()) { l in
                    HStack(alignment: .top) {
                        Text(l.date.formatted(date: .omitted, time: .standard))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        Text(l.text).font(.callout).textSelection(.enabled)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { host = model.scannerHost }
    }
}
