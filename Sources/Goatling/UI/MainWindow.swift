import SwiftUI
import UniformTypeIdentifiers
import GoatlingCore

struct MainWindow: View {
    @Bindable var model: AppModel
    @State private var laterTake: (TokenReference, Double)?
    @State private var deleting: UUID?
    @State private var retranscribe: Clip?
    @State private var rebuilding: Clip?
    @State private var renaming = false
    @State private var projectName = ""
    @State private var rulesVisible = false
    @State private var waveformHeight = 210.0
    @State private var resizeStart: Double?
    @State private var timelineVisible = false
    @State private var expanded = false
    @State private var showCuts = true
    @State private var showPauses = true
    @State private var showHoles = true
    @State private var fontSize = 17.0
    @State private var showingShortcuts = false
    @State private var search = ""
    var body: some View {
        VStack(spacing: 10) {
            if let session = model.session {
                notices(session)
                GeometryReader { geometry in
                    HStack(spacing: 12) {
                        videoPanel(session).frame(width: expanded ? geometry.size.width : geometry.size.width * 0.39)
                        if !expanded { transcriptPanel(session).frame(maxWidth: .infinity) }
                    }
                }
                waveformPanel(session)
                transport(session)
                if timelineVisible { clipDrawer(session).frame(height: 132) }
            } else {
                ContentUnavailableView { Label("Your editing room", systemImage: "film.stack") } description: {
                    Text("Create a project and add videos. Your edits save automatically.")
                } actions: { Button("New project") { Task { await model.newProject() } }.buttonStyle(.borderedProminent) }
            }
        }
        .padding(14).background(Studio.background).tint(Studio.accent)
        .toolbar {
            ToolbarItem(placement: .navigation) { projectMenu }
            ToolbarItemGroup(placement: .primaryAction) {
                if let session = model.session {
                    Text(session.saved ? "Saved" : "Saving…").font(.caption).foregroundStyle(.secondary)
                    Button("Rules", systemImage: "slider.horizontal.3") { rulesVisible.toggle() }
                        .popover(isPresented: $rulesVisible) { InspectorView(session: session, model: model).frame(width: 350, height: 650).tint(Studio.accent) }
                    Button("Export", systemImage: "square.and.arrow.up") { model.exportVideo() }
                        .disabled(session.exportBlockReason != nil).help(session.exportBlockReason ?? "Export cleaned video (⌘E)")
                }
            }
        }
        .sheet(isPresented: $model.showExport) { if let session = model.session { ExportSheet(session: session, controller: session.exporter) } }
        .alert("Goatling", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("OK") { model.error = nil } } message: { Text(model.error ?? "") }
        .alert("Rename project", isPresented: $renaming) {
            TextField("Project name", text: $projectName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { model.session?.mutate { $0.name = projectName.trimmingCharacters(in: .whitespacesAndNewlines) } }
        }
        .confirmationDialog("Move this project to the Trash?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Move to Trash", role: .destructive) { if let id = deleting { Task { await model.delete(id) } }; deleting = nil }
        }
        .confirmationDialog("Replace transcript and word decisions?", isPresented: Binding(get: { retranscribe != nil }, set: { if !$0 { retranscribe = nil } })) {
            Button("Re-transcribe") { if let clip = retranscribe { model.session?.transcribe(clip, force: true) }; retranscribe = nil }
        } message: { Text("Matching raw chunks are reused. Word decisions and undo history are cleared because word indices may change.") }
        .dropDestination(for: URL.self) { urls, _ in Task { if model.session == nil { await model.newProject() }; await model.session?.add(urls) }; return true }
        .confirmationDialog("Rebuild cached transcript?", isPresented: Binding(get: { rebuilding != nil }, set: { if !$0 { rebuilding = nil } })) {
            Button("Rebuild without API requests") { if let clip = rebuilding { model.session?.rebuildCachedTranscript(clip) }; rebuilding = nil }
        } message: { Text("Restores words lost by the earlier assembler using existing raw chunks. Backs up the old transcript and edits, clears this clip’s word decisions and undo history, and reruns local detection. AI suggestions must be reapplied explicitly. No key or network is needed.") }
        .frame(minWidth: 1080, minHeight: 760)
        .navigationTitle("Goatling")
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await model.session?.refreshKeyPresence() } }
    }
    private var projectMenu: some View {
        Menu {
            Button("New project", systemImage: "plus") { Task { await model.newProject() } }
            Section("Open recent") { ForEach(model.projects) { project in Button(project.name) { Task { await model.open(project.id) } } } }
            if let session = model.session {
                Divider()
                Button("Rename…") { projectName = session.manifest.name; renaming = true }
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.paths.project(session.manifest.id)]) }
                Button("Delete to Trash…", role: .destructive) { deleting = session.manifest.id }
            }
        } label: { Label(model.session?.manifest.name ?? "Projects", systemImage: "film.stack") }
    }
    @ViewBuilder private func notices(_ session: ProjectSession) -> some View {
        if let text = session.saveError ?? session.operationError ?? session.player.error ?? session.notice {
            HStack { Text(text).font(.caption); Spacer(); if session.saveError != nil { Button("Retry save") { Task { await model.flush() } } }; SettingsLink { Text("Settings") }; Button("Dismiss") { session.operationError = nil; session.notice = nil } }
                .padding(9).background(Color(nsColor: Studio.filler).opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
        }
    }
    private func transcriptPanel(_ session: ProjectSession) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Script").font(.headline)
                Button { session.undo() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(!session.undoStack.canUndo).help("Undo (⌘Z)")
                Button { session.redo() } label: { Image(systemName: "arrow.uturn.forward") }.disabled(!session.undoStack.canRedo)
                HStack(spacing: 6) { Image(systemName: "magnifyingglass").foregroundStyle(.secondary); TextField("Find words", text: $search).textFieldStyle(.plain) }.padding(7).background(Studio.inset, in: RoundedRectangle(cornerRadius: 4))
                Button { session.followScript = true; session.scriptRevealToken += 1 } label: { Image(systemName: "scope").foregroundStyle(session.followScript ? Studio.accent : .secondary).padding(4).background(session.followScript ? Studio.accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 4)) }
                    .accessibilityLabel(session.followScript ? "Following script playhead" : "Resume script follow")
                    .help(session.followScript ? "Following the playhead. Scroll to stop." : "Jump to the playhead and follow it")
                Toggle("Hide cut", isOn: Binding(get: { !showCuts }, set: { showCuts = !$0 })).toggleStyle(.checkbox).fixedSize()
                Toggle(isOn: Binding(get: { session.editingLayout }, set: { session.editingLayout = $0 })) { Label("Edit layout", systemImage: "text.cursor") }
                    .toggleStyle(.button).fixedSize().disabled(session.readOnly)
                    .help("Type spaces and line breaks to format the script. Off: Space plays/pauses. Esc to finish.")
                Button { showingShortcuts.toggle() } label: { Image(systemName: "questionmark.circle") }
                    .help("Editor shortcuts")
                    .popover(isPresented: $showingShortcuts) {
                        VStack(alignment: .leading, spacing: 9) {
                            Text("Editor shortcuts").font(.headline)
                            Text("Space  Play / pause\nB  Split at playhead\nOption-click  Split at pointer\nRight-click wall  Remove split\nX or Delete  Cut selection\nShift-K  Restore selection\nReturn / double-click  Edit one word\n⌘Z / ⇧⌘Z  Undo / redo\nEdit layout: Space / Return  Add whitespace\nEscape  Finish layout / cancel word edit\nWheel / pinch  Zoom at pointer\nShift-wheel / horizontal swipe  Pan\nDrag region  Select and zoom\nHollow grip  Move one edge\nFilled grip  Move shared edges\nOption-drag  Separate a shared boundary")
                                .font(.system(size: 12)).lineSpacing(5)
                        }.padding(18)
                    }
                Menu {
                    Toggle("Pause tags", isOn: $showPauses)
                    Toggle("Untranscribed tags", isOn: $showHoles)
                    Picker("Type size", selection: $fontSize) { ForEach([15.0,17,19,21], id: \.self) { Text("\(Int($0)) pt").tag($0) } }
                    Button("Reset layout") { session.resetLayout() }.disabled(session.readOnly)
                    Button("Transcribe missing clips") { session.transcribeAll() }.disabled(!session.hasOpenAIKey)
                    Divider(); Text("Space: play/pause · X/Delete: cut · Shift-K: restore")
                    Text("Edit layout: Space/Return insert whitespace, Esc to finish")
                } label: { Image(systemName: "textformat") }.menuStyle(.borderlessButton).frame(width: 20)
            }.buttonStyle(.plain).font(.system(size: 12)).padding(14)
            Divider()
            if let legacy = session.manifest.clips.first(where: { session.transcripts[$0.id] != nil && session.transcripts[$0.id]?.assembly == nil }) {
                Button("Earlier transcript · rebuild cached words", systemImage: "arrow.clockwise") { rebuilding = legacy }.font(.caption).padding(8).disabled(session.readOnly)
            }
            let missing = session.manifest.clips.filter { session.transcripts[$0.id] == nil }
            if !missing.isEmpty {
                ScrollView {
                    ForEach(missing) { clip in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(clip.displayName).font(.caption).foregroundStyle(.secondary)
                            Text(clip.audio == nil ? "No audio in this clip" : "Not transcribed yet").font(.headline)
                            if let job = session.jobs[clip.id], job.error == nil { ProgressView(value: job.fraction); Text(job.detail).font(.caption) }
                            else if clip.audio != nil {
                                HStack {
                                    Button("Transcribe") { session.transcribe(clip) }.buttonStyle(.borderedProminent).disabled(!session.hasOpenAIKey || session.readOnly || session.missing.contains(clip.id))
                                    if !session.hasOpenAIKey { SettingsLink { Text("Add key in Settings") } }
                                }
                            }
                            if let error = session.jobs[clip.id]?.error { Text(error).font(.caption).foregroundStyle(Color(nsColor: Studio.filler)) }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).background(Studio.inset, in: RoundedRectangle(cornerRadius: 5)).padding(10)
                    }
                }.frame(maxHeight: session.transcripts.isEmpty ? .infinity : 170)
            }
            TranscriptView(session: session, showCuts: showCuts, showPauses: showPauses, showHoles: showHoles, fontSize: fontSize, search: search)
            ZStack {
                if !session.selectedTokens.isEmpty, !session.editingWord, !session.isDraggingWall { SelectionActions(session: session) }
            }.frame(height: 44).frame(maxWidth: .infinity).background(Studio.panel)
            if session.manifest.clips.isEmpty { Button("Add clips", systemImage: "plus") { model.addClipsPanel() }.padding(30) }
        }.background(Studio.panel, in: RoundedRectangle(cornerRadius: 6)).clipShape(RoundedRectangle(cornerRadius: 6))
    }
    private func waveformPanel(_ session: ProjectSession) -> some View {
        VStack(spacing: 4) {
            Capsule().fill(.secondary.opacity(0.4)).frame(width: 44, height: 3).padding(.vertical, 4).frame(maxWidth: .infinity).contentShape(Rectangle())
                .gesture(DragGesture().onChanged { value in
                    if resizeStart == nil { resizeStart = waveformHeight }
                    waveformHeight = min(360, max(150, (resizeStart ?? 210) - value.translation.height))
                }.onEnded { _ in resizeStart = nil })
            HStack(spacing: 12) {
                Text("Audio / source time").font(.system(size: 12, weight: .semibold))
                legend("Filler", Studio.filler); legend("Pause", Studio.pause); legend("Retake", Studio.retake); legend("Speech", Studio.speech); legend("Untranscribed", Studio.other)
                Text("╱ cut").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { session.waveformZoom = max(1, session.waveformZoom / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }
                Slider(value: Binding(get: { log2(session.waveformZoom) }, set: { session.waveformZoom = pow(2, $0) }), in: 0...log2(1000)).frame(width: 100)
                Button { session.waveformZoom = min(1000, session.waveformZoom * 1.5) } label: { Image(systemName: "plus.magnifyingglass") }
                Button("Fit") { session.waveformZoom = 1; session.waveformStart = 0 }
                Button { session.followWaveform = true; session.revealPlayheadInWaveform(center: true) } label: { Label(session.followWaveform ? "Following" : "Follow", systemImage: "scope").foregroundStyle(session.followWaveform ? Studio.accent : .secondary) }
                    .help(session.followWaveform ? "Following the playhead. Scroll sideways to stop." : "Jump to the playhead and follow it")
                Button { session.splitAtPlayhead() } label: { Label { Text("Split") } icon: { HStack(spacing: 2) { Image(systemName: "scissors"); Rectangle().frame(width: 1, height: 12) } } }.disabled(session.readOnly || session.playheadSource == nil).help("B: split at playhead · Option-click: split at pointer · minimum 20 ms per side")
                Button { session.removeSelectedSplit() } label: { Image(systemName: "minus.circle") }.disabled(session.readOnly || session.selectedSplit == nil).help("Remove split: merge using the left part’s decision").accessibilityLabel("Remove selected split")
                Button("Focus") { session.zoomToSelection() }.disabled(session.selectionSpan == nil)
                Menu {
                    Button("Refine word timing on this Mac") { session.refineTiming() }
                    Button("Install speech model and refine…") { session.refineTiming(install: true) }
                    Button("Reset selected timing trims") { session.resetTiming() }.disabled(session.selectedTokens.isEmpty)
                } label: { Label("Timing", systemImage: "waveform.badge.magnifyingglass") }.menuStyle(.borderlessButton).fixedSize().disabled(session.readOnly)
            }.buttonStyle(.plain).padding(.horizontal, 14)
            WaveformEditor(session: session).frame(height: waveformHeight)
            ZStack {
                if session.hasSelection, !session.isDraggingWall, !session.editingWord { SelectionActions(session: session) }
            }.frame(height: 44)
            HStack(spacing: 10) {
                Group {
                    if let notice = session.splitNotice { Text(notice) }
                    else if let status = session.timingStatus { Text(status) }
                    else { Text("Wheel: zoom · Shift/swipe: pan · hollow grip: one edge · filled grip: shared · B: blade · ⌥-click: split") }
                }.lineLimit(1).truncationMode(.tail).help(session.splitNotice ?? session.timingStatus ?? "")
                Spacer(minLength: 8)
                // Fixed slot: the last hovered retake's link stays put (no layout jumps) until another retake is hovered.
                Button { if let laterTake { session.seek(clip: laterTake.0.clip, time: laterTake.1) } } label: {
                    Text("Later take → \(Studio.clock(laterTake?.1 ?? 0))").monospacedDigit()
                }.buttonStyle(.plain).foregroundStyle(Studio.accent).opacity(laterTake == nil ? 0 : 1).disabled(laterTake == nil)
            }.font(.caption).foregroundStyle(.secondary).frame(height: 18).padding(.horizontal, 14).padding(.bottom, 8)
            .onChange(of: session.hoveredToken) { _, ref in
                if let ref, let time = session.laterTake(for: ref) { laterTake = (ref, time) }
            }
        }.background(Studio.panel, in: RoundedRectangle(cornerRadius: 6))
    }
    private func legend(_ title: String, _ color: NSColor) -> some View {
        HStack(spacing: 4) { Rectangle().fill(Color(nsColor: color)).frame(width: 7, height: 7); Text(title) }.font(.system(size: 10)).foregroundStyle(.secondary)
    }
    private func videoPanel(_ session: ProjectSession) -> some View {
        VStack(spacing: 0) {
            HStack {
                let v = session.manifest.clips.first?.video
                let canvas: String = { switch session.manifest.settings.canvas { case .matchFirstClip: return "\(v?.orientedWidth ?? 0) × \(v?.orientedHeight ?? 0)"; case .fixed(let w, let h): return "\(w) × \(h)" } }()
                Menu { Text("Canvas: \(canvas)"); Text("Preview: \(session.player.mode.rawValue)") } label: { Label("Canvas \(canvas)", systemImage: "rectangle.dashed") }.menuStyle(.borderlessButton).fixedSize()
                Spacer()
                Button { expanded.toggle() } label: { Label(expanded ? "Show script" : "Enlarge", systemImage: "arrow.up.left.and.arrow.down.right") }.buttonStyle(.plain)
            }.font(.caption).padding(14)
            ZStack { Color.black; PlayerView(controller: session.player)
                if session.cleanedMap.outputDuration == 0 { Text("Nothing left to play").foregroundStyle(.secondary) }
            }
        }.background(Studio.panel, in: RoundedRectangle(cornerRadius: 6)).clipShape(RoundedRectangle(cornerRadius: 6))
    }
    private func transport(_ session: ProjectSession) -> some View {
        HStack(spacing: 14) {
            Button { session.player.togglePlay() } label: { Image(systemName: session.player.isPlaying ? "pause.fill" : "play.fill").frame(width: 36, height: 36).background(Studio.inset, in: Circle()) }.buttonStyle(.plain).help("Play / pause (Space)")
            Button("↺ −5s") { session.player.seek(session.player.currentTime - 5) }.buttonStyle(.plain)
            Text("\(Studio.clock(session.player.currentTime, tenths: true)) / \(Studio.clock(session.player.built?.map.outputDuration ?? session.cleanedMap.outputDuration))").font(.system(size: 12)).monospacedDigit().fixedSize()
            Button(String(format: "%g×", session.player.playbackRate)) {
                let speeds: [Float] = [1,1.25,1.5,2,0.75]; let i = speeds.firstIndex(of: session.player.playbackRate) ?? 0
                session.player.playbackRate = speeds[(i + 1) % speeds.count]; if session.player.isPlaying { session.player.player.rate = session.player.playbackRate }
            }.buttonStyle(.plain).frame(width: 32)
            Spacer()
            Toggle("Original", isOn: Binding(get: { session.player.mode == .original }, set: { _ in session.transportKey("o") })).toggleStyle(.checkbox)
            Button { timelineVisible.toggle() } label: { Text(timelineVisible ? "Clips −" : "Clips +").font(.caption) }.buttonStyle(.plain)
        }.padding(12).background(Studio.panel, in: RoundedRectangle(cornerRadius: 6))
    }
    private func clipDrawer(_ session: ProjectSession) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(session.manifest.clips) { clip in clipCard(clip, session: session) }
                Button { model.addClipsPanel() } label: { Image(systemName: "plus").frame(width: 72, height: 84).background(Studio.inset, in: RoundedRectangle(cornerRadius: 10)) }.buttonStyle(.plain)
            }.padding(12)
        }.background(Studio.panel, in: RoundedRectangle(cornerRadius: 6))
    }
    private func clipCard(_ clip: Clip, session: ProjectSession) -> some View {
        let thumbnail = model.paths.project(session.manifest.id).appendingPathComponent("thumbs/\(clip.id).jpg")
        return VStack(alignment: .leading, spacing: 5) {
            ZStack { RoundedRectangle(cornerRadius: 7).fill(Studio.inset); if let image = NSImage(contentsOf: thumbnail) { Image(nsImage: image).resizable().scaledToFit() } }.frame(width: 132, height: 67)
            Text(clip.displayName).font(.caption).lineLimit(1)
            Text(session.missing.contains(clip.id) ? "⚠ Missing · Locate…" : session.changed.contains(clip.id) ? "⚠ Source changed" : Studio.clock(clip.duration)).font(.caption2).foregroundStyle(.secondary)
        }.frame(width: 132).onTapGesture { session.selectedClip = clip.id; session.seek(clip: clip.id, time: 0) }
        .draggable(clip.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let value = items.first, let id = UUID(uuidString: value), let from = session.manifest.clips.firstIndex(where: { $0.id == id }), let to = session.manifest.clips.firstIndex(where: { $0.id == clip.id }) else { return false }
            session.move(from: IndexSet(integer: from), to: to > from ? to + 1 : to); return true
        }
        .contextMenu {
            Button("Transcribe / Continue") { session.transcribe(clip) }.disabled(clip.audio == nil)
            Button("Rebuild cached transcript…") { rebuilding = clip }.disabled(session.transcripts[clip.id] == nil)
            Button("Re-transcribe…") { retranscribe = clip }.disabled(clip.audio == nil)
            Button("Cancel job") { session.cancelJob(clip.id) }
            Button("Locate…") { model.locate(clip) }
            if session.changed.contains(clip.id) { Button("Ignore source change…") { model.locate(clip, useCurrent: true) }; Button("Re-transcribe changed source…") { model.locate(clip, useCurrent: true, retranscribe: true) } }
            Button("Remove", role: .destructive) { session.remove(clip.id) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: clip.media.path)]) }
        }
    }
}
