import AppKit
import SwiftUI
import SidebarModel

extension BrowserViewModel {

    var easelDocumentStore: EaselDocumentStore { easelStore }
    var easelRevision: Int { easelMutationRevision }

    func easelTitle(for ref: SidebarEaselRef) -> String {
        easelStore.document(id: ref.easelDocumentID)?.title ?? "Easel"
    }

    func easelDocument(forSidebarItem id: UUID) -> EaselDocument? {
        guard let ref = store.easelRef(withSidebarID: id) else { return nil }
        return easelStore.document(id: ref.easelDocumentID)
    }

    func updateEaselDocument(_ document: EaselDocument) {
        easelStore.save(document)
        easelMutationRevision &+= 1
    }

    /// A new Easel or note in `spaceID` (the active space when nil), shown
    /// unless `select` is false (the capture menu's Send To a space).
    @discardableResult
    func createEasel(title: String = "Untitled Easel", note: Bool = false, in spaceID: Space.ID? = nil,
                     select: Bool = true) -> SidebarEaselRef? {
        let document = note
            ? EaselDocumentOps.noteDocument(title: title)
            : EaselDocumentOps.emptyEasel(title: title)
        easelStore.create(document)
        let ref = store.addEaselSidebarItem(documentID: document.id, spaceID: spaceID)
        if select { store.selectEasel(ref.id) }
        easelMutationRevision &+= 1
        return ref
    }

    func selectEasel(_ sidebarItemID: UUID) {
        closeLibrary()
        store.selectEasel(sidebarItemID)
    }

    func renameEasel(documentID: UUID, title: String) {
        easelStore.renameDocument(id: documentID, title: title)
        easelMutationRevision &+= 1
    }

    func deleteEaselSidebarItem(_ sidebarItemID: UUID) {
        store.removeEaselSidebarItem(sidebarItemID)
        loadSelectedIfNeeded()
    }

    func deleteEaselDocument(_ documentID: UUID) {
        easelStore.deleteDocument(id: documentID, sidebar: store)
        easelMutationRevision &+= 1
        loadSelectedIfNeeded()
    }

    func captureThumbnail(_ captureID: UUID) -> NSImage? {
        guard let record = store.capture(withID: captureID),
              let data = captureFileStore.loadPNG(for: record) else { return nil }
        return NSImage(data: data)
    }

    /// Capture Full Page and Capture Visible Area. On the main actor: it reads and changes the
    /// model on both sides of the engine's answer. Without it the function ran on a concurrency
    /// thread (this class has no actor), and so did everything after the `await`.
    @MainActor
    func performCapture(scope: CaptureScope) async {
        guard let tab = store.selectedTab else { return }
        let engine = engineHost.engine(for: tab, profileID: profileID(for: tab))
        do {
            let png = try await engine.captureSnapshot(scope: scope)
            let record = CaptureRecord(
                sourceURL: engine.currentURL ?? tab.url,
                sourceTitle: engine.pageTitle ?? tab.title,
                scope: scope
            )
            try captureFileStore.savePNG(png, for: record)
            store.addCapture(record)
            lastCapturePreview = record
            isCapturePreviewPresented = true
        } catch {
            captureFailed(error, scope: scope)
        }
    }

    /// A capture that was not made: a toast that says why, in Darni's words.
    func captureFailed(_ error: Error, scope: CaptureScope) {
        showCaptureProblem(CaptureFailure(error).message(scope: scope))
    }

    func showCaptureProblem(_ message: String) {
        showToast(message, systemImage: "exclamationmark.triangle")
    }

    /// The Library's Copy: the same types as the capture menu's (`writeCapture`).
    func copyCaptureToClipboard(_ record: CaptureRecord) {
        guard let data = captureFileStore.loadPNG(for: record) else { return }
        writeCapture(png: data, to: capturePasteboard)
    }

    /// Copy, wherever a capture is copied from: one item with the PNG and a
    /// TIFF of it, so it pastes the same way into every app.
    func writeCapture(png: Data, to pasteboard: NSPasteboard) {
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        if let tiff = NSImage(data: png)?.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    func deleteCapture(_ record: CaptureRecord) {
        captureFileStore.deletePNG(for: record)
        store.removeCapture(id: record.id)
    }

    /// `select: false` leaves the window where it is (the capture menu's Send To…).
    func insertCapture(_ record: CaptureRecord, intoEasel documentID: UUID, select: Bool = true) {
        guard var document = easelStore.document(id: documentID) else { return }
        let block = EaselBlock(
            frame: EaselFrame(x: 80, y: 80, width: 320, height: 240),
            payload: .image(captureID: record.id)
        )
        EaselDocumentOps.insertBlock(block, in: &document)
        easelStore.save(document)
        easelMutationRevision &+= 1
        if select, let ref = store.easelRef(forDocumentID: documentID) {
            store.selectEasel(ref.id)
        }
    }

    func insertCaptureIntoNewEasel(_ record: CaptureRecord) {
        guard let ref = createEasel(title: record.sourceTitle) else { return }
        insertCapture(record, intoEasel: ref.easelDocumentID)
    }
}
