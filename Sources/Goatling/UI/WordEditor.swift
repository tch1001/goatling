import AppKit

@MainActor final class WordEditorController: NSViewController, NSTextFieldDelegate, NSPopoverDelegate {
    let field = NSTextField()
    private let original: String
    var onSave: ((String) -> Void)?
    var onClose: (() -> Void)?
    private var closed = false
    init(text: String, original: String) {
        self.original = original; super.init(nibName: nil, bundle: nil)
        field.stringValue = text; field.delegate = self
    }
    required init?(coder: NSCoder) { nil }
    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 126))
        let label = NSTextField(labelWithString: "Edit word · blank restores original")
        label.frame = NSRect(x: 14, y: 98, width: 332, height: 16); label.font = .systemFont(ofSize: 11); root.addSubview(label)
        field.frame = NSRect(x: 14, y: 64, width: 332, height: 26); field.placeholderString = original; root.addSubview(field)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelEdit)); cancel.frame = NSRect(x: 180, y: 14, width: 80, height: 30); cancel.bezelStyle = .rounded; cancel.keyEquivalent = "\u{1b}"; root.addSubview(cancel)
        let save = NSButton(title: "Save", target: self, action: #selector(saveEdit)); save.frame = NSRect(x: 264, y: 14, width: 80, height: 30); save.bezelStyle = .rounded; save.keyEquivalent = "\r"; root.addSubview(save)
        view = root
    }
    @objc private func saveEdit() { onSave?(field.stringValue); close() }
    @objc private func cancelEdit() { close() }
    private func close() { guard !closed else { return }; closed = true; onClose?() }
    func popoverDidClose(_ notification: Notification) { close() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { saveEdit(); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { cancelEdit(); return true }
        return false
    }
}
