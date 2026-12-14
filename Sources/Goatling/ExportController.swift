import Foundation
import Observation
import GoatlingCore

enum ExportPhase { case idle, preparing, ready, exporting, cancelling, finished, failed }

@MainActor @Observable
final class ExportController {
    var settings = ExportSettings()
    private(set) var phase = ExportPhase.idle
    private(set) var compatible: [Preset] = []
    private(set) var checkingCompatibility = false
    private(set) var built: BuiltComposition?
    private(set) var clips: [Clip] = []
    private(set) var fraction = 0.0
    private(set) var detail = ""
    private(set) var error: String?
    private(set) var destination: URL?
    private(set) var preflight: DiskPreflight?
    private(set) var needsSpaceConfirmation = false
    private(set) var receipt: ExportReceipt?
    private var exportTask: Task<Void, Never>?
    private var subtitles = ""
    private var generation = 0
    private var compatibilityGeneration = 0
    private var lastProgress = Date.distantPast

    var isRunning: Bool { exportTask != nil }
    var canStart: Bool {
        !isRunning && !checkingCompatibility && built != nil &&
        compatible.contains(settings.preset) && (phase == .ready || phase == .finished)
    }
    var estimatedBytes: Int64 { built.map { ExportPreflight.estimatedBytes(clips: clips, map: $0.map) } ?? 0 }

    func prepare(project: ProjectManifest, audio: [UUID: AnalyzedAudio], transcripts: [UUID: ClipTranscript]) async {
        guard !isRunning else { return }
        generation += 1; compatibilityGeneration += 1
        checkingCompatibility = false; compatible = []; detail = ""; fraction = 0
        let ticket = generation
        phase = .preparing; error = nil; receipt = nil; destination = nil
        preflight = nil; needsSpaceConfirmation = false; built = nil
        clips = project.clips; settings = project.settings.export
        do {
            let result = try await Exporter().prepare(project: project, audio: audio, transcripts: transcripts)
            try Task.checkCancellation()
            guard ticket == generation else { return }
            guard result.map.outputDuration > 0 else { throw GoatlingError.invalid("Nothing left to play.") }
            built = result
            subtitles = SRTWriter.render(SRTWriter.cues(project: project, transcripts: transcripts, map: result.map, audio: audio))
            await refreshCompatibility()
            if ticket == generation { phase = .ready }
        } catch is CancellationError { if ticket == generation { phase = .idle } }
        catch { if ticket == generation { self.error = Exporter.describe(error); phase = .failed } }
    }
    func refreshCompatibility() async {
        compatibilityGeneration += 1
        let ticket = compatibilityGeneration, container = settings.container
        guard let built else { return }
        compatible = []; checkingCompatibility = true; error = nil
        do {
            let choices = try await Exporter().compatiblePresets(for: built, container: container).filter { Preset.availableInUI.contains($0) }
            try Task.checkCancellation()
            guard ticket == compatibilityGeneration else { return }
            compatible = choices
            if !choices.contains(settings.preset), let first = choices.first { settings.preset = first }
            if choices.isEmpty { error = "No compatible export presets are available for this format." }
        } catch is CancellationError {}
        catch { if ticket == compatibilityGeneration { self.error = Exporter.describe(error) } }
        if ticket == compatibilityGeneration { checkingCompatibility = false }
    }
    func requestExport(to url: URL) {
        guard canStart, let built else { return }
        do {
            try ExportPreflight.validate(destination: url, clips: clips, map: built.map)
            destination = url; preflight = ExportPreflight.check(destination: url, clips: clips, map: built.map)
            error = nil
            if preflight?.isLow == true { needsSpaceConfirmation = true }
            else { start() }
        } catch { self.error = Exporter.describe(error) }
    }
    func exportDespiteLowSpace() { needsSpaceConfirmation = false; start() }
    func chooseAnotherDestination() { needsSpaceConfirmation = false; destination = nil; preflight = nil }
    private func start() {
        guard canStart, let built, let destination else { return }
        let clips = clips, settings = settings, subtitles = subtitles
        generation += 1; let ticket = generation
        phase = .exporting; fraction = 0; detail = "Preparing export"; error = nil; receipt = nil
        lastProgress = .distantPast
        exportTask = Task { [weak self] in
            do {
                let result = try await Exporter().export(built, clips: clips, settings: settings, to: destination, overwrite: true, subtitles: subtitles) { [weak self] value, text in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == ticket, self.isRunning, self.phase != .cancelling,
                              Date().timeIntervalSince(self.lastProgress) >= 0.1 else { return }
                        self.lastProgress = Date(); self.fraction = value; self.detail = text
                    }
                }
                guard let self, self.generation == ticket else { return }
                self.receipt = result; self.phase = .finished; self.fraction = 1; self.detail = "Export complete"
            } catch is CancellationError {
                if let self, self.generation == ticket { self.phase = .ready; self.detail = "Export cancelled"; self.fraction = 0 }
            } catch {
                if let self, self.generation == ticket { self.phase = .ready; self.error = Exporter.describe(error); self.detail = "Export failed" }
            }
            if self?.generation == ticket { self?.exportTask = nil }
        }
    }
    func cancel() { if isRunning { phase = .cancelling; detail = "Cancelling…"; exportTask?.cancel() } }
    func cancelAndWait() async { let task = exportTask; cancel(); await task?.value }
}
