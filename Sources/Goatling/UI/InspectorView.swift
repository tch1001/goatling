import SwiftUI
import GoatlingCore

struct CutReviewItem: Identifiable {
    let id: String
    let clip: UUID
    let source: CutSource
    var tokens: [TokenID]
    var text: String
    var start: Double
    var end: Double
    var cut: Bool
}
extension ProjectSession {
    var reviewItems: [CutReviewItem] {
        var rows: [CutReviewItem] = []
        for clip in manifest.clips {
            var items: [(TokenID, TokenState, String, Double, Double)] = []
            let splitPieces = pieces(clip.id).filter { $0.token.partID != nil }
            let splitBases = Set(splitPieces.map { $0.token.base })
            for (token, state) in manifest.edit.tokens[clip.id] ?? [:] where state.decision.isCut || (state.manual == nil && state.marks.contains { !$0.cut && $0.suppressed != true }) {
                guard token.partID == nil, !splitBases.contains(token) else { continue }
                switch token {
                case .word(let i): if let t = transcripts[clip.id], t.words.indices.contains(i) { let w = t.words[i]; items.append((token, state, w.text, w.start, w.end)) }
                case .gap(let i): if let a = audio[clip.id], a.analysis.runs.indices.contains(i) { let r = a.analysis.runs[i]; items.append((token, state, String(format: "Pause · %.1f s", r.duration), r.start, r.end)) }
                case .part: break
                case .hole: if let s = span(for: .init(clip.id, token)) { items.append((token, state, String(format: "Untranscribed · %.1f s", s.duration), s.start, s.end)) }
                }
            }
            var ordinal: [TokenID: Int] = [:]
            for piece in splitPieces {
                ordinal[piece.token.base, default: 0] += 1
                let state = manifest.edit.state(clip: clip.id, token: piece.token)
                guard state.decision.isCut || (state.manual == nil && state.marks.contains { !$0.cut && $0.suppressed != true }) else { continue }
                let name: String
                switch piece.token.base {
                case .word(let i): name = displayText(clip: clip.id, word: i)
                case .gap: name = "Pause"
                case .hole: name = "Untranscribed"
                case .part: name = "Piece"
                }
                items.append((piece.token, state, "\(name) (part \(ordinal[piece.token.base] ?? 1))", piece.span.start, piece.span.end))
            }
            for (token, state, text, start, end) in items.sorted(by: { $0.3 < $1.3 }) {
                let source = state.decision.source ?? .manual, cut = state.decision.isCut
                if case .word = token, let previous = rows.last, previous.clip == clip.id && previous.source == source && previous.cut == cut && start - previous.end < 0.5 && previous.tokens.last.map({ if case .word = $0 { return true }; return false }) == true {
                    rows[rows.count - 1].tokens.append(token); rows[rows.count - 1].text += " " + text; rows[rows.count - 1].end = end
                } else { rows.append(.init(id: "\(clip.id)-\(token.string)", clip: clip.id, source: source, tokens: [token], text: text, start: start, end: end, cut: cut)) }
            }
        }
        return rows
    }
}
struct InspectorView: View {
    @Bindable var session: ProjectSession
    @Bindable var model: AppModel
    @State private var otherExpanded = true
    @State private var aiExpanded = false
    @State private var moreExpanded = false
    @State private var confirmRestore = false
    @State private var pendingThreshold = false
    @State private var thresholdValue = -45.0
    private var rows: [CutReviewItem] { session.reviewItems }
    private var activeCount: Int { rows.filter(\.cut).count }
    var body: some View {
        VStack(spacing: 0) {
            HStack { Text("Editing rules").font(.headline); Spacer(); Text("\(activeCount) active").font(.caption).foregroundStyle(.secondary) }.padding(18)
            ScrollView {
                VStack(alignment: .leading, spacing: 21) {
                    autoCuts
                }.padding(18)
            }
        }.onChange(of: model.settings.anthropicModel) { _, _ in Task { await model.saveSettings() } }
        .confirmationDialog("Restore all cuts?", isPresented: $confirmRestore) {
            Button("Restore all") { session.restoreAll() }
        } message: { Text("All current cuts will be kept. You can undo this change.") }
        .confirmationDialog("Replace gap decisions?", isPresented: $pendingThreshold) {
            Button("Recompute silent runs") { var s = session.manifest.settings.cleanup; s.silenceThresholdDB = thresholdValue == 1 ? nil : min(-10, max(-100, thresholdValue)); session.changeCleanup(s) }
        } message: { Text("Changing the energy threshold clears gap decisions and undo history. Other controls preserve manual choices.") }
    }
    @ViewBuilder private var autoCuts: some View {
        VStack(alignment: .leading, spacing: 9) {
            row("Retakes", icon: "arrow.triangle.2.circlepath", color: Color(nsColor: Studio.retake), source: .retake, binding: setting(\.cutRetakes), help: "Keeps the final complete take. Conflicting AI cuts become review flags.")
            Text("Keep the complete take").font(.caption2).foregroundStyle(.secondary).padding(.horizontal, 9).padding(.vertical, 5).background(Studio.inset, in: Capsule()).padding(.leading, 31)
        }
        Divider().opacity(0.4)
        DisclosureGroup("Other cuts", isExpanded: $otherExpanded) {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 7) {
                    row("Filler words", icon: "text.quote", color: Color(nsColor: Studio.filler), source: .filler, binding: setting(\.cutFillers), help: "Cuts isolated filler words; meaningful uses stay for review.")
                    Text("\(count(.filler)) of \(rows.filter { $0.source == .filler }.count) removed").font(.caption2).foregroundStyle(.secondary).padding(.leading, 31)
                }
                VStack(alignment: .leading, spacing: 8) {
                    row("Pauses", icon: "pause.fill", color: Color(nsColor: Studio.pause), source: .silence, binding: setting(\.cutSilences), help: "Shortens energy-detected pauses to the target duration. Manual choices win.")
                    HStack(spacing: 4) {
                        Text("Longer than").foregroundStyle(.secondary)
                        durationMenu(setting(\.minSilence), choices: [0.15,0.2,0.25,0.3,0.5,0.7,1,1.5,2], minimum: 0.15)
                        Text("to").foregroundStyle(.secondary)
                        durationMenu(Binding(get: { session.manifest.settings.cleanup.pauseTarget ?? (session.manifest.settings.cleanup.padAfterSpeech + session.manifest.settings.cleanup.padBeforeSpeech) }, set: { var s = session.manifest.settings.cleanup; s.pauseTarget = $0; session.changeCleanup(s) }), choices: [0,0.05,0.1,0.15,0.25,0.3,0.5,1], minimum: 0)
                    }.font(.system(size: 10))
                }
                DisclosureGroup(isExpanded: $aiExpanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Model", selection: $model.settings.anthropicModel) { Text("Haiku 5.5").tag("claude-haiku-5-5"); Text("Sonnet 5.5").tag("claude-sonnet-5-5"); Text("Opus 5.5").tag("claude-opus-5-5") }.labelsHidden()
                        TextField("Model ID", text: $model.settings.anthropicModel).textFieldStyle(.roundedBorder)
                        if !session.hasAnthropicKey { SettingsLink { Text("Add Anthropic key in Settings") } }
                        Button("Analyze with Claude", systemImage: "sparkles") { session.analyzeClaude() }.disabled(session.transcripts.values.allSatisfy { $0.words.isEmpty })
                        ForEach(session.manifest.clips) { clip in
                            if let job = session.jobs[clip.id] { Text(job.detail).font(.caption); if job.error == nil { ProgressView(value: job.fraction) } }
                            if let summary = session.llmSummaries[clip.id] { Text(summary).font(.caption).foregroundStyle(.secondary) }
                        }
                        Text("Automatic suggestions preserve a complete retake.").font(.caption2).foregroundStyle(.secondary)
                    }.padding(.top, 10)
                } label: { row("Claude pass", icon: "sparkles", color: Studio.accent, source: .llm, binding: setting(\.cutAI), help: "Runs Claude to find fillers, false starts and retakes. Review uncertain suggestions.") }
            }.padding(.top, 16)
        }.font(.system(size: 12, weight: .medium))
        Divider().opacity(0.4)
        Toggle(isOn: setting(\.smoothJumpCuts)) { Label("Smooth jump cuts", systemImage: "waveform.path") }.toggleStyle(.switch).controlSize(.mini).font(.system(size: 12)).help("Three-frame video dissolve and audio crossfade, in preview and export. Slightly shortens the timeline.")
        Button("Restore all", systemImage: "arrow.counterclockwise") { confirmRestore = true }.buttonStyle(.plain).font(.system(size: 12)).disabled(activeCount == 0 || session.readOnly)
        Divider().opacity(0.4)
        DisclosureGroup("More", isExpanded: $moreExpanded) { more.padding(.top, 12) }.font(.system(size: 12))
        Text("Saved \(Studio.clock(session.cleanedMap.joinedDuration - session.cleanedMap.outputDuration))").font(.caption).foregroundStyle(.secondary)
    }
    private func row(_ title: String, icon: String, color: Color, source: CutSource, binding: Binding<Bool>, help: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(color).frame(width: 24, height: 25).background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
            Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            Image(systemName: "info.circle").font(.system(size: 9)).foregroundStyle(.tertiary).help(help)
            Spacer(minLength: 0)
            Text("\(count(source))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Toggle(title, isOn: binding).labelsHidden().toggleStyle(.switch).controlSize(.mini).disabled(session.readOnly)
        }
    }
    private func count(_ source: CutSource) -> Int { rows.filter { $0.source == source && $0.cut }.count }
    /// Type any value (applied on Return / leaving the field) or pick a preset.
    private func durationMenu(_ value: Binding<Double>, choices: [Double], minimum: Double) -> some View {
        HStack(spacing: 1) {
            TextField("", value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = max(minimum, min(30, $0)) }), format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.plain).multilineTextAlignment(.trailing).frame(width: 34).monospacedDigit()
            Text("s").foregroundStyle(.secondary)
            Menu { ForEach(choices, id: \.self) { seconds in Button(String(format: "%g s", seconds)) { value.wrappedValue = seconds } } } label: { Image(systemName: "chevron.down").font(.system(size: 8)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.padding(.horizontal, 5).padding(.vertical, 3).background(Studio.inset, in: RoundedRectangle(cornerRadius: 5))
    }
    @ViewBuilder private var more: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Preview", selection: Binding(get: { session.player.mode }, set: { session.player.mode = $0; session.rebuild() })) { ForEach(PlaybackMode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            Picker("Language", selection: Binding(get: { languageName }, set: { value in session.mutate { $0.settings.language = value == "global" ? .useGlobal : value == "auto" ? .auto : .code(value) } })) { Text("Global").tag("global"); Text("English").tag("en"); Text("French").tag("fr"); Text("Spanish").tag("es"); Text("Auto").tag("auto") }
            Picker("Canvas", selection: Binding(get: { canvasName }, set: { name in session.mutate { $0.settings.canvas = name == "portrait" ? .fixed(width: 1080, height: 1920) : name == "1080" ? .fixed(width: 1920, height: 1080) : name == "4k" ? .fixed(width: 3840, height: 2160) : .matchFirstClip } })) { Text("Original").tag("first"); Text("1920 × 1080").tag("1080"); Text("1080 × 1920").tag("portrait"); Text("3840 × 2160").tag("4k") }
            Text("Speech padding: after \(session.manifest.settings.cleanup.padAfterSpeech, specifier: "%.2f")s / before \(session.manifest.settings.cleanup.padBeforeSpeech, specifier: "%.2f")s").font(.caption)
            Slider(value: setting(\.padAfterSpeech), in: 0...0.5, step: 0.01); Slider(value: setting(\.padBeforeSpeech), in: 0...0.5, step: 0.01)
            Text(session.manifest.settings.cleanup.silenceThresholdDB.map { "Silence threshold: \(Int($0)) dBFS" } ?? "Silence threshold: Auto").font(.caption)
            HStack { TextField("dBFS", value: $thresholdValue, format: .number).frame(width: 55); Button("Apply…") { pendingThreshold = true } }
            Button("Automatic threshold…") { thresholdValue = 1; pendingThreshold = true }
            TextField("Always fillers", text: listSetting(\.alwaysFillers)); TextField("Contextual fillers", text: listSetting(\.contextualFillers)); TextField("Never fillers", text: listSetting(\.neverFillers))
            Text("Retake similarity \(session.manifest.settings.cleanup.retakeSimilarity, specifier: "%.2f")").font(.caption); Slider(value: setting(\.retakeSimilarity), in: 0.6...1, step: 0.01)
            Picker("Export", selection: Binding(get: { session.manifest.settings.export.preset }, set: { value in session.mutate { $0.settings.export.preset = value } })) { ForEach(Preset.availableInUI, id: \.self) { Text($0.title).tag($0) } }
            if let clip = session.manifest.clips.first(where: { $0.id == session.selectedClip }) {
                Text(clip.displayName).font(.headline)
                Text(clip.media.path).font(.caption2).textSelection(.enabled)
                Text("\(clip.media.fingerprint.fileSize) bytes · \(clip.video?.codec ?? "?") · \(clip.video?.nominalFPS ?? 0, specifier: "%.2f") fps").font(.caption2)
                if let params = session.transcripts[clip.id]?.params { Text("\(params.model) · sent \(params.language ?? "Auto") · detected \(params.detectedLanguage ?? "unknown")").font(.caption2) }
                Button("Locate…") { model.locate(clip) }
                Button("Transcribe / Continue") { session.transcribe(clip) }.disabled(clip.audio == nil)
            }
            Button("Reset to suggestions") { session.resetSuggestions() }
            SettingsLink { Text("App settings…") }
        }.textFieldStyle(.roundedBorder).disabled(session.readOnly)
    }
    private var languageName: String { switch session.manifest.settings.language { case .useGlobal: "global"; case .auto: "auto"; case .code(let code): code } }
    private var canvasName: String { switch session.manifest.settings.canvas { case .matchFirstClip: "first"; case .fixed(let w, let h): w == 3840 ? "4k" : h == 1920 ? "portrait" : "1080" } }
    private func listSetting(_ key: WritableKeyPath<CleanupSettings, [String]>) -> Binding<String> { Binding(get: { session.manifest.settings.cleanup[keyPath: key].joined(separator: ", ") }, set: { var s = session.manifest.settings.cleanup; s[keyPath: key] = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }; session.changeCleanup(s) }) }
    private func setting<T>(_ key: WritableKeyPath<CleanupSettings, T>) -> Binding<T> { Binding(get: { session.manifest.settings.cleanup[keyPath: key] }, set: { var s = session.manifest.settings.cleanup; s[keyPath: key] = $0; session.changeCleanup(s) }) }
}
