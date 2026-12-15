import SwiftUI

struct ContentView: View {
    @StateObject private var runner = SpikeRunner()

    var body: some View {
        NavigationStack {
            List {
                Section("Foundation Models") {
                    LabeledContent("Availability", value: runner.availability)
                    Text(runner.status)
                    if runner.total > 0 {
                        ProgressView(value: Double(runner.results.count), total: Double(runner.total))
                    }
                    if !runner.summary.isEmpty { Text(runner.summary).font(.footnote) }
                    Button("Run all 60 cases") { Task { await runner.run() } }
                        .disabled(runner.running)
                }
                Section("Results") {
                    ForEach(runner.results) { r in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(r.id).font(.caption.monospaced())
                                Spacer()
                                Text("\(Int(r.latencyMs)) ms").font(.caption)
                                Image(systemName: r.ok ? "checkmark.circle" : "xmark.octagon")
                                    .foregroundStyle(r.ok ? .green : .red)
                            }
                            Text(r.text).font(.footnote).lineLimit(2)
                            if !r.note.isEmpty { Text(r.note).font(.caption2).foregroundStyle(.red) }
                        }
                    }
                }
            }
            .navigationTitle("Parser spike")
        }
        .task {
            if CommandLine.arguments.contains("-autorun") { await runner.run() }
        }
    }
}
