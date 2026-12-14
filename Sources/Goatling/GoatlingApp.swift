import SwiftUI

@MainActor
struct GoatlingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    var body: some Scene {
        Window("Goatling", id: "main") {
            MainWindow(model: model)
                .task { delegate.model = model; await model.start() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in Task { await model.flush() } }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.session?.refreshMedia(); model.session?.rebuild(); model.session?.analyzeAll() }
        }.defaultSize(width: 1440, height: 900).commands {
            CommandGroup(after: .newItem) {
                Button("New Project") { Task { await model.newProject() } }.keyboardShortcut("n")
                Button("Add Clips…") { model.addClipsPanel() }.keyboardShortcut("i")
                Button("Export Video…") { model.exportVideo() }.keyboardShortcut("e")
                    .disabled(model.session == nil || model.session?.exportBlockReason != nil || model.showExport)
            }
            CommandGroup(after: .importExport) {
                Button("Export Subtitles…") { model.exportSubtitles() }.disabled(model.session?.transcripts.isEmpty != false)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.session?.undo() }.keyboardShortcut("z").disabled(model.session?.undoStack.canUndo != true)
                Button("Redo") { model.session?.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(model.session?.undoStack.canRedo != true)
            }
        }
        Settings { SettingsView(model: model) }
    }
}
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        Task {
            await model.session?.exporter.cancelAndWait()
            await model.flush()
            if let error = model.session?.saveError {
                let alert = NSAlert(); alert.messageText = "Changes are not saved"; alert.informativeText = error
                alert.addButton(withTitle: "Keep editing"); alert.addButton(withTitle: "Quit without saving")
                sender.reply(toApplicationShouldTerminate: alert.runModal() == .alertSecondButtonReturn)
            } else { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) {
        // applicationShouldTerminate awaited the actor's final atomic save.
        model?.session?.player.stop()
    }
}
