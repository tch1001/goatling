import SwiftUI
import GoatlingCore

struct ScriptLocation {
    let range: NSRange
    let reference: TokenReference
    var references: Set<TokenReference> = []
    var allReferences: Set<TokenReference> { references.isEmpty ? [reference] : references }
    let start: Double
    let cut: Bool
    let color: NSColor
}
struct LayoutAddress: Hashable {
    let clip: UUID
    let word: Int
    let offset: Int
}
struct LayoutRun {
    let address: LayoutAddress
    let range: NSRange
    let whitespace: String
}
struct TranscriptSignature: Equatable {
    let sessionID: ObjectIdentifier
    let contentRevision: Int
    let timingRevision: Int
    let planRevision: Int
    let showCuts: Bool
    let showPauses: Bool
    let showHoles: Bool
    let pauseCutoff: Double
    let fontSize: Double
    let search: String
    let dark: Bool
}
struct TranscriptView: NSViewRepresentable {
    let session: ProjectSession
    var showCuts = true
    var showPauses = true
    var showHoles = true
    var fontSize = 17.0
    var search = ""
    @Environment(\.colorScheme) private var colorScheme
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = ScriptScrollView(); scroll.hasVerticalScroller = true; scroll.verticalScroller = ScriptScroller(); scroll.drawsBackground = false
        let text = ScriptTextView(frame: .zero)
        text.isEditable = true; text.isSelectable = true; text.isRichText = true; text.drawsBackground = false
        text.allowsUndo = false; text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false; text.isAutomaticTextReplacementEnabled = false
        text.isContinuousSpellCheckingEnabled = false; text.isAutomaticSpellingCorrectionEnabled = false
        text.isVerticallyResizable = true; text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]; text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 22, height: 26)
        text.insertionPointColor = Studio.accentNS
        scroll.documentView = text; update(text); return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) { if let text = scroll.documentView as? ScriptTextView { update(text) } }
    private func update(_ view: ScriptTextView) {
        if view.session !== session { view.resetSession() }
        view.session = session
        if view.layoutEditing != session.editingLayout { view.layoutEditing = session.editingLayout; view.window?.invalidateCursorRects(for: view) }
        let signature = TranscriptSignature(sessionID: ObjectIdentifier(session), contentRevision: session.contentRevision, timingRevision: session.scriptTimingRevision, planRevision: session.planRevision, showCuts: showCuts, showPauses: showPauses, showHoles: showHoles, pauseCutoff: session.manifest.settings.cleanup.minSilence, fontSize: fontSize, search: search, dark: colorScheme == .dark)
        if view.signature != signature {
            let began = EditorMetrics.begin()
            defer { EditorMetrics.end("script.rebuild", began) }
            let searchChanged = view.signature?.search != search
            view.signature = signature
            let output = NSMutableAttributedString(string: "")
            let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = 8; paragraph.paragraphSpacing = 3
            let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: Studio.text, .paragraphStyle: paragraph]
            let dim: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph]
            var locations: [ScriptLocation] = [], layouts: [LayoutRun] = [], carets: [Int: LayoutAddress] = [:]
            var joinedOffset = 0.0
            var paragraphStamp = ScriptParagraphStamp()
            func stamp(_ time: Double) {
                if paragraphStamp.beginContent() { output.append(NSAttributedString(string: Studio.clock(time) + "\n", attributes: dim)) }
            }
            func whitespace(_ value: String, address: LayoutAddress, time: Double) {
                layouts.append(.init(address: address, range: .init(location: output.length, length: (value as NSString).length), whitespace: value))
                output.append(NSAttributedString(string: value, attributes: base))
                paragraphStamp.whitespace(value)
                carets[output.length] = address
            }
            for clip in session.manifest.clips {
                defer { joinedOffset += clip.duration }
                guard let transcript = session.transcripts[clip.id] else { continue }
                if output.length > 0 { output.append(NSAttributedString(string: "\n\n", attributes: base)) }
                if session.manifest.clips.count > 1 { output.append(NSAttributedString(string: clip.displayName + "\n", attributes: dim)) }
                paragraphStamp = ScriptParagraphStamp()
                let layout = session.manifest.edit.layouts[clip.id] ?? ScriptLayout()
                let states = session.manifest.edit.tokens[clip.id] ?? [:]
                let piecesByBase = Dictionary(grouping: session.pieces(clip.id), by: { $0.token.base })
                let items = ScriptPresentation.items(pieces: session.pieces(clip.id), states: states, pauseCutoff: session.manifest.settings.cleanup.minSilence, showPauses: showPauses, showHoles: showHoles, showCuts: showCuts)
                var hiddenLayout: [(LayoutAddress, String)] = []
                for item in items {
                    switch item {
                    case .word(let piece):
                        guard case .word(let i) = piece.token else { continue }
                        let start = piece.span.start
                        let parts = piecesByBase[piece.token] ?? [piece]
                        let allCut = parts.allSatisfy { TokenState.resolved($0.token, in: states).decision.isCut }
                        if allCut && !showCuts {
                            if let value = layout.before[i], value.contains("\n") { hiddenLayout.append((.init(clip: clip.id, word: i, offset: 0), value)) }
                            continue
                        }
                        let text = session.displayText(clip: clip.id, word: i), characters = Array(text)
                        let ranges = ScriptPresentation.characterRanges(text: text, parts: parts)
                        for (address, value) in hiddenLayout { whitespace(value, address: address, time: joinedOffset + start) }
                        hiddenLayout = []
                        whitespace(layout.separator(before: i, words: transcript.words), address: .init(clip: clip.id, word: i, offset: 0), time: joinedOffset + start)
                        stamp(joinedOffset + start)
                        for (partIndex, part) in parts.enumerated() {
                            let state = TokenState.resolved(part.token, in: states), cut = state.decision.isCut
                            if cut && !showCuts { continue }
                            let color = Studio.category(state)
                            var attributes = base
                            if cut {
                                attributes[.foregroundColor] = Studio.text.withAlphaComponent(0.55)
                                attributes[.backgroundColor] = color.withAlphaComponent(0.1)
                                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                                attributes[.strikethroughColor] = color
                            }
                            if let original = session.rawTranscripts[clip.id]?.words[i].text, text != original {
                                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
                                attributes[.underlineColor] = NSColor.secondaryLabelColor
                                attributes[.toolTip] = "Original: " + original
                            }
                            let begin = output.length
                            if showCuts && parts.count > 1 && (partIndex > 0 || ranges[partIndex].isEmpty) {
                                var divider = attributes; divider[.foregroundColor] = Studio.accentNS
                                divider[.toolTip] = "User split · part \(partIndex + 1) · divider follows time proportion"
                                output.append(NSAttributedString(string: "┆", attributes: divider))
                            }
                            for offset in ranges[partIndex] {
                                if offset > 0 { whitespace(layout.inside[i]?[offset] ?? "", address: .init(clip: clip.id, word: i, offset: offset), time: joinedOffset + part.span.start) }
                                stamp(joinedOffset + part.span.start)
                                carets[output.length] = .init(clip: clip.id, word: i, offset: offset)
                                output.append(NSAttributedString(string: String(characters[offset]), attributes: attributes))
                            }
                            if output.length > begin {
                                locations.append(.init(range: .init(location: begin, length: output.length - begin), reference: .init(clip.id, part.token), start: part.span.start, cut: cut, color: color))
                            }
                        }
                        // Layout anchors continue to address the original word's graphemes.
                        let endAddress = LayoutAddress(clip: clip.id, word: i, offset: text.count)
                        whitespace(layout.inside[i]?[text.count] ?? "", address: endAddress, time: joinedOffset + start)
                        for offset in (layout.inside[i] ?? [:]).keys.sorted() where offset > text.count {
                            whitespace(layout.inside[i]?[offset] ?? "", address: .init(clip: clip.id, word: i, offset: offset), time: joinedOffset + start)
                        }
                    case .tag(let merged):
                        guard let first = merged.pieces.first else { continue }
                        stamp(joinedOffset + merged.start)
                        let cut = merged.pieces.allSatisfy { TokenState.resolved($0.token, in: states).decision.isCut }
                        let hasCuts = merged.pieces.contains { TokenState.resolved($0.token, in: states).decision.isCut }
                        let retained = session.manifest.clips.firstIndex(where: { $0.id == clip.id }).flatMap { index -> Double? in
                            guard session.keepRanges.indices.contains(index) else { return nil }
                            return merged.pieces.reduce(0) { sum, piece in
                                sum + session.keepRanges[index].reduce(0) { $0 + max(0, min(piece.span.end, $1.end) - max(piece.span.start, $1.start)) }
                            }
                        } ?? merged.duration
                        let symbol = merged.hasPause ? (merged.hasHole ? "Ⅱ ≈" : "Ⅱ") : "≈"
                        let label = hasCuts ? String(format: "%@ %.1fs → %gs", symbol, merged.duration, (retained * 100).rounded() / 100) : String(format: "%@ %.1fs", symbol, merged.duration)
                        let color = merged.hasPause ? Studio.pause : Studio.other
                        let attachment = NSTextAttachment(); attachment.attachmentCell = NSTextAttachmentCell(imageCell: tag(label, cut: cut, color: color))
                        if let last = output.string.last, !last.isWhitespace { output.append(NSAttributedString(string: " ", attributes: base)) }
                        let begin = output.length; output.append(NSAttributedString(attachment: attachment))
                        let detail = merged.pieces.map { piece in
                            let name: String = { if case .gap = piece.token.base { return "Pause" }; return "Untranscribed" }()
                            return String(format: "%@ %.3f s", name, piece.span.duration)
                        }.joined(separator: " · ")
                        output.addAttribute(.toolTip, value: detail, range: .init(location: begin, length: 1))
                        output.append(NSAttributedString(string: " ", attributes: base))
                        locations.append(.init(range: .init(location: begin, length: 1), reference: .init(clip.id, first.token), references: Set(merged.tokens.map { TokenReference(clip.id, $0) }), start: merged.start, cut: cut, color: color))
                    }
                }
            }
            var firstMatch: NSRange?
            if !search.isEmpty {
                let units = Array(output.string.utf16)
                let sourceIndices = units.indices.filter { units[$0] != 0x2506 }
                let text = String(decoding: sourceIndices.map { units[$0] }, as: UTF16.self) as NSString
                var range = NSRange(location: 0, length: text.length)
                while range.length > 0 {
                    let match = text.range(of: search, options: [.caseInsensitive, .diacriticInsensitive], range: range)
                    if match.location == NSNotFound { break }
                    let displayMatch = NSRange(location: sourceIndices[match.location], length: sourceIndices[NSMaxRange(match) - 1] - sourceIndices[match.location] + 1)
                    if firstMatch == nil { firstMatch = displayMatch }
                    output.addAttribute(.backgroundColor, value: Studio.accentNS.withAlphaComponent(0.25), range: displayMatch)
                    range = .init(location: NSMaxRange(match), length: text.length - NSMaxRange(match))
                }
            }
            let selection = view.selectedRange()
            let scrollOrigin = view.enclosingScrollView?.contentView.bounds.origin
            view.updating = true
            view.textStorage?.setAttributedString(output); view.locations = locations; view.locationIndex = Dictionary(locations.flatMap { item in item.allReferences.map { ($0, item) } }, uniquingKeysWith: { a, _ in a }); view.layoutRuns = layouts; view.carets = carets
            if let pending = view.pendingCaret, let run = layouts.first(where: { $0.address == pending.0 }) {
                // After a line break, move beyond the generated timecode.
                let next = carets.filter { $0.value == pending.0 }.map(\.key).max() ?? run.range.location
                view.setSelectedRange(.init(location: run.whitespace.contains("\n") ? next : run.range.location + min(pending.1, run.range.length), length: 0))
                view.pendingCaret = nil
            } else if !session.selectedTokens.isEmpty {
                let selected = locations.filter { !session.selectedTokens.isDisjoint(with: $0.allReferences) }
                if !selected.isEmpty { view.setSelectedRanges(selected.map { NSValue(range: $0.range) }, affinity: .downstream, stillSelecting: false) }
                else { view.setSelectedRange(.init(location: min(selection.location, output.length), length: 0)) }
            } else if NSMaxRange(selection) <= output.length { view.setSelectedRange(selection) }
            view.updating = false
            view.invalidateHighlights()
            if let scrollOrigin { view.enclosingScrollView?.contentView.scroll(to: scrollOrigin) }
            if searchChanged, let firstMatch { view.scrollRangeToVisible(firstMatch) }
        }
        view.synchronizeSelection()
        if view.revealToken != session.scriptRevealToken { view.revealToken = session.scriptRevealToken; view.forceReveal = true }
        view.highlightPlayback()
    }
    private func tag(_ label: String, cut: Bool, color: NSColor = Studio.pause) -> NSImage {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium), .foregroundColor: color.withAlphaComponent(cut ? 0.6 : 1)]
        let text = label as NSString, size = text.size(withAttributes: attrs)
        let image = NSImage(size: .init(width: size.width + 12, height: 22))
        image.lockFocus(); color.withAlphaComponent(0.12).setFill()
        NSRect(x: 0, y: 0, width: image.size.width, height: 22).fill()
        color.withAlphaComponent(0.6).setFill(); NSRect(x: 0, y: 0, width: 2, height: 22).fill()
        text.draw(at: .init(x: 6, y: 5), withAttributes: attrs); image.unlockFocus(); image.accessibilityDescription = label
        return image
    }
}

@MainActor final class ScriptTextView: NSTextView {
    weak var session: ProjectSession?
    var locations: [ScriptLocation] = []
    var layoutRuns: [LayoutRun] = []
    var carets: [Int: LayoutAddress] = [:]
    var signature: TranscriptSignature?
    var layoutEditing = false
    var locationIndex: [TokenReference: ScriptLocation] = [:]
    private var wordEditor: NSPopover?
    private var splitWordTarget: TokenReference?
    private var highlightedHover: TokenReference?
    private var highlightedPlayhead: TokenReference?
    private var highlightsValid = false
    var updating = false
    var pendingCaret: (LayoutAddress, Int)?
    private var lastSelection: Set<TokenReference> = []
    private var highlightRanges: [NSRange] = []
    override func updateTrackingAreas() {
        super.updateTrackingAreas(); for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    private func location(at event: NSEvent) -> ScriptLocation? {
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        let i = Partition.lowerBound(locations.count) { NSMaxRange(locations[$0].range) > index }
        return locations.indices.contains(i) && NSLocationInRange(index, locations[i].range) ? locations[i] : nil
    }
    override func resetCursorRects() { addCursorRect(visibleRect, cursor: layoutEditing ? .iBeam : .arrow) }
    override func mouseMoved(with event: NSEvent) {
        let item = location(at: event)
        session?.hoveredToken = item?.reference
        (layoutEditing ? NSCursor.iBeam : item == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let item = location(at: event), case .word = item.reference.token.base {
            setSelectedRange(item.range); publishSelection(); openWordEditor(item); return
        }
        // Shift-click extends the selection by whole words/tags from the current selection to the clicked one.
        if event.modifierFlags.contains(.shift), let item = location(at: event), selectedRange().location != NSNotFound {
            let current = selectedRanges.map(\.rangeValue).reduce(selectedRange()) { NSUnionRange($0, $1) }
            setSelectedRange(current.length == 0 ? item.range : NSUnionRange(current, item.range)); publishSelection(); return
        }
        super.mouseDown(with: event)
        if let item = location(at: event), selectedRange().length <= item.range.length {
            session?.seek(clip: item.reference.clip, time: item.start)
            if !event.modifierFlags.contains(.option) { setSelectedRange(item.range) }
        }
        publishSelection()
    }
    override func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting flag: Bool) {
        super.setSelectedRange(charRange, affinity: affinity, stillSelecting: flag)
        if !updating, !flag { Task { @MainActor [weak self] in self?.publishSelection() } }
    }
    private func publishSelection() {
        guard !updating, let session else { return }
        let range = selectedRange()
        let ranges = selectedRanges.map(\.rangeValue)
        let refs = Set(locations.filter { item in ranges.contains { NSIntersectionRange(item.range, $0).length > 0 } }.flatMap(\.allReferences))
        if refs != lastSelection {
            lastSelection = refs
            let rect = layoutManager.flatMap { lm in textContainer.map { lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: $0) } } ?? .zero
            let anchor = CGPoint(x: rect.midX + textContainerInset.width, y: rect.minY + textContainerInset.height - visibleRect.minY)
            session.select(refs, origin: "script", anchor: anchor)
        }
    }
    func updateSelectionAnchor() {
        guard let session, !updating, !session.selectedTokens.isEmpty, let lm = layoutManager, let container = textContainer else { return }
        let range = selectedRange()
        let rect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
        let anchor = CGPoint(x: rect.midX + textContainerInset.width, y: rect.minY + textContainerInset.height - visibleRect.minY)
        if session.selectionAnchor != anchor { session.selectionAnchor = anchor }
    }
    func synchronizeSelection() {
        guard let session, session.selectionOrigin == "waveform", session.selectedTokens != lastSelection else { return }
        let matches = locations.filter { !session.selectedTokens.isDisjoint(with: $0.allReferences) }
        updating = true
        if !matches.isEmpty { setSelectedRanges(matches.map { NSValue(range: $0.range) }, affinity: .downstream, stillSelecting: false) }
        else { setSelectedRange(.init(location: 0, length: 0)) }
        updating = false; lastSelection = session.selectedTokens
    }
    var lastRevealed: NSRange?
    var forceReveal = false
    var revealToken = 0
    /// Scrolls so a range sits in the middle third; leaves the view alone if it is already there.
    func revealCentered(_ range: NSRange) {
        guard let lm = layoutManager, let container = textContainer, let clip = enclosingScrollView?.contentView else { return }
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = lm.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        let visible = clip.documentVisibleRect
        let y = max(0, min(bounds.height - visible.height, rect.midY - visible.height * 0.35))
        if abs(y - visible.minY) < 1 { return }
        if forceReveal || abs(y - visible.minY) > visible.height {
            clip.scroll(to: .init(x: visible.minX, y: y))
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12; context.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(.init(x: visible.minX, y: y))
            }
        }
        enclosingScrollView?.reflectScrolledClipView(clip)
    }
    func resetSession() {
        wordEditor?.close(); signature = nil; lastSelection = []; lastRevealed = nil
        forceReveal = true; highlightedHover = nil; highlightedPlayhead = nil
    }
    func invalidateHighlights() { highlightsValid = false }
    func highlightPlayback() {
        guard let session else { return }
        var playing: TokenReference?
        if let built = session.player.built {
            let source = built.map.source(forOutput: session.player.currentTime)
            if built.clipIDs.indices.contains(source.clip), let piece = session.piece(clip: built.clipIDs[source.clip], at: source.t) { playing = .init(built.clipIDs[source.clip], piece.token) }
        }
        if !highlightsValid || highlightedHover != session.hoveredToken || highlightedPlayhead != playing {
            let began = EditorMetrics.begin()
            defer { EditorMetrics.end("script.highlight", began) }
            for range in highlightRanges where NSMaxRange(range) <= (textStorage?.length ?? 0) {
                layoutManager?.removeTemporaryAttribute(.underlineStyle, forCharacterRange: range)
                layoutManager?.removeTemporaryAttribute(.underlineColor, forCharacterRange: range)
                layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
            }
            highlightRanges = []
            if let hovered = session.hoveredToken, let item = locationIndex[hovered] {
                layoutManager?.addTemporaryAttribute(.backgroundColor, value: Studio.accentNS.withAlphaComponent(0.2), forCharacterRange: item.range); highlightRanges.append(item.range)
            }
            if let playing, let item = locationIndex[playing] {
                layoutManager?.addTemporaryAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue, .underlineColor: Studio.accentNS], forCharacterRange: item.range); highlightRanges.append(item.range)
            }
            highlightedHover = session.hoveredToken; highlightedPlayhead = playing; highlightsValid = true
        }
        if session.followScript, !session.editingWord, let playing {
            let item = locationIndex[playing] ?? locations.first { $0.reference.clip == playing.clip && $0.start >= (session.span(for: playing)?.start ?? 0) }
            if let item, item.range != lastRevealed || forceReveal {
                revealCentered(item.range); lastRevealed = item.range; forceReveal = false
            }
        }
    }
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let lm = layoutManager, let container = textContainer, let context = NSGraphicsContext.current?.cgContext else { return }
        for item in locations where item.cut {
            let glyphs = lm.glyphRange(forCharacterRange: item.range, actualCharacterRange: nil)
            lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: .init(location: NSNotFound, length: 0), in: container) { [self] box, _ in
                let box = box.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
                guard box.intersects(rect) else { return }
                context.saveGState(); context.clip(to: box); context.setStrokeColor(item.color.withAlphaComponent(0.15).cgColor)
                for x in stride(from: box.minX - box.height, through: box.maxX, by: 6) { context.move(to: .init(x: x, y: box.maxY)); context.addLine(to: .init(x: x + box.height, y: box.minY)) }
                context.strokePath(); context.restoreGState()
            }
        }
    }
    override func keyDown(with event: NSEvent) {
        let key = event.charactersIgnoringModifiers?.lowercased()
        if event.modifierFlags.contains(.command) {
            if key == "z" { if event.modifierFlags.contains(.shift) { session?.redo() } else { session?.undo() }; return }
            super.keyDown(with: event); return
        }
        let editing = session?.editingLayout == true
        if event.keyCode == 53, editing { session?.editingLayout = false; needsDisplay = true; return }   // Esc ends layout editing
        if key == " ", !editing || event.modifierFlags.contains(.option) { session?.player.togglePlay(); return }
        if key == "x" { publishSelection(); session?.decideSelection(.cut); return }
        if key == "k", event.modifierFlags.contains(.shift) { publishSelection(); session?.decideSelection(.keep); return }
        if !editing {
            if key == "b" { session?.splitAtPlayhead(); toolTip = session?.splitNotice; return }
            if event.keyCode == 36 || event.keyCode == 76 { editSelectedWord(); return }
            // Outside layout editing, the script is not a text field: only Delete (cut selection) and navigation keys act.
            if event.keyCode == 51 || event.keyCode == 117 { if selectedRange().length > 0 { publishSelection(); session?.decideSelection(.cut) }; return }
            if event.specialKey != nil, event.keyCode != 36, event.keyCode != 76 { super.keyDown(with: event) }
            return
        }
        super.keyDown(with: event)
    }
    override func insertNewline(_ sender: Any?) { insertText("\n", replacementRange: .init(location: NSNotFound, length: 0)) }
    override var shouldDrawInsertionPoint: Bool { session?.editingLayout == true && super.shouldDrawInsertionPoint }
    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        guard session?.editingLayout == true else { return }
        let text = (insertString as? NSAttributedString)?.string ?? (insertString as? String ?? "")
        guard ScriptLayout.allows(text), !text.isEmpty else { NSSound.beep(); return }
        let index = replacementRange.location == NSNotFound ? selectedRange().location : replacementRange.location
        guard let (run, position) = layoutTarget(at: index) else { NSSound.beep(); return }
        var value = run.whitespace; let at = value.index(value.startIndex, offsetBy: min(position, value.count)); value.insert(contentsOf: text, at: at)
        applyLayout(run.address, value, cursor: position + text.count)
    }
    private func layoutTarget(at index: Int) -> (LayoutRun, Int)? {
        if let run = layoutRuns.first(where: { $0.range.length > 0 && index >= $0.range.location && index <= NSMaxRange($0.range) }) { return (run, min(run.whitespace.count, index - run.range.location)) }
        if let address = carets[index], let run = layoutRuns.first(where: { $0.address == address }) { return (run, run.whitespace.count) }
        if let item = locations.first(where: { NSLocationInRange(index, $0.range) }), case .word(let word) = item.reference.token.base {
            let address = LayoutAddress(clip: item.reference.clip, word: word, offset: 0)
            if let run = layoutRuns.first(where: { $0.address == address }) { return (run, run.whitespace.count) }
        }
        return nil
    }
    private func applyLayout(_ address: LayoutAddress, _ value: String, cursor: Int) {
        guard session?.readOnly == false else { NSSound.beep(); return }
        pendingCaret = (address, cursor)
        session?.editLayout(clip: address.clip, word: address.word, offset: address.offset, whitespace: value)
    }
    override func deleteBackward(_ sender: Any?) { deleteWhitespace(backward: true) }
    override func deleteForward(_ sender: Any?) { deleteWhitespace(backward: false) }
    private func deleteWhitespace(backward: Bool) {
        guard session?.editingLayout == true else { if selectedRange().length > 0 { publishSelection(); session?.decideSelection(.cut) }; return }
        if selectedRange().length > 0 {
            let range = selectedRange()
            if let run = layoutRuns.first(where: { range.location >= $0.range.location && NSMaxRange(range) <= NSMaxRange($0.range) }) {
                let value = (run.whitespace as NSString).replacingCharacters(in: .init(location: range.location - run.range.location, length: range.length), with: "")
                applyLayout(run.address, value, cursor: range.location - run.range.location)
            } else { publishSelection(); session?.decideSelection(.cut) }
            return
        }
        guard let (run, position) = layoutTarget(at: selectedRange().location), !run.whitespace.isEmpty else { NSSound.beep(); return }
        let at = backward ? position - 1 : position
        guard at >= 0, at < run.whitespace.count else { NSSound.beep(); return }
        var value = run.whitespace; value.remove(at: value.index(value.startIndex, offsetBy: at))
        applyLayout(run.address, value, cursor: at)
    }
    override func cut(_ sender: Any?) { publishSelection(); session?.decideSelection(.cut) }
    override func paste(_ sender: Any?) {
        guard let value = NSPasteboard.general.string(forType: .string) else { return }
        insertText(value, replacementRange: .init(location: NSNotFound, length: 0))
    }
    // No system text action may mutate immutable words (including Services / drag-drop).
    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool { false }
    override func menu(for event: NSEvent) -> NSMenu? {
        // Act on what was right-clicked, unless it is part of the current selection.
        if let item = location(at: event), !selectedRanges.map(\.rangeValue).contains(where: { NSIntersectionRange($0, item.range).length > 0 }) {
            setSelectedRange(item.range); publishSelection()
        }
        let menu = NSMenu()
        splitWordTarget = location(at: event)?.reference
        if let ref = splitWordTarget, case .word = ref.token.base {
            let split = NSMenuItem(title: "Split word at playhead", action: #selector(splitWord), keyEquivalent: "")
            split.target = self; menu.addItem(split)
        }
        if let refs = session?.selectedTokens, Set(refs.map { TokenReference($0.clip, $0.token.base) }).count == 1, let ref = refs.first, case .word = ref.token.base {
            let entry = NSMenuItem(title: "Edit word… (Return)", action: #selector(editSelectedWord), keyEquivalent: ""); entry.target = self; menu.addItem(entry)
        }
        for (title, action) in [("Cut selection (X / Delete)", #selector(cutSelected)), ("Restore selection (Shift-K)", #selector(restoreSelected)), ("Play selection", #selector(playSelected)), ("Zoom waveform to selection", #selector(focusSelected)), ("Reset selected timings", #selector(resetSelected)), ("Restore whole retake", #selector(restoreRetake))] {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: ""); entry.target = self; menu.addItem(entry)
        }
        return menu
    }
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(splitWord) { return splitWordTarget.map { session?.canSplitWordAtPlayhead($0) == true && session?.readOnly == false } ?? false }
        return super.validateMenuItem(menuItem)
    }
    @objc private func splitWord() { if let ref = splitWordTarget, session?.canSplitWordAtPlayhead(ref) == true { session?.splitAtPlayhead(); toolTip = session?.splitNotice } }
    @objc private func editSelectedWord() {
        guard let session, Set(session.selectedTokens.map { TokenReference($0.clip, $0.token.base) }).count == 1, let ref = session.selectedTokens.first, let item = locationIndex[ref] else { return }
        openWordEditor(item)
    }
    private func openWordEditor(_ item: ScriptLocation) {
        guard let session, !session.readOnly, case .word(let i) = item.reference.token.base, let lm = layoutManager, let container = textContainer else { return }
        wordEditor?.close()
        let controller = WordEditorController(text: session.displayText(clip: item.reference.clip, word: i), original: session.rawTranscripts[item.reference.clip]?.words[i].text ?? "")
        let popover = NSPopover(); popover.behavior = .transient; popover.contentViewController = controller; popover.contentSize = .init(width: 360, height: 126)
        controller.onSave = { [weak session] value in session?.editWordText(item.reference, text: value) }
        controller.onClose = { [weak self, weak session, weak popover] in
            session?.editingWord = false; popover?.close(); self?.window?.makeFirstResponder(self)
        }
        popover.delegate = controller; session.editingWord = true
        let rect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: item.range, actualCharacterRange: nil), in: container).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        wordEditor = popover; popover.show(relativeTo: rect, of: self, preferredEdge: .maxY)
        popover.contentViewController?.view.window?.makeFirstResponder(controller.field)
        controller.field.selectText(nil)
    }
    @objc private func cutSelected() { session?.decideSelection(.cut) }
    @objc private func restoreSelected() { session?.decideSelection(.keep) }
    @objc private func playSelected() { session?.playSelection() }
    @objc private func focusSelected() { session?.zoomToSelection() }
    @objc private func resetSelected() { session?.resetTiming() }
    @objc private func restoreRetake() { session?.restoreSelectedRetakes() }
}

@MainActor final class ScriptScroller: NSScroller {
    override func mouseDown(with event: NSEvent) {
        ((superview as? NSScrollView)?.documentView as? ScriptTextView)?.session?.followScript = false
        super.mouseDown(with: event)
    }
}
@MainActor final class ScriptScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        (documentView as? ScriptTextView)?.session?.followScript = false
        super.scrollWheel(with: event)
    }
    override func reflectScrolledClipView(_ cView: NSClipView) {
        super.reflectScrolledClipView(cView)
        Task { @MainActor [weak self] in (self?.documentView as? ScriptTextView)?.updateSelectionAnchor() }
    }
}
