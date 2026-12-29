import Charts
import CoreTransferable
import LowbridgeGuidance
import SwiftUI
import UniformTypeIdentifiers

/// The CSV for the share sheet. Made only when the driver shares it: nothing is written before that.
struct DriveSpreadsheet: Transferable {
    var drives: [DriveRecord]
    var name: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { sheet in Data(DriveStats.csv(sheet.drives, timeZone: .current).utf8) }
            .suggestedFileName { $0.name }
    }
}

/// Words and numbers the drive screens share.
@MainActor
enum DriveWords {
    static func speed(_ mps: Double) -> String { "\(Int((mps * 2.236936).rounded())) mph" }
    static func miles(_ m: Double) -> String { let mi = m / DriveStats.metresPerMile; return String(format: mi < 10 ? "%.1f mi" : "%.0f mi", mi) }
    static func time(_ s: Double) -> String { RoutePanel.duration(s) }
    static func usd(_ v: Double) -> String { String(format: v < 10 ? "$%.2f" : "$%.0f", v) }
    static func date(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }
    static func clock(_ t: Double) -> String { date(t).formatted(date: .omitted, time: .shortened) }
    static func end(_ e: DriveEnd) -> String { e.name?.split(separator: ",").first.map(String.init) ?? "Unnamed place" }
    static func title(_ r: DriveRecord) -> String { "\(end(r.from)) to \(end(r.to))" }

    static func fuel(_ distance_m: Double) -> String? {
        DriveStats.fuelUSD(distance_m: distance_m, mpg: UserDefaults.standard.double(forKey: "driveMPG"),
                           pricePerGallon: UserDefaults.standard.double(forKey: "driveGasPrice")).map { "about \(usd($0))" }
    }
}

/// Your drives: this week, the weeks before, the usual commute, work miles and every drive. From the map's menu and Settings.
struct DriveHistoryView: View {
    @State private var store = DriveLogStore.shared
    @AppStorage(DriveLogStore.enabledKey) private var save = true
    @AppStorage("driveMPG") private var mpg = 0.0
    @AppStorage("driveGasPrice") private var gasPrice = 0.0
    @State private var confirmDelete = false
    @State private var shown = 30

    var body: some View {
        List {
            if store.drives.isEmpty {
                Section {
                    Text(save ? "Your drives appear here after you follow a route or use free drive." : "Saving drives is off.")
                        .foregroundStyle(.secondary).accessibilityIdentifier("drives-empty")
                }
            } else {
                summary
                commute
                work
                recent
            }
            options
        }
        .navigationTitle("Your drives")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.immediately)
        .task { store.load() }
    }

    private var weeks: [DriveStats.Week] { DriveStats.weeks(store.drives, count: 8, now: .now, calendar: .current) }

    @ViewBuilder private var summary: some View {
        let w = weeks
        if let this = w.last {
            Section("This week") {
                LabeledContent("Drives", value: "\(this.totals.drives)")
                LabeledContent("Distance", value: DriveWords.miles(this.totals.distance_m))
                LabeledContent("Time driving", value: DriveWords.time(this.totals.driving_s))
                if this.totals.slow_s >= 60 { LabeledContent("Slow or stopped", value: DriveWords.time(this.totals.slow_s)) }
                if let f = DriveWords.fuel(this.totals.distance_m) { LabeledContent("Fuel", value: f) }
                if w.count > 1 { LabeledContent("Last week", value: milesAndTime(w[w.count - 2].totals)) }
            }
        }
        if w.filter({ $0.totals.drives > 0 }).count > 1 {
            Section("Miles each week") {
                Chart(w) { week in
                    BarMark(x: .value("Week of", week.start, unit: .weekOfYear), y: .value("Miles", week.totals.distance_m / DriveStats.metresPerMile))
                        .foregroundStyle(Theme.go.color)
                }
                .frame(height: 140)
            }
        }
    }

    private func milesAndTime(_ t: DriveStats.Totals) -> String {
        let miles: String = DriveWords.miles(t.distance_m), time: String = DriveWords.time(t.driving_s)
        return miles + " · " + time
    }

    @ViewBuilder private var commute: some View {
        let ways = DriveStats.commutes(store.drives)
        if !ways.isEmpty {
            Section {
                ForEach(ways, id: \.toWork) { c in
                    LabeledContent(c.toWork ? "To work" : "To home") {
                        VStack(alignment: .trailing) {
                            Text(DriveWords.time(c.typical_s)).foregroundStyle(.primary)
                            Text("usually \(DriveWords.time(c.low_s)) to \(DriveWords.time(c.high_s))").font(.caption)
                        }
                    }
                }
            } header: { Text("Your commute") } footer: { Text("From your drives between Home and Work. Longer stops are not counted.") }
        }
    }

    @ViewBuilder private var work: some View {
        let cal = Calendar.current
        if store.drives.contains(where: { $0.purpose == .work }),
           let month = cal.dateInterval(of: .month, for: .now), let year = cal.dateInterval(of: .year, for: .now) {
            Section("Work miles") {
                LabeledContent("This month", value: DriveWords.miles(DriveStats.totals(store.drives, from: month.start, to: month.end, purpose: .work).distance_m))
                LabeledContent("This year", value: DriveWords.miles(DriveStats.totals(store.drives, from: year.start, to: year.end, purpose: .work).distance_m))
                ShareLink("Share as a spreadsheet", item: DriveSpreadsheet(drives: store.drives.filter { $0.purpose == .work }, name: "lowbridge-work-drives.csv"),
                          preview: SharePreview("Work drives"))
            }
        }
    }

    private var recent: some View {
        Section("Drives") {
            ForEach(store.drives.prefix(shown)) { r in
                NavigationLink { DriveDetailView(id: r.id) } label: { DriveRow(record: r) }
                    .accessibilityIdentifier("drive-row")
            }
            .onDelete { rows in for id in rows.map({ store.drives[$0].id }) { store.delete(id) } }
            if store.drives.count > shown { Button("Show more") { shown += 50 } }
        }
    }

    /// A number the driver types; empty is "not set".
    private func number(_ title: String, _ value: Binding<Double>) -> some View {
        LabeledContent(title) {
            TextField("Not set", value: Binding<Double?>(get: { value.wrappedValue > 0 ? value.wrappedValue : nil }, set: { value.wrappedValue = $0 ?? 0 }), format: .number)
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
        }
    }

    private var options: some View {
        Section {
            Toggle("Save my drives", isOn: $save)
                .onChange(of: save) { if !save { store.stopRecording() } }
            number("Miles per gallon", $mpg)
            number("Price per gallon ($)", $gasPrice)
            if !store.drives.isEmpty {
                ShareLink("Share all drives as a spreadsheet", item: DriveSpreadsheet(drives: store.drives, name: "lowbridge-drives.csv"), preview: SharePreview("Drives"))
                Button("Delete all drives", role: .destructive) { confirmDelete = true }
                    .confirmationDialog("Delete every saved drive? This cannot be undone.", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("Delete all", role: .destructive) { store.deleteAll() }
                    }
            }
        } header: { Text("Options") } footer: {
            Text("Drives are kept only on this iPhone and are left out of backups. Only drives where you follow a route or use free drive are saved. Set both fuel numbers to see an estimated cost.")
        }
    }
}

private struct DriveRow: View {
    var record: DriveRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(DriveWords.title(record)).lineLimit(1)
            Text(details).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    /// "Mon, Dec 28, 8:02 AM · 6.1 mi · 24 min · Commute"
    private var details: String {
        let day: String = DriveWords.date(record.start).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        var parts: [String] = [day + ", " + DriveWords.clock(record.start), DriveWords.miles(record.distance_m), DriveWords.time(record.driving_s)]
        if record.purpose != .personal { parts.append(record.purpose.title) }
        return parts.joined(separator: " · ")
    }
}

/// One drive. Read from the store by id, so a purpose change or a name that arrives late shows.
struct DriveDetailView: View {
    var id: String
    @State private var store = DriveLogStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    var body: some View {
        List {
            if let r = store.drives.first(where: { $0.id == id }) { content(r) }
        }
        .navigationTitle("Drive")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func content(_ r: DriveRecord) -> some View {
        Section {
            LabeledContent("From", value: r.from.name ?? "Unnamed place")
            LabeledContent("To", value: r.to.name ?? "Unnamed place")
            LabeledContent("When", value: "\(DriveWords.date(r.start).formatted(date: .abbreviated, time: .shortened)) to \(DriveWords.clock(r.end))")
            Picker("This drive was", selection: Binding(get: { r.purpose }, set: { store.setPurpose($0, of: r.id) })) {
                ForEach(DrivePurpose.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("drive-purpose")
        }
        Section {
            LabeledContent("Distance", value: DriveWords.miles(r.distance_m))
            LabeledContent("Time driving", value: DriveWords.time(r.driving_s))
            LabeledContent("Average speed", value: DriveWords.speed(r.average_mps))
            LabeledContent("Top speed", value: DriveWords.speed(r.top_mps))
            LabeledContent("Slow or stopped", value: DriveWords.time(r.slow_s))
            if r.limitKnown_s >= 60 {
                LabeledContent("Over the limit", value: r.over_s < 30 ? "No" : "\(DriveWords.time(r.over_s)) of \(DriveWords.time(r.limitKnown_s))")
            }
            if let f = DriveWords.fuel(r.distance_m) { LabeledContent("Fuel", value: f) }
        } footer: {
            Text(r.limitKnown_s >= 60 ? "Speeds are from GPS. The limit is checked only where the map has a posted one." : "Speeds are from GPS.")
        }
        if !r.stops.isEmpty {
            Section("Stops") {
                ForEach(r.stops, id: \.at) { s in LabeledContent(DriveWords.clock(s.at), value: DriveWords.time(s.duration_s)) }
            }
        }
        Section {
            // The map is the driver's while a route is up: the old drive is offered only when nothing else is on it.
            if !RouteModel.shared.navigating && RouteModel.shared.route == nil && !r.line.isEmpty {
                Button("Show on map") { DrivePreview.shared.show(r, model: .shared) }.accessibilityIdentifier("drive-show-map")
            }
            Button("Delete this drive", role: .destructive) { confirmDelete = true }
                .confirmationDialog("Delete this drive? This cannot be undone.", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) { dismiss(); store.delete(r.id) }
                }
        }
    }
}

/// The history as a sheet, from the map's menu.
struct DriveHistorySheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DriveHistoryView()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// The map screen's side of drive history: the sheet, and leaving an old drive's line when the map is wanted for something else.
struct DrivesPresentation: ViewModifier {
    var model: RouteModel
    @Binding var showDrives: Bool
    @Binding var showAbout: Bool
    @State private var preview = DrivePreview.shared

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showDrives) { DriveHistorySheet() }
            .onChange(of: preview.record?.id) { _, id in if id != nil { showDrives = false; showAbout = false } }  // "Show on map"
            .onChange(of: model.navigating || model.destination != nil) { _, has in if has { preview.close() } }
    }
}

/// Under the map while an old drive is drawn on it.
struct DrivePreviewCard: View {
    var record: DriveRecord

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(DriveWords.title(record)).font(Theme.Text.secondary.weight(.semibold)).lineLimit(1)
                Text("\(DriveWords.date(record.start).formatted(date: .abbreviated, time: .shortened)) · \(DriveWords.miles(record.distance_m))")
                    .font(Theme.Text.minimum).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { DrivePreview.shared.close() } label: { Image(systemName: "xmark.circle.fill").font(.title2).minTap() }
                .foregroundStyle(.secondary).accessibilityLabel("Close this drive").accessibilityIdentifier("drive-preview-close")
        }
        .padding(12)
        .background(Theme.panel.color, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 8)
    }
}
