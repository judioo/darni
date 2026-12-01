import AppKit
import SidebarModel

/// The engine side of the extensions toolbar (Chromium ABI 1.33). WebKit
/// has none, and the toolbar stays hidden there.
protocol ExtensionToolbarBackend: AnyObject {
    /// Asks for the tab's actions; the answer arrives through `setActions`.
    func refreshActions(for engine: any WebEngine, scale: CGFloat)
    /// A toolbar click: runs the action, or opens its popup under `anchor`.
    func runAction(_ extensionID: String, for engine: any WebEngine, anchor: NSView?)
    /// The window's page changed: a popup for another tab closes.
    func selectedEngineChanged(_ engine: (any WebEngine)?)
}

/// Arc-style extensions: pinned actions beside the URL field, everything
/// else in the extensions menu, popups under the clicked button. Actions are
/// per tab (chrome.action per-tab state), so they are kept per engine.
@Observable
final class ExtensionsController {
    static let webStoreURL = URL(string: "https://chromewebstore.google.com/")!

    /// The engine has toolbar actions (Chromium ABI 1.33 `extension_actions`).
    var isAvailable = false
    private(set) var actionsByEngine: [ObjectIdentifier: [ExtensionActionItem]] = [:]
    private(set) var pins: ExtensionPins
    /// Extensions whose new windows open as tabs in the space on screen.
    private(set) var windowsAsTabs: ExtensionWindowsAsTabs
    /// The extension whose popup is open (its button stays highlighted).
    var openPopupExtensionID: String?
    /// The page the open popup was opened for. Its button is highlighted in
    /// that page's toolbar only: a private window and a browser window show
    /// the same pins. Nil: the backend does not say (every toolbar shows it).
    var openPopupEngine: ObjectIdentifier?
    /// Each window's extension side panel (`isOpen` for a button highlight).
    let sidePanels = ExtensionSidePanelController()
    @ObservationIgnored weak var backend: ExtensionToolbarBackend?
    /// Pins and Open New Windows as Tabs live here (a scratch suite in the self-test).
    @ObservationIgnored var defaults: UserDefaults {
        didSet {
            pins = ExtensionPins.load(from: defaults)
            windowsAsTabs = ExtensionWindowsAsTabs.load(from: defaults)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        pins = ExtensionPins.load(from: defaults)
        windowsAsTabs = ExtensionWindowsAsTabs.load(from: defaults)
    }

    func actions(for engine: (any WebEngine)?) -> [ExtensionActionItem] {
        guard let engine else { return [] }
        return actionsByEngine[ObjectIdentifier(engine)] ?? []
    }

    func pinnedActions(for engine: (any WebEngine)?) -> [ExtensionActionItem] {
        pins.pinned(actions(for: engine))
    }

    /// An extension matching `isWanted` has an action in some tab: it is
    /// installed and enabled in a profile in use.
    func hasAction(where isWanted: (String) -> Bool) -> Bool {
        actionsByEngine.values.contains { $0.contains { isWanted($0.id) } }
    }

    /// The extension's name, when a tab has shown its action.
    func name(of extensionID: String) -> String? {
        for items in actionsByEngine.values {
            if let item = items.first(where: { $0.id == extensionID }), !item.name.isEmpty { return item.name }
        }
        return nil
    }

    /// The extension's toolbar icon, when a tab has shown its action (the debugger strip shows it by the name).
    func iconPNG(of extensionID: String) -> Data? {
        for items in actionsByEngine.values {
            if let png = items.first(where: { $0.id == extensionID })?.iconPNG { return png }
        }
        return nil
    }

    func setActions(_ items: [ExtensionActionItem], for engine: AnyObject) {
        let key = ObjectIdentifier(engine)
        if actionsByEngine[key] != items { actionsByEngine[key] = items }
    }

    func forgetEngine(_ engine: AnyObject) {
        actionsByEngine[ObjectIdentifier(engine)] = nil
    }

    func refresh(_ engine: (any WebEngine)?, scale: CGFloat) {
        backend?.selectedEngineChanged(engine)
        guard isAvailable, let engine else { return }
        backend?.refreshActions(for: engine, scale: scale)
    }

    func run(_ extensionID: String, for engine: (any WebEngine)?, anchor: NSView?) {
        guard isAvailable, let engine else { return }
        backend?.runAction(extensionID, for: engine, anchor: anchor)
    }

    /// `engine`: the page of the toolbar that asks.
    func isActionHighlighted(_ extensionID: String, for engine: (any WebEngine)? = nil, in window: SidebarWindowID?) -> Bool {
        if openPopupExtensionID == extensionID {
            guard let owner = openPopupEngine, let engine else { return true }
            if owner == ObjectIdentifier(engine) { return true }
        }
        return sidePanels.isOpen(extensionID, in: window)
    }

    /// The backend's popup opened or closed (`engine`: the page it is for).
    func setOpenPopup(_ extensionID: String?, for engine: AnyObject?) {
        openPopupExtensionID = extensionID
        openPopupEngine = extensionID == nil ? nil : engine.map { ObjectIdentifier($0) }
    }

    func togglePin(_ extensionID: String) {
        pins.toggle(extensionID)
        if savesPins { pins.save(to: defaults) }
    }

    /// The extension's menu item Open New Windows as Tabs.
    func toggleWindowsAsTabs(_ extensionID: String) {
        windowsAsTabs.toggle(extensionID)
        if savesPins { windowsAsTabs.save(to: defaults) }
    }

    /// False for the site controls preview: its pins and switches are never written anywhere.
    @ObservationIgnored private var savesPins = true

    /// Pins that are never written anywhere (the site controls preview).
    func usePinsInMemory(_ pins: ExtensionPins) {
        savesPins = false
        self.pins = pins
    }
}

extension BrowserViewModel {
    /// Opens `url` as a new today tab, if the engine admits it. Chromium's
    /// own pages reuse a tab already on that page's host (Chrome's singleton rule).
    func openPageInNewTab(_ url: URL, title: String? = nil) {
        // Never a Chromium settings page Darni has its own UI for (search engine, downloads), whoever asks.
        guard NavigationURLPolicy.allowsShellRoute(url, engine: engineHost.navigationSchemes) else { return }
        let name = title ?? url.host() ?? url.absoluteString
        if url.scheme?.lowercased() == "chrome",
           let existing = store.displayTabs().first(where: { $0.url.scheme?.lowercased() == "chrome" && $0.url.host() == url.host() }) {
            store.updateTab(existing.id, title: name, url: url)
            store.focusTab(existing.id)
        } else {
            let tab = store.addTab(kind: .today, title: name, url: url)
            store.selectTab(tab.id)
        }
        loadSelectedIfNeeded()
    }

    func openChromeWebStore() {
        openPageInNewTab(ExtensionsController.webStoreURL, title: "Chrome Web Store")
    }
}
