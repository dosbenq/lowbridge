import LowbridgeRegions
import SwiftUI

/// About > Regions: what can be downloaded, what is installed, and the download controls.
struct RegionsView: View {
    @State private var manager = RegionManager.shared
    @State private var url = UserDefaults.standard.string(forKey: "regionManifestURL") ?? ""
    @State private var deleting: Region?

    private func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    var body: some View {
        List {
            Section {
                TextField("Region manifest URL", text: $url)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .onSubmit { UserDefaults.standard.set(url.isEmpty ? nil : url, forKey: "regionManifestURL"); Task { await manager.refresh() } }
            } footer: { Text(manager.note ?? "Regions are read from this manifest; nothing downloads unless a URL is set.") }
            Section("Regions") {
                ForEach(manager.rows) { row($0) }
                if manager.rows.isEmpty { Text("No regions.").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Regions")
        .navigationBarTitleDisplayMode(.inline)
        .task { await manager.refresh() }
        .refreshable { await manager.refresh() }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete and free \(size(deleting?.size ?? 0))", role: .destructive) { if let d = deleting { manager.delete(d.id) }; deleting = nil }
            Button("Keep", role: .cancel) { deleting = nil }
        }
    }

    private func row(_ r: Region) -> some View {
        let status = manager.status(r), offer = manager.available(r.id) ?? r, inst = manager.installed[r.id]
        var plan: UpdatePlan? { if case .updateAvailable = status { manager.updatePlan(offer) } else { nil } }
        return VStack(alignment: .leading, spacing: 6) {
            Text(r.name).font(.headline)
            Text([plan.map { "Update: \(size($0.fetchBytes)) of \(size($0.totalBytes))" } ?? "Download \(size(offer.size))", inst.map { "Installed \(size($0.size))" }, "Data \(inst?.dataVersion ?? offer.dataVersion)"]
                .compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
            if let u = inst?.update, status == .installed {
                Text("Last update downloaded \(size(u.downloadedBytes)) of \(size(u.downloadedBytes + u.reusedBytes)); \(size(u.reusedBytes)) unchanged").font(.footnote).foregroundStyle(.secondary)
            }
            switch status {
            case .notInstalled:
                Button("Download") { manager.download(offer) }.buttonStyle(.bordered)
            case .installed:
                Button("Delete", role: .destructive) { deleting = r }.buttonStyle(.bordered)
            case .updateAvailable(let from):
                Text("Update available: \(from) → \(offer.dataVersion)").font(.footnote).foregroundStyle(.orange)
                HStack {
                    Button("Update") { manager.download(offer) }.buttonStyle(.borderedProminent)
                    Button("Delete", role: .destructive) { deleting = r }.buttonStyle(.bordered)
                }
            case .transfer(let t):
                if t.phase == .downloading || t.phase == .verifying { ProgressView(value: t.fraction) }
                Text(transferText(t)).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                HStack {
                    switch t.phase {
                    case .downloading: Button("Cancel") { manager.cancel(r.id) }.buttonStyle(.bordered)
                    case .verifying: EmptyView()
                    case .paused, .failed:
                        Button("Resume") { manager.download(offer) }.buttonStyle(.borderedProminent)
                        Button("Discard", role: .destructive) { manager.discard(r.id) }.buttonStyle(.bordered)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .buttonStyle(.bordered)
    }

    private func transferText(_ t: Transfer) -> String {
        let amount = "\(size(t.done)) of \(size(t.total))"
        switch t.phase {
        case .downloading: return "Downloading \(amount)"
        case .verifying: return "Verifying and installing"
        case .paused: return "Cancelled at \(amount); resume keeps what is done"
        case .failed(let why): return "Failed: \(why). Resume to continue."
        }
    }
}
