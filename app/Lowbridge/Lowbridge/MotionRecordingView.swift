import LowbridgeGuidance
import SwiftUI

/// Settings > Advanced > Lane testing > Motion recording (LB-070). Starts and stops record mode, takes the passenger's lane-change marks
/// (ground truth for the detector), and lists the logs with share and delete. Nothing leaves the phone unless shared here.
struct MotionRecordingView: View {
    @State private var recorder = MotionRecorder.shared
    @State private var confirmDeleteAll = false

    var body: some View {
        List {
            Section {
                Text("Records the phone's motion sensors and GPS to a file on this phone, to test lane-change detection on a real drive. Off unless you start it.")
                Text("The file stays on this phone, is left out of backups and is never uploaded. It leaves the phone only if you share it below. Keep the app open while recording: it stops when the phone locks or the app goes to the background.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Recording") {
                if recorder.recording {
                    if let started = recorder.started {
                        LabeledContent("Recording for") { Text(started, style: .timer).monospacedDigit() }
                    }
                    LabeledContent("Samples, fixes", value: "\(recorder.samples), \(recorder.fixes)")
                    LabeledContent("File size", value: ByteCountFormatter.string(fromByteCount: Int64(recorder.bytes), countStyle: .file))
                    LabeledContent("Lane changes detected",
                                   value: "\(recorder.detected.filter { $0.direction == .left }.count) left, \(recorder.detected.filter { $0.direction == .right }.count) right")
                    LabeledContent("Marked by you",
                                   value: "\(recorder.marks.filter { $0.label == "left" }.count) left, \(recorder.marks.filter { $0.label == "right" }.count) right")
                    HStack(spacing: 12) {
                        markButton("Changed left", systemImage: "arrow.up.left", label: "left")
                        markButton("Changed right", systemImage: "arrow.up.right", label: "right")
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                    Button("Stop recording", role: .destructive) { recorder.stop() }
                } else {
                    Toggle("Include positions", isOn: $recorder.positions)
                    Text(recorder.positions
                         ? "Latitude and longitude are saved with each fix, so the drive can be replayed on the map."
                         : "Only speed and heading are saved, no positions. Enough to test lane-change detection.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Start recording") { recorder.start() }
                        .disabled(!recorder.available)
                }
                if let error = recorder.error {
                    Text(error).foregroundStyle(.red).font(.footnote)
                }
            }
            Section("Saved recordings") {
                if recorder.logs.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                }
                ForEach(recorder.logs, id: \.self) { url in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(url.deletingPathExtension().lastPathComponent).font(.callout.monospacedDigit())
                            Text(size(url)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !(recorder.recording && url == recorder.logs.first) {
                            ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                                .buttonStyle(.borderless)
                        }
                    }
                    .swipeActions {
                        if !(recorder.recording && url == recorder.logs.first) {
                            Button("Delete", role: .destructive) { recorder.delete(url) }
                        }
                    }
                }
                if !recorder.logs.isEmpty {
                    Button("Delete all recordings", role: .destructive) { confirmDeleteAll = true }
                }
            }
        }
        .navigationTitle("Motion recording")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { recorder.refreshLogs() }
        .confirmationDialog("Delete all motion recordings from this phone?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { recorder.deleteAll() }
        }
    }

    private func markButton(_ title: String, systemImage: String, label: String) -> some View {
        Button { recorder.mark(label) } label: {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(.borderedProminent)
    }

    private func size(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
