import AppKit
import SwiftUI
import SidebarModel

/// The sidebar's drop line (owner, 2026-12-13): while a row is dragged, one
/// thin line across the list at the exact place it will land, with a small
/// hollow circle at its left end. The rows from there on move down to make
/// room for it, on the sidebar's spring; with Reduce Motion nothing moves
/// and the line sits in the room the rows already leave between them.
enum SidebarDropLineMetrics {
    /// The line's weight: `SidebarInsertionLine`'s, the one a split's pane chips use.
    static let thickness: CGFloat = SidebarInsertionLine.thickness
    /// The circle at the line's left end, across its outside.
    static let ringDiameter: CGFloat = 7
    static let ringWeight: CGFloat = 1.5
    /// From the row highlight's edges in to the line's ends.
    static let inset: CGFloat = 2
    /// The room the rows open for the line: the rows under it move down by this.
    static let gap: CGFloat = 8
    /// How long the line and its room stay after a drag stops being aimed
    /// between two rows. A pointer that goes from one row's drop target to
    /// the next is aimed at nothing for a moment: without this the rows would
    /// close up and part again at every row.
    static let grace: TimeInterval = 0.09

    /// The room the rows open; none with Reduce Motion.
    static func gap(reduceMotion: Bool) -> CGFloat { reduceMotion ? 0 : gap }

    /// Where the line is in a list `width` wide, for the place whose rows
    /// start `indent` in (`SidebarMetrics.rowIndent`) and whose boundary is
    /// at `boundaryY`: centred in the room the rows opened, from the row
    /// highlight's left edge at that depth to its right edge.
    static func frame(boundaryY: CGFloat, indent: CGFloat, width: CGFloat, gap: CGFloat) -> NSRect {
        let left = SidebarMetrics.rowInset + indent + inset
        let right = width - SidebarMetrics.rowInset - inset
        return NSRect(x: left, y: boundaryY + gap / 2 - ringDiameter / 2, width: max(ringDiameter, right - left), height: ringDiameter)
    }
}

/// The line itself: a hollow circle, then the line to the list's right
/// edge, in the accent every drop area of the sidebar uses
/// (`SidebarInsertionLine`). It takes no click and is no drop target.
final class SidebarDropLineView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        // Over the rows, whichever the table adds after it.
        layer?.zPosition = 100
        isHidden = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsDisplay = true }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The circle's rectangle and the line's, in the view's bounds.
    static func parts(in bounds: NSRect) -> (ring: NSRect, line: NSRect) {
        let diameter = SidebarDropLineMetrics.ringDiameter, weight = SidebarDropLineMetrics.thickness
        let ring = NSRect(x: bounds.minX, y: bounds.midY - diameter / 2, width: diameter, height: diameter)
        let line = NSRect(x: ring.maxX, y: bounds.midY - weight / 2, width: max(0, bounds.maxX - ring.maxX), height: weight)
        return (ring, line)
    }

    override func draw(_ dirtyRect: NSRect) {
        let (ring, line) = Self.parts(in: bounds)
        let color = NSColor.controlAccentColor
        color.setFill()
        NSBezierPath(roundedRect: line, xRadius: line.height / 2, yRadius: line.height / 2).fill()
        let weight = SidebarDropLineMetrics.ringWeight
        let circle = NSBezierPath(ovalIn: ring.insetBy(dx: weight / 2, dy: weight / 2))
        circle.lineWidth = weight
        color.setStroke()
        circle.stroke()
    }
}

/// The sidebar's spring on a view that has just been put in a new place:
/// it starts from where it was drawn and settles where it is. The view's
/// frame is the new one from the start, so whatever is laid out against it
/// (a drop target, the next move) sees no in-between.
enum SidebarDropSpring {
    static let key = "darniDropLine"

    /// Stiffness and damping of `SpacePaging.Spring.click` for a mass of 1.
    static var parameters: (stiffness: CGFloat, damping: CGFloat) {
        let spring = SpacePaging.Spring.click
        let omega = 2 * Double.pi / spring.response
        return (CGFloat(omega * omega), CGFloat(2 * spring.dampingFraction * omega))
    }

    /// Moves `view` to `origin`. Animated: it is drawn from where it is
    /// drawn now (part of the way through an earlier move, if one is still
    /// running) to its new place.
    static func move(_ view: NSView, to origin: NSPoint, animated: Bool) {
        let old = view.frame.origin
        guard old != origin else {
            // Already there: a move still running goes on, unless this one is to be at once.
            if !animated { view.layer?.removeAnimation(forKey: key) }
            return
        }
        // Where an earlier move still has it, from the place it was going to.
        var inFlight = CGPoint.zero
        if let layer = view.layer, layer.animation(forKey: key) != nil, let shown = layer.presentation() {
            inFlight = CGPoint(x: shown.position.x - layer.position.x, y: shown.position.y - layer.position.y)
        }
        view.layer?.removeAnimation(forKey: key)
        view.setFrameOrigin(origin)
        guard animated, let layer = view.layer else { return }
        let from = NSPoint(x: old.x - origin.x + inFlight.x, y: old.y - origin.y + inFlight.y)
        guard abs(from.x) > 0.25 || abs(from.y) > 0.25 else { return }
        let animation = CASpringAnimation(keyPath: "position")
        let (stiffness, damping) = parameters
        animation.mass = 1
        animation.stiffness = stiffness
        animation.damping = damping
        animation.isAdditive = true
        animation.fromValue = NSValue(point: from)
        animation.toValue = NSValue(point: .zero)
        animation.duration = animation.settlingDuration
        layer.add(animation, forKey: key)
    }
}

// MARK: - The line and the room for it

extension SidebarListController {

    /// Reduce Motion as the list has it (`reduceMotionForTesting` first).
    var dropLineReduceMotion: Bool { reduceMotionForTesting ?? reduceMotion }

    /// A drag is over this window's sidebar: its own, another window's, or a link's.
    private var dragIsUnderWay: Bool { context.draggedItemID != nil || hostsAllRows }

    /// The drag's aim changed (a row's drop target, a section's end row or
    /// the list's own drop area wrote it). The line follows on the next turn
    /// of the main queue: one move for however many writes a turn has (a
    /// drop target that lets go and the next that takes over).
    func dropAimChanged() {
        guard isActive, !dropAimPending else { return }
        dropAimPending = true
        DispatchQueue.main.async { [weak self] in self?.applyDropAim() }
    }

    private func applyDropAim(afterGrace: Bool = false) {
        dropAimPending = false
        guard isActive else { return }
        dropAimGeneration += 1
        let line = currentDropLine()
        if line == nil, dropLine != nil, !afterGrace, dragIsUnderWay {
            let generation = dropAimGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + SidebarDropLineMetrics.grace) { [weak self] in
                guard let self, self.dropAimGeneration == generation else { return }
                self.applyDropAim(afterGrace: true)
            }
            return
        }
        guard line != dropLine else { return }
        let wasShown = dropLine != nil
        dropLine = line
        layoutDropLine(animated: true, lineMoves: wasShown)
    }

    /// The line for the drag's aim in the rows as they are. None once the
    /// drag is over, whatever a drop target that was never told it ended
    /// still says.
    private func currentDropLine() -> SidebarDropLine? {
        guard dragIsUnderWay, let aim = context.dropAim else { return nil }
        return SidebarDropLine.line(for: aim, in: rows)
    }

    /// The rows changed under a drag: the line is worked out again for the
    /// new list and everything is put in place at once.
    func rowsChangedUnderDropLine() {
        let line = currentDropLine()
        guard line != nil || dropLine != nil else { return }
        dropLine = line
        layoutDropLine(animated: false, lineMoves: false)
    }

    /// How far down the row at `index` is drawn to make room for the line.
    func dropGapOffset(forRowAt index: Int) -> CGFloat {
        guard let dropLine, dropLine.opensGap(beforeRowAt: index, in: rows) else { return 0 }
        return SidebarDropLineMetrics.gap(reduceMotion: dropLineReduceMotion)
    }

    /// Where the line is in the table, or nil when none is shown.
    var dropLineFrame: NSRect? { dropLine == nil || dropLineView.isHidden ? nil : dropLineView.frame }

    /// Puts the line at its place and each row on show at its offset.
    /// `lineMoves`: the line was already on show, so it glides to its new
    /// place; a line that appears is just there.
    func layoutDropLine(animated: Bool, lineMoves: Bool) {
        guard let table = tableView else { return }
        let moves = animated && !dropLineReduceMotion && table.window != nil
        table.enumerateAvailableRowViews { rowView, index in
            (rowView as? SidebarTableRowView)?.setGapOffset(dropGapOffset(forRowAt: index), animated: moves)
        }
        guard let dropLine, !rows.isEmpty, table.numberOfRows == rows.count else {
            dropLineView.layer?.removeAnimation(forKey: SidebarDropSpring.key)
            dropLineView.isHidden = true
            return
        }
        let boundaryY = dropLine.boundary < rows.count
            ? table.rect(ofRow: dropLine.boundary).minY
            : table.rect(ofRow: rows.count - 1).maxY
        let frame = SidebarDropLineMetrics.frame(
            boundaryY: boundaryY,
            indent: SidebarMetrics.rowIndent(depth: dropLine.depth, isMini: context.isMini),
            width: table.bounds.width,
            gap: SidebarDropLineMetrics.gap(reduceMotion: dropLineReduceMotion)
        )
        if dropLineView.superview !== table { table.addSubview(dropLineView) }
        let wasHidden = dropLineView.isHidden
        dropLineView.isHidden = false
        dropLineView.setFrameSize(frame.size)
        SidebarDropSpring.move(dropLineView, to: frame.origin, animated: moves && lineMoves && !wasHidden)
    }
}

// MARK: - The list's own drop area

@MainActor
extension SidebarListController {

    /// What a drag over the list carries, as the list's own drop area reads it.
    private enum OfferedDrag {
        /// Sidebar rows: the row under the pointer when the drag began.
        case rows(UUID)
        /// Links or files from a page or another app.
        case links
    }

    private func offered(_ sender: NSDraggingInfo) -> OfferedDrag? {
        let board = sender.draggingPasteboard
        let isSidebarDrag = SidebarDragPayload.isSidebarDrag(board)
        // The row comes from the model, as it does for a row's drop target; a sidebar drag
        // the model does not know is read from the drag (`SidebarDragPayload.load`).
        if let id = model.sidebarDragItem(offered: context.draggedItemID, carriesSidebarItem: isSidebarDrag)
            ?? (isSidebarDrag ? SidebarDragPayload.itemID(from: board) : nil) {
            return model.store.entry(withID: id) == nil ? nil : .rows(id)
        }
        return board.canReadObject(forClasses: [NSURL.self], options: nil) ? .links : nil
    }

    /// The aim of a drag at `point` of the table, by where the pointer is
    /// among the rows as they are laid out (`SidebarListDropArea`).
    func listDropAim(at point: NSPoint) -> SidebarDropAim? {
        guard let table = tableView, !rows.isEmpty, table.numberOfRows == rows.count else { return nil }
        let index = table.row(at: point)
        guard index >= 0 else {
            // Under the last row, not beside the list.
            guard point.y >= table.rect(ofRow: rows.count - 1).maxY else { return nil }
            return SidebarListDropArea.aim(over: nil, fraction: 0)
        }
        let rect = table.rect(ofRow: index)
        return SidebarListDropArea.aim(over: rows[index], fraction: Double((point.y - rect.minY) / max(rect.height, 1)))
    }

    private func aim(for sender: NSDraggingInfo, of drag: OfferedDrag) -> SidebarDropAim? {
        guard let table = tableView, let aim = listDropAim(at: table.convert(sender.draggingLocation, from: nil)) else { return nil }
        switch drag {
        case .rows(let id): return model.canDropDraggedRows(from: id, at: aim, in: spaceID) ? aim : nil
        case .links: return aim
        }
    }

    /// A drag is over a part of the list that is no row's drop target: the
    /// space header, the Today divider, New Tab, a row's margin, the room
    /// under the last row. From the list's scroll view and its plain rows.
    func listDragUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isActive, let drag = offered(sender) else {
            setListAim(nil)
            return []
        }
        // A drag from a page, another app or another window: the rows go live for it
        // (and that window's sidebar opens), as when it reaches a plain row.
        if context.draggedItemID == nil { noteExternalDrag(sender.draggingPasteboard) }
        guard let aim = aim(for: sender, of: drag) else {
            setListAim(nil)
            return []
        }
        guard case .rows = drag else {
            setListAim(aim)
            return .copy
        }
        // A pane chip's drag is off its own row here, as over any other row.
        model.splitPaneChipDragLeftRow()
        if context.listAim != aim { SidebarDropHaptics.enteredSectionEnd() }
        setListAim(aim)
        return .move
    }

    func listDragExited() {
        setListAim(nil)
    }

    func listDragPerform(_ sender: NSDraggingInfo) -> Bool {
        guard isActive, let drag = offered(sender), let aim = aim(for: sender, of: drag) else {
            setListAim(nil)
            return false
        }
        defer {
            // As a row's drop does: the drag is over, in every window.
            setListAim(nil)
            context.draggedBinding.wrappedValue = nil
            _ = SidebarGroupingDwell.isReady(over: nil)
            model.sidebarDragEnded()
        }
        switch drag {
        case .rows(let id):
            withAnimation(.easeInOut(duration: 0.15)) { model.dropDraggedRows(from: id, at: aim, in: spaceID) }
            SidebarDropHaptics.dropped(moved: true)
            return true
        case .links:
            let urls = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
            guard !urls.isEmpty else { return false }
            model.openDroppedURLs(urls, at: aim, in: spaceID)
            return true
        }
    }

    private func setListAim(_ aim: SidebarDropAim?) {
        guard context.listAim != aim else { return }
        context.setListAim(aim)
    }
}
