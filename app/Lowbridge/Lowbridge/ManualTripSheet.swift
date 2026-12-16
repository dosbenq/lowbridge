import Foundation
import LowbridgeSearch
import LowbridgeTripPlanner
import LowbridgeVoice
import SwiftUI

/// LB-065: the trip typed in by hand. It is what Edit opens (prefilled with the planned trip), and what the driver gets when the
/// on-device model is unavailable or a sentence cannot be parsed. It makes the same TripRequest the voice parser does, so the same
/// solver and plan card follow.
struct ManualDraft {
    var destination = ""
    var stops: [String] = []
    var useArrive = false, arrive = Date()
    var useDepart = false, depart = Date()

    static let maxStops = 4

    init() {}

    init(request r: TripRequest) {
        destination = r.destination.map(Self.words) ?? ""
        stops = r.stops.map { Self.words($0.kind, $0.query) }
        if let t = r.arrive_by, let d = Self.date(t) { useArrive = true; arrive = d }
        if let t = r.depart_at, let d = Self.date(t) { useDepart = true; depart = d }
    }

    /// The words to show for a request's place: a category id as its label ("Gas stations"), anything else as spoken.
    static func words(_ p: TripPlace) -> String { words(p.kind, p.query) }
    static func words(_ kind: LowbridgeTripPlanner.PlaceKind, _ query: String) -> String {
        kind == .category ? (StopCategories.category(id: query)?.label ?? query) : query
    }

    /// Typed words as a place: a category word ("gas", "coffee shop") becomes the category, a known chain a brand, the rest a place.
    static func place(_ typed: String) -> (kind: LowbridgeTripPlanner.PlaceKind, query: String) {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = StopRules.category(for: t) { return (.category, id) }
        if let c = StopCategories.all.first(where: { $0.label.caseInsensitiveCompare(t) == .orderedSame }) { return (.category, c.id) }
        return (KnownBrands.isBrand(t) ? .brand : .place, t)
    }

    static func hhmm(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
    static func date(_ hhmm: String) -> Date? {
        guard let m = TripTime.minutes(hhmm) else { return nil }
        return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date())
    }

    var canPlan: Bool { !destination.trimmingCharacters(in: .whitespaces).isEmpty }

    var request: TripRequest {
        let d = Self.place(destination)
        let st = stops.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(Self.maxStops).map { s -> TripStop in
            let p = Self.place(s); return TripStop(kind: p.kind, query: p.query)
        }
        return TripRequest(destination: TripPlace(query: d.query, kind: d.kind), stops: Array(st),
                           arrive_by: useArrive ? Self.hhmm(arrive) : nil, depart_at: useDepart ? Self.hhmm(depart) : nil)
    }
}

struct ManualTripSheet: View {
    var planner: VoicePlanner
    @State private var draft: ManualDraft
    @Environment(\.dismiss) private var dismiss

    init(planner: VoicePlanner) { self.planner = planner; _draft = State(initialValue: planner.draft) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Where to") {
                    TextField("Destination", text: $draft.destination).textInputAutocapitalization(.words).autocorrectionDisabled()
                }
                Section {
                    ForEach(draft.stops.indices, id: \.self) { i in
                        TextField("Stop, for example gas or a place name", text: $draft.stops[i]).autocorrectionDisabled()
                    }
                    .onDelete { draft.stops.remove(atOffsets: $0) }
                    if draft.stops.count < ManualDraft.maxStops {
                        Button { draft.stops.append("") } label: { Label("Add a stop", systemImage: "plus.circle.fill") }
                    }
                } header: { Text("Stops along the route") } footer: {
                    Text("Each is searched along your route. The planner picks the order.")
                }
                Section("Times (optional)") {
                    Toggle("Arrive by", isOn: $draft.useArrive)
                    if draft.useArrive { DatePicker("Arrive by", selection: $draft.arrive, displayedComponents: .hourAndMinute) }
                    Toggle("Leave at", isOn: $draft.useDepart)
                    if draft.useDepart { DatePicker("Leave at", selection: $draft.depart, displayedComponents: .hourAndMinute) }
                }
                Section { } footer: { Text("Avoid options and your vehicle come from your settings. The trip starts from your current location.") }
            }
            .navigationTitle("Enter trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { planner.showManual = false; dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Plan trip") { planner.submit(draft.request) }.disabled(!draft.canPlan) }
            }
        }
        .presentationDetents([.large])
    }
}
