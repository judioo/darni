import AppKit
import SidebarModel
import UniformTypeIdentifiers

/// An area or element capture, shown where it was taken with its menu beside
/// it (Arc's result card, EASEL-CAPTURE §4.2; owner's report of 2026-12-07).
/// Until something is picked it is only here: "Save to Library", "Send To…"
/// and "New Easel" store it, Esc or a click elsewhere drops it.
struct PageCaptureResult: Identifiable {
    let id = UUID()
    /// The capture as it is now ("Edit" replaces it).
    var png: Data
    /// What the Library gets, once it is saved there (`isInLibrary`).
    let record: CaptureRecord
    /// Where it was taken, as a fraction of the page view (top-left origin).
    let region: CaptureRect
    let tabID: Tab.ID
    let window: SidebarWindowID?
    var isInLibrary = false
    /// A copy handed to Messages or Markup: the system's temporary folder
    /// keeps it, as those apps may still read it after the menu has gone.
    var handedOut = false
}

/// What the capture menu's toast says when a row could not do its part, in
/// Darni's words (as `CaptureFailure`'s: no error's own text is shown).
enum CaptureResultProblem {
    static let library = "The capture could not be saved to the Library"
    static let file = "The capture could not be saved"
    static let share = "The capture could not be shared"
}

/// The macOS share services the menu uses.
enum CaptureShareService: CaseIterable {
    /// "Send via iMessage…".
    case messages
    /// "Edit": Darni has no image editor of its own, so this is the system's
    /// Markup (the one Preview and Quick Look use), through the share service.
    case markup

    var name: NSSharingService.Name {
        switch self {
        case .messages: return .composeMessage
        case .markup: return NSSharingService.Name("com.apple.MarkupUI.Markup")
        }
    }
}

/// Hands a capture file to a share service. Tests replace it.
protocol CaptureSharing: AnyObject {
    func isAvailable(_ service: CaptureShareService) -> Bool
    /// False when the service would not take the file. `completion` gets what
    /// the service gave back (Markup's edited picture), or nil when it failed.
    func perform(_ service: CaptureShareService, file: URL, window: NSWindow?, completion: @escaping ([Any]?) -> Void) -> Bool
}

/// Chooses where "Save…" writes. Tests replace it.
protocol CaptureDestinationChoosing: AnyObject {
    func chooseDestination(suggestedName: String, in window: NSWindow?, completion: @escaping (URL?) -> Void)
}

final class SystemCaptureSharing: NSObject, CaptureSharing {
    private var running: [ObjectIdentifier: (delegate: ShareDelegate, service: NSSharingService)] = [:]

    func isAvailable(_ service: CaptureShareService) -> Bool {
        NSSharingService(named: service.name) != nil
    }

    func perform(_ service: CaptureShareService, file: URL, window: NSWindow?, completion: @escaping ([Any]?) -> Void) -> Bool {
        guard let sharing = NSSharingService(named: service.name), sharing.canPerform(withItems: [file]) else { return false }
        let key = ObjectIdentifier(sharing)
        let delegate = ShareDelegate(window: window) { [weak self] items in
            self?.running[key] = nil
            completion(items)
        }
        running[key] = (delegate, sharing)
        sharing.delegate = delegate
        sharing.perform(withItems: [file])
        return true
    }

    private final class ShareDelegate: NSObject, NSSharingServiceDelegate {
        weak var window: NSWindow?
        let done: ([Any]?) -> Void

        init(window: NSWindow?, done: @escaping ([Any]?) -> Void) {
            self.window = window
            self.done = done
        }

        func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) { done(items) }
        func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) { done(nil) }
        func sharingService(_ sharingService: NSSharingService, sourceWindowForShareItems items: [Any],
                            sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
            window
        }
    }
}

/// The macOS save panel, as a sheet on the capture's window. There is no
/// Darni-styled file panel; every save in Darni uses this one.
final class SavePanelCaptureChooser: CaptureDestinationChoosing {
    func chooseDestination(suggestedName: String, in window: NSWindow?, completion: @escaping (URL?) -> Void) {
        let panel = NSSavePanel()
        panel.title = "Save Capture"
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        if let window, window.isVisible {
            panel.beginSheetModal(for: window) { completion($0 == .OK ? panel.url : nil) }
        } else {
            completion(panel.runModal() == .OK ? panel.url : nil)
        }
    }
}

extension BrowserViewModel {

    /// The area or element capture is done: show it in place with its menu.
    func showCaptureResult(_ png: Data, from tab: Tab, engine: any WebEngine, detail: CaptureDetail,
                           region: CaptureRect, window: SidebarWindowID?) {
        dismissCaptureResult()
        let record = CaptureRecord(
            sourceURL: engine.currentURL ?? tab.url,
            sourceTitle: engine.pageTitle ?? tab.title,
            scope: .visible,
            detail: detail
        )
        pageCaptureResult = PageCaptureResult(png: png, record: record, region: region, tabID: tab.id, window: window)
    }

    /// Esc, a click beside the capture, or the tab no longer shown. A capture
    /// not saved anywhere goes with it.
    func dismissCaptureResult() {
        guard let result = pageCaptureResult else { return }
        pageCaptureResult = nil
        if !result.handedOut { try? FileManager.default.removeItem(at: captureShareFolder(result)) }
    }

    /// Browser window `window` draws the capture: the window it was taken in,
    /// while it still shows that tab.
    func captureResultShows(_ result: PageCaptureResult, in window: SidebarWindowID) -> Bool {
        (result.window.map { $0 == window } ?? true) && selectedTab(in: window)?.id == result.tabID
    }

    /// The window's shown tab changed: a capture of another page goes.
    func dismissCaptureResultIfTabLeft(in window: SidebarWindowID?) {
        guard let result = pageCaptureResult, result.window == window,
              selectedTab(in: window)?.id != result.tabID else { return }
        dismissCaptureResult()
    }

    /// Rows this Mac cannot do. Save to Library always shows: the Library's Media page holds captures.
    var captureResultHiddenActions: Set<CaptureResultAction> {
        var hidden: Set<CaptureResultAction> = []
        if !captureSharing.isAvailable(.messages) { hidden.insert(.sendViaMessages) }
        if !captureSharing.isAvailable(.markup) { hidden.insert(.edit) }
        return hidden
    }

    func performCaptureResultAction(_ action: CaptureResultAction) {
        guard pageCaptureResult != nil else { return }
        switch action {
        case .saveToLibrary:
            guard storeCaptureResult() != nil else { return }
            showToast("Saved to Library", systemImage: "photo.on.rectangle")
            dismissCaptureResult()
        case .copy:
            copyCaptureResult()
        case .save:
            saveCaptureResultToFile()
        case .sendViaMessages:
            shareCaptureResult(.messages)
        case .edit:
            shareCaptureResult(.markup)
        case .retake:
            retakeCapture()
        case .newEasel:
            guard let record = storeCaptureResult() else { return }
            dismissCaptureResult()
            insertCaptureIntoNewEasel(record)
        }
    }

    /// Into the Library's Media, once: what Easels hold is a Library capture.
    @discardableResult
    func storeCaptureResult() -> CaptureRecord? {
        guard var result = pageCaptureResult else { return nil }
        if result.isInLibrary { return result.record }
        do {
            try captureFileStore.savePNG(result.png, for: result.record)
        } catch {
            showCaptureProblem(CaptureResultProblem.library)
            return nil
        }
        store.addCapture(result.record)
        result.isInLibrary = true
        pageCaptureResult = result
        return result.record
    }

    func copyCaptureResult() {
        guard let result = pageCaptureResult else { return }
        writeCapture(png: result.png, to: capturePasteboard)
        showToast("Copied", systemImage: "doc.on.doc")
        dismissCaptureResult()
    }

    func saveCaptureResultToFile() {
        guard let result = pageCaptureResult else { return }
        let name = CaptureFileName.suggested(title: result.record.sourceTitle, date: result.record.createdAt)
        captureDestinationChooser.chooseDestination(suggestedName: name, in: captureResultWindow(result)) { [weak self] url in
            guard let self, let url, let current = self.pageCaptureResult, current.id == result.id else { return }
            do {
                try current.png.write(to: url, options: .atomic)
                self.dismissCaptureResult()
            } catch {
                self.showCaptureProblem(CaptureResultProblem.file)
            }
        }
    }

    /// "Send via iMessage…" and "Edit": a copy of the PNG in a folder of its
    /// own, handed to the service. Markup's edited picture replaces the capture.
    func shareCaptureResult(_ service: CaptureShareService) {
        guard var result = pageCaptureResult else { return }
        let folder = captureShareFolder(result)
        let file = folder.appendingPathComponent(CaptureFileName.suggested(title: result.record.sourceTitle, date: result.record.createdAt))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try result.png.write(to: file, options: .atomic)
        } catch {
            showCaptureProblem(CaptureResultProblem.share)
            return
        }
        let started = captureSharing.perform(service, file: file, window: captureResultWindow(result)) { [weak self] items in
            guard service == .markup, let self, let items else { return }
            self.applyEditedCapture(items: items, file: file, handedOut: result.png, resultID: result.id)
        }
        guard started else {
            showToast(service == .messages ? "Messages can't send this capture" : "Markup is not available",
                      systemImage: "exclamationmark.triangle")
            return
        }
        result.handedOut = true
        pageCaptureResult = result
        if service == .messages { dismissCaptureResult() }
    }

    /// Markup's answer: a picture or a file, an item provider holding one,
    /// or nothing new (it saved over the file it was given). A file still
    /// holding what was handed out is no edit.
    func applyEditedCapture(items: [Any], file: URL, handedOut: Data, resultID: PageCaptureResult.ID) {
        let fromFile = { (try? Data(contentsOf: file)).flatMap { $0 == handedOut ? nil : Self.pngData(from: $0) } }
        if let edited = items.lazy.compactMap(Self.pngData(from:)).first {
            return replaceCapture(with: edited, resultID: resultID)
        }
        let providers = items.compactMap { ($0 as? NSExtensionItem)?.attachments }.joined()
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) else {
            return replaceCapture(with: fromFile(), resultID: resultID)
        }
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
            DispatchQueue.main.async { [weak self] in
                self?.replaceCapture(with: data.flatMap(Self.pngData(from:)) ?? fromFile(), resultID: resultID)
            }
        }
    }

    private func replaceCapture(with edited: Data?, resultID: PageCaptureResult.ID) {
        guard let edited, var result = pageCaptureResult, result.id == resultID, edited != result.png else { return }
        result.png = edited
        pageCaptureResult = result
        if result.isInLibrary { try? captureFileStore.savePNG(edited, for: result.record) }
    }

    /// Retake: the same tab's drag-or-click overlay again.
    func retakeCapture() {
        guard let result = pageCaptureResult else { return }
        dismissCaptureResult()
        guard selectedTab(in: result.window)?.id == result.tabID else { return }
        beginPageCapture(in: result.window)
    }

    // MARK: Send To…

    /// The Easels (not notes) and spaces whose names match what was typed.
    func captureSendTargets(matching query: String) -> [CaptureSendTarget] {
        let easels = store.allEaselRefs().compactMap { ref -> (documentID: UUID, title: String)? in
            guard let document = easelStore.document(id: ref.easelDocumentID), document.kind == .easel else { return nil }
            return (document.id, document.title)
        }
        return CaptureSendSearch.targets(query: query, easels: easels, spaces: store.spaces.map { ($0.id, $0.name) })
    }

    /// An Easel gets the capture as a picture; a space gets a new Easel
    /// holding it. Darni stays on the page, and a toast says where it went.
    func sendCaptureResult(to target: CaptureSendTarget) {
        guard let record = storeCaptureResult() else { return }
        switch target {
        case .easel(let documentID, let title):
            guard easelStore.document(id: documentID) != nil else { return }
            insertCapture(record, intoEasel: documentID, select: false)
            showToast("Sent to \(title)", systemImage: "scribble.variable")
        case .space(let spaceID, let name):
            guard store.space(withID: spaceID) != nil else { return }
            guard let ref = createEasel(title: record.sourceTitle.isEmpty ? "Untitled Easel" : record.sourceTitle,
                                        in: spaceID, select: false) else { return }
            insertCapture(record, intoEasel: ref.easelDocumentID, select: false)
            showToast("Sent to \(name)", systemImage: "square.stack")
        }
        dismissCaptureResult()
    }

    // MARK: Helpers

    private func captureResultWindow(_ result: PageCaptureResult) -> NSWindow? {
        (result.window ?? store.keyWindowID).flatMap(openBrowserWindow)
    }

    /// One folder per capture, for share services (`CaptureShareFolders`).
    func captureShareFolder(_ result: PageCaptureResult) -> URL {
        CaptureShareFolders.folder(for: result.id, root: captureShareRoot)
    }

    /// Copies handed out a day ago or more go: at launch off the main
    /// thread, at quit before it returns (`waiting`).
    func sweepCaptureShareFolders(waiting: Bool) {
        let root = captureShareRoot, now = captureClock()
        let sweep = { _ = CaptureShareFolders.sweep(root: root, now: now) }
        if waiting { sweep() } else { DispatchQueue.global(qos: .utility).async(execute: sweep) }
    }

    /// PNG bytes from what a share service returns.
    static func pngData(from item: Any) -> Data? {
        switch item {
        case let image as NSImage:
            return image.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(CaptureImaging.png)
        case let url as URL where url.isFileURL:
            return (try? Data(contentsOf: url)).flatMap(pngData(from:))
        case let data as Data:
            return CaptureImaging.cgImage(data).flatMap(CaptureImaging.png)
        default:
            return nil
        }
    }
}
