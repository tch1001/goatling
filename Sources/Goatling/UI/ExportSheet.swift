import SwiftUI
import UniformTypeIdentifiers
import GoatlingCore

struct ExportSheet: View {
    let session: ProjectSession
    @Bindable var controller: ExportController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export video").font(.title2.bold())
            if controller.phase == .preparing { ProgressView("Preparing cleaned video…") }
            if let built = controller.built {
                Text(String(format: "Cleaned %.2f s · Original %.2f s", built.map.outputDuration, built.map.joinedDuration))
                    .monospacedDigit()
                Text("Estimated free space needed: \(bytes(controller.estimatedBytes))").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Format", selection: $controller.settings.container) {
                Text("MP4").tag(Container.mp4); Text("MOV").tag(Container.mov)
            }.pickerStyle(.segmented)
                .disabled(controller.isRunning || controller.needsSpaceConfirmation || controller.phase == .preparing)
            Picker("Quality", selection: $controller.settings.preset) {
                ForEach(controller.compatible, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(controller.compatible.isEmpty || controller.isRunning || controller.needsSpaceConfirmation)
            Toggle("Also write subtitles (.srt)", isOn: $controller.settings.writeSRT).disabled(controller.isRunning)
            if controller.checkingCompatibility { ProgressView("Checking available formats…").controlSize(.small) }
            if session.untranscribedClipCount > 0 { Text("\(session.untranscribedClipCount) clip(s) have no transcript; only available silence/gap edits apply.").font(.caption).foregroundStyle(.orange) }
            if session.unanalyzedClipCount > 0 {
                Text("\(session.unanalyzedClipCount) clip(s) have no audio analysis and will be exported uncut.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if controller.built?.videoComposition != nil {
                Text("Mixed clips fit the project canvas with black bars. HDR sources render as Rec. 709 SDR.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = controller.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if controller.isRunning {
                ProgressView(value: controller.fraction)
                HStack { Text(controller.detail); Spacer(); Text(String(format: "%.0f%%", controller.fraction * 100)).monospacedDigit() }
            } else if !controller.detail.isEmpty { Text(controller.detail).foregroundStyle(.secondary) }
            if controller.needsSpaceConfirmation, let space = controller.preflight {
                Text("Low disk space: \(bytes(space.availableBytes ?? 0)) available; approximately \(bytes(space.estimatedBytes)) needed.")
                    .foregroundStyle(.orange)
                HStack {
                    Button("Choose another destination") { controller.chooseAnotherDestination() }
                    Button("Export anyway") { persistSettings(); controller.exportDespiteLowSpace() }
                }
            }
            if let receipt = controller.receipt {
                Text(receipt.destination.lastPathComponent).textSelection(.enabled)
                Button("Reveal in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([receipt.destination]) }
            }
            HStack {
                Spacer()
                if controller.isRunning {
                    Button("Cancel export") { controller.cancel() }.disabled(controller.phase == .cancelling)
                } else {
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    if controller.phase == .failed {
                        Button("Retry") { Task { await controller.prepare(project: session.manifest, audio: session.audio, transcripts: session.transcripts) } }
                    }
                    Button("Export…") { chooseDestination() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!controller.canStart || controller.needsSpaceConfirmation)
                }
            }
        }
        .padding(24).frame(width: 510)
        .interactiveDismissDisabled(controller.isRunning)
        .task { session.refreshMedia(); await controller.prepare(project: session.manifest, audio: session.audio, transcripts: session.transcripts) }
        .onChange(of: controller.settings.container) { _, _ in
            if !controller.isRunning { Task { await controller.refreshCompatibility() } }
        }
        .onChange(of: controller.isRunning) { _, value in if value { session.player.player.pause() } }
    }
    private func persistSettings() { session.setExportSettings(controller.settings) }
    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [controller.settings.container == .mp4 ? UTType.mpeg4Movie : UTType.quickTimeMovie]
        panel.nameFieldStringValue = session.manifest.name.replacingOccurrences(of: "/", with: "-") + "." + controller.settings.container.rawValue
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            persistSettings()
            controller.requestExport(to: url)
        }
    }
    private func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }
}
