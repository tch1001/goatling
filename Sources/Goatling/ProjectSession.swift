import Foundation
import AppKit
import Observation
import GoatlingCore

@MainActor @Observable
final class ProjectSession {
    private(set) var manifest: ProjectManifest {
        didSet {
            if manifest.clips != oldValue.clips || manifest.edit.tokens != oldValue.edit.tokens || manifest.edit.layouts != oldValue.edit.layouts || manifest.edit.wordText != oldValue.edit.wordText {
                contentRevision += 1
            }
        }
    }
    private(set) var contentRevision = 0
    private(set) var geometryRevision = 0
    private(set) var scriptTimingRevision = 0
    private(set) var planRevision = 0
    private(set) var isDraggingWall = false
    var editingWord = false
    struct SplitSelection: Equatable { var clip: UUID; var id: Int }
    var selectedSplit: SplitSelection?
    var splitFlash: SplitSelection?
    var splitNotice: String?
    @ObservationIgnored private var splitNoticeGeneration = 0
    @ObservationIgnored private var partitionCaches: [UUID: PartitionCache] = [:]
    private struct TimingInput: Equatable {
        var raw: ClipTranscript; var alignment: TimingAlignment?; var audio: AnalyzedAudio?; var duration: Double
    }
    @ObservationIgnored private var timingInputs: [UUID: TimingInput] = [:]
    @ObservationIgnored private var baseTranscripts: [UUID: ClipTranscript] = [:]
    @ObservationIgnored private var laterTakes: [TokenReference: Double] = [:]
    @ObservationIgnored private var laterTakeInputs: [UUID: ClipTranscript] = [:]
    @ObservationIgnored private var lastScriptTimingUpdate = Date.distantPast
    let store: ProjectStore
    var projectLease: ProjectLease?
    var readOnly = false
    let player = PlayerController()
    let exporter = ExportController()
    var untranscribedClipCount: Int { manifest.clips.filter { $0.audio != nil && transcripts[$0.id] == nil }.count }
    var unanalyzedClipCount: Int { manifest.clips.filter { $0.audio != nil && audio[$0.id] == nil }.count }
    var exportBlockReason: String? {
        if readOnly { return "This project is open read-only in another instance." }
        if importing { return "Wait for the current import to finish." }
        if !missing.isEmpty { return "Missing clips: " + manifest.clips.filter { missing.contains($0.id) }.map(\.displayName).joined(separator: ", ") }
        if !changed.isEmpty { return "Source media changed. Re-import the changed clips before exporting." }
        if jobs.values.contains(where: { $0.error == nil }) { return "Wait for audio analysis to finish." }
        if cleanedMap.outputDuration == 0 { return "Nothing left to play." }
        return nil
    }
    func setExportSettings(_ settings: ExportSettings) { manifest.settings.export = settings; didChange() }

    var appSettings = AppSettings()
    var transcripts: [UUID: ClipTranscript] = [:] // resolved view; immutable raw artifacts stay separate
    var rawTranscripts: [UUID: ClipTranscript] = [:]
    var alignments: [UUID: TimingAlignment] = [:]
    var timingStatus: String?
    var selectedTokens: Set<TokenReference> = []
    var hoveredToken: TokenReference?
    /// A dragged waveform range (joined source time); lets audio with no word/pause be cut.
    var selectedRange: TimeSpan?
    /// Layout editing: only while on do Space/Return/Delete type whitespace in the script.
    var editingLayout = false
    /// Keep the playhead in view while playing. Manual scrolling turns these off; the Follow buttons turn them back on.
    var followWaveform = true
    var followScript = true
    /// Bumped by the script's Follow button to recentre on the current word once.
    var scriptRevealToken = 0
    /// Playhead in joined source time (sum of clip durations before its clip + time in clip).
    var playheadJoined: Double? {
        guard let built = player.built else { return nil }
        let source = built.map.source(forOutput: player.currentTime)
        guard built.clipIDs.indices.contains(source.clip) else { return nil }
        var offset = 0.0
        for clip in manifest.clips { if clip.id == built.clipIDs[source.clip] { return offset + source.t }; offset += clip.duration }
        return nil
    }
    /// Scrolls the waveform so the playhead is visible; `center` recentres it.
    func revealPlayheadInWaveform(center: Bool) {
        guard let t = playheadJoined else { return }
        let total = manifest.clips.reduce(0) { $0 + $1.duration }, visible = total / max(1, waveformZoom)
        let start = min(max(0, waveformStart), max(0, total - visible))
        let target = max(0, min(total - visible, t - visible * 0.35))
        if center || abs(target - start) > 0.0001 { waveformStart = target }
    }
    var hasSelection: Bool { !selectedTokens.isEmpty || selectedRange != nil }
    var selectionOrigin = ""
    var selectionAnchor: CGPoint = .zero
    var waveformZoom = 1.0
    var waveformStart = 0.0
    var hasOpenAIKey = false
    var hasAnthropicKey = false
    private var timingTasks: [UUID: Task<Void, Never>] = [:]
    private var trimBefore: EditSnapshot?
    @ObservationIgnored private var wallBase: (snapshot: EditSnapshot, pieces: [AudioPiece])?
    private var trimWords: [Word] = []
    var llmSummaries: [UUID: String] = [:]
    var stages: [UUID: ClipStage] = [:]
    var selectedClip: UUID?
    let keys = KeyStore()
    let http = HTTPClient()
    private var planningTask: Task<Void, Never>?
    private var planningGeneration = 0
    private var plannedRanges: [[TimeSpan]] = [] { didSet { if oldValue != plannedRanges { planRevision += 1 } } }
    private var plannedMap = TimelineMap(durations: [], keepRanges: [])
    private var detectionTask: Task<Void, Never>?
    private var detectionGeneration = 0
    private var isClosed = false
    private var allTranscriptionTask: Task<Void, Never>?
    private var paidTickets: [UUID: UUID] = [:]
    private var paidTasks: [UUID: Task<Void, Never>] = [:]
    var notice: String?
    var saveError: String?
    var operationError: String?
    var importing = false
    var saved = true
    var missing: Set<UUID> = []
    var changed: Set<UUID> = []
    private var saveTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var revision = 0
    var audio: [UUID: AnalyzedAudio] = [:]
    var jobs: [UUID: JobState] = [:]
    var undoStack = UndoStack<EditSnapshot>()
    private var analysisTasks: [UUID: Task<Void, Never>] = [:]
    private var analysisTickets: [UUID: UUID] = [:]
    private var lastProgress: [UUID: Date] = [:]
    private var snapshot: EditSnapshot { .init(clips: manifest.clips, edit: manifest.edit) }
    var keepRanges: [[TimeSpan]] { plannedRanges }
    var cleanedMap: TimelineMap { plannedMap }

    init(_ loaded: ProjectLoad, store: ProjectStore) {
        manifest = loaded.manifest; notice = loaded.notice; self.store = store
        plannedRanges = manifest.clips.map { [.init(0, $0.duration)] }
        plannedMap = .init(durations: manifest.clips.map(\.duration), keepRanges: plannedRanges)
    }
    func start() {
        player.mode = .cut; refreshMedia(); rebuild()
        Task { await loadTranscripts(); if !readOnly { analyzeAll() } }
    }
    func loadTranscripts() async {
        for clip in manifest.clips {
            do {
                let value: ClipTranscript?
                if readOnly { value = (try? await store.readArtifact(project: manifest.id, relativePath: "transcripts/\(clip.id)/transcript.json")).flatMap { try? JSONCoding.decoder().decode(ClipTranscript.self, from: $0) } }
                else { value = try await store.loadTranscript(project: manifest.id, clip: clip.id) }
                if let value { rawTranscripts[clip.id] = value } }
            catch { operationError = error.localizedDescription }
            if let cached = try? await store.loadAudio(project: manifest.id, clip: clip) {
                let threshold = manifest.settings.cleanup.silenceThresholdDB ?? max(-55, min(-30, cached.analysis.noiseFloorDB + 10))
                if readOnly || abs(cached.analysis.thresholdDB - threshold) < 1e-6 { audio[clip.id] = cached }
            }
            if let transcript = rawTranscripts[clip.id], let audio = audio[clip.id] { alignments[clip.id] = try? await store.loadTiming(project: manifest.id, transcript: transcript, audio: audio) }
            if readOnly { continue }
            stages[clip.id] = await ClipPipeline().stage(clip: clip, project: manifest.id, store: store, language: ClipPipeline.language(project: manifest.settings, app: appSettings))
        }
        resolveTimings()
        await refreshKeyPresence()
        if !readOnly { await detectNow() }
        rebuild()
        if !readOnly { refineTiming(interactive: false) }
    }
    func rebuildCachedTranscript(_ clip: Clip) {
        guard !readOnly, !isClosed, paidTasks[clip.id] == nil else { return }
        paidTasks[clip.id] = Task { [weak self] in
            guard let self else { return }
            defer { paidTasks[clip.id] = nil; jobs[clip.id] = nil }
            jobs[clip.id] = .init(detail: "Rebuilding cached words")
            do {
                let value = try await ClipPipeline().assembleCached(clip: clip, project: manifest.id, store: store)
                try Task.checkCancellation()
                guard !isClosed, manifest.clips.contains(where: { $0.id == clip.id }) else { return }
                let backup = "transcripts/\(clip.id)/before-assembly-2-\(UUID().uuidString)"
                if let old = rawTranscripts[clip.id] { try await store.writeArtifact(JSONCoding.encoder().encode(old), project: manifest.id, relativePath: backup + ".transcript.json") }
                try await store.writeArtifact(JSONCoding.encoder().encode(manifest), project: manifest.id, relativePath: backup + ".project.json")
                try await store.saveTranscript(value, project: manifest.id)
                rawTranscripts[clip.id] = value; alignments[clip.id] = nil
                manifest.edit.wordTimings[clip.id] = nil; manifest.edit.layouts[clip.id] = nil; manifest.edit.wordText[clip.id] = nil; resolveTimings()
                manifest.edit.tokens[clip.id] = manifest.edit.tokens[clip.id]?.filter { if case .word = $0.key.base { return false }; return true }
                llmSummaries[clip.id] = nil; stages[clip.id] = .transcribed
                await detectNow(); undoStack.clear(); didChange(); rebuild(); await flush(); refineTiming(interactive: false)
                notice = "Rebuilt \(value.words.count) words from cached chunks; \(value.assembly?.removedWords ?? 0) audited removals. No API requests. Previous transcript and edits were backed up."
            } catch is CancellationError {} catch { operationError = error.localizedDescription }
        }
    }
    func transcribeAll() {
        guard !readOnly, !isClosed, allTranscriptionTask == nil else { return }
        allTranscriptionTask = Task { defer { allTranscriptionTask = nil }; for clip in manifest.clips where clip.audio != nil && transcripts[clip.id] == nil {
            if Task.isCancelled || isClosed { break }
            transcribe(clip); await paidTasks[clip.id]?.value
        } }
    }
    func transcribe(_ clip: Clip, force: Bool = false) {
        guard !readOnly, !isClosed, paidTasks[clip.id] == nil, !missing.contains(clip.id), !changed.contains(clip.id) else { return }
        let language = ClipPipeline.language(project: manifest.settings, app: appSettings)
        let ticket = UUID(); paidTickets[clip.id] = ticket
        paidTasks[clip.id] = Task { [weak self] in
            guard let self else { return }
            defer { self.paidTasks[clip.id] = nil; self.paidTickets[clip.id] = nil }
            do {
                guard let key = try await keys.read(.openai) else { throw GoatlingError.invalid("Add an OpenAI key in Settings, then Transcribe.") }
                if let analysisTask = analysisTasks[clip.id] { await analysisTask.value }
                jobs[clip.id] = .init(detail: "Transcribing")
                let analyzed = try await ClipPipeline().analyze(clip: clip, project: manifest.id, store: store, threshold: manifest.settings.cleanup.silenceThresholdDB)
                audio[clip.id] = analyzed
                let value = try await ClipPipeline().transcribe(clip: clip, project: manifest.id, store: store, audio: analyzed, language: language, key: key, client: WhisperClient(http: http), force: force, progress: { [weak self] fraction, detail in
                    Task { @MainActor [weak self] in self?.paidProgress(clip.id, ticket: ticket, fraction: fraction, detail: detail) }
                })
                try Task.checkCancellation()
                guard let index = manifest.clips.firstIndex(where: { $0.id == clip.id }) else { return }
                rawTranscripts[clip.id] = value; alignments[clip.id] = nil; resolveTimings(); manifest.clips[index].transcription = value.params
                if force {
                    manifest.edit.wordTimings[clip.id] = nil; manifest.edit.layouts[clip.id] = nil; manifest.edit.wordText[clip.id] = nil
                    manifest.edit.tokens[clip.id] = manifest.edit.tokens[clip.id]?.filter { if case .word = $0.key.base { return false }; return true }
                    undoStack.clear()
                }
                resolveTimings()
                stages[clip.id] = .transcribed; jobs[clip.id] = nil
                await detectNow()
                didChange(); rebuild()
                if appSettings.llmEnabledByDefault, let anthropicKey = try await keys.read(.anthropic) {
                    try await applyClaude(clip, key: anthropicKey)
                }
                refineTiming(interactive: false)
            } catch is CancellationError { jobs[clip.id] = nil }
            catch { jobs[clip.id] = .init(detail: "Transcription failed", error: error.localizedDescription); operationError = error.localizedDescription }
        }
    }
    func analyzeClaude() {
        guard !readOnly, !isClosed else { return }
        for clip in manifest.clips where transcripts[clip.id] != nil && paidTasks[clip.id] == nil {
            let ticket = UUID(); paidTickets[clip.id] = ticket
        paidTasks[clip.id] = Task { [weak self] in
                guard let self else { return }; defer { paidTasks[clip.id] = nil; paidTickets[clip.id] = nil }
                do {
                    guard let key = try await keys.read(.anthropic) else { throw GoatlingError.invalid("Add an Anthropic key in Settings.") }
                    try await applyClaude(clip, key: key)
                } catch is CancellationError { jobs[clip.id] = nil }
                catch { jobs[clip.id] = .init(detail: "Claude failed", error: error.localizedDescription); operationError = error.localizedDescription }
            }
        }
    }
    private func applyClaude(_ clip: Clip, key: String) async throws {
        guard !isClosed, let ticket = paidTickets[clip.id], let original = transcripts[clip.id] else { return }
        let textOverrides = manifest.edit.wordText[clip.id]
        var transcript = original
        for i in transcript.words.indices { transcript.words[i].text = displayText(clip: clip.id, word: i) }
        jobs[clip.id] = .init(detail: "Analyzing with Claude")
        let result = try await LLMAnalyzer(client: AnthropicClient(http: http)).analyze(transcript: transcript, runs: audio[clip.id]?.analysis.runs ?? [], edit: manifest.edit, model: appSettings.anthropicModel, key: key, project: manifest.id, store: store) { [weak self] fraction, detail in
            Task { @MainActor [weak self] in self?.paidProgress(clip.id, ticket: ticket, fraction: fraction, detail: detail) }
        }
        try Task.checkCancellation()
        guard manifest.clips.contains(where: { $0.id == clip.id }), transcripts[clip.id] == original, manifest.edit.wordText[clip.id] == textOverrides else { return }
        perform("Apply Claude suggestions") { $0.edit = result.applying(to: $0.edit, clip: clip.id) }
        let llmMarks = (manifest.edit.tokens[clip.id] ?? [:]).values.flatMap(\.marks).filter { $0.source == .llm }
        let cuts = Set(llmMarks.filter { $0.cut && $0.suppressed != true }.compactMap(\.group)).count
        let review = Set(llmMarks.filter { !$0.cut }.compactMap(\.group)).count
        llmSummaries[clip.id] = "Claude: \(cuts) cuts, \(review) for review. " + result.warnings.joined(separator: " ")
        stages[clip.id] = .llmDone; jobs[clip.id] = nil
    }
    private func paidProgress(_ clip: UUID, ticket: UUID, fraction: Double, detail: String) {
        guard !isClosed, paidTickets[clip] == ticket, Date().timeIntervalSince(lastProgress[clip] ?? .distantPast) >= 0.1 else { return }
        lastProgress[clip] = Date(); jobs[clip] = .init(fraction: fraction, detail: detail)
    }
    func cancelJob(_ id: UUID) { paidTasks[id]?.cancel(); analysisTasks[id]?.cancel() }

    func refreshMedia() {
        missing = []; changed = []
        var next = manifest
        for i in next.clips.indices {
            let result = MediaResolver().resolve(next.clips[i].media)
            next.clips[i].media = result.reference
            if result.missing { missing.insert(next.clips[i].id) }
            if result.changed { changed.insert(next.clips[i].id) }
        }
        if next != manifest { manifest = next; if !readOnly { didChange() } }
    }
    func mutate(_ body: (inout ProjectManifest) -> Void) {
        guard !readOnly else { return }
        body(&manifest); didChange(); rebuild()
    }
    private func didChange() {
        guard !readOnly else { return }
        revision += 1; saved = false
        manifest.modifiedAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            await self?.flush()
        }
    }
    func flush() async {
        guard !readOnly, !isDraggingWall else { return }
        saveTask?.cancel()
        let snapshot = manifest, version = revision
        do {
            try await store.save(snapshot)
            if revision == version { saved = true; saveError = nil }
            retryTask?.cancel(); retryTask = nil
        } catch {
            saveError = "Not saved: \(error.localizedDescription)"; saved = false
            if retryTask == nil {
                retryTask = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                    self?.retryTask = nil; await self?.flush()
                }
            }
        }
    }
    func add(_ urls: [URL]) async {
        guard !readOnly, !importing else { return }
        importing = true; defer { importing = false }
        do {
            let original = manifest
            let imported = try await ProjectImporter().add(urls, to: original, store: store)
            let additions = Array(imported.clips.dropFirst(original.clips.count))
            if additions.contains(where: { added in original.clips.contains { $0.media.fingerprint == added.media.fingerprint } }) {
                notice = "Already in project; available audio and transcript caches were reused."
            }
            perform("Add clips") { $0.clips.append(contentsOf: additions) }; await loadTranscripts(); analyzeAll()
        } catch { operationError = error.localizedDescription }
    }
    func remove(_ id: UUID) { timingTasks[id]?.cancel(); paidTasks[id]?.cancel(); analysisTasks[id]?.cancel(); analysisTasks[id] = nil; analysisTickets[id] = nil; perform("Remove clip") { $0.clips.removeAll { $0.id == id } } }
    func move(from: IndexSet, to: Int) {
        perform("Reorder clips") { p in
            let moving = from.sorted().map { p.clips[$0] }
            for index in from.sorted(by: >) { p.clips.remove(at: index) }
            let destination = to - from.filter { $0 < to }.count
            p.clips.insert(contentsOf: moving, at: destination)
        }
    }
    func rebuild() {
        guard !isClosed else { return }
        resolveTimings()
        planningTask?.cancel(); planningGeneration += 1
        let ticket = planningGeneration, project = manifest, analyzed = audio, words = transcripts, absent = missing
        planningTask = Task { [weak self] in
            let ranges = await Task.detached { CutPlanner.plan(project, audio: analyzed, transcripts: words) }.value
            guard !Task.isCancelled, let self, !self.isClosed, self.planningGeneration == ticket else { return }
            self.plannedRanges = ranges
            self.plannedMap = .init(durations: project.clips.map(\.duration), keepRanges: ranges, crossfadeDuration: project.settings.cleanup.smoothJumpCuts ? SmoothCompositionBuilder.fadeDuration(clips: project.clips) : 0)
            var playable = project
            let playableRanges = project.clips.enumerated().filter { !absent.contains($0.element.id) }.map { ranges[$0.offset] }
            playable.clips.removeAll { absent.contains($0.id) }
            self.player.rebuild(playable, ranges: playableRanges)
        }
    }
    func perform(_ label: String, reconcile: Bool = true, rebuildMedia: Bool = true, _ body: (inout ProjectManifest) -> Void) {
        guard !readOnly else { return }
        let before = snapshot
        body(&manifest)
        if rebuildMedia { resolveTimings() }
        if reconcile { manifest.edit = RetakeReconciler.project(manifest, audio: audio, transcripts: transcripts) }
        if snapshot != before { undoStack.push(before, label: label); didChange(); if rebuildMedia { rebuild() } }
    }
    func undo() { guard !readOnly else { return }; selectedSplit = nil; splitFlash = nil; if let value = undoStack.undo(current: snapshot) { manifest.clips = value.clips; manifest.edit = value.edit; didChange(); rebuild(); analyzeAll() } }
    func redo() { guard !readOnly else { return }; selectedSplit = nil; splitFlash = nil; if let value = undoStack.redo(current: snapshot) { manifest.clips = value.clips; manifest.edit = value.edit; didChange(); rebuild(); analyzeAll() } }
    func transportKey(_ key: String) {
        switch key {
        case " ": player.togglePlay()
        case "j": player.seek(player.currentTime - 5)
        case "l": player.seek(player.currentTime + 5)
        case "o": player.mode = player.mode == .cut ? .original : .cut; rebuild()
        case "up": player.jumpCut(-1)
        case "down": player.jumpCut(1)
        default: break
        }
    }
    func toggle(clip: UUID, token: TokenID) {
        perform("Toggle gap") { p in
            if token.partID != nil {
                let cut = p.edit.state(clip: clip, token: token).decision.isCut
                p.edit.tokens[clip, default: [:]][token, default: .init()].manual = cut ? .keep : .cut
            } else { p.edit.tokens[clip, default: [:]][token, default: .init()].toggle() }
        }
    }
    func setDecision(_ items: [(UUID, TokenID)], _ decision: ManualDecision) {
        perform(decision == .cut ? "Cut gaps" : "Restore gaps") { p in
            for (id, token) in items {
                var state = p.edit.tokens[id]?[token] ?? .init()
                state.manual = decision
                p.edit.tokens[id, default: [:]][token] = state
            }
        }
    }
    func restoreAll() {
        perform("Restore all cuts") { p in
            for id in p.edit.tokens.keys { for token in p.edit.tokens[id]!.keys where p.edit.tokens[id]![token]!.decision.isCut { p.edit.tokens[id]?[token]?.manual = .keep } }
            p.edit.rangeCuts = [:]
        }
    }
    func resetSuggestions() {
        perform("Reset to suggestions") { p in
            for id in p.edit.tokens.keys { for token in p.edit.tokens[id]!.keys { p.edit.tokens[id]?[token]?.manual = nil } }
        }
    }
    func seek(clip: UUID, time: Double) {
        guard let built = player.built, let index = built.clipIDs.firstIndex(of: clip) else { return }
        player.seek(built.map.outputSnapped(forSource: time, clip: index))
    }
    func analyzeAll() {
        guard !readOnly, !isClosed else { return }
        for clip in manifest.clips where clip.audio != nil && audio[clip.id] == nil && !missing.contains(clip.id) && !changed.contains(clip.id) {
            analyze(clip)
        }
    }
    func analyze(_ clip: Clip) {
        guard !readOnly, !isClosed, analysisTasks[clip.id] == nil else { return }
        jobs[clip.id] = .init(detail: "Analyzing audio")
        let projectID = manifest.id, threshold = manifest.settings.cleanup.silenceThresholdDB
        let ticket = UUID(); analysisTickets[clip.id] = ticket
        analysisTasks[clip.id] = Task { [weak self, store] in
            do {
                let result = try await ClipPipeline().analyze(clip: clip, project: projectID, store: store, threshold: threshold) { [weak self] fraction, detail in
                    Task { @MainActor [weak self] in
                        guard let self, self.analysisTickets[clip.id] == ticket, Date().timeIntervalSince(self.lastProgress[clip.id] ?? .distantPast) >= 0.1 else { return }
                        self.lastProgress[clip.id] = Date()
                        self.jobs[clip.id] = .init(fraction: fraction, detail: detail)
                    }
                }
                try Task.checkCancellation()
                guard let self, self.analysisTickets[clip.id] == ticket, self.manifest.clips.contains(where: { $0.id == clip.id }) else { return }
                self.audio[clip.id] = result
                self.resolveTimings()
                await self.detectNow()
                self.jobs[clip.id] = nil; self.stages[clip.id] = await ClipPipeline().stage(clip: clip, project: projectID, store: store, language: ClipPipeline.language(project: self.manifest.settings, app: self.appSettings)); self.rebuild(); self.refineTiming(interactive: false)
            } catch is CancellationError {
                if self?.analysisTickets[clip.id] == ticket { self?.jobs[clip.id] = nil }
            } catch {
                if self?.analysisTickets[clip.id] == ticket { self?.jobs[clip.id] = .init(detail: "Analysis failed", error: error.localizedDescription) }
            }
            if self?.analysisTickets[clip.id] == ticket { self?.analysisTasks[clip.id] = nil; self?.analysisTickets[clip.id] = nil }
        }
    }
    private func detectNow() async {
        guard !readOnly, !isClosed else { return }
        detectionGeneration += 1; let ticket = detectionGeneration
        let project = manifest, analyzed = audio, words = transcripts
        let generated = await DetectionRunner.project(project, audio: analyzed, transcripts: words)
        guard !Task.isCancelled, !isClosed, ticket == detectionGeneration, manifest.settings.cleanup == project.settings.cleanup,
              manifest.clips.map(\.id) == project.clips.map(\.id) else { return }
        perform("Refresh detector suggestions") { p in p.edit = DetectionRunner.mergeLocal(generated, into: p.edit, clips: p.clips.map(\.id)) }
    }
    func changeCleanup(_ settings: CleanupSettings) {
        guard !readOnly else { return }
        let thresholdChanged = settings.silenceThresholdDB != manifest.settings.cleanup.silenceThresholdDB
        if thresholdChanged {
            for task in analysisTasks.values { task.cancel() }; analysisTasks.removeAll(); analysisTickets.removeAll()
            for id in manifest.edit.tokens.keys {
                manifest.edit.tokens[id] = manifest.edit.tokens[id]?.filter { if case .gap = $0.key.base { return false }; return true }
                manifest.edit.gapTimings[id] = nil; manifest.edit.gapFragments[id] = nil
            }
            audio.removeAll(); alignments.removeAll(); for task in timingTasks.values { task.cancel() }; timingTasks.removeAll(); undoStack.clear()
        }
        manifest.settings.cleanup = settings
        manifest.edit = RetakeReconciler.project(manifest, audio: audio, transcripts: transcripts)
        detectionTask?.cancel()
        detectionTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            await self?.detectNow()
        }
        didChange(); rebuild(); analyzeAll()
    }
    func close() async {
        cancelWallDrag()
        for task in timingTasks.values { task.cancel() }; timingTasks.removeAll()
        isClosed = true; allTranscriptionTask?.cancel(); detectionTask?.cancel(); planningTask?.cancel()
        await exporter.cancelAndWait()
        for task in paidTasks.values { task.cancel() }; for task in paidTasks.values { await task.value }; paidTasks.removeAll()
        for task in analysisTasks.values { task.cancel() }; analysisTasks.removeAll(); analysisTickets.removeAll()
        await flush(); saveTask?.cancel(); retryTask?.cancel(); player.stop(); projectLease = nil
    }
}

extension ProjectSession {
    func applyRelink(_ candidate: RelinkCandidate) async {
        guard !readOnly, let index = manifest.clips.firstIndex(where: { $0.id == candidate.clip.id }) else { return }
        let id = candidate.clip.id
        cancelJob(id)
        if let task = paidTasks[id] { await task.value }
        if let task = analysisTasks[id] { await task.value }
        do {
            if var transcript = rawTranscripts[id] { transcript.source = candidate.clip.media; try await store.saveTranscript(transcript, project: manifest.id); rawTranscripts[id] = transcript }
            manifest.clips[index] = candidate.clip
            if !candidate.sameFingerprint {
                audio[id] = nil; alignments[id] = nil
                manifest.edit.tokens[id] = manifest.edit.tokens[id]?.filter { if case .gap = $0.key.base { return false }; return true }
                manifest.edit.gapTimings[id] = nil; manifest.edit.gapFragments[id] = nil
            }
            undoStack.clear(); refreshMedia(); didChange(); rebuild(); analyzeAll()
        } catch { operationError = error.localizedDescription }
    }
    func contextAction(_ action: String, clip id: UUID, token: TokenID) {
        selectedClip = id
        guard let transcript = transcripts[id] else { return }
        switch action {
        case "every", "never":
            guard case .word(let index) = token.base, transcript.words.indices.contains(index) else { return }
            let text = TextNormalizer.normalize(transcript.words[index].text)
            if action == "never" {
                var settings = manifest.settings.cleanup; settings.neverFillers.append(text); changeCleanup(settings)
            } else {
                let items = transcripts.flatMap { clip, transcript in transcript.words.enumerated().filter { TextNormalizer.normalize($0.element.text) == text }.map { (clip, TokenID.word($0.offset)) } }
                setDecision(items, .cut)
            }
        case "restoreRetake":
            guard case .word(let index) = token.base else { return }
            var settings = manifest.settings.cleanup; settings.cutRetakes = true
            let result = RetakeDetector.detect(words: transcript.words, runs: audio[id]?.analysis.runs ?? [], settings: settings)
            guard let group = result.groups.first(where: { $0.takes.contains { $0.contains(index) } }) else { return }
            let bases = Set(group.takes.flatMap { $0 }.map { TokenID.word($0) })
            setDecision((bases.map { (id, $0) }) + pieces(id).filter { bases.contains($0.token.base) }.map { (id, $0.token) }, .keep)
        case "take":
            guard case .word(let index) = token.base else { return }
            let result = RetakeDetector.detect(words: transcript.words, runs: audio[id]?.analysis.runs ?? [], settings: manifest.settings.cleanup)
            guard let group = result.groups.first(where: { $0.takes.contains { $0.contains(index) } }), let keep = group.takes.first(where: { $0.contains(index) }) else { return }
            perform("Keep this take instead") { p in
                for word in group.takes.flatMap({ $0 }) {
                    let tokens = Set([TokenID.word(word)] + pieces(id).filter { $0.token.base == .word(word) }.map(\.token))
                    for token in tokens { p.edit.tokens[id, default: [:]][token, default: .init()].manual = keep.contains(word) ? .keep : .cut }
                }
            }
        case "restoreCut":
            guard let clipIndex = manifest.clips.firstIndex(where: { $0.id == id }) else { return }
            let at: Double
            at = span(for: .init(id, token))?.start ?? 0
            guard keepRanges.indices.contains(clipIndex) else { return }
            let ranges = keepRanges[clipIndex]
            let start = ranges.last { $0.end <= at }?.end ?? 0
            let end = ranges.first { $0.start > at }?.start ?? manifest.clips[clipIndex].duration
            let selectedParts = pieces(id).filter { $0.token.partID != nil && $0.span.start < end && $0.span.end > start }
            perform("Restore whole cut") { p in
                for piece in selectedParts { p.edit.tokens[id, default: [:]][piece.token, default: .init()].manual = .keep }
                for (i, word) in transcript.words.enumerated() where word.start < end && word.end > start { p.edit.tokens[id, default: [:]][.word(i), default: .init()].manual = .keep }
                for (i, run) in (audio[id]?.analysis.runs ?? []).enumerated() where run.start < end && run.end > start { p.edit.tokens[id, default: [:]][.gap(i), default: .init()].manual = .keep }
            }
        default: break
        }
    }
    func dismissFlag(clip: UUID, token: TokenID) { perform("Dismiss suggestion") { $0.edit.tokens[clip, default: [:]][token, default: .init()].manual = .keep } }
}

extension ProjectSession {
    func resolveTimings(only selected: UUID? = nil) {
        var changed = false
        for clip in manifest.clips where selected == nil || clip.id == selected {
            let raw = rawTranscripts[clip.id]
            if let raw {
                let input = TimingInput(raw: raw, alignment: alignments[clip.id], audio: audio[clip.id], duration: clip.duration)
                if timingInputs[clip.id] != input {
                    baseTranscripts[clip.id] = TimingRefiner.effective(raw, alignment: input.alignment, audio: input.audio, edit: .init(), duration: clip.duration)
                    timingInputs[clip.id] = input
                }
            }
            let previous = partitionCaches[clip.id]?.generation ?? 0
            let result = partitionCaches[clip.id, default: .init()].resolve(clip: clip.id, words: baseTranscripts[clip.id]?.words ?? [], runs: audio[clip.id]?.analysis.runs ?? [], duration: clip.duration, audio: audio[clip.id], edit: manifest.edit)
            if previous != partitionCaches[clip.id]?.generation {
                changed = true
                if var value = raw { value.words = result.words; transcripts[clip.id] = value }
            }
        }
        if changed {
            let valid = selectedTokens.filter { partitionCaches[$0.clip]?.value.tokenSpans[$0.token] != nil }
            if valid != selectedTokens { selectedTokens = valid; selectionOrigin = "waveform" }
            if let selectedSplit, UserSplits.walls(clip: selectedSplit.clip, edit: manifest.edit).contains(where: { $0.id == selectedSplit.id }) == false { self.selectedSplit = nil }
            geometryRevision += 1
            if !isDraggingWall || Date().timeIntervalSince(lastScriptTimingUpdate) >= 0.2 {
                scriptTimingRevision += 1; lastScriptTimingUpdate = Date()
            }
        }
        if !isDraggingWall { refreshLaterTakes() }
    }
    private func refreshLaterTakes() {
        // This used to run the entire O(n²) detector on every mouse-move tooltip.
        for clip in manifest.clips {
            guard let t = transcripts[clip.id], laterTakeInputs[clip.id] != t else { continue }
            laterTakes = laterTakes.filter { $0.key.clip != clip.id }
            var settings = manifest.settings.cleanup; settings.cutRetakes = true
            for group in RetakeDetector.detect(words: t.words, runs: audio[clip.id]?.analysis.runs ?? [], settings: settings).groups {
                guard let last = group.takes.last?.first else { continue }
                for i in group.takes.dropLast().flatMap({ $0 }) { laterTakes[.init(clip.id, .word(i))] = t.words[last].start }
            }
            laterTakeInputs[clip.id] = t
        }
    }
    func displayText(clip: UUID, word: Int) -> String {
        let original = rawTranscripts[clip]?.words
        guard let original, original.indices.contains(word) else { return "" }
        return manifest.edit.text(clip: clip, word: word, original: original[word].text)
    }
    func editWordText(_ ref: TokenReference, text: String) {
        guard case .word(let i) = ref.token.base, rawTranscripts[ref.clip]?.words.indices.contains(i) == true else { return }
        perform("Edit word", reconcile: false, rebuildMedia: false) { $0.edit.setText(text, clip: ref.clip, word: i) }
    }
    func refreshKeyPresence() async { hasOpenAIKey = await keys.isSet(.openai); hasAnthropicKey = await keys.isSet(.anthropic) }
    func refineTiming(install: Bool = false, interactive: Bool = true) {
        guard !readOnly else { return }
        for clip in manifest.clips where timingTasks[clip.id] == nil && !missing.contains(clip.id) && !changed.contains(clip.id) {
            guard let raw = rawTranscripts[clip.id], let analyzed = audio[clip.id] else { continue }
            timingTasks[clip.id] = Task { [weak self] in
                guard let self else { return }; defer { timingTasks[clip.id] = nil }
                do {
                    timingStatus = "Refining word timing on this Mac…"
                    let value = try await SpeechTimingService().refine(clip: clip, transcript: raw, audio: analyzed, project: manifest.id, store: store, allowInstall: install, requestAuthorization: interactive, progress: { [weak self] _, text in Task { @MainActor [weak self] in self?.timingStatus = text } })
                    try Task.checkCancellation(); guard !isClosed, manifest.clips.contains(where: { $0.id == clip.id }), rawTranscripts[clip.id] == raw, audio[clip.id] == analyzed else { return }
                    alignments[clip.id] = value; resolveTimings(); rebuild()
                    timingStatus = value.notice ?? "On-device timing: \(value.quality.alignedWords)/\(value.quality.wordCount) aligned; \(value.quality.movedOver100MS) words moved over 100 ms."
                    // Deliberately do not rerun paid analysis or change any token decision.
                } catch is CancellationError { timingStatus = "Timing refinement cancelled" }
                catch { timingStatus = error.localizedDescription }
            }
        }
    }
    var selectionSpan: TimeSpan? {
        var start = Double.infinity, end = -Double.infinity, offset = 0.0
        for clip in manifest.clips {
            for ref in selectedTokens where ref.clip == clip.id {
                if let span = span(for: ref) { start = min(start, offset + span.start); end = max(end, offset + span.end) }
            }
            offset += clip.duration
        }
        if let selectedRange { start = min(start, selectedRange.start); end = max(end, selectedRange.end) }
        return start.isFinite && end > start ? .init(start, end) : nil
    }
    func span(for ref: TokenReference) -> TimeSpan? {
        partitionCaches[ref.clip]?.value.tokenSpans[ref.token]
    }
    func runs(_ clip: UUID) -> [SilentRun] { Partition.effectiveRuns(audio[clip]?.analysis.runs ?? [], clip: clip, edit: manifest.edit) }
    func partitionGeneration(_ clip: UUID) -> Int { partitionCaches[clip]?.generation ?? 0 }
    func pieces(_ clip: UUID) -> [AudioPiece] { partitionCaches[clip]?.value.pieces ?? [] }
    func piece(clip: UUID, at time: Double) -> AudioPiece? { partitionCaches[clip]?.value.piece(at: time) }
    func select(_ refs: Set<TokenReference>, origin: String, anchor: CGPoint = .zero) {
        selectedSplit = nil
        var expanded = refs
        for id in Set(refs.map(\.clip)) {
            let spans = refs.filter { $0.clip == id }.compactMap { ref -> TimeSpan? in if case .word = ref.token.base { return span(for: ref) }; return nil }
            guard let a = spans.map(\.start).min(), let b = spans.map(\.end).max() else { continue }
            for piece in pieces(id) where piece.span.start >= a - 1e-6 && piece.span.end <= b + 1e-6 { expanded.insert(.init(id, piece.token)) }
        }
        selectedRange = nil
        if selectedTokens != expanded { selectedTokens = expanded; selectionOrigin = origin }
        selectionAnchor = anchor
    }
    func selectTimeRange(_ range: TimeSpan) {
        var refs: Set<TokenReference> = [], offset = 0.0
        for clip in manifest.clips {
            let local = TimeSpan(range.start - offset, range.end - offset)
            refs.formUnion(pieces(clip.id).filter { $0.span.start < local.end && $0.span.end > local.start }.map { TokenReference(clip.id, $0.token) })
            offset += clip.duration
        }
        select(refs, origin: "waveform")
        selectedRange = range.duration > 0 ? range : nil
    }
    /// Selects a hand-cut range (clip-local) so it can be restored.
    func selectRangeCut(clip: UUID, _ cut: TimeSpan) {
        var offset = 0.0
        for c in manifest.clips { if c.id == clip { break }; offset += c.duration }
        selectTimeRange(.init(offset + cut.start, offset + cut.end))
    }
    /// The selected range split per clip, clip-local.
    private func rangePieces(_ range: TimeSpan) -> [(UUID, TimeSpan)] {
        var result: [(UUID, TimeSpan)] = [], offset = 0.0
        for clip in manifest.clips {
            let a = max(range.start - offset, 0), b = min(range.end - offset, clip.duration)
            if b > a { result.append((clip.id, .init(a, b))) }
            offset += clip.duration
        }
        return result
    }
    var selectionCanCut: Bool {
        selectedTokens.contains(where: { manifest.edit.state(clip: $0.clip, token: $0.token).decision.isCut != true })
    }
    var selectionCanRestore: Bool {
        if selectedTokens.contains(where: { manifest.edit.state(clip: $0.clip, token: $0.token).decision.isCut == true }) { return true }
        guard let selectedRange else { return false }
        return rangePieces(selectedRange).contains { id, piece in (manifest.edit.rangeCuts[id] ?? []).contains { $0.start < piece.end && $0.end > piece.start } }
    }
    func decideSelection(_ decision: ManualDecision) {
        let items = selectedTokens.map { ($0.clip, $0.token) }
        guard let range = selectedRange ?? (decision == .keep ? selectionSpan : nil) else { setDecision(items, decision); return }
        let pieces = rangePieces(range)
        perform(decision == .cut ? "Cut range" : "Restore range") { p in
            for (id, token) in items {
                var state = p.edit.tokens[id]?[token] ?? .init()
                state.manual = decision
                p.edit.tokens[id, default: [:]][token] = state
            }
            if decision == .keep {
                for (id, piece) in pieces {
                    guard let existing = p.edit.rangeCuts[id] else { continue }
                    let left = RangeCuts.subtract([piece], from: existing, minimum: 0.06)
                    p.edit.rangeCuts[id] = left.isEmpty ? nil : left
                }
            }
        }
    }
    func playSelection() { if let range = selectionSpan { player.playSelection(manifest, joined: range, ranges: keepRanges) } }
    func zoomToSelection() {
        guard let range = selectionSpan else { return }
        let span = max(0.6, range.duration * 1.4)
        waveformZoom = min(1000, max(1, manifest.clips.reduce(0) { $0 + $1.duration } / span))
        waveformStart = max(0, range.start - (span - range.duration) / 2)
    }
    var playheadSource: (clip: UUID, time: Double)? {
        guard let joined = playheadJoined else { return nil }
        var offset = 0.0
        for clip in manifest.clips {
            if joined < offset + clip.duration { return (clip.id, joined - offset) }
            offset += clip.duration
        }
        return nil
    }
    func canSplitWordAtPlayhead(_ ref: TokenReference) -> Bool {
        guard case .word = ref.token.base, let source = playheadSource, source.clip == ref.clip,
              let piece = piece(clip: source.clip, at: source.time), piece.token.base == ref.token.base else { return false }
        return UserSplits.canInsert(at: source.time, pieces: [piece])
    }
    func splitAtPlayhead() {
        guard let source = playheadSource else { reportSplit("Move the playhead inside a piece first.", refused: true); return }
        insertSplit(clip: source.clip, at: source.time)
    }
    func insertSplit(clip: UUID, at time: Double) {
        guard !readOnly else { reportSplit("This project is read-only.", refused: true); return }
        let pieces = pieces(clip)
        guard UserSplits.canInsert(at: time, pieces: pieces) else {
            reportSplit("Cannot split here: each side needs at least 20 ms.", refused: true); return
        }
        var id: Int?
        perform("Split piece") { p in id = UserSplits.insert(at: time, clip: clip, pieces: pieces, edit: &p.edit) }
        if let id {
            let selection = SplitSelection(clip: clip, id: id)
            selectedTokens = []; selectedRange = nil; selectionOrigin = "waveform"; selectedSplit = selection; splitFlash = selection
            reportSplit("Split inserted · drag the wall, or right-click to remove.")
        }
    }
    func removeSelectedSplit() {
        guard let selectedSplit else { return }
        let pieces = pieces(selectedSplit.clip)
        perform("Remove split") { p in UserSplits.remove(id: selectedSplit.id, clip: selectedSplit.clip, pieces: pieces, edit: &p.edit) }
        self.selectedSplit = nil; splitFlash = nil; selectedTokens = []; selectedRange = nil
        reportSplit("Split removed · merged piece uses the left part’s decision.")
    }
    private func reportSplit(_ message: String, refused: Bool = false) {
        splitNotice = message; splitNoticeGeneration += 1
        let generation = splitNoticeGeneration
        if refused { NSSound.beep() }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, generation == self.splitNoticeGeneration else { return }
            self.splitNotice = nil; self.splitFlash = nil
        }
    }
    /// Members of a partition wall: pieces whose start (leading) or end (trailing) is at `time`.
    /// Holes are implicit and follow; words and pauses move.
    func wall(clip: UUID, near time: Double) -> [(TokenID, Bool)] {
        pieces(clip).compactMap { piece -> (TokenID, Bool)? in
            if case .hole = piece.token { return nil }
            if abs(piece.span.start - time) < Partition.minimumHole { return (piece.token, true) }
            if abs(piece.span.end - time) < Partition.minimumHole { return (piece.token, false) }
            return nil
        }
    }
    func moveWall(clip: UUID, members: [WallEdge], from: Double, to value: Double, finished: Bool) {
        guard !readOnly, !members.isEmpty, let c = manifest.clips.first(where: { $0.id == clip }), value.isFinite else { return }
        if wallBase == nil {
            wallBase = (snapshot, pieces(clip)); isDraggingWall = true; saveTask?.cancel()
            planningTask?.cancel(); planningGeneration += 1; player.suspendRebuild()
        }
        guard let base = wallBase else { return }
        let began = EditorMetrics.begin()
        defer { EditorMetrics.end("wall.drag", began) }
        let edit = PartitionWalls.move(clip: clip, pieces: base.pieces, members: members, from: from, to: value, duration: c.duration, edit: base.snapshot.edit)
        manifest.edit.wordTimings = edit.wordTimings; manifest.edit.gapTimings = edit.gapTimings; manifest.edit.gapFragments = edit.gapFragments
        manifest.edit.splits = edit.splits; manifest.edit.splitIDs = edit.splitIDs
        resolveTimings(only: clip)
        if finished {
            isDraggingWall = false; scriptTimingRevision += 1
            if base.snapshot != snapshot { undoStack.push(base.snapshot, label: "Move boundary"); didChange() }
            else if !saved { didChange() }
            rebuild(); wallBase = nil
        }
    }
    func cancelWallDrag() {
        guard let base = wallBase else { return }
        manifest.edit = base.snapshot.edit; wallBase = nil; isDraggingWall = false
        resolveTimings(); scriptTimingRevision += 1; rebuild(); if !saved { didChange() }
    }
    func trim(_ ref: TokenReference, leading: Bool, to time: Double, finished: Bool) {
        guard !readOnly, case .word(let i) = ref.token.base, let clip = manifest.clips.first(where: { $0.id == ref.clip }), let transcript = transcripts[ref.clip] else { return }
        if trimBefore == nil { trimBefore = snapshot; trimWords = transcript.words }
        manifest.edit.wordTimings[ref.clip] = ManualTiming.trim(words: trimWords, overrides: trimBefore?.edit.wordTimings[ref.clip] ?? [:], word: i, leading: leading, to: time, duration: clip.duration)
        isDraggingWall = !finished; resolveTimings(only: ref.clip)
        if finished, let before = trimBefore { if before != snapshot { undoStack.push(before, label: "Trim word timing"); didChange(); rebuild() }; trimBefore = nil; trimWords = [] }
    }
    func restoreSelectedRetakes() {
        var selected: Set<TokenReference> = []
        var settings = manifest.settings.cleanup; settings.cutRetakes = true
        for clip in Set(selectedTokens.map(\.clip)) {
            guard let transcript = transcripts[clip] else { continue }
            let groups = RetakeDetector.detect(words: transcript.words, runs: audio[clip]?.analysis.runs ?? [], settings: settings).groups
            for group in groups where group.takes.contains(where: { take in take.contains { word in selectedTokens.contains { $0.clip == clip && $0.token.base == .word(word) } } }) {
                let bases = Set(group.takes.flatMap { $0 }.map { TokenID.word($0) })
                selected.formUnion(bases.map { TokenReference(clip, $0) })
                selected.formUnion(pieces(clip).filter { bases.contains($0.token.base) }.map { TokenReference(clip, $0.token) })
            }
        }
        setDecision(selected.map { ($0.clip, $0.token) }, .keep)
    }
    func resetTiming() {
        perform("Reset timing") { p in for ref in selectedTokens {
            switch ref.token.base { case .word(let i): p.edit.wordTimings[ref.clip]?[i] = nil; case .gap(let i): p.edit.gapTimings[ref.clip]?[i] = nil; p.edit.gapFragments[ref.clip]?[i] = nil; case .hole, .part: break }
        } }
    }
    func editLayout(clip: UUID, word: Int, offset: Int, whitespace: String) {
        guard ScriptLayout.allows(whitespace) else { return }
        perform("Format script", reconcile: false, rebuildMedia: false) { p in try? p.edit.layouts[clip, default: .init()].set(whitespace, word: word, offset: offset) }
    }
    func resetLayout() { perform("Reset script layout", reconcile: false, rebuildMedia: false) { $0.edit.layouts = [:] } }
    func laterTake(for ref: TokenReference) -> Double? { laterTakes[.init(ref.clip, ref.token.base)] }
}
