import CoreLocation
import LowbridgeRegions
import SwiftUI

/// Settings > Offline maps: saved areas and trips, saving a new area, the Wi-Fi rule and what is stored.
struct OfflineMapsView: View {
    @State private var saver = OfflineSaver.shared
    @State private var net = NetState.shared
    @AppStorage(OfflineSettings.wifiOnlyKey) private var wifiOnly = false
    @State private var deleting: SavedArea?
    @State private var picking: PendingSave?
    @State private var clearAll = false
    @State private var stored = Stored()

    struct Stored { var tiles: Int64 = 0, cells: Int64 = 0, pinned: Int64 = 0 }

    var body: some View {
        List {
            Section {
                if saver.areas.isEmpty { Text("Nothing saved yet. Save an area, or tap Save this trip on a route.").foregroundStyle(.secondary) }
                ForEach(saver.areas) { row($0) }
            } header: { Text("Saved for offline use") } footer: {
                Text("Saved areas draw, search and route with no connection. They are kept until you delete them and do not count toward the cache limits below.")
            }
            Section("Save an area") {
                if let c = WorldCoverage.shared.mapCenter {
                    Button("Around the map centre (25 km)") { prepare("Map centre", Metro.around(center: c, km: 25)) }
                }
                ForEach(Metro.all) { m in Button(m.name) { prepare(m.name, m.bbox) } }
            }
            Section {
                Toggle("Download on Wi-Fi only", isOn: $wifiOnly)
            } footer: {
                Text("On cellular, only the first 20 km of a trip's roads download in the background; the rest waits for Wi-Fi. Maps you save are never downloaded on cellular if this is on.")
            }
            Section("Stored on this iPhone") {
                LabeledContent("Saved areas and trips", value: mbString(stored.pinned))
                LabeledContent("Map cache", value: mbString(stored.tiles))
                LabeledContent("Road cache", value: mbString(stored.cells))
                Stepper("Map cache limit \(TileSource.cacheLimitMB) MB", value: Binding(get: { TileSource.cacheLimitMB }, set: { TileSource.cacheLimitMB = $0; refresh() }), in: 100...5000, step: 100)
                Stepper("Road cache limit \(CellSource.cacheLimitMB) MB", value: Binding(get: { CellSource.cacheLimitMB }, set: { CellSource.cacheLimitMB = $0; refresh() }), in: 100...5000, step: 100)
                Button("Clear map and road caches", role: .destructive) { clearAll = true }
            }
        }
        .navigationTitle("Offline maps")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: refresh)
        .onChange(of: saver.progress) { refresh() }
        .confirmationDialog("Clear the caches?", isPresented: $clearAll, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { TileSource.shared.clearCache(); CellSource.sharedCache.clear(); refresh() }
        } message: { Text("Pieces of the map and roads are downloaded again when needed. Saved areas and trips are not touched.") }
        .confirmationDialog("Delete \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let d = deleting { saver.delete(d.id); refresh() }; deleting = nil }
        } message: { Text("What this area shares with another saved area stays.") }
        .sheet(item: $picking) { p in SaveAreaSheet(pending: p) { picking = nil } }
    }

    private func prepare(_ name: String, _ bbox: [Double]) { picking = PendingSave(name: name, bbox: bbox) }

    private func refresh() { stored = Stored(tiles: TileSource.shared.cache.totalBytes, cells: CellSource.sharedCache.totalBytes, pinned: saver.savedBytes) }

    private func row(_ a: SavedArea) -> some View {
        let p = saver.progress[a.id]
        return VStack(alignment: .leading, spacing: 6) {
            HStack { Image(systemName: a.kind == .trip ? "car" : "map"); Text(a.name).font(.headline) }
            Text(summary(a, p)).font(.footnote).foregroundStyle(.secondary)
            if a.state == .downloading, let p, p.total > 0 { ProgressView(value: Double(p.done), total: Double(p.total)) }
            if let n = p?.note { Text(n).font(.footnote).foregroundStyle(.secondary) }
            HStack {
                switch a.state {
                case .downloading: Button("Pause") { saver.cancel(a.id) }
                case .complete: EmptyView()
                default: Button("Resume") { saver.resume(a.id) }.buttonStyle(.borderedProminent)
                }
                Button("Delete", role: .destructive) { deleting = a }
            }.buttonStyle(.bordered)
        }.padding(.vertical, 4)
    }

    private func summary(_ a: SavedArea, _ p: OfflineSaver.Progress?) -> String {
        let size = mbString(Int64(a.plannedBytes))
        switch a.state {
        case .complete: return "\(size) · saved \(a.createdAt.formatted(date: .abbreviated, time: .omitted))"
        case .downloading: return "Downloading \(mbString(Int64(p?.bytes ?? 0))) of \(size)"
        case .waitingForWiFi: return "\(size) · waiting for Wi-Fi"
        case .paused: return "\(size) · paused"
        case .failed: return "\(size) · stopped, no connection"
        }
    }
}

struct PendingSave: Identifiable { var id: String { name }; var name: String; var bbox: [Double] }

/// Shows the size of an area before it is downloaded.
struct SaveAreaSheet: View {
    var pending: PendingSave
    var done: () -> Void
    @State private var plan: SavePlan?
    @State private var failed = false
    @State private var net = NetState.shared

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text(pending.name).font(.title2.bold())
                if let p = plan {
                    LabeledContent("Download size", value: mbString(Int64(p.totalBytes))).font(.title3)
                    Text("Map \(mbString(Int64(p.tileBytes))) · roads for routing \(mbString(Int64(p.cellBytes))) (\(p.cellCount) pieces)").font(.footnote).foregroundStyle(.secondary)
                    if net.expensive { Label("You are on cellular. Saving a whole area is better on Wi-Fi.", systemImage: "antenna.radiowaves.left.and.right").font(.footnote) }
                    Button("Download") { OfflineSaver.shared.saveArea(name: pending.name, bbox: pending.bbox, plan: p); done() }
                        .buttonStyle(.borderedProminent).disabled(p.items.isEmpty || (OfflineSettings.wifiOnly && net.expensive))
                    if OfflineSettings.wifiOnly && net.expensive { Text("Download on Wi-Fi only is on.").font(.footnote).foregroundStyle(.secondary) }
                } else if failed {
                    Text(OfflineText.offlineBanner).foregroundStyle(.secondary)
                } else { HStack { ProgressView(); Text("Working out the size…") } }
                Spacer()
            }
            .padding()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) } }
            .task {
                plan = await OfflineSaver.shared.estimateArea(bbox: pending.bbox)
                if plan == nil { failed = true }
            }
        }
        .presentationDetents([.medium])
    }
}

/// Under the route summary: "Save this trip" and what is already on the phone for it.
struct SaveTripRow: View {
    var model: RouteModel
    @State private var saver = OfflineSaver.shared
    @State private var prefetch = CorridorPrefetcher.shared
    @State private var net = NetState.shared
    @State private var plan: SavePlan?
    @State private var asking = false
    @State private var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let m = prefetch.message {
                Label(m, systemImage: icon).font(Theme.Text.minimum).foregroundStyle(.secondary).accessibilityIdentifier("roads-state")
            }
            HStack {
                Button { Task { plan = await saver.estimateTrip(line: model.line); asking = plan != nil } } label: {
                    Label(saved ? "Trip saved" : "Save this trip", systemImage: saved ? "checkmark.circle" : "arrow.down.circle")
                }
                .buttonStyle(.bordered).disabled(saved || !net.online).accessibilityIdentifier("save-trip")
                if !net.online { Text("Needs a connection").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .confirmationDialog("Save this trip for offline use?", isPresented: $asking, titleVisibility: .visible) {
            Button("Download \(mbString(Int64(plan?.totalBytes ?? 0)))") {
                saved = true
                Task { await saver.saveTrip(name: model.destinationName.map { "Trip to \($0)" } ?? "Saved trip", line: model.line, request: model.savedTripRequest(), usesCells: model.usesCells) }
            }
        } message: {
            Text("The map along the road and around both ends, and the roads for routing and rerouting. About \(mbString(Int64(plan?.totalBytes ?? 0))). It stays until you delete it in Settings > Offline maps.")
        }
        .onChange(of: model.line.count) { saved = false }
    }

    private var icon: String {
        switch prefetch.state {
        case .ready: return "checkmark.circle"
        case .partly: return "circle.bottomhalf.filled"
        case .noSignal: return "antenna.radiowaves.left.and.right.slash"
        case .waitingForWiFi: return "wifi"
        default: return "arrow.down.circle"
        }
    }
}

/// Top of the map: no connection.
struct OfflineBanner: View {
    @State private var net = NetState.shared
    var body: some View {
        if !net.online {
            Label("Offline", systemImage: "wifi.slash")
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.regularMaterial, in: .capsule)
                .accessibilityLabel(OfflineText.offlineBanner)
                .accessibilityIdentifier("offline-banner")
        }
    }
}
