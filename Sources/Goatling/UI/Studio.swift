import SwiftUI
import GoatlingCore

@MainActor enum Studio {
    static func adaptive(_ dark: UInt32, _ light: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }
    static let background = Color(nsColor: adaptive(0x16181A, 0xF3F1E9))
    static let panel = Color(nsColor: adaptive(0x202528, 0xFFFEF8))
    static let inset = Color(nsColor: adaptive(0x2C3334, 0xE5E8DF))
    static let accentNS = adaptive(0xAAC49A, 0x416343)
    static let accent = Color(nsColor: accentNS)
    static let text = adaptive(0xEDE9D9, 0x242E2B)
    static let filler = adaptive(0xD5AC5E, 0x90621E)
    static let pause = adaptive(0x85AEC8, 0x346B88)
    static let retake = adaptive(0xE59A8F, 0xA54840)
    static let speech = adaptive(0x8EAEA4, 0x3E7465)
    /// Untranscribed audio (no word, no pause).
    static let other = adaptive(0xA9A39A, 0x6E685F)
    static func category(_ state: TokenState?, gap: Bool = false) -> NSColor {
        if gap { return pause }
        if state?.marks.contains(where: { $0.source == .retake || ($0.source == .llm && ($0.reason.hasPrefix("retake:") || $0.reason.hasPrefix("false_start:"))) }) == true { return retake }
        if state?.marks.contains(where: { $0.source == .filler || ($0.source == .llm && $0.reason.hasPrefix("filler:")) }) == true { return filler }
        return speech
    }
    static func clock(_ seconds: Double, tenths: Bool = false) -> String {
        let t = max(0, seconds.isFinite ? seconds : 0)
        return tenths ? String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) : String(format: "%d:%02d", Int(t) / 60, Int(t) % 60)
    }
}
struct SelectionActions: View {
    @Bindable var session: ProjectSession
    var body: some View {
        if session.hasSelection {
            HStack(spacing: 10) {
                if session.selectionCanCut { Button("Cut", systemImage: "scissors") { session.decideSelection(.cut) }.disabled(session.readOnly) }
                if session.selectionCanRestore { Button("Restore", systemImage: "arrow.uturn.backward") { session.decideSelection(.keep) }.disabled(session.readOnly) }
                Divider().frame(height: 14)
                Button("Play", systemImage: "play.fill") { session.playSelection() }.help("Play selected source audio, including cuts")
                Button("Focus", systemImage: "plus.magnifyingglass") { session.zoomToSelection() }.help("Zoom waveform to selection")
            }.font(.system(size: 11, weight: .medium)).buttonStyle(.plain).padding(11)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(Studio.accent.opacity(0.5)))
                .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
        }
    }
}
