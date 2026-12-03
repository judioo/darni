import AppKit
import SidebarModel

/// Finder's drag of several selected rows (owner, 2026-12-02, screen
/// recording of Finder's list view): each row's picture leaves its own place
/// and they fly together under the pointer into one stack, with the red
/// count bubble. Two rows apart come together as one item.
///
/// That is AppKit's own drag of several items: one `NSDraggingItem` per
/// row, each starting at its row's frame with the row as drawn, in a
/// `.stack` formation. AppKit animates them into the formation and draws
/// the count from the session's items. SwiftUI's `onDrag` makes a session
/// of one item; the sidebar's hosting views add the other rows to it as it
/// begins (`SidebarCountingHostingView.beginDraggingSession`), so the drag
/// stays SwiftUI's own (its end, its drop targets) and only its picture
/// grows.
enum SidebarMultiDragLayout {
    /// `.stack`: the rows lie on top of each other with a small offset,
    /// edges aligned, the dragged row on top: one item, as Finder's list
    /// view draws a drag of rows. `.pile` turns each picture a little at
    /// random, which suits icons more than full-width rows; `.list` keeps
    /// them apart and never brings two rows together.
    static let formation: NSDraggingFormation = .stack

    struct Item: Equatable {
        let id: UUID
        /// Where the row's picture starts, in the drag's source view.
        let frame: CGRect
        /// The row under the pointer: SwiftUI's own item, on top of the stack.
        let isLeader: Bool
    }

    /// The items of a drag that carries `ids` (sidebar order), begun on
    /// `leader` whose picture is at `leaderFrame`: the leader first (the
    /// pasteboard's first item is the dragged row, as for one row), then
    /// the others in sidebar order. Each starts at its own row
    /// (`rowFrames`); a row the list has not laid out starts at the
    /// leader's. Empty for one row: the drag stays SwiftUI's as it was.
    static func items(carrying ids: [UUID], leader: UUID, leaderFrame: CGRect, rowFrames: [UUID: CGRect]) -> [Item] {
        guard ids.count > 1, ids.contains(leader) else { return [] }
        return [Item(id: leader, frame: leaderFrame, isLeader: true)]
            + ids.filter { $0 != leader }.map { Item(id: $0, frame: rowFrames[$0] ?? leaderFrame, isLeader: false) }
    }
}

/// A row's picture as it is drawn on screen, for its drag item.
enum SidebarRowSnapshot {
    /// The view's layers rendered as they are (fills, the selection's grey,
    /// icon and title); nil for a view with no size or no layer.
    static func image(of view: NSView) -> NSImage? {
        let size = view.bounds.size
        guard size.width >= 1, size.height >= 1, let layer = view.layer else { return nil }
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        // A layer draws with its origin at the top when its geometry is
        // flipped (a flipped view's); the bitmap's is at the bottom.
        if layer.contentsAreFlipped() {
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
        }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.render(in: context)
        }
        guard let image = context.makeImage() else { return nil }
        return NSImage(cgImage: image, size: size)
    }
}

extension SidebarDragPayload {
    /// The pasteboard item of a row a drag carries besides the one under the
    /// pointer: the sidebar's own type only, so a page or another app takes
    /// no row ids as text (the first item is SwiftUI's, as for one row).
    static func pasteboardItem(for id: UUID) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setData(Data(id.uuidString.utf8), forType: pasteboardType)
        return item
    }
}

extension SidebarListController {

    /// The items a drag beginning in `host` (a row's hosting view in this
    /// list) is made of, when it carries several rows: SwiftUI's own item
    /// for the row under the pointer, then one per other row, each at its
    /// row's place with its picture. Nil for a drag of one row, or one this
    /// list did not begin: SwiftUI's items go as they are.
    func multiDragItems(in host: NSView, original: [NSDraggingItem]) -> [NSDraggingItem]? {
        guard original.count == 1, let leaderItem = original.first, let drag = model.sidebarDrag, drag.carriesSeveral,
              drag.began(in: context.window), let table = tableView, host.isDescendant(of: table) else { return nil }
        let carried = Set(drag.itemIDs)
        var frames: [UUID: CGRect] = [:]
        var images: [UUID: NSImage] = [:]
        for (index, row) in rows.enumerated() {
            guard case .item(let item, _) = row, carried.contains(item.id), index < table.numberOfRows else { continue }
            frames[item.id] = host.convert(table.rect(ofRow: index), from: table)
            if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false), let image = SidebarRowSnapshot.image(of: cell) {
                images[item.id] = image
            }
        }
        let plan = SidebarMultiDragLayout.items(carrying: drag.itemIDs, leader: drag.itemID,
                                                leaderFrame: leaderItem.draggingFrame, rowFrames: frames)
        guard !plan.isEmpty else { return nil }
        // A row with no picture of its own (scrolled out of the list) shows the dragged row's.
        let fallback = images[drag.itemID] ?? leaderItem.imageComponents?.first?.contents as? NSImage
        return plan.map { item in
            if item.isLeader { return leaderItem }
            let dragging = NSDraggingItem(pasteboardWriter: SidebarDragPayload.pasteboardItem(for: item.id))
            dragging.setDraggingFrame(item.frame, contents: images[item.id] ?? fallback)
            return dragging
        }
    }

    // MARK: ⌃⇧-click

    /// ⌃⇧-click on this list's rows while the window has a selection
    /// (`BrowserViewModel.handleControlShiftClick`): taken before the row's
    /// SwiftUI menu sees it, since ⌃-click is a right-click on the Mac.
    /// True: the event is taken and goes no further.
    func takesControlShiftClick(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown, isActive,
              event.modifierFlags.intersection([.shift, .command, .option, .control]) == [.control, .shift],
              let table = tableView, let window = table.window, event.window === window,
              model.store.multiSelection(in: context.window)?.spaceID == spaceID else { return false }
        // The list must be what is under the pointer: not a popover, a pager's other page or the card.
        guard let content = window.contentView,
              let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
              hit.isDescendant(of: table) else { return false }
        let index = table.row(at: table.convert(event.locationInWindow, from: nil))
        var id: UUID?
        if rows.indices.contains(index), case .item(let item, _) = rows[index] { id = item.id }
        return model.handleControlShiftClick(on: id, in: context.window)
    }
}
