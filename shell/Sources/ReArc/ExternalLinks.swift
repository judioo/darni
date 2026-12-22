import AppKit
import SidebarModel

/// Receives links other apps open in ReArc (the `GetURL` Apple Event sent
/// to the default browser) on both engines, and hands them to the model.
/// Links that arrive before the model exists (the one that launched the
/// app) wait until it attaches. On the Chromium path they also wait for the
/// engine (`hold`): the early window attaches its model before ready, and a
/// link opened then would get a WebKit engine.
final class ExternalLinkRouter: NSObject {
    static let shared = ExternalLinkRouter()

    private weak var model: BrowserViewModel?
    private var pending: [URL] = []
    private var observers: [NSObjectProtocol] = []
    /// Links queue even with a model attached, until `release`.
    private(set) var isHeld = false

    /// Installs the handler now and again around launch, since AppKit (and
    /// SwiftUI's app delegate) may install their own while finishing launch.
    func install() {
        installHandler()
        guard observers.isEmpty else { return }
        for name in [NSApplication.willFinishLaunchingNotification, NSApplication.didFinishLaunchingNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.installHandler()
            })
        }
    }

    private func installHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    /// Links received before a model attached (the launch probe reports them).
    var pendingURLs: [URL] { pending }

    func attach(_ model: BrowserViewModel) {
        installHandler()
        self.model = model
        flush()
    }

    /// Queues every link until `release` (Chromium, before its engine is ready).
    func hold() {
        isHeld = true
    }

    /// Opens the links queued so far in the attached model, if any.
    func release() {
        isHeld = false
        flush()
    }

    private func flush() {
        guard let model, !isHeld else { return }
        let queued = pending
        pending = []
        queued.forEach { model.openExternalURL($0) }
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: text) else { return }
        receive(url)
    }

    func receive(_ url: URL) {
        if let model, !isHeld {
            model.openExternalURL(url)
        } else {
            pending.append(url)
        }
    }
}

/// Whether ReArc is the default web browser, and asking macOS to make it so.
protocol DefaultBrowserSetting {
    /// Only an app bundle can be registered (`swift run` cannot).
    var canBecomeDefault: Bool { get }
    var isDefault: Bool { get }
    /// macOS asks the user to confirm; `completion` gets nil on success.
    func makeDefault(_ completion: @escaping (Error?) -> Void)
}

/// What Settings shows for the default browser, re-read whenever it may have
/// changed (Settings shown, ReArc or a window active again, macOS's confirmation
/// done). `update` returns true only on the check that sees ReArc turn into
/// the default: Settings plays its tick then, not every time it opens.
struct DefaultBrowserStatus: Equatable {
    /// Nil until the first check.
    private(set) var isDefault: Bool?

    /// Records `now`; true when ReArc has just become the default.
    @discardableResult
    mutating func update(isDefault now: Bool) -> Bool {
        let became = isDefault == false && now
        isDefault = now
        return became
    }
}

/// LaunchServices through NSWorkspace (the replacement for
/// `LSSetDefaultHandlerForURLScheme`). http and https are set together.
struct SystemDefaultBrowser: DefaultBrowserSetting {
    var bundle: Bundle = .main

    /// Never a verify copy: macOS keeps the default browser by bundle identifier, so a copy
    /// made to be checked would take the person's links, and leave them with no browser once
    /// it is unregistered and deleted (security/PRE-verify-bundle-identifier.md, 6).
    var canBecomeDefault: Bool {
        bundle.bundleURL.pathExtension == "app" && bundle.bundleIdentifier != nil
            && !BundleIdentity.isVerifyCopy(bundleIdentifier: bundle.bundleIdentifier)
    }

    var isDefault: Bool {
        guard canBecomeDefault,
              let handler = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) else { return false }
        return Bundle(url: handler)?.bundleIdentifier == bundle.bundleIdentifier
    }

    func makeDefault(_ completion: @escaping (Error?) -> Void) {
        guard canBecomeDefault else {
            DispatchQueue.main.async { completion(CocoaError(.featureUnsupported)) }
            return
        }
        let app = bundle.bundleURL
        NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "http") { error in
            if let error {
                DispatchQueue.main.async { completion(error) }
                return
            }
            NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "https") { error in
                DispatchQueue.main.async { completion(error) }
            }
        }
    }
}

extension BrowserViewModel {

    /// A link from another app that passed the flood guard (`openExternalURL`): an Air Traffic
    /// Control rule's space or Little Arc profile, else Little Arc or the current space, per the
    /// user's choice (`ExternalLinkRouting.route`). A new tab or Little Darni window shows and
    /// saves the link's address only once its page commits (`BrowserViewModel+IncomingLinks`).
    func routeExternalURL(_ url: URL) {
        let route = ExternalLinkRouting.route(url, destination: externalLinkDestination, in: store,
                                              engine: engineHost.navigationSchemes, rules: linkRouting,
                                              waitingLinks: incomingLinkAddresses.filter { incomingLinkWaits($0.key) })
        // A rule's archived space comes back for the link, whether it opens a
        // new tab or focuses one already there (RC-802 AC-01). Never the
        // default route, which would take a container's site into the main profile.
        guard restoreArchivedSpaceForLink(route) else {
            NSApp?.activate(ignoringOtherApps: true)
            return
        }
        // Another app's link: the tab it takes the screen from was not left by the person in Darni.
        asProgram {
            switch route {
            case .littleArc(let url, let profileID):
                openLittleArc(url: url, profileID: profileID, incomingLink: url)
            case .focusLittleArc(let id):
                requestLittleArcWindow(id)
            case .newTab(let url, let spaceID):
                // An Air Traffic Control space is switched to (with its profile) first.
                openIncomingLinkTab(url, in: spaceID)
            case .focusTab(let id):
                store.focusTab(id)
                loadSelectedIfNeeded()
            case .rejected:
                return
            }
        }
        NSApp?.activate(ignoringOtherApps: true)
    }

    /// Restores the archived space `route` leads to, with a toast. False when
    /// it is archived and cannot be restored (a toast says so).
    private func restoreArchivedSpaceForLink(_ route: ExternalLinkRouting.Route) -> Bool {
        let spaceID: Space.ID?
        switch route {
        case .newTab(_, let id): spaceID = id
        case .focusTab(let id): spaceID = store.spaceContaining(tabID: id)
        case .littleArc, .focusLittleArc, .rejected: spaceID = nil
        }
        guard let spaceID, store.space(withID: spaceID)?.isArchived == true else { return true }
        guard store.restoreArchivedSpace(spaceID) == nil else {
            showToast("This link's space is archived and could not be restored", systemImage: "archivebox")
            return false
        }
        showToast("Restored \(store.space(withID: spaceID)?.name ?? "Space") for a link", systemImage: "archivebox")
        return true
    }

    var isDefaultBrowser: Bool { defaultBrowser.isDefault }

    /// Set as Default Browser (app menu, command bar). The result shows in
    /// `defaultBrowserMessage` when there is something to say.
    func setAsDefaultBrowser() {
        guard defaultBrowser.canBecomeDefault else {
            defaultBrowserMessage = "Run Darni from its app bundle to make it your default browser."
            return
        }
        guard !defaultBrowser.isDefault else {
            defaultBrowserMessage = "Darni is already your default browser."
            return
        }
        defaultBrowser.makeDefault { [weak self] error in
            guard let self else { return }
            if let error {
                self.defaultBrowserMessage = "Darni could not become the default browser: \(error.localizedDescription)"
            } else {
                self.defaultBrowserRevision += 1
            }
        }
    }
}
