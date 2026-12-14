import SwiftUI
import GoatlingCore

struct WaveformEditor: NSViewRepresentable {
    let session: ProjectSession
    func makeNSView(context: Context) -> WaveformSurface {
        let view = WaveformSurface(); view.session = session
        view.setAccessibilityLabel("Source waveform editor. Scroll or pinch to zoom; Shift-scroll or swipe sideways to pan. Drag across a region to select and zoom to it; drag word edges to trim.")
        return view
    }
    func updateNSView(_ view: WaveformSurface, context: Context) {
        view.session = session; view.refresh(); view.invalidateOverlay()
        view.followIfNeeded()
    }
}
@MainActor final class WaveformSurface: NSView {
    struct Span {
        var reference: TokenReference
        var start: Double; var end: Double; var offset: Double
        var label: String; var color: NSColor; var cut: Bool
    }
    weak var session: ProjectSession?
    var spans: [Span] = []
    private struct CachedSpans { var generation: Int; var content: Int; var offset: Double; var values: [Span] }
    private var clipSpans: [UUID: CachedSpans] = [:]
    private var clipGrips: [UUID: (generation: Int, scale: Double, values: [WallGrip])] = [:]
    private var removed: [TimeSpan] = []
    private var offsets: [(Clip, Double)] = []
    private var dragStart: Double?
    /// A partition wall being dragged: clip, its joined offset, original time, and the pieces it moves.
    private struct Wall { var clip: UUID; var offset: Double; var grip: WallGrip
        var time: Double { grip.time }
    }
    private var grips: [Wall] = []
    private var gripScale = 0.0
    private var hoveredWall: Wall?
    private var pointer: NSPoint?
    private var lastGeometry = -1, lastContent = -1, lastPlan = -1
    private weak var cachedSession: ProjectSession?
    private var previousPlayingRef: TokenReference?
    private var previousPlayhead: Double?
    private var previousViewport = TimeSpan(-1, -1)
    private var previousSelection: Set<TokenReference> = []
    private var previousRange: TimeSpan?
    private var previousHover: TokenReference?
    private var previousSplitFlash: ProjectSession.SplitSelection?
    private var followedTime: Double?
    private var wasFollowing = false
    private var wasPlaying = false
    private var zoomUntil = Date.distantPast
    var isZooming: Bool { zoomAnimation != nil || Date() < zoomUntil }
    private var bodyRect: CGRect { CGRect(x: 0, y: 25, width: bounds.width, height: max(20, bounds.height - 51)) }
    private var trimHandle: Wall?
    var trimHandleActive: Bool { trimHandle != nil || dragStart != nil }
    private var moved = false
    private var optionSplit: (UUID, Double)?
    private var contextSplit: (UUID, Double)?
    private var downX: CGFloat = 0
    /// Source time of the word edge under the pointer (drawn as a grip).
    private var hoverEdge: Double?
    private var zoomAnimation: Timer?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private var total: Double { max(0.001, session?.manifest.clips.reduce(0) { $0 + $1.duration } ?? 0) }
    private var visibleDuration: Double { total / max(1, session?.waveformZoom ?? 1) }
    private var start: Double { min(max(0, session?.waveformStart ?? 0), max(0, total - visibleDuration)) }
    private var scale: Double { bounds.width / max(0.001, visibleDuration) }
    func refresh() {
        guard let session else { return }
        if cachedSession !== session {
            cachedSession = session; lastGeometry = -1; lastContent = -1; lastPlan = -1
            clipSpans = [:]; clipGrips = [:]; gripScale = -1
        }
        let geometryChanged = lastGeometry != session.geometryRevision
        if geometryChanged || lastContent != session.contentRevision || lastPlan != session.planRevision {
            let began = EditorMetrics.begin()
            defer { EditorMetrics.end("waveform.refresh", began) }
            lastGeometry = session.geometryRevision; lastContent = session.contentRevision; lastPlan = session.planRevision
            var offset = 0.0; spans = []; offsets = []; removed = []
            for (clipIndex, clip) in session.manifest.clips.enumerated() {
                var clipCuts: [TimeSpan] = []
                if session.keepRanges.indices.contains(clipIndex) {
                    var cursor = 0.0
                    for keep in session.keepRanges[clipIndex] {
                        if keep.start > cursor { clipCuts.append(.init(cursor, keep.start)) }
                        cursor = keep.end
                    }
                    if cursor < clip.duration { clipCuts.append(.init(cursor, clip.duration)) }
                }
                if session.isDraggingWall {
                    clipCuts = UserSplits.previewCuts(clipCuts, pieces: session.pieces(clip.id), states: session.manifest.edit.tokens[clip.id] ?? [:], rangeCuts: session.manifest.edit.rangeCuts[clip.id] ?? [])
                }
                removed += clipCuts.map { .init(offset + $0.start, offset + $0.end) }
                offsets.append((clip, offset))
                let generation = session.partitionGeneration(clip.id)
                if let cached = clipSpans[clip.id], cached.generation == generation, cached.content == session.contentRevision, cached.offset == offset {
                    spans += cached.values
                } else {
                    var values: [Span] = []
                    for piece in session.pieces(clip.id) {
                        let state = session.manifest.edit.state(clip: clip.id, token: piece.token)
                        let label: String, color: NSColor
                        switch piece.token.base {
                        case .word(let i): label = session.displayText(clip: clip.id, word: i); color = Studio.category(state)
                        case .gap: label = String(format: "Ⅱ %.2f s", piece.span.duration); color = Studio.pause
                        case .part: label = "Part"; color = Studio.other
                        case .hole: label = String(format: "≈ %.2f s", piece.span.duration); color = Studio.other
                        }
                        values.append(.init(reference: .init(clip.id, piece.token), start: offset + piece.span.start, end: offset + piece.span.end, offset: offset, label: label, color: color, cut: state.decision.isCut))
                    }
                    clipSpans[clip.id] = .init(generation: generation, content: session.contentRevision, offset: offset, values: values)
                    spans += values
                }
                offset += clip.duration
            }
            if geometryChanged { gripScale = -1 }
            needsDisplay = true
        }
        if gripScale != scale {
            grips = offsets.flatMap { clip, offset in
                let generation = session.partitionGeneration(clip.id)
                if clipGrips[clip.id]?.generation != generation || clipGrips[clip.id]?.scale != scale {
                    clipGrips[clip.id] = (generation, scale, PartitionWalls.layout(session.pieces(clip.id), scale: scale))
                }
                return (clipGrips[clip.id]?.values ?? []).map { Wall(clip: clip.id, offset: offset, grip: $0) }
            }
            grips.sort { $0.offset + $0.time < $1.offset + $1.time }; gripScale = scale
            needsDisplay = true
        }
        if trimHandle == nil, let pointer {
            let found = handle(at: pointer)
            if found?.clip != hoveredWall?.clip || found?.grip != hoveredWall?.grip {
                hoveredWall = found; hoverEdge = found.map { $0.offset + $0.time }; needsDisplay = true
                if bodyRect.contains(pointer) { (found == nil ? NSCursor.arrow : NSCursor.resizeLeftRight).set() }
            }
        }
    }
    func followIfNeeded() {
        guard let session else { return }
        let t = session.playheadJoined
        let changed = t != followedTime || session.followWaveform != wasFollowing || session.player.isPlaying != wasPlaying
        followedTime = t; wasFollowing = session.followWaveform; wasPlaying = session.player.isPlaying
        guard changed, session.followWaveform, !trimHandleActive, !isZooming else { return }
        Task { @MainActor [weak self, weak session] in
            guard let self, let session, session.followWaveform, !self.trimHandleActive, !self.isZooming else { return }
            session.revealPlayheadInWaveform(center: false)
        }
    }
    func invalidateOverlay() {
        guard let session else { return }
        let viewport = TimeSpan(start, start + visibleDuration)
        let currentPiece = session.playheadJoined.flatMap { t -> Span? in
            let i = Partition.lowerBound(spans.count) { spans[$0].end > t }
            return spans.indices.contains(i) && spans[i].start <= t ? spans[i] : nil
        }
        if session.splitFlash != previousSplitFlash || viewport != previousViewport || session.selectedTokens != previousSelection || session.selectionSpan != previousRange {
            needsDisplay = true
        } else {
            for t in [previousPlayhead, session.playheadJoined].compactMap({ $0 }) { setNeedsDisplay(CGRect(x: x(t) - 3, y: 0, width: 6, height: bounds.height)) }
            if previousHover != session.hoveredToken || previousPlayingRef != currentPiece?.reference {
                for span in spans where span.reference == previousHover || span.reference == session.hoveredToken || span.reference == previousPlayingRef || span.reference == currentPiece?.reference {
                    setNeedsDisplay(CGRect(x: x(span.start) - 2, y: 0, width: max(4, x(span.end) - x(span.start) + 4), height: bounds.height))
                }
            }
        }
        previousViewport = viewport; previousSelection = session.selectedTokens; previousRange = session.selectionSpan
        previousSplitFlash = session.splitFlash
        previousHover = session.hoveredToken; previousPlayhead = session.playheadJoined; previousPlayingRef = currentPiece?.reference
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    private func x(_ t: Double) -> Double { (t - start) * scale }
    private func time(_ point: NSPoint) -> Double { max(0, min(total, start + point.x / max(1, bounds.width) * visibleDuration)) }
    private func hatch(_ rect: CGRect, color: NSColor, in context: CGContext, body: CGRect) {
        context.saveGState(); context.clip(to: rect.intersection(bounds)); context.setStrokeColor(color.cgColor); context.setLineWidth(1)
        for at in stride(from: max(-body.height, rect.minX - body.height), through: min(bounds.width, rect.maxX), by: 7) {
            context.move(to: .init(x: at, y: body.maxY)); context.addLine(to: .init(x: at + body.height, y: body.minY))
        }
        context.strokePath(); context.restoreGState()
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let session, let context = NSGraphicsContext.current?.cgContext else { return }
        let began = EditorMetrics.begin()
        defer { EditorMetrics.end("waveform.draw", began) }
        let body = bodyRect
        let firstSpan = Partition.lowerBound(spans.count) { spans[$0].end >= start }
        let lastSpan = Partition.lowerBound(spans.count) { spans[$0].start > start + visibleDuration }
        let visible = Array(spans[firstSpan..<max(firstSpan, lastSpan)])
        var playhead: Double?
        if let built = session.player.built {
            let source = built.map.source(forOutput: session.player.currentTime)
            if built.clipIDs.indices.contains(source.clip), let clip = offsets.first(where: { $0.0.id == built.clipIDs[source.clip] }) { playhead = clip.1 + source.t }
        }
        // Every removed stretch is hatched, including audio no word or pause covers.
        for cut in removed where cut.end >= start && cut.start <= start + visibleDuration {
            hatch(CGRect(x: x(cut.start), y: body.minY, width: max(1, x(cut.end) - x(cut.start)), height: body.height), color: NSColor.secondaryLabelColor.withAlphaComponent(0.35), in: context, body: body)
        }
        for span in visible {
            let rect = CGRect(x: x(span.start), y: body.minY, width: max(1, x(span.end) - x(span.start)), height: body.height)
            let isSpeech: Bool = { if case .word = span.reference.token.base { return true }; return false }()
            let fillRect = isSpeech ? rect : CGRect(x: rect.minX, y: body.midY - 14, width: rect.width, height: 28)
            span.color.withAlphaComponent(isSpeech ? 0.15 : 0.28).setFill(); fillRect.fill()
            if !isSpeech {
                let visibleBand = fillRect.intersection(bounds).insetBy(dx: 4, dy: 0)
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: span.color]
                let label = span.label as NSString
                if WallVisibility.fitsLabel(labelWidth: label.size(withAttributes: attrs).width, visibleWidth: visibleBand.width + 8) {
                    context.saveGState(); context.clip(to: visibleBand)
                    label.draw(at: .init(x: visibleBand.minX, y: body.midY - 6), withAttributes: attrs)
                    context.restoreGState()
                }
            }
            if span.cut, span.reference.token.partID != nil {
                hatch(rect, color: span.color.withAlphaComponent(0.4), in: context, body: body)
            }
            for cut in removed where cut.start < span.end && cut.end > span.start {
                let a = x(max(cut.start, span.start)), b = x(min(cut.end, span.end))
                hatch(CGRect(x: a, y: body.minY, width: b - a, height: body.height), color: span.color.withAlphaComponent(0.4), in: context, body: body)
            }
            if session.selectedTokens.contains(span.reference) || session.hoveredToken == span.reference {
                Studio.accentNS.withAlphaComponent(0.2).setFill(); rect.fill()
                Studio.accentNS.withAlphaComponent(0.8).setStroke(); NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
            }
            if scale >= 65, case .word = span.reference.token.base {
                let label = span.label as NSString
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: span.color]
                context.saveGState(); context.clip(to: CGRect(x: rect.minX + 2, y: body.maxY + 2, width: max(0, rect.width - 4), height: 22))
                label.draw(at: .init(x: rect.minX + 3, y: body.maxY + 4), withAttributes: attrs); context.restoreGState()
            }
            if let playhead, playhead >= span.start && playhead < span.end, case .word = span.reference.token.base {
                Studio.accentNS.setFill(); CGRect(x: rect.minX, y: body.maxY - 2, width: rect.width, height: 2).fill()
            }
        }
        var spanIndex = 0, clipIndex = 0, cutIndex = 0
        for pixel in stride(from: 0.0, to: bounds.width, by: 2) {
            let t = start + pixel / scale
            while clipIndex + 1 < offsets.count && offsets[clipIndex + 1].1 <= t { clipIndex += 1 }
            guard offsets.indices.contains(clipIndex) else { break }
            let (clip, offset) = offsets[clipIndex]
            guard let audio = session.audio[clip.id] else { continue }
            let sample = Int(max(0, t - offset) / audio.analysis.hop)
            guard audio.envelope.indices.contains(sample) else { continue }
            while spanIndex + 1 < visible.count && visible[spanIndex + 1].start <= t { spanIndex += 1 }
            let span = visible.indices.contains(spanIndex) && visible[spanIndex].start <= t && visible[spanIndex].end > t ? visible[spanIndex] : nil
            if let span, case .gap = span.reference.token.base { continue }
            if let span, case .hole = span.reference.token.base { continue }
            while cutIndex < removed.count && removed[cutIndex].end <= t { cutIndex += 1 }
            let isRemoved = cutIndex < removed.count && removed[cutIndex].start <= t
            let amplitude = max(0.015, min(1, pow(10, (Double(audio.envelope[sample]) - 100) / 40) * 1.8))
            let height = body.height * amplitude * 0.44
            context.setStrokeColor((span?.color ?? Studio.speech).withAlphaComponent(isRemoved ? 0.25 : 0.95).cgColor)
            context.setLineWidth(1.2); context.move(to: .init(x: pixel, y: body.midY - height)); context.addLine(to: .init(x: pixel, y: body.midY + height)); context.strokePath()
        }
        // The selected region: a tinted band with solid edges and its length, on top of the waveform.
        if let range = session.selectionSpan, range.end >= start, range.start <= start + visibleDuration {
            let a = x(range.start), b = x(range.end)
            let band = CGRect(x: a, y: body.minY, width: max(2, b - a), height: body.height)
            Studio.accentNS.withAlphaComponent(0.16).setFill(); band.fill()
            Studio.accentNS.setFill()
            CGRect(x: a - 1, y: body.minY, width: 2, height: body.height).fill(); CGRect(x: b - 1, y: body.minY, width: 2, height: body.height).fill()
            CGRect(x: a, y: body.minY, width: max(2, b - a), height: 3).fill()
            let label = String(format: "%.2f s", range.duration) as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: Studio.accentNS]
            let size = label.size(withAttributes: attrs)
            if b - a > size.width + 8 { label.draw(at: .init(x: (a + b - size.width) / 2, y: body.minY + 5), withAttributes: attrs) }
        }
        let step = [0.1,0.25,0.5,1,2,5,10,20,30,60,120,300,600].first { $0 >= visibleDuration / 10 } ?? 600
        let first = floor(start / step) * step
        for t in stride(from: first, through: start + visibleDuration, by: step) {
            let at = x(t); NSColor.secondaryLabelColor.withAlphaComponent(0.3).setFill(); CGRect(x: at, y: 19, width: 1, height: 5).fill()
            (Studio.clock(t, tenths: visibleDuration < 10) as NSString).draw(at: .init(x: at + 4, y: 3), withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor])
        }
        if let playhead { Studio.accentNS.setFill(); CGRect(x: x(playhead) - 1, y: 0, width: 2, height: bounds.height).fill() }
        // Hollow side grips split a shared wall. The solid centre grip moves both sides.
        let firstGrip = Partition.lowerBound(grips.count) { x(grips[$0].offset + grips[$0].time) >= -7 }
        for wall in grips.dropFirst(firstGrip) {
            let at = x(wall.offset + wall.time)
            if at > bounds.width + 7 { break }
            let decoration = decoration(for: wall, at: pointer)
            if decoration == .hidden { continue }
            if decoration == .line {
                NSColor.secondaryLabelColor.withAlphaComponent(0.15).setFill()
                CGRect(x: at, y: body.minY, width: 0.5, height: body.height).fill()
                continue
            }
            let y = body.minY + body.height * wall.grip.yFraction
            let rect = CGRect(x: at - 3, y: y - 6, width: 6, height: 12)
            let isSplit = wall.grip.splitID != nil
            let ink = isSplit ? Studio.accentNS : NSColor.secondaryLabelColor
            ink.withAlphaComponent(wall.grip.shared ? 0.85 : 0.6).setStroke()
            if isSplit {
                ink.withAlphaComponent(0.5).setFill()
                CGRect(x: at - 0.5, y: body.minY, width: 1, height: body.height).fill()
                ("✂" as NSString).draw(at: .init(x: at - 5, y: body.minY), withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: ink])
            }
            let path = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
            if wall.grip.shared { ink.withAlphaComponent(0.7).setFill(); path.fill() } else { path.stroke() }
        }
        if let wall = trimHandle ?? hoveredWall, let originalEdge = wall.grip.edges.first {
            let current = session.pieces(wall.clip).first { $0.token == originalEdge.token }
            let edge = WallEdge(token: originalEdge.token, leading: originalEdge.leading, span: current?.span ?? originalEdge.span)
            let at = x(wall.offset + edge.time)
            NSColor.labelColor.withAlphaComponent(0.85).setFill(); CGRect(x: at - 1, y: body.minY, width: 2, height: body.height).fill()
            if trimHandle != nil {
                let grip = NSBezierPath(roundedRect: CGRect(x: at - 3, y: body.minY + body.height * wall.grip.yFraction - 6, width: 6, height: 12), xRadius: 2, yRadius: 2)
                if wall.grip.shared { grip.fill() } else { NSColor.labelColor.setStroke(); grip.stroke() }
            }
            var words = session.transcripts[wall.clip]?.words ?? []
            for i in words.indices { words[i].text = session.displayText(clip: wall.clip, word: i) }
            let label = PartitionWalls.label(edge: edge, pieces: session.pieces(wall.clip), words: words) + (wall.grip.splitID != nil ? " · user split" : wall.grip.shared ? " · shared (⌥-drag separates)" : wall.grip.stacked ? " · separate edge" : " · lone edge")
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.labelColor]
            let size = (label as NSString).size(withAttributes: attrs)
            let box = CGRect(x: max(4, min(bounds.width - min(size.width + 16, bounds.width - 8) - 4, at + 12)), y: 2, width: min(size.width + 16, bounds.width - 8), height: size.height + 10)
            NSColor.windowBackgroundColor.withAlphaComponent(0.96).setFill(); NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
            (label as NSString).draw(in: box.insetBy(dx: 8, dy: 5), withAttributes: attrs)
        }
    }
    private func span(at point: NSPoint) -> Span? {
        let t = time(point), i = Partition.lowerBound(spans.count) { spans[$0].end > t }
        return spans.indices.contains(i) && spans[i].start <= t ? spans[i] : nil
    }
    private func decoration(for wall: Wall, at point: NSPoint?) -> WallDecoration {
        let localPointer = point.flatMap { bodyRect.contains($0) && trimHandle == nil ? time($0) - wall.offset : nil }
        return WallVisibility.decoration(wall.grip, pointerTime: localPointer, scale: scale, bodyHeight: bodyRect.height, dragging: wall.grip.splitID.map { session?.splitFlash == .init(clip: wall.clip, id: $0) } ?? false)
    }
    private func handle(at point: NSPoint) -> Wall? {
        guard bodyRect.contains(point) else { return nil }
        let t = time(point), fraction = (point.y - bodyRect.minY) / bodyRect.height
        let first = Partition.lowerBound(grips.count) { grips[$0].offset + grips[$0].time >= t - 7 / scale }
        let last = Partition.lowerBound(grips.count) { grips[$0].offset + grips[$0].time > t + 7 / scale }
        let candidates = grips[first..<max(first, last)].filter { decoration(for: $0, at: point) == .grip && WallVisibility.grabbable($0.grip, bodyHeight: bodyRect.height) }
        let local = candidates.map { wall -> WallGrip in var grip = wall.grip; grip.time += wall.offset; return grip }
        guard let hit = PartitionWalls.hit(local, time: t, yFraction: fraction, scale: scale, height: bodyRect.height), let index = local.firstIndex(of: hit) else { return nil }
        return candidates[index]
    }
    private func updateCursor(_ point: NSPoint) {
        let previousPointer = pointer; pointer = point
        // Revealing a cluster must not depend on already hitting an invisible grip.
        for p in [previousPointer, pointer].compactMap({ $0 }) {
            setNeedsDisplay(CGRect(x: p.x - 22, y: bodyRect.minY, width: 44, height: bodyRect.height))
        }
        let found = trimHandle ?? handle(at: point)
        if found != nil { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
        hoveredWall = found
        let edge = found.map { $0.offset + $0.time }
        if edge != hoverEdge || found != nil { hoverEdge = edge; needsDisplay = true }
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil), t = time(point)
        pointer = point
        moved = false; trimHandle = nil; downX = point.x; dragStart = nil; optionSplit = nil
        if event.modifierFlags.contains(.option), let (clip, offset) = offsets.last(where: { $0.1 <= t }) {
            optionSplit = (clip.id, t - offset)
        }
        if !event.modifierFlags.contains(.shift), let found = handle(at: point) {
            // Clicking a wall seeks to it; dragging moves it.
            var target = found
            if event.modifierFlags.contains(.option), target.grip.shared, target.grip.splitID == nil {
                // Left of the line chooses the trailing/left edge; right chooses leading/right.
                let leading = point.x >= x(found.offset + found.time)
                if let edge = target.grip.edges.first(where: { $0.leading == leading }) { target.grip.edges = [edge] }
            }
            trimHandle = target
            session?.selectedSplit = target.grip.splitID.map { .init(clip: target.clip, id: $0) }
            session?.seek(clip: found.clip, time: found.time)
            NSCursor.resizeLeftRight.set()
            return
        }
        if let (clip, time) = optionSplit {
            session?.insertSplit(clip: clip, at: time); toolTip = session?.splitNotice; optionSplit = nil
            return
        }
        // Shift-click extends the current selection to include the clicked piece (or point).
        if event.modifierFlags.contains(.shift), let session, let current = session.selectionSpan {
            let piece = span(at: point)
            let lo = min(current.start, piece?.start ?? t), hi = max(current.end, piece?.end ?? t)
            session.selectTimeRange(.init(lo, hi))
            needsDisplay = true
            return
        }
        dragStart = t
        if let span = span(at: point) {
            session?.select([span.reference], origin: "waveform")
            session?.seek(clip: span.reference.clip, time: t - span.offset)
        } else {
            session?.select([], origin: "waveform")
            if let (clip, offset) = offsets.last(where: { $0.1 <= t }) {
                session?.seek(clip: clip.id, time: t - offset)
                // Clicking a hand-cut range selects it, so it can be restored.
                if let cut = session?.manifest.edit.rangeCuts[clip.id]?.first(where: { $0.start <= t - offset && $0.end > t - offset }) { session?.selectRangeCut(clip: clip.id, cut) }
            }
        }
    }
    override func mouseDragged(with event: NSEvent) {
        moved = true
        let point = convert(event.locationInWindow, from: nil), t = time(point)
        if let wall = trimHandle {
            NSCursor.resizeLeftRight.set()
            session?.moveWall(clip: wall.clip, members: wall.grip.edges, from: wall.time, to: t - wall.offset, finished: false)
            hoverEdge = t
        } else if let dragStart, abs(point.x - downX) >= 3 { session?.selectTimeRange(.init(min(dragStart, t), max(dragStart, t))) }
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if moved, let wall = trimHandle { session?.moveWall(clip: wall.clip, members: wall.grip.edges, from: wall.time, to: time(point) - wall.offset, finished: true) }
        else if moved, let dragStart, abs(point.x - downX) >= 6 { zoom(to: dragStart, time(point)) }
        else if !moved, let (clip, time) = optionSplit { session?.insertSplit(clip: clip, at: time); toolTip = session?.splitNotice }
        optionSplit = nil
        dragStart = nil; trimHandle = nil
        updateCursor(point)
    }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateCursor(point)
        // Only touch hover state / tooltip when the piece under the pointer changes (avoids tooltip blinking and redraw churn).
        let span = span(at: point)
        guard span?.reference != session?.hoveredToken else { return }
        session?.hoveredToken = span?.reference
        toolTip = span.map { span in span.label + " · " + Studio.clock(span.start, tenths: true) + (session?.laterTake(for: span.reference).map { " · Later take at " + Studio.clock($0) } ?? "") }
    }
    override func mouseExited(with event: NSEvent) {
        if trimHandle == nil { NSCursor.arrow.set() }
        if let pointer { setNeedsDisplay(CGRect(x: pointer.x - 22, y: bodyRect.minY, width: 44, height: bodyRect.height)) }
        pointer = nil; hoveredWall = nil; session?.hoveredToken = nil
        if hoverEdge != nil { hoverEdge = nil; needsDisplay = true }
    }
    private func zoom(_ factor: Double, at point: NSPoint) {
        guard let session else { return }
        zoomAnimation?.invalidate(); zoomAnimation = nil
        zoomUntil = Date().addingTimeInterval(0.3)
        let anchor = time(point), ratio = point.x / max(1, bounds.width)
        session.waveformZoom = min(1000, max(1, session.waveformZoom * factor))
        session.waveformStart = max(0, min(total - total / session.waveformZoom, anchor - ratio * total / session.waveformZoom))
        preserveFollowIfVisible()
    }
    /// Fit the dragged range in view with a margin, animated so the zoom reads as a zoom.
    private func zoom(to a: Double, _ b: Double) {
        guard session != nil, total > 0 else { return }
        let lo = max(0, min(a, b)), hi = min(total, max(a, b))
        let span = max(0.3, (hi - lo) * 1.25)
        let targetZoom = min(1000, max(1, total / span))
        let visible = total / targetZoom
        let targetStart = max(0, min(total - visible, lo - (visible - (hi - lo)) / 2))
        let fromStart = start, fromEnd = start + visibleDuration, toEnd = targetStart + visible
        let began = Date(); zoomAnimation?.invalidate()
        zoomAnimation = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] timer in
            let keepRunning = MainActor.assumeIsolated {
                guard let self, let session = self.session else { return false }
                let p = min(1, Date().timeIntervalSince(began) / 0.18), e = 1 - pow(1 - p, 3)
                let s = fromStart + (targetStart - fromStart) * e, end = fromEnd + (toEnd - fromEnd) * e
                session.waveformZoom = min(1000, max(1, self.total / max(0.001, end - s)))
                session.waveformStart = s
                if p >= 1 { self.zoomAnimation = nil; self.preserveFollowIfVisible(); return false }
                return true
            }
            if !keepRunning { timer.invalidate() }
        }
    }
    private func preserveFollowIfVisible() {
        guard let session, session.followWaveform, let t = session.playheadJoined else { return }
        if t < start || t > start + visibleDuration { session.followWaveform = false }
    }
    override func magnify(with event: NSEvent) { zoom(max(0.2, 1 + event.magnification), at: convert(event.locationInWindow, from: nil)) }
    override func scrollWheel(with event: NSEvent) {
        // Vertical scroll (mouse wheel or two-finger) zooms at the cursor; horizontal or Shift-scroll pans.
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if event.modifierFlags.contains(.shift) || abs(dx) > abs(dy) {
            zoomAnimation?.invalidate(); zoomAnimation = nil
            session?.followWaveform = false
            let delta = abs(dx) > abs(dy) ? dx : dy
            let points = event.hasPreciseScrollingDeltas ? delta : delta * 12
            session?.waveformStart = max(0, min(total - visibleDuration, start - points / max(1, scale)))
        } else if dy != 0 {
            zoom(exp(dy * (event.hasPreciseScrollingDeltas ? 0.012 : 0.12)), at: convert(event.locationInWindow, from: nil))
        }
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, trimHandle != nil {
            session?.cancelWallDrag(); trimHandle = nil; hoveredWall = nil; hoverEdge = nil; moved = false; needsDisplay = true; return
        }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
            if event.modifierFlags.contains(.shift) { session?.redo() } else { session?.undo() }; return
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "b" where event.modifierFlags.intersection([.command, .control]).isEmpty: session?.splitAtPlayhead(); toolTip = session?.splitNotice
        case "x": session?.decideSelection(.cut)
        case "k" where event.modifierFlags.contains(.shift): session?.decideSelection(.keep)
        case "+", "=": zoom(1.5, at: .init(x: bounds.midX, y: 0))
        case "-": zoom(1 / 1.5, at: .init(x: bounds.midX, y: 0))
        case " ": session?.player.togglePlay()
        default: if event.keyCode == 51 { session?.decideSelection(.cut) } else { super.keyDown(with: event) }
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil), t = time(point)
        let insideRange = session?.selectedRange.map { $0.start <= t && $0.end >= t } ?? false
        if let span = span(at: point), !insideRange, session?.selectedTokens.contains(span.reference) != true {
            session?.select([span.reference], origin: "waveform")
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        contextSplit = offsets.last(where: { $0.1 <= t }).map { ($0.0.id, t - $0.1) }
        let split = NSMenuItem(title: "Split here", action: #selector(splitHere), keyEquivalent: ""); split.target = self
        split.isEnabled = session?.readOnly == false && contextSplit != nil; menu.addItem(split)
        let near = grips.filter { $0.grip.splitID != nil && abs(x($0.offset + $0.time) - point.x) <= 5 }.min { abs(x($0.offset + $0.time) - point.x) < abs(x($1.offset + $1.time) - point.x) }
        if let near, let id = near.grip.splitID { session?.selectedSplit = .init(clip: near.clip, id: id) }
        if session?.selectedSplit != nil {
            let remove = NSMenuItem(title: "Remove split", action: #selector(removeSplit), keyEquivalent: ""); remove.target = self; remove.isEnabled = session?.readOnly == false; menu.addItem(remove)
        }
        menu.addItem(.separator())
        for (title, selector) in [("Cut selection", #selector(cutSelected)), ("Restore selection", #selector(restoreSelected)), ("Play selection", #selector(playSelected)), ("Zoom to selection", #selector(zoomSelected)), ("Reset selected timings", #selector(resetSelected))] {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: ""); item.target = self; menu.addItem(item)
        }
        return menu
    }
    @objc private func splitHere() { if let (clip, time) = contextSplit { session?.insertSplit(clip: clip, at: time); toolTip = session?.splitNotice } }
    @objc private func removeSplit() { session?.removeSelectedSplit() }
    @objc private func cutSelected() { session?.decideSelection(.cut) }
    @objc private func restoreSelected() { session?.decideSelection(.keep) }
    @objc private func playSelected() { session?.playSelection() }
    @objc private func zoomSelected() { session?.zoomToSelection() }
    @objc private func resetSelected() { session?.resetTiming() }
}
