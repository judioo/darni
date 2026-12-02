import AppKit
import SwiftUI
import XCTest
@testable import ReArc
@testable import SidebarModel

/// A drag offered to views directly, as AppKit offers one: no drag session,
/// no pointer, no screen. The pasteboard is a private one.
final class OfferedDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    var draggingLocation: NSPoint
    private weak var window: NSWindow?
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    /// SwiftUI's drop view reads the last answer it gave from AppKit's own dragging info.
    var lastOperation: NSDragOperation = []

    init(pasteboard: NSPasteboard, location: NSPoint, window: NSWindow) {
        draggingPasteboard = pasteboard
        draggingLocation = location
        self.window = window
    }

    @objc(_lastDragDestinationOperation) func lastDragDestinationOperation() -> UInt { lastOperation.rawValue }
    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.move, .copy, .generic] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1123 }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [],
        for view: NSView?,
        classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}

/// One window's sidebar, with the drag as `BrowserView` gives it to its sidebar.
struct WindowSidebar: View {
    let model: BrowserViewModel
    let window: SidebarWindowID

    var body: some View {
        SidebarView(model: model, draggedItemID: model.sidebarDragBinding(in: window))
            .environment(\.sidebarWindow, window)
            .environment(\.themeChrome, ThemeChromeColors(theme: .default, dark: false))
            .frame(width: 228, height: 700)
    }
}

/// Where in a row a drag is let go: its upper part is before it.
enum SidebarDropPart { case before, middle, after }

/// The sidebar's real drop targets driven with no screen: AppKit's dragging
/// calls on the views SwiftUI's `onDrop` and the plain rows register, for
/// sidebars laid out off screen, with a private pasteboard that holds what
/// a sidebar drag holds. Used by `CrossWindowDragTests` and `SidebarMultiDragShellTests`.
@MainActor
protocol SidebarDropHarness: XCTestCase {
    /// Released in the test's tearDown.
    var pasteboards: [NSPasteboard] { get set }
}

extension SidebarDropHarness {
    /// What a sidebar drag puts on the pasteboard: the row's id as text and
    /// as the sidebar's own type (read from the drag the owner made).
    func sidebarDrag(of id: UUID, privateType: Bool = true) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("rearc-xwindow-\(UUID().uuidString)"))
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(id.uuidString, forType: .string)
        if privateType { item.setData(Data(id.uuidString.utf8), forType: SidebarDragPayload.pasteboardType) }
        board.writeObjects([item])
        pasteboards.append(board)
        return board
    }

    func settle(_ view: NSView) { Build1164TestSupport.settle(view) }

    /// Whether a view registered for drags takes one with `board`'s types.
    /// SwiftUI's drop view registers for any data; a plain row for text and links.
    func takes(_ view: NSView, _ board: NSPasteboard) -> Bool {
        let registered = Set(view.registeredDraggedTypes.map(\.rawValue))
        if registered.contains("public.data") || registered.contains("public.item") { return !registered.isEmpty }
        return !registered.isDisjoint(with: (board.types ?? []).map(\.rawValue))
    }

    /// The view AppKit offers a drag at `point` (window coordinates): the
    /// frontmost, deepest one registered for what the drag carries.
    func destination(in view: NSView, at point: NSPoint, for board: NSPasteboard) -> NSView? {
        guard !view.isHidden, view.convert(view.bounds, to: nil).contains(point) else { return nil }
        for sub in view.subviews.reversed() {
            if let hit = destination(in: sub, at: point, for: board) { return hit }
        }
        return takes(view, board) ? view : nil
    }

    func list(in host: NSView, space: Space.ID) throws -> (table: NSTableView, controller: SidebarListController) {
        let tables = Build1164TestSupport.subviews(of: host).compactMap { $0 as? NSTableView }
        let table = try XCTUnwrap(tables.first { ($0.dataSource as? SidebarListController)?.spaceID == space }, "no list for the space")
        return (table, try XCTUnwrap(table.dataSource as? SidebarListController))
    }

    /// A row's frame in its window.
    func frame(of row: SidebarListRow.ID, in host: NSView, space: Space.ID) throws -> NSRect {
        let (table, controller) = try list(in: host, space: space)
        let index = try XCTUnwrap(controller.rows.firstIndex { $0.id == row }, "no row \(row)")
        return table.convert(table.rect(ofRow: index), to: nil)
    }


    /// A point of a frame in window coordinates, where y grows upward: a row's upper part is before it.
    func point(_ part: SidebarDropPart, of rect: NSRect) -> NSPoint {
        let fraction: CGFloat = part == .before ? 0.8 : part == .middle ? 0.5 : 0.2
        return NSPoint(x: rect.midX, y: rect.minY + rect.height * fraction)
    }

    /// The pointer of a drag arrives at `point`: the view there is offered it.
    @discardableResult
    func enter(_ board: NSPasteboard, at point: NSPoint, host: NSView, window: NSWindow) throws -> NSDragOperation {
        let drag = OfferedDrag(pasteboard: board, location: point, window: window)
        let operation = try XCTUnwrap(destination(in: host, at: point, for: board), "nothing takes a drag at \(point)").draggingEntered(drag)
        settle(host)
        return operation
    }

    /// The pointer moves over `point` and the button comes up there.
    func drop(_ board: NSPasteboard, at point: NSPoint, host: NSView, window: NSWindow) throws -> (operation: NSDragOperation, performed: Bool) {
        let drag = OfferedDrag(pasteboard: board, location: point, window: window)
        let target = try XCTUnwrap(destination(in: host, at: point, for: board), "nothing takes a drag at \(point)")
        var operation = target.draggingEntered(drag)
        for _ in 0 ..< 2 {
            drag.lastOperation = operation
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            operation = target.draggingUpdated(drag)
        }
        guard !operation.isEmpty, target.prepareForDragOperation(drag) else {
            target.draggingExited(drag)
            settle(host)
            return (operation, false)
        }
        let performed = target.performDragOperation(drag)
        target.concludeDragOperation(drag)
        settle(host)
        return (operation, performed)
    }

    /// The SwiftUI drop targets of a hosted sidebar that lie wholly above or below its list.
    func targets(in host: NSView, space: Space.ID, above: Bool) throws -> [NSRect] {
        let scroll = try XCTUnwrap(try list(in: host, space: space).table.enclosingScrollView)
        let listFrame = scroll.convert(scroll.bounds, to: nil)
        let bounds = host.convert(host.bounds, to: nil)
        return Build1164TestSupport.subviews(of: host)
            .filter { $0.registeredDraggedTypes.map(\.rawValue).contains("public.data") && !$0.isHidden && !$0.isDescendant(of: scroll) }
            .map { $0.convert($0.bounds, to: nil) }
            .filter { bounds.contains($0) && $0.width > 1 && $0.height > 1 && (above ? $0.minY >= listFrame.maxY - 1 : $0.maxY <= listFrame.minY + 1) }
            .sorted { $0.minX < $1.minX }
    }

    /// The row's SwiftUI drop target, live under a drag that has just come over a plain row.
    func liveTarget(_ board: NSPasteboard, at point: NSPoint, host: NSView, window: NSWindow) throws -> NSView {
        _ = try XCTUnwrap(destination(in: host, at: point, for: board)).draggingEntered(OfferedDrag(pasteboard: board, location: point, window: window))
        // The rows stay live for a drag from outside only while a button is down: no long wait.
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let target = try XCTUnwrap(destination(in: host, at: point, for: board))
        XCTAssertFalse(target is SidebarPlainRowCell, "the row's SwiftUI drop target is under the drag")
        return target
    }

    /// What a drag of several rows puts on the pasteboard
    /// (`SidebarMultiDrag`): the row under the pointer first, as one row's
    /// drag holds it, then each other row as the sidebar's own type only.
    func sidebarDrag(of ids: [UUID]) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("rearc-multidrag-\(UUID().uuidString)"))
        board.clearContents()
        let first = NSPasteboardItem()
        first.setString(ids[0].uuidString, forType: .string)
        first.setData(Data(ids[0].uuidString.utf8), forType: SidebarDragPayload.pasteboardType)
        board.writeObjects([first] + ids.dropFirst().map { SidebarDragPayload.pasteboardItem(for: $0) })
        pasteboards.append(board)
        return board
    }
}
