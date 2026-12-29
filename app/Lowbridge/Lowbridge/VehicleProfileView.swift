import SwiftUI

/// Route-sheet row showing the current profile; tap to edit it in a sheet.
struct VehicleChip: View {
    var model: RouteModel
    @State private var editing = false

    var body: some View {
        HStack {
            Button { editing = true } label: {
                Label(model.vehicle.summary, systemImage: model.vehicle.kind == .car ? "car.fill" : "box.truck.fill")
                    .font(.subheadline).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            Menu {  // LB-052: roads to avoid
                Toggle("Avoid tolls", isOn: Bindable(model).avoid.tolls)
                Toggle("Avoid highways", isOn: Bindable(model).avoid.highways)
                Toggle("Avoid ferries", isOn: Bindable(model).avoid.ferries)
                Toggle("Avoid hard lefts", isOn: Bindable(model).avoid.hardLefts)
            } label: {
                Label(model.avoid.any ? "Avoiding" : "Avoid", systemImage: model.avoid.any ? "nosign" : "slash.circle").font(.subheadline)
            }
        }
        .sheet(isPresented: $editing) { VehicleProfileView(model: model) }
    }
}

struct VehicleProfileView: View {
    var model: RouteModel
    @Environment(\.dismiss) private var dismiss

    /// Binding into the profile; editing a preset's value turns it into a custom profile.
    private func field<T>(_ kp: WritableKeyPath<VehicleProfile, T>) -> Binding<T> {
        Binding { model.vehicle[keyPath: kp] } set: { model.vehicle[keyPath: kp] = $0; model.vehicle.kind = .custom }
    }
    private var metric: Binding<Bool> { Binding { model.vehicle.metric } set: { model.vehicle.metric = $0 } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Vehicle", selection: Binding {
                        model.vehicle.kind
                    } set: { k in
                        var p = VehicleProfile.preset(k); p.metric = model.vehicle.metric
                        if k == .custom { p = model.vehicle; p.kind = .custom }
                        model.vehicle = p
                    }) { ForEach(VehicleProfile.Kind.allCases) { Text($0.title).tag($0) } }
                    Picker("Units", selection: metric) { Text("ft, in, lb").tag(false); Text("m, kg").tag(true) }
                        .pickerStyle(.segmented)
                }
                if model.vehicle.kind != .car {
                    Section {
                        LengthRow(title: "Height", m: field(\.height_m), metric: model.vehicle.metric)
                        LengthRow(title: "Width", m: field(\.width_m), metric: model.vehicle.metric)
                        LengthRow(title: "Length", m: field(\.length_m), metric: model.vehicle.metric)
                        WeightRow(kg: field(\.weight_kg), metric: model.vehicle.metric)
                        HStack { Text("Axles"); Spacer(); TextField("–", value: field(\.axles), format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 80) }
                        Toggle("Heavy truck (HGV)", isOn: field(\.hgv))
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            if !model.vehicle.missing.isEmpty {
                                Label("A heavy truck needs its \(model.vehicle.missing.joined(separator: " and ")) before routing.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.stop.color)
                            }
                            Text("Rental presets: U-Haul clearance height and maximum gross weight. Axles are saved but not used for routing yet.")
                        }
                    }
                } else {
                    Section { } footer: { Text("No size limits are checked for a car.") }
                }
                VehicleMarkerPicker()
            }
            .navigationTitle("Vehicle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.disabled(!model.vehicle.missing.isEmpty) }
            .interactiveDismissDisabled(!model.vehicle.missing.isEmpty)
        }
        .presentationDetents([.large])
    }
}

private struct LengthRow: View {
    var title: String
    @Binding var m: Double?
    var metric: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if metric {
                TextField("–", value: $m, format: .number.precision(.fractionLength(0...2))).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 80)
                Text("m").foregroundStyle(.secondary)
            } else {
                TextField("–", value: feet, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 50)
                Text("ft").foregroundStyle(.secondary)
                TextField("0", value: inches, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 40)
                Text("in").foregroundStyle(.secondary)
            }
        }
    }

    private var total: Int { Int(((m ?? 0) / 0.0254).rounded()) }
    private var feet: Binding<Int?> {
        Binding { m == nil ? nil : total / 12 } set: { m = $0.map { (Double($0) * 12 + Double(total % 12)) * 0.0254 } }
    }
    private var inches: Binding<Int?> {
        Binding { m == nil ? nil : total % 12 } set: { if m != nil { m = (Double(total / 12) * 12 + Double($0 ?? 0)) * 0.0254 } }
    }
}

private struct WeightRow: View {
    @Binding var kg: Double?
    var metric: Bool

    var body: some View {
        HStack {
            Text("Weight")
            Spacer()
            TextField("–", value: metric ? $kg : lb, format: .number.precision(.fractionLength(0))).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 100)
            Text(metric ? "kg" : "lb").foregroundStyle(.secondary)
        }
    }
    private var lb: Binding<Double?> { Binding { kg.map { $0 / 0.45359237 } } set: { kg = $0.map { $0 * 0.45359237 } } }
}
