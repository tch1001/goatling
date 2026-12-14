import Foundation
import AppKit
import UniformTypeIdentifiers
import Observation
import GoatlingCore

@MainActor @Observable
final class AppModel {
    let paths = AppPaths()
    let store: ProjectStore
    let settingsStore: SettingsStore
    var projects: [ProjectManifest] = []
    var session: ProjectSession?
    var settings = AppSettings()
    var error: String?
    var showExport = false
    init() { store = ProjectStore(paths: paths); settingsStore = SettingsStore(paths: paths) }
    func start() async {
        do {
            settings = try await settingsStore.load()
            await refreshLibrary()
            let args = CommandLine.arguments
            let requested = args.firstIndex(of: "--open-project").flatMap { args.indices.contains($0 + 1) ? UUID(uuidString: args[$0 + 1]) : nil }
            if let requested { await open(requested) }
            else if let id = settings.lastProjectID, projects.contains(where: { $0.id == id }) { await open(id) }
            else if let first = projects.first { await open(first.id) }
        } catch { self.error = error.localizedDescription }
    }
    func refreshLibrary() async {
        do {
            var result: [ProjectManifest] = []
            for id in try await store.list() {
                do { result.append(try await store.inspect(id)) }
                catch {
                    do { let access = try await store.open(id); result.append(access.loaded.manifest) }
                    catch { self.error = error.localizedDescription }
                }
            }
            projects = result.sorted { $0.modifiedAt > $1.modifiedAt }
        } catch { self.error = error.localizedDescription }
    }
    func newProject() async {
        guard !showExport else { error = "Close the export sheet first."; return }
        guard session?.importing != true else { error = "Wait for the current import to finish."; return }
        var config = ProjectSettings(); config.cleanup = settings.defaultCleanup; config.export = settings.defaultExport
        let p = ProjectManifest(name: "Untitled project", settings: config)
        do { try await store.save(p); await refreshLibrary(); await open(p.id) } catch { self.error = error.localizedDescription }
    }
    func open(_ id: UUID) async {
        guard session?.manifest.id != id else { return }
        guard !showExport else { error = "Close the export sheet first."; return }
        guard session?.importing != true else { error = "Wait for the current import to finish."; return }
        if let session {
            await session.flush()
            guard session.saveError == nil else { error = session.saveError; return }
        }
        do {
            let access = try await store.open(id)
            let loaded = access.loaded
            await session?.close()
            session = ProjectSession(loaded, store: store); session?.appSettings = settings; session?.projectLease = access.lease; session?.readOnly = access.readOnly; session?.start()
            settings.lastProjectID = id; try await settingsStore.save(settings)
            await refreshLibrary()
        } catch { self.error = error.localizedDescription }
    }
    func delete(_ id: UUID) async {
        guard !showExport else { error = "Close the export sheet first."; return }
        guard session?.manifest.id != id || session?.importing != true else { error = "Wait for the current import to finish."; return }
        do {
            if session?.manifest.id == id { await session?.close(); session = nil }
            let access = try await store.open(id)
            guard !access.readOnly else { throw GoatlingError.invalid("Cannot delete a project in use by another instance.") }
            try await store.trash(id)
            withExtendedLifetime(access.lease) {}
            if settings.lastProjectID == id { settings.lastProjectID = nil; try await settingsStore.save(settings) }
            await refreshLibrary()
        } catch { self.error = error.localizedDescription }
    }
    func addClipsPanel() {
        guard !showExport else { return }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.session == nil { await self.newProject() }
                await self.session?.add(urls)
            }
        }
    }
    func locate(_ clip: Clip, useCurrent: Bool = false, retranscribe: Bool = false) {
        guard let session, !session.readOnly else { return }
        let sessionID = session.manifest.id
        func apply(_ url: URL) {
            Task { @MainActor in
                do {
                    let candidate = try await MediaResolver().relink(clip, to: url)
                    guard self.session?.manifest.id == sessionID else { return }
                    if !candidate.sameFingerprint {
                        let alert = NSAlert(); alert.messageText = "Use different source media?"
                        alert.informativeText = "The fingerprint differs. Its duration is within 0.1 seconds, but existing word timings and decisions may no longer match."
                        alert.addButton(withTitle: "Use this file"); alert.addButton(withTitle: "Cancel")
                        guard alert.runModal() == .alertFirstButtonReturn else { return }
                    }
                    await session.applyRelink(candidate)
                    if retranscribe { session.transcribe(candidate.clip, force: true) }
                } catch { self.error = error.localizedDescription }
            }
        }
        if useCurrent { apply(URL(fileURLWithPath: clip.media.path)); return }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.movie]; panel.canChooseDirectories = false
        panel.begin { response in if response == .OK, let url = panel.url { apply(url) } }
    }
    func exportSubtitles() {
        guard let session else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [UTType(filenameExtension: "srt") ?? .plainText]
        panel.nameFieldStringValue = session.manifest.name.replacingOccurrences(of: "/", with: "-") + ".srt"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try SRTWriter.write(SRTWriter.render(SRTWriter.cues(project: session.manifest, transcripts: session.transcripts, map: session.cleanedMap, audio: session.audio)), to: url) }
            catch { self.error = error.localizedDescription }
        }
    }
    func exportVideo() {
        guard let session else { return }
        session.refreshMedia()
        if let reason = session.exportBlockReason { error = reason; return }
        showExport = true
    }
    func saveSettings() async {
        do { try await settingsStore.save(settings); session?.appSettings = settings; await session?.refreshKeyPresence() } catch { self.error = error.localizedDescription }
    }
    func flush() async { await session?.flush() }
}
