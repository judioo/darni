import AppKit
import SidebarModel

/// A tab Darni can offer to share (the screen sharing sheet's list).
struct ScreenShareCandidate: Identifiable, Equatable {
    /// The engine's number for the tab: the answer's target.
    let engineTabID: UInt64
    /// The sidebar tab; nil for a page that is none (a peek, a small window, a private window's page).
    let tabID: UUID?
    let title: String
    let site: String
    /// The asking page's own tab.
    let isCurrent: Bool
    var favicon: NSImage?
    var faviconToken = ""

    var id: UInt64 { engineTabID }

    static func == (a: ScreenShareCandidate, b: ScreenShareCandidate) -> Bool {
        a.engineTabID == b.engineTabID && a.tabID == b.tabID && a.title == b.title && a.site == b.site && a.isCurrent == b.isCurrent
    }
}

/// A tab whose page shares this one: the bar over the shared tab names its site.
struct ScreenShareViewer: Identifiable, Equatable {
    let capturer: UUID
    let site: String
    var id: UUID { capturer }
}

/// What the screen sharing sheet and bars need from the browser view model.
protocol ScreenShareRouting: AnyObject {
    /// The tabs the page of `prompts` may share: its own first when `includeAsker`,
    /// then the loaded tabs of its profile as the sidebar lists them.
    func screenShareCandidates(for prompts: PagePromptCenter, asker: UInt64, includeAsker: Bool) -> [ScreenShareCandidate]
    /// The page's request was answered with `share`, going to `site`.
    func screenShareStarted(_ share: ScreenShare<UUID>, site: String, from prompts: PagePromptCenter)
    /// Ends everything the tab's page shares.
    func stopScreenShare(of capturer: UUID)
}

/// Where the page menu's Arc items and the prompts' links go (the browser view model).
protocol PageLinkRouting: AnyObject {
    func openLinkInNewTab(_ url: URL, from prompts: PagePromptCenter)
    /// The link in front, in a new browser window.
    func openLinkInNewWindow(_ url: URL, from prompts: PagePromptCenter)
    /// A new browser window showing what the key window shows (the engine
    /// opened the menu's link in front, Chromium ABI 1.58).
    func openBrowserWindow(from prompts: PagePromptCenter)
    func openLinkInLittleArc(_ url: URL, from prompts: PagePromptCenter)
    func openLinkInNewSplit(_ url: URL, from prompts: PagePromptCenter)
    /// The link in a Peek over the page (as a Shift-click opens it).
    func openLinkInPeek(_ url: URL, from prompts: PagePromptCenter)
    func openLinkInPrivateWindow(_ url: URL, from prompts: PagePromptCenter)
    func searchWeb(for text: String, from prompts: PagePromptCenter)
    /// Copy Link Address: true when the shell copied the link, without its
    /// trackers (`BrowserViewModel+CleanLinks`); false leaves it to the engine.
    func copyLinkAddress(_ link: String, from prompts: PagePromptCenter) -> Bool
    /// The page's default search engine when it can search by image (nil otherwise).
    func imageSearchProvider(for prompts: PagePromptCenter) -> SearchProvider?
    /// Shows the tab a prompt belongs to (a leave-site prompt on a tab being closed).
    func revealPage(of prompts: PagePromptCenter)
    /// Chromium's site details page for `origin`.
    func openSiteSettings(origin: String, from prompts: PagePromptCenter)
    var navigationSchemes: NavigationURLPolicy.EngineSchemes { get }
}

extension PageLinkRouting {
    func copyLinkAddress(_ link: String, from prompts: PagePromptCenter) -> Bool { false }
}

/// One page's prompts, shown over that page only (`PagePromptOverlay`) so
/// other tabs and windows stay usable: the JavaScript dialog, permission
/// and password prompts, the file panel and the page menu. Each engine owns
/// one; the engine forwards requests and cancellations, the overlay shows
/// them, and answers go back through the reply closure exactly once. A
/// cancelled request is dropped without a reply.
@Observable
final class PagePromptCenter {
    struct Dialog: Identifiable {
        let request: JavaScriptDialogRequest
        let offersSuppression: Bool
        fileprivate let reply: (JavaScriptDialogReply) -> Void
        var id: UInt64 { request.id }
    }

    struct Permission: Identifiable {
        let request: PermissionPromptRequest
        fileprivate let reply: (PermissionDecision, Bool) -> Void
        var id: UInt64 { request.id }
    }

    struct Password: Identifiable {
        let prompt: PasswordSavePrompt
        fileprivate let reply: (PasswordPromptAction) -> Void
        var id: UInt64 { prompt.id }
    }

    struct AutofillSave: Identifiable {
        let offer: AutofillSaveOffer
        fileprivate let reply: (AutofillSaveAction) -> Void
        var id: UInt64 { offer.id }
    }

    struct HTTPAuth: Identifiable {
        let challenge: HTTPAuthChallenge
        /// nil cancels.
        fileprivate let reply: ((username: String, password: String)?) -> Void
        var id: UInt64 { challenge.id }
    }

    struct ClientCertificate: Identifiable {
        let request: ClientCertificateRequest
        /// nil cancels.
        fileprivate let reply: (String?) -> Void
        var id: UInt64 { request.id }
    }

    /// A passkey or security key request (Chromium ABI 1.68): the step it is at.
    struct Passkey: Identifiable {
        let id: UInt64
        var step: PasskeyStep
        /// True when the engine took the answer.
        fileprivate let reply: (PasskeyAction) -> Bool
    }

    /// A page's request to share a tab, a window or the screen (Chromium ABI
    /// 1.70): what may be offered and the tabs Darni can share.
    struct ScreenSharePrompt: Identifiable {
        let id: UInt64
        let request: ScreenShareRequest
        var candidates: [ScreenShareCandidate]
        /// True when the engine took the answer.
        fileprivate let reply: (ScreenShareChoice) -> Bool
    }

    /// What the suggestion list does with the engine (Chromium ABI 1.34).
    struct AutofillActions {
        enum AcceptOutcome { case accepted, busy, gone }
        var accept: (_ request: UInt64, _ row: Int) -> AcceptOutcome
        var select: (_ request: UInt64, _ row: Int?) -> Void
        var dismiss: (_ request: UInt64) -> Void
    }

    // MARK: Identity (set by EngineHost when the engine is made)

    /// The sidebar tab this page belongs to; nil for peeks, Little Arc and private windows.
    @ObservationIgnored var ownerTabID: UUID?
    @ObservationIgnored var profileID: Profile.ID?
    /// A private window's session; its permission answers are never saved.
    @ObservationIgnored var privateSession: UUID?
    /// The engine opens the menu's links itself, keeping the page as
    /// initiator (Chromium ABI 1.58); the shell opens them otherwise.
    @ObservationIgnored var engineOpensLinks = false
    @ObservationIgnored var role: EngineRole = .tab
    @ObservationIgnored weak var router: PageLinkRouting?
    @ObservationIgnored weak var sitePermissions: SitePermissionsController?
    /// Who lists the tabs to share and records what is shared: the link
    /// router when it can (the browser view model), or the one set here.
    @ObservationIgnored weak var screenShareRouterOverride: ScreenShareRouting?
    var screenShareRouter: ScreenShareRouting? { screenShareRouterOverride ?? (router as? ScreenShareRouting) }

    /// `SitePermissionStore` scope: the profile, or the private session.
    var permissionScope: String {
        if let privateSession { return SitePermissionStore.ephemeralPrefix + privateSession.uuidString }
        return profileID?.uuidString ?? "default"
    }

    // MARK: Presented state

    private(set) var dialog: Dialog? { didSet { if oldValue != nil, dialog == nil { permissionUncovered() } } }
    /// The prompt's text field.
    var dialogText = ""
    /// "Don't allow this page to create more dialogs".
    var suppressDialogs = false
    private(set) var permission: Permission?
    /// "Remember this decision" (sends persist).
    var rememberPermission = false
    private(set) var password: Password?
    private(set) var autofillSave: AutofillSave?
    private(set) var httpAuth: HTTPAuth? { didSet { if oldValue != nil, httpAuth == nil { permissionUncovered() } } }
    /// The sign-in sheet's fields; cleared as soon as it is answered.
    var authUsername = ""
    var authPassword = ""
    /// The suggestion list drawn for the focused field (Chromium only).
    private(set) var autofill: AutofillPopup?
    /// The row under the pointer (previewed in the page).
    var autofillHover: Int?
    @ObservationIgnored private var autofillShownAt = Date.distantPast
    @ObservationIgnored private var autofillActions: AutofillActions?
    @ObservationIgnored private var authQueue: [HTTPAuth] = []
    private(set) var clientCertificate: ClientCertificate? { didSet { if oldValue != nil, clientCertificate == nil { permissionUncovered() } } }
    /// The identity selected in the certificate sheet.
    var selectedCertificate: String?
    /// The passkey request this page is in, at its current step.
    private(set) var passkey: Passkey? { didSet { if oldValue != nil, passkey == nil { permissionUncovered() } } }
    /// The security key PIN being typed. Cleared when it is sent and with every new step; never logged.
    var passkeyPin = ""
    var passkeyPinConfirmation = ""
    /// What the sheet found wrong with the PIN before sending it.
    private(set) var passkeyPinProblem: String?
    /// The step has its answer and the engine's next step has not arrived:
    /// the sheet's buttons but Cancel wait (the engine takes one answer per
    /// step; security review PK-06).
    private(set) var passkeyAwaitsStep = false
    /// The screen sharing request this page is in.
    private(set) var screenShare: ScreenSharePrompt? { didSet { if oldValue != nil, screenShare == nil { permissionUncovered() } } }
    /// The sheet's state: the kind shown, the tab picked in its list, the sound box.
    var screenShareKind: ScreenShareKind = .tab
    /// Another row picked: Share waits again (`rearmScreenShareInput`).
    var screenShareSelection: UInt64? { didSet { if screenShareSelection != oldValue { rearmScreenShareInput() } } }
    var screenShareAudio = false
    /// Share takes no click and no Return until this long after the sheet
    /// appeared, its kind changed or another row was picked (security review
    /// SS-01), as Chromium's InputEventActivationProtector does for its
    /// dialogs. For a tab this sheet is the only gate (macOS asks nothing),
    /// and a page asks on a click or a key: the person's next presses, meant
    /// for the page, must not land on a row and then on Share.
    static let screenShareInputDelay: TimeInterval = 0.5
    /// When Share answers again, on the page's clock (`permissionClock`).
    @ObservationIgnored private var screenShareReadyAt: TimeInterval = .infinity
    /// For the sheet: Share is drawn as taking input. `answerScreenShare`
    /// checks the clock itself, so a press already queued when this turns
    /// true is still judged by its own time.
    private(set) var screenShareInputEnabled = false
    /// The engine refused the last answer (the tab went): said in the sheet.
    private(set) var screenShareProblem: String?
    /// The answer went to the engine and its outcome has not arrived: for a
    /// window or the screen the macOS picker is open, and Darni's sheet is
    /// out of its way.
    private(set) var screenShareAwaitsOutcome = false
    /// This page holds a live share stream (`media_capture`).
    private(set) var isSharingScreen = false
    /// What this page was answered with since its stream went live, for the bar's words.
    private(set) var screenShareChosen: [ScreenShare<UUID>] = []
    /// The site the shares went to (the asking frame's).
    private(set) var screenShareSite = ""
    /// Other tabs' pages that share this tab now (set by the browser model).
    var sharedBy: [ScreenShareViewer] = []
    /// Ends everything this page shares (set by the engine).
    @ObservationIgnored var stopScreenShareAction: (() -> Void)?
    @ObservationIgnored private var certificateQueue: [ClientCertificate] = []

    @ObservationIgnored private var dialogQueue: [Dialog] = []
    @ObservationIgnored private var permissionQueue: [Permission] = []
    @ObservationIgnored private(set) var dialogGuard = JavaScriptDialogGuard()
    /// Requests answered by the shell, per channel, for logs and the self-test.
    @ObservationIgnored private(set) var answered: [String: Int] = [:]
    @ObservationIgnored private(set) var cancelled: [String: Int] = [:]

    // MARK: Native presenters (replaceable for tests and the self-test)

    @ObservationIgnored var filePanels: FilePanelPresenting = SystemFilePanelPresenter()
    @ObservationIgnored var contextMenus: PageContextMenuPresenting = NSMenuContextMenuPresenter()
    @ObservationIgnored var autofillPanels: AutofillPanelPresenting = AutofillPanelPresenter()
    @ObservationIgnored private var fileChooser: (id: UInt64, request: FileChooserRequest, handle: FilePanelHandle?, reply: ([String]?) -> Void)?
    /// The view under the page (the overlay's anchor): window for sheets, coordinates for menus.
    @ObservationIgnored weak var anchorView: NSView?
    /// Who had the keyboard when a run of dialogs began; it gets it back after the last one.
    @ObservationIgnored weak var keyboardOwnerBeforeDialog: NSResponder?

    @ObservationIgnored private let permissionClock: () -> TimeInterval
    @ObservationIgnored private var permissionReadyAt: TimeInterval = .infinity
    private(set) var permissionInteractionEnabled = false

    init(permissionClock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.permissionClock = permissionClock
    }

    /// The UI also disables the whole card; checking the deadline here covers
    /// keys/clicks already queued when the card appeared or the window focused.
    var permissionInteractionAllowed: Bool { !permissionCovered && permissionClock() >= permissionReadyAt }

    /// A JavaScript dialog, sign-in or certificate sheet is drawn over the permission card.
    /// The card takes no input then, and its delay restarts once it is uncovered (F-04).
    var permissionCovered: Bool {
        dialog != nil || httpAuth != nil || clientCertificate != nil || passkeySheetShown || screenShareSheetShown
    }

    /// The screen sharing sheet is drawn (not while the macOS picker has the request).
    var screenShareSheetShown: Bool { screenShare != nil && !screenShareAwaitsOutcome }

    /// The passkey sheet is drawn (also, waiting, while macOS shows its own prompt for the request).
    var passkeySheetShown: Bool { passkey?.step.showsSheet == true }

    /// The page is asking the user something (a permission, automatic downloads included, a
    /// sign-in, a certificate or a dialog); an auto-hiding address bar stays shown meanwhile.
    var asksUser: Bool { permission != nil || permissionCovered }

    /// Anything waiting for the person's answer over this page: a question
    /// (`asksUser`), a password or address to save, a passkey or sharing request
    /// at any step, or the file panel. Another app may not move the window or
    /// select a tab meanwhile (`ScriptingController`, PRE ruling 5).
    var holdsQuestion: Bool {
        asksUser || password != nil || autofillSave != nil || passkey != nil || screenShare != nil || fileChooser != nil
    }

    private func permissionUncovered() {
        if !permissionCovered { rearmPermissionInteractionDelay() }
    }

    func rearmPermissionInteractionDelay() {
        guard permission != nil else { return }
        permissionInteractionEnabled = false
        permissionReadyAt = permissionClock() + 0.5
        let deadline = permissionReadyAt
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.permission != nil, self.permissionReadyAt == deadline else { return }
            self.permissionInteractionEnabled = self.permissionInteractionAllowed
        }
    }

    var hostWindow: NSWindow? { anchorView?.window }

    // MARK: JavaScript dialogs

    /// Shows `request`, or answers it at once when the page's dialogs are suppressed.
    func presentDialog(_ request: JavaScriptDialogRequest, reply: @escaping (JavaScriptDialogReply) -> Void) {
        switch dialogGuard.admit(request.kind) {
        case .suppress(let answer):
            count(&answered, "dialog")
            reply(answer)
        case .present(let offers):
            let dialog = Dialog(request: request, offersSuppression: offers, reply: reply)
            if self.dialog == nil {
                show(dialog)
            } else {
                dialogQueue.append(dialog)
            }
            if request.kind == .beforeUnload { router?.revealPage(of: self) }
        }
    }

    /// The overlay's OK / Leave (`accept`) or Cancel / Stay.
    func answerDialog(accept: Bool) {
        guard let dialog else { return }
        let reply: JavaScriptDialogReply
        if accept, dialog.request.kind == .prompt {
            reply = .prompt(dialogText)
        } else {
            reply = JavaScriptDialogReply(accept: accept)
        }
        if dialog.offersSuppression, suppressDialogs { dialogGuard.suppress() }
        count(&answered, "dialog")
        advanceDialog()
        dialog.reply(reply)
        // Dialogs queued behind a newly suppressed page are answered now.
        if dialogGuard.isSuppressed { drainSuppressedDialogs() }
    }

    /// The engine withdrew the request (navigation, close, frame gone).
    func cancelDialog(id: UInt64) {
        if dialog?.id == id {
            count(&cancelled, "dialog")
            advanceDialog()
        } else if let index = dialogQueue.firstIndex(where: { $0.id == id }) {
            count(&cancelled, "dialog")
            dialogQueue.remove(at: index)
        }
    }

    private func show(_ dialog: Dialog) {
        dialogText = dialog.request.defaultText
        suppressDialogs = false
        self.dialog = dialog
    }

    private func advanceDialog() {
        dialog = nil
        if !dialogQueue.isEmpty { show(dialogQueue.removeFirst()) }
    }

    private func drainSuppressedDialogs() {
        let pending = ([dialog].compactMap { $0 } + dialogQueue).filter { $0.request.kind != .beforeUnload }
        guard !pending.isEmpty else { return }
        dialogQueue.removeAll { queued in pending.contains { $0.id == queued.id } }
        if let current = dialog, pending.contains(where: { $0.id == current.id }) { advanceDialog() }
        for dialog in pending {
            count(&answered, "dialog")
            dialog.reply(JavaScriptDialogGuard.suppressedReply(for: dialog.request.kind))
        }
    }

    /// A new primary document: the dialog limit starts over.
    func documentChanged() {
        dialogGuard.reset()
    }

    // MARK: Permissions

    func presentPermission(_ request: PermissionPromptRequest, reply: @escaping (PermissionDecision, Bool) -> Void) {
        let entry = Permission(request: request, reply: reply)
        if permission == nil {
            rememberPermission = false
            permission = entry
            rearmPermissionInteractionDelay()
        } else {
            permissionQueue.append(entry)
        }
    }

    /// Allow / Block (with "Remember" as persist) or the close button (dismiss).
    func answerPermission(_ decision: PermissionDecision) {
        guard permissionInteractionAllowed, let current = permission else { return }
        let persist = decision != .dismiss && rememberPermission
        sitePermissions?.record(decision, remembered: persist, request: current.request, scope: permissionScope)
        count(&answered, "permission")
        advancePermission()
        current.reply(decision, persist)
    }

    func cancelPermission(id: UInt64) {
        if permission?.id == id {
            count(&cancelled, "permission")
            advancePermission()
        } else if let index = permissionQueue.firstIndex(where: { $0.id == id }) {
            count(&cancelled, "permission")
            permissionQueue.remove(at: index)
        }
    }

    private func advancePermission() {
        permission = nil
        permissionInteractionEnabled = false
        permissionReadyAt = .infinity
        if !permissionQueue.isEmpty {
            rememberPermission = false
            permission = permissionQueue.removeFirst()
            rearmPermissionInteractionDelay()
        }
    }

    // MARK: Password offers

    func presentPassword(_ prompt: PasswordSavePrompt, reply: @escaping (PasswordPromptAction) -> Void) {
        // A newer offer replaces an unanswered one (Chromium cancels the old one too).
        if let previous = password {
            password = nil
            previous.reply(.notNow)
        }
        password = Password(prompt: prompt, reply: reply)
    }

    func answerPassword(_ action: PasswordPromptAction) {
        guard let current = password else { return }
        password = nil
        count(&answered, "password")
        current.reply(action)
    }

    func cancelPassword(id: UInt64) {
        guard password?.id == id else { return }
        count(&cancelled, "password")
        password = nil
    }

    // MARK: Card and address save offers (Chromium ABI 1.37)

    func presentAutofillSave(_ offer: AutofillSaveOffer, reply: @escaping (AutofillSaveAction) -> Void) {
        // One offer per page (Chromium withdraws the old one too).
        if let previous = autofillSave {
            autofillSave = nil
            previous.reply(.ignore)
        }
        autofillSave = AutofillSave(offer: offer, reply: reply)
    }

    func answerAutofillSave(_ action: AutofillSaveAction) {
        guard let current = autofillSave else { return }
        autofillSave = nil
        count(&answered, "autofill_save")
        current.reply(action)
    }

    func cancelAutofillSave(id: UInt64) {
        guard autofillSave?.id == id else { return }
        count(&cancelled, "autofill_save")
        autofillSave = nil
    }

    // MARK: HTTP authentication (Chromium ABI 1.38, WebKit challenges)

    func presentHTTPAuth(_ challenge: HTTPAuthChallenge, reply: @escaping ((username: String, password: String)?) -> Void) {
        let entry = HTTPAuth(challenge: challenge, reply: reply)
        if httpAuth == nil {
            showHTTPAuth(entry)
        } else {
            authQueue.append(entry)
        }
        router?.revealPage(of: self)
    }

    /// Log In (true) or Cancel. Over-long credentials are refused by the sheet.
    func answerHTTPAuth(signIn: Bool) {
        guard let current = httpAuth else { return }
        let credentials = signIn ? (username: authUsername, password: authPassword) : nil
        if let credentials, !HTTPAuthChallenge.isValidCredential(credentials.username) || !HTTPAuthChallenge.isValidCredential(credentials.password) {
            return
        }
        count(&answered, "http_auth")
        advanceHTTPAuth()
        current.reply(credentials)
    }

    func cancelHTTPAuth(id: UInt64) {
        if httpAuth?.id == id {
            count(&cancelled, "http_auth")
            advanceHTTPAuth()
        } else if let index = authQueue.firstIndex(where: { $0.id == id }) {
            count(&cancelled, "http_auth")
            authQueue.remove(at: index)
        }
    }

    private func showHTTPAuth(_ entry: HTTPAuth) {
        authUsername = ""
        authPassword = ""
        httpAuth = entry
    }

    private func advanceHTTPAuth() {
        httpAuth = nil
        authUsername = ""
        authPassword = ""
        if !authQueue.isEmpty { showHTTPAuth(authQueue.removeFirst()) }
    }

    // MARK: Passkeys and security keys (Chromium ABI 1.68)

    /// A step of request `id`: the first one opens the sheet, later ones
    /// replace what it shows. A second request on the same page takes the
    /// sheet over, and the first is cancelled (one sheet, one answer).
    func presentPasskey(id: UInt64, step: PasskeyStep, reply: @escaping (PasskeyAction) -> Bool) {
        if let current = passkey, current.id != id {
            count(&cancelled, "passkey")
            passkey = nil
            _ = current.reply(.cancel)
        }
        passkeyAwaitsStep = false
        let previous = passkey?.step
        // A typed PIN survives a redraw of the same step, and nothing else.
        if previous?.kind != step.kind || previous?.pinError != step.pinError || previous?.isBusy != step.isBusy {
            clearPasskeyPin()
        }
        passkey = Passkey(id: id, step: step, reply: reply)
    }

    /// The request is over (done, cancelled, failed, or its page gone): no reply.
    func endPasskey(id: UInt64) {
        guard passkey?.id == id else { return }
        count(&cancelled, "passkey")
        clearPasskeyPin()
        passkeyAwaitsStep = false
        passkey = nil
    }

    /// The sheet's buttons. The sheet stays until the engine sends the next
    /// step or the end, so a refused answer leaves it as it was. An answer
    /// the engine took is the step's only one: the buttons wait for the
    /// next step, and a second click sends nothing.
    func answerPasskey(_ action: PasskeyAction) {
        guard let current = passkey else { return }
        if action == .cancel {
            count(&answered, "passkey")
            // Cancel always ends the request; the sheet goes at once.
            clearPasskeyPin()
            passkeyAwaitsStep = false
            passkey = nil
            _ = current.reply(action)
            return
        }
        guard !passkeyAwaitsStep, !current.step.isBusy else { return }
        count(&answered, "passkey")
        // Opening System Settings changes nothing in the request: no step follows it.
        let repeatable = current.step.kind == .bluetoothDenied && action == .proceed
        if current.reply(action), !repeatable, passkey?.id == current.id { passkeyAwaitsStep = true }
    }

    /// Sends the typed PIN when it may be sent; else says why not.
    func submitPasskeyPin() {
        guard let current = passkey, case .pin(let mode) = current.step.kind, !current.step.isBusy, !passkeyAwaitsStep else { return }
        if let problem = PasskeyPin.problem(pin: passkeyPin, confirmation: passkeyPinConfirmation, mode: mode,
                                            minLength: current.step.pinMinLength) {
            passkeyPinProblem = problem
            return
        }
        let pin = passkeyPin
        clearPasskeyPin()
        count(&answered, "passkey")
        if current.reply(.pin(pin)), passkey?.id == current.id { passkeyAwaitsStep = true }
    }

    private func clearPasskeyPin() {
        passkeyPin = ""
        passkeyPinConfirmation = ""
        passkeyPinProblem = nil
    }

    // MARK: Screen sharing (Chromium ABI 1.70)

    /// The engine asks what `asker` (its number for this page's tab) may
    /// share. One sheet per page: a second request takes it over and the
    /// first is cancelled.
    func presentScreenShare(id: UInt64, asker: UInt64, request: ScreenShareRequest, reply: @escaping (ScreenShareChoice) -> Bool) {
        if let current = screenShare, current.id != id {
            count(&cancelled, "screen_share")
            screenShare = nil
            _ = current.reply(.cancel)
        }
        let candidates = screenShareRouter?
            .screenShareCandidates(for: self, asker: asker, includeAsker: request.allowsCurrentTab) ?? []
        screenShareAwaitsOutcome = false
        screenShareProblem = nil
        screenShareKind = request.initialKind
        // Nothing is ever picked for the person, whatever the page prefers: a key
        // or click meant for the page must not be able to confirm a share.
        screenShareSelection = nil
        screenShareAudio = request.audioDefault(for: screenShareKind)
        screenShare = ScreenSharePrompt(id: id, request: request, candidates: candidates, reply: reply)
        rearmScreenShareInput()
    }

    /// Share may answer now: the sheet has been still for `screenShareInputDelay`.
    var screenShareInputAllowed: Bool { screenShare != nil && permissionClock() >= screenShareReadyAt }

    /// The sheet appeared or changed under the pointer: Share waits again.
    private func rearmScreenShareInput() {
        screenShareInputEnabled = false
        guard screenShare != nil else {
            screenShareReadyAt = .infinity
            return
        }
        screenShareReadyAt = permissionClock() + Self.screenShareInputDelay
        let deadline = screenShareReadyAt
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.screenShareInputDelay) { [weak self] in
            guard let self, self.screenShare != nil, self.screenShareReadyAt == deadline else { return }
            self.screenShareInputEnabled = self.screenShareInputAllowed
        }
    }

    /// The sheet shows another kind: its sound box starts at that kind's default.
    func selectScreenShareKind(_ kind: ScreenShareKind) {
        guard let request = screenShare?.request, request.offers(kind), screenShareKind != kind else { return }
        screenShareKind = kind
        screenShareAudio = request.audioDefault(for: kind)
        screenShareProblem = nil
        rearmScreenShareInput()
    }

    /// The answer the sheet's Share button would send now; nil while it has none (no tab picked).
    var screenShareAnswer: ScreenShareChoice? {
        guard let current = screenShare, !screenShareAwaitsOutcome else { return nil }
        let request = current.request
        let audio = screenShareAudio && request.offersAudio(for: screenShareKind)
        switch screenShareKind {
        case .tab:
            guard let id = screenShareSelection, current.candidates.contains(where: { $0.engineTabID == id }) else { return nil }
            return .tab(id, audio: audio)
        case .window:
            return request.offersWindow && !request.needsScreenRecordingPermission ? .window(audio: audio) : nil
        case .screen:
            return request.offersScreen && !request.needsScreenRecordingPermission ? .screen(audio: audio) : nil
        }
    }

    /// The sheet's buttons. Cancel ends the request at once, always. A share
    /// is ignored while the sheet has just appeared or changed
    /// (`screenShareInputDelay`), by click and by Return alike. Otherwise it
    /// goes to the engine, and the request stays until its outcome arrives:
    /// for a window or the screen the macOS picker opens then, and the person
    /// may still cancel there. A refused answer leaves the sheet as it was.
    func answerScreenShare(_ choice: ScreenShareChoice) {
        guard let current = screenShare else { return }
        if choice == .cancel {
            count(&answered, "screen_share")
            screenShare = nil
            screenShareAwaitsOutcome = false
            _ = current.reply(.cancel)
            return
        }
        guard !screenShareAwaitsOutcome, screenShareInputAllowed else { return }
        count(&answered, "screen_share")
        if current.reply(choice) {
            if screenShare?.id == current.id { screenShareAwaitsOutcome = true }
        } else if screenShare?.id == current.id {
            screenShareProblem = "That can't be shared right now."
            if case .tab(let id, _) = choice {
                screenShare?.candidates.removeAll { $0.engineTabID == id }
                screenShareSelection = nil
            }
        }
    }

    /// The request is over: no reply. A share that began is recorded for the
    /// bar over this page and told to the browser model.
    func endScreenShare(id: UInt64, outcome: ScreenShareOutcome) {
        guard let current = screenShare, current.id == id else { return }
        if !screenShareAwaitsOutcome { count(&cancelled, "screen_share") }
        screenShare = nil
        screenShareAwaitsOutcome = false
        screenShareProblem = nil
        guard case .shared(let kind, let target, let audio) = outcome else { return }
        let candidate = target.flatMap { id in current.candidates.first { $0.engineTabID == id } }
        // A tab that is no sidebar tab (this page in a peek or a small window) has no id: the bar says "a tab".
        let share = ScreenShare<UUID>(kind: kind, target: candidate?.isCurrent == true ? ownerTabID : candidate?.tabID, audio: audio)
        screenShareChosen.append(share)
        screenShareSite = current.request.site
        screenShareRouter?.screenShareStarted(share, site: current.request.site, from: self)
    }

    /// `media_capture`: this page holds a share stream, or its last one ended.
    func screenShareCaptureChanged(_ live: Bool) {
        guard live != isSharingScreen else { return }
        isSharingScreen = live
        if !live {
            screenShareChosen = []
            screenShareSite = ""
        }
    }

    /// The words of the bar over this page while it shares; nil when it
    /// shares nothing. Another tab is "a tab", never its title: this bar sits
    /// on the page that is in the call, and in a window or screen share the
    /// people in the call see it (security review, note N-1). The sidebar's
    /// card, beside the tab list, names the tab.
    var sharingLine: String? {
        guard isSharingScreen else { return nil }
        var ledger = ScreenShareLedger<UUID>()
        // Any id stands for this page: the ledger only needs to tell "this tab" from another.
        let me = ownerTabID ?? Self.unlistedPage
        screenShareChosen.forEach { ledger.noteChosen($0, by: me) }
        ledger.captureChanged(me, isCapturingDisplay: true)
        let summary = ledger.summary(of: me) { _ in nil }
        return screenShareSite.isEmpty ? "Sharing \(summary)" : ScreenShareText.capturerLine(summary: summary, site: screenShareSite)
    }

    private static let unlistedPage = UUID()

    /// The bar's Stop on the page that shares.
    func stopScreenShare() {
        stopScreenShareAction?()
    }

    /// The bar's Stop on a tab another tab's page shares.
    func stopScreenShare(of viewer: ScreenShareViewer) {
        screenShareRouter?.stopScreenShare(of: viewer.capturer)
    }

    // MARK: Client certificates (Chromium ABI 1.41)

    func presentClientCertificate(_ request: ClientCertificateRequest, reply: @escaping (String?) -> Void) {
        let entry = ClientCertificate(request: request, reply: reply)
        if clientCertificate == nil {
            showClientCertificate(entry)
        } else {
            certificateQueue.append(entry)
        }
        router?.revealPage(of: self)
    }

    /// OK with the selected identity, or Cancel (nil).
    func answerClientCertificate(_ fingerprint: String?) {
        guard let current = clientCertificate else { return }
        if let fingerprint, !current.request.identities.contains(where: { $0.fingerprint == fingerprint }) { return }
        count(&answered, "client_certificate")
        advanceClientCertificate()
        current.reply(fingerprint)
    }

    func cancelClientCertificate(id: UInt64) {
        if clientCertificate?.id == id {
            count(&cancelled, "client_certificate")
            advanceClientCertificate()
        } else if let index = certificateQueue.firstIndex(where: { $0.id == id }) {
            count(&cancelled, "client_certificate")
            certificateQueue.remove(at: index)
        }
    }

    private func showClientCertificate(_ entry: ClientCertificate) {
        selectedCertificate = entry.request.sortedIdentities().first?.fingerprint
        clientCertificate = entry
    }

    private func advanceClientCertificate() {
        clientCertificate = nil
        selectedCertificate = nil
        if !certificateQueue.isEmpty { showClientCertificate(certificateQueue.removeFirst()) }
    }

    // MARK: Autofill suggestions (Chromium ABI 1.34)

    /// Shows or updates the list. Chromium decides when it shows and hides,
    /// and routes the field's arrow keys, Return, Tab and Escape itself.
    func showAutofill(_ popup: AutofillPopup, actions: AutofillActions) {
        if autofill?.requestID != popup.requestID {
            autofillShownAt = Date()
            autofillHover = nil
        }
        autofillActions = actions
        autofill = popup
        autofillPanels.show(popup, for: self)
    }

    /// Keyboard selection in the field (phase 2).
    func selectAutofillRow(requestID: UInt64, row: Int?) {
        guard var popup = autofill, popup.requestID == requestID else { return }
        popup.selected = row
        autofill = popup
        autofillPanels.show(popup, for: self)
    }

    /// The engine hid the list (phase 1), or the page went away.
    func hideAutofill(requestID: UInt64? = nil) {
        guard let popup = autofill, requestID == nil || popup.requestID == requestID else { return }
        autofill = nil
        autofillHover = nil
        autofillPanels.hide(for: self)
    }

    /// A click on a row. Within Chromium's early-accept guard the engine
    /// answers busy, and the accept is retried once the guard has passed.
    func acceptAutofillRow(_ row: Int) {
        guard let popup = autofill, let actions = autofillActions,
              popup.rows.contains(where: { $0.id == row && $0.isAcceptable && $0.kind != .separator }) else { return }
        switch actions.accept(popup.requestID, row) {
        case .accepted:
            count(&answered, "autofill")
        case .gone:
            hideAutofill(requestID: popup.requestID)
        case .busy:
            let delay = AutofillAcceptPolicy.retryDelay(shownAt: autofillShownAt)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.autofill?.requestID == popup.requestID else { return }
                if actions.accept(popup.requestID, row) == .accepted { self.count(&self.answered, "autofill") }
            }
        }
    }

    /// Pointer over a fill row previews it in the page; nil clears the preview.
    func previewAutofillRow(_ row: Int?) {
        guard let popup = autofill else { return }
        autofillHover = row
        let previewable = row.flatMap { id in popup.rows.first { $0.id == id && $0.kind == .fill } } != nil
        autofillActions?.select(popup.requestID, previewable ? row : nil)
    }

    func dismissAutofill() {
        guard let popup = autofill else { return }
        autofillActions?.dismiss(popup.requestID)
        hideAutofill(requestID: popup.requestID)
    }

    /// Seconds the current list has been shown (the self-test waits out the guard).
    var autofillShownFor: TimeInterval { Date().timeIntervalSince(autofillShownAt) }

    // MARK: File chooser

    /// Shows the open or save panel as a sheet on the page's window. `reply`
    /// gets ABI-valid paths, or nil for cancel; never both, never twice.
    func chooseFiles(_ request: FileChooserRequest, reply: @escaping ([String]?) -> Void) {
        guard fileChooser == nil else {
            // One panel per page; Chromium serializes choosers, so this is a stale request.
            return reply(nil)
        }
        fileChooser = (request.id, request, nil, reply)
        let handle = filePanels.present(request, in: hostWindow) { [weak self] urls in
            guard let self, self.fileChooser?.id == request.id else { return }
            self.fileChooser = nil
            self.count(&self.answered, "file")
            let paths = urls.flatMap { FileChooserReply.validPaths($0.map(\.path), mode: request.mode) }
            reply(paths)
        }
        if fileChooser?.id == request.id { fileChooser?.handle = handle }
    }

    /// The engine withdrew the chooser: close the panel without replying.
    func cancelFileChooser(id: UInt64) {
        guard let current = fileChooser, current.id == id else { return }
        fileChooser = nil
        count(&cancelled, "file")
        current.handle?.close()
    }

    var fileChooserRequest: FileChooserRequest? { fileChooser?.request }

    // MARK: Page context menu

    /// Shows `plan` at `point` (top-left page coordinates) and reports the
    /// chosen item, or nil when the menu closed without a choice. Arc items
    /// are performed here; the caller performs engine items.
    func showContextMenu(
        _ plan: PageContextMenuPlan,
        params: PageContextMenuParams,
        at point: CGPoint,
        perform: @escaping (PageContextMenuItem?) -> Void
    ) {
        contextMenus.present(plan, at: point, in: anchorView) { [weak self] item in
            guard let self else { return perform(nil) }
            self.count(&self.answered, "context")
            if let item, self.performShellItem(item, params: params) {
                perform(nil)
            } else {
                perform(item)
            }
        }
    }

    /// Runs the items the shell owns. True when `item` was one of them.
    @discardableResult
    func performShellItem(_ item: PageContextMenuItem, params: PageContextMenuParams, engineDeclined: Bool = false) -> Bool {
        let opensPage = ([.openLinkInNewTab, .openLinkInNewWindow, .openLinkInLittleArc, .openLinkInNewSplit, .openImageInNewTab]
            as [PageContextMenuItem]).contains(item)
        // The engine opens links with the page as initiator (Sec-Fetch-Site, SameSite cookies);
        // a private window's link becomes another window of its session (F-06).
        if opensPage, engineOpensLinks, !engineDeclined { return false }
        switch item {
        case .openLinkInNewTab:
            if let url = params.openableLink { router?.openLinkInNewTab(url, from: self) }
        case .openLinkInNewWindow:
            if let url = params.openableLink { router?.openLinkInNewWindow(url, from: self) }
        case .openLinkInPrivateWindow:
            if let url = params.openableLink { router?.openLinkInPrivateWindow(url, from: self) }
        case .searchImage:
            if let image = params.openableImage, let url = router?.imageSearchProvider(for: self)?.imageSearchURL(for: image) {
                router?.openLinkInNewTab(url, from: self)
            }
        case .openLinkInLittleArc:
            if let url = params.openableLink { router?.openLinkInLittleArc(url, from: self) }
        case .openLinkInNewSplit:
            if let url = params.openableLink { router?.openLinkInNewSplit(url, from: self) }
        case .openLinkInPeek:
            if let url = params.openableLink { router?.openLinkInPeek(url, from: self) }
        case .openImageInNewTab:
            if let url = params.openableImage { router?.openLinkInNewTab(url, from: self) }
        case .copyImageAddress:
            copyToPasteboard(params.srcURL)
        case .searchFor(let text):
            router?.searchWeb(for: text, from: self)
        case .viewSource:
            if let page = URL(string: params.pageURL),
               let source = NavigationURLPolicy.viewSourceURL(for: page, engine: router?.navigationSchemes ?? []) {
                router?.openLinkInNewTab(source, from: self)
            }
        case .copyLink:
            // A link with trackers is copied clean, by the shell; any other is the engine's to copy.
            return router?.copyLinkAddress(params.linkURL, from: self) ?? false
        case .saveLinkAs, .saveImage, .copyImage, .cut, .copy, .paste, .selectAll, .back, .forward, .reload, .inspect:
            return false
        }
        return true
    }

    /// Arc page options for this page: Little Arc and split only for sidebar tabs; new and
    /// private windows not from a private window (its links open in its session already).
    func contextMenuOptions(
        canGoBack: Bool, canGoForward: Bool, canViewSource: Bool, canInspect: Bool, canSaveLink: Bool = false
    ) -> PageContextMenuPlan.Options {
        PageContextMenuPlan.Options(
            canGoBack: canGoBack,
            canGoForward: canGoForward,
            canOpenLittleArc: privateSession == nil,
            canOpenSplit: ownerTabID != nil && role == .tab,
            canOpenPeek: ownerTabID != nil && role == .tab && privateSession == nil,
            canOpenWindow: privateSession == nil,
            canOpenPrivateWindow: privateSession == nil,
            canSaveLink: canSaveLink,
            imageSearchName: router?.imageSearchProvider(for: self)?.name,
            canViewSource: canViewSource,
            canInspect: canInspect,
            showsDisabledInspect: true
        )
    }

    // MARK: Teardown

    /// The page is going away without the engine answering for it (WebKit
    /// completion handlers must still be called): every open request gets
    /// its conservative answer.
    func answerAllConservatively() {
        let dialogs = [dialog].compactMap { $0 } + dialogQueue
        dialog = nil
        dialogQueue = []
        dialogs.forEach { $0.reply(JavaScriptDialogReply(accept: $0.request.kind == .alert)) }
        let permissions = [permission].compactMap { $0 } + permissionQueue
        permission = nil
        permissionQueue = []
        permissions.forEach { $0.reply(.dismiss, false) }
        if let password {
            self.password = nil
            password.reply(.notNow)
        }
        if let save = autofillSave {
            autofillSave = nil
            save.reply(.ignore)
        }
        let auths = [httpAuth].compactMap { $0 } + authQueue
        httpAuth = nil
        authQueue = []
        authUsername = ""
        authPassword = ""
        auths.forEach { $0.reply(nil) }
        let certificates = [clientCertificate].compactMap { $0 } + certificateQueue
        clientCertificate = nil
        certificateQueue = []
        selectedCertificate = nil
        certificates.forEach { $0.reply(nil) }
        if let request = passkey {
            passkey = nil
            clearPasskeyPin()
            _ = request.reply(.cancel)
        }
        if let request = screenShare {
            screenShare = nil
            screenShareAwaitsOutcome = false
            _ = request.reply(.cancel)
        }
        hideAutofill()
        if let chooser = fileChooser {
            fileChooser = nil
            chooser.handle?.close()
            chooser.reply(nil)
        }
    }

    /// The engine retired every request (tab closed): clear without replying.
    func withdrawAll() {
        for (channel, pending) in [("dialog", (dialog == nil ? 0 : 1) + dialogQueue.count),
                                   ("permission", (permission == nil ? 0 : 1) + permissionQueue.count),
                                   ("password", password == nil ? 0 : 1),
                                   ("autofill_save", autofillSave == nil ? 0 : 1),
                                   ("http_auth", (httpAuth == nil ? 0 : 1) + authQueue.count),
                                   ("client_certificate", (clientCertificate == nil ? 0 : 1) + certificateQueue.count),
                                   ("passkey", passkey == nil ? 0 : 1),
                                   ("screen_share", screenShare == nil ? 0 : 1)] where pending > 0 {
            cancelled[channel, default: 0] += pending
        }
        dialog = nil
        dialogQueue = []
        permission = nil
        permissionQueue = []
        password = nil
        autofillSave = nil
        httpAuth = nil
        authQueue = []
        authUsername = ""
        authPassword = ""
        clientCertificate = nil
        certificateQueue = []
        selectedCertificate = nil
        passkey = nil
        clearPasskeyPin()
        screenShare = nil
        screenShareAwaitsOutcome = false
        screenShareCaptureChanged(false)
        sharedBy = []
        hideAutofill()
        if let chooser = fileChooser {
            fileChooser = nil
            count(&cancelled, "file")
            chooser.handle?.close()
        }
    }

    var hasPendingPrompt: Bool {
        dialog != nil || permission != nil || password != nil || fileChooser != nil || autofillSave != nil || httpAuth != nil
            || clientCertificate != nil || passkey != nil || screenShare != nil
    }

    private func count(_ counter: inout [String: Int], _ channel: String) {
        counter[channel, default: 0] += 1
    }

    private func copyToPasteboard(_ string: String) {
        guard !string.isEmpty else { return }
        let pasteboard = AppPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
}
