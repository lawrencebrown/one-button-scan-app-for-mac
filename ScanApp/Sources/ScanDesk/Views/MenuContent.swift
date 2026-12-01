import AppKit
import SwiftUI

/// The menu bar popover: status, profile, Scan Now and the latest scans.
struct MenuContent: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                StatusDot(model: model)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.state.label).font(.headline).lineLimit(2)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.state.busy { ProgressView().controlSize(.small) }
            }

            Picker("Profile", selection: $model.activeProfileID) {
                ForEach(model.profiles) { Text($0.name).tag($0.id) }
            }
            .labelsHidden()
            Text(summary(model.activeProfile)).font(.caption).foregroundStyle(.secondary)

            Button {
                model.scan(trigger: "Scan Now")
            } label: {
                Label("Scan Now", systemImage: "doc.viewfinder").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.state.busy || model.scannerIP == nil)

            if !model.recent.isEmpty {
                Divider()
                Text("Recent").font(.caption).foregroundStyle(.secondary)
                ForEach(model.recent.prefix(5)) { r in
                    Button {
                        NSWorkspace.shared.open(r.url)
                    } label: {
                        HStack {
                            Image(systemName: "doc.richtext")
                            Text(r.url.deletingPathExtension().lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(r.date, style: .relative).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()
            HStack {
                Button("Open ScanDesk") { MainWindowController.shared.show() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 300)
    }

    private var subtitle: String {
        if !model.scannerOnline { return "Scanner offline" }
        return model.buttonReady ? "Press the scanner's button to scan" : "Scanner connected"
    }

    func summary(_ p: Profile) -> String {
        var parts = ["\(p.resolution) dpi", p.colour.label, p.doubleSided ? "2-sided" : "1-sided"]
        if p.searchable { parts.append("searchable") }
        parts.append("→ " + (p.folder as NSString).lastPathComponent)
        return parts.joined(separator: " · ")
    }
}

struct StatusDot: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Circle().fill(color).frame(width: 10, height: 10)
    }
    var color: Color {
        if case .failed = model.state { return .orange }
        if model.state.busy { return .blue }
        return model.scannerOnline ? .green : .gray
    }
}
