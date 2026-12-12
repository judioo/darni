import AppKit
import SwiftUI
import SidebarModel

extension BrowserViewModel {
    /// The command bar's Site Controls: the key window's URL field opens its panel.
    func showSiteControlCenter() {
        siteControlCenterRequest += 1
    }

    /// What the engine holds for the page's site, when it reports that (Chromium ABI 1.67).
    func siteAccessModel(for engine: (any WebEngine)?) -> SiteAccessModel? {
        guard let model = (engine as? SiteAccessProviding)?.siteAccess, model.isAvailable else { return nil }
        return model
    }

    /// The panel's Settings rows: blocking (when the engine has it), the site's permissions
    /// (the engine's own state where it reports it, else the answers recorded here), then automatic PiP.
    func siteControlSettingRows(for engine: any WebEngine, site: SiteControlCenter.Site, now: Date = Date()) -> [SiteControlCenter.SettingRow] {
        let access = siteAccessModel(for: engine)
        return SiteControlCenter.settingRows(
            contentBlocking: contentBlockingRow(for: engine, site: site),
            websiteDarkMode: websiteDarkModeRow(for: engine, site: site),
            // An answer for another site (the page moved on, the next answer is on its way) is not shown.
            siteAccess: access.map { $0.access.flatMap { $0.origin == site.origin ? $0 : nil } ?? SiteAccess(origin: site.origin) },
            needsReload: access?.needsReload ?? false,
            permissions: sitePermissions.entries(origin: site.origin, scope: engine.pagePrompts.permissionScope),
            permissionsInEngine: sitePermissionsLiveInEngine,
            autoPiP: AutoPiPPolicy.effectiveHostPreference(host: Self.autoPiPHost(site), settings: store.autoPiPPolicy, now: now),
            autoPiPEnabled: effectiveVideoLeaveMode.showsVideo,
            now: now
        )
    }

    /// Auto-PiP keys sites by the URL's own host, `www.` and all.
    static func autoPiPHost(_ site: SiteControlCenter.Site) -> String {
        URL(string: site.origin)?.host() ?? site.host
    }

    func performSiteSetting(_ action: SiteControlCenter.SettingAction, on row: SiteControlCenter.SettingRow,
                            engine: any WebEngine, site: SiteControlCenter.Site) {
        switch row.kind {
        case .autoPictureInPicture:
            let host = Self.autoPiPHost(site)
            switch action {
            case .allow: store.allowAutoPiP(forHost: host)
            case .block: store.setAutoPiPDisabled(forHost: host)
            case .snoozeOneHour: store.snoozeAutoPiP(forHost: host)
            case .reset, .openSiteSettings, .turnOffBlockingForSite, .turnOnBlockingForSite, .openBlockingSettings,
                 .turnOffBlockingForSiteOnly, .removeDevice, .reloadPage,
                 .darkModeOnForSite, .darkModeOffForSite: break
            }
        case .websiteDarkMode:
            // The row is a switch: on, or off, and what is stored follows from the setting.
            switch action {
            case .darkModeOnForSite: turnWebsiteDarkMode(on: true, forSiteOf: engine, site: site)
            case .darkModeOffForSite: turnWebsiteDarkMode(on: false, forSiteOf: engine, site: site)
            case .allow, .block, .reset, .snoozeOneHour, .openSiteSettings, .turnOffBlockingForSite, .turnOnBlockingForSite,
                 .openBlockingSettings, .turnOffBlockingForSiteOnly, .removeDevice, .reloadPage: break
            }
        case .contentBlocking:
            switch action {
            case .turnOffBlockingForSite: setContentBlocking(false, forSiteOf: engine, site: site)
            case .turnOnBlockingForSite: setContentBlocking(true, forSiteOf: engine, site: site)
            case .turnOffBlockingForSiteOnly: narrowContentBlockingException(forSiteOf: engine, site: site)
            case .openBlockingSettings: showSettings(.profiles)
            case .allow, .block, .reset, .snoozeOneHour, .openSiteSettings, .removeDevice, .reloadPage,
                 .darkModeOnForSite, .darkModeOffForSite: break
            }
        case .sitePermission, .siteDevice:
            // The engine's own state: it checks that the page is still on the site the row was shown for.
            if action == .openSiteSettings { return openSiteSettings(origin: site.origin) }
            // With the origin this view showed, not the one the model holds by now.
            siteAccessModel(for: engine)?.perform(action, on: row, origin: site.origin)
        case .reloadToApply:
            if action == .reloadPage { engine.reload(ignoringCache: false) }
        case .permission(let key):
            let scope = engine.pagePrompts.permissionScope
            let type = PermissionType(key)
            switch action {
            case .allow, .block:
                let request = PermissionPromptRequest(id: 0, origin: site.origin, types: [type])
                sitePermissions.record(action == .allow ? .allow : .deny, remembered: true, request: request, scope: scope)
            case .reset:
                sitePermissions.reset(origin: site.origin, scope: scope, type: type)
            case .openSiteSettings:
                openSiteSettings(origin: site.origin)
            case .snoozeOneHour, .turnOffBlockingForSite, .turnOnBlockingForSite, .openBlockingSettings, .turnOffBlockingForSiteOnly,
                 .removeDevice, .reloadPage, .darkModeOnForSite, .darkModeOffForSite:
                break
            }
        }
    }

    @MainActor
    func siteControlsFooter(for engine: any WebEngine) -> SiteControlCenter.Footer {
        SiteControlCenter.footer(siteConnection(of: engine))
    }
}

/// Arc's site controls popover from the toolbar (Arc `ARC_SiteControlCenter`):
/// Share, Boost, Capture and Capture Full Page; every extension, pinned ones
/// first with a pin button; the site's settings; the connection and a ⋯ menu.
/// Built only while open: the toolbar reads none of this.
struct SiteControlCenterView: View {
    let model: BrowserViewModel
    let engine: any WebEngine
    let site: SiteControlCenter.Site
    /// The toolbar button: extension popups open under it once the panel closes.
    var anchor: NSView?
    /// A preview's pointer, by tile (`SiteControlsPreview`).
    var preview: String? = SiteControlsPreview.requested
    let dismiss: () -> Void
    @Environment(\.sidebarWindow) private var window
    @Environment(\.colorScheme) private var colorScheme
    /// The pointer is over the Extensions section: Manage shows.
    @State private var isOverExtensions = false
    /// The blocking row's list is open (spec §3 "Blocked on this page").
    @State private var showsBlockedList = false
    /// The Secure button's connection details are open.
    @State private var showsConnection = false

    static let tile = CGSize(width: 48, height: 32)
    static let spacing: CGFloat = 8
    static let width = CGFloat(SiteControlCenter.extensionColumns) * tile.width + CGFloat(SiteControlCenter.extensionColumns - 1) * spacing

    private var url: URL { engine.currentURL ?? URL(string: site.origin)! }
    private var controller: ExtensionsController { model.extensions }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            quickActions
            if controller.isAvailable {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        header("Extensions", top: 10, bottom: 9)
                        Spacer()
                        // Arc shows it while the pointer is over the section
                        // (2026-11-14 captures); chrome://extensions/ in a
                        // tab, as the tiles' menus.
                        Button("Manage", action: manageExtensions)
                            .buttonStyle(.plain)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .opacity(isOverExtensions || preview != nil ? 1 : 0)
                            .darniHelp("Manage Extensions")
                            .accessibilityLabel("Manage Extensions")
                    }
                    SiteControlsExtensionGrid(model: model, engine: engine, preview: preview, manage: manageExtensions) { id in
                        dismiss()
                        // The popup opens once the panel has closed.
                        DispatchQueue.main.async { controller.run(id, for: engine, anchor: anchor) }
                    } add: {
                        dismiss()
                        model.openChromeWebStore()
                    }
                }
                .onHover { isOverExtensions = $0 }
                .animation(.easeOut(duration: 0.12), value: isOverExtensions)
            }
            header("Settings", top: 16, bottom: 8)
            settingRows
            Divider().padding(.top, 10).padding(.bottom, 8)
            footer
        }
        .padding(10)
        .frame(width: Self.width + 20)
        // The blocked list comes and goes with the page (a reload after Allow): the popover must end up as tall as this.
        .background(PopoverContentSizeKeeper())
    }

    private var settingRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(model.siteControlSettingRows(for: engine, site: site)) { row in
                SiteControlsSettingRowView(row: row, isDark: colorScheme == .dark,
                                           disclosure: row.hasBlockedList ? $showsBlockedList : nil) { action in
                    if action == .openSiteSettings || action == .openBlockingSettings || action == .reloadPage { dismiss() }
                    model.performSiteSetting(action, on: row, engine: engine, site: site)
                }
                if row.kind == .contentBlocking {
                    SiteControlsBlockedListView(model: model, engine: engine, site: site, isOpen: row.hasBlockedList && showsBlockedList)
                }
            }
        }
        // The engine's state is asked for when the panel opens, so it shows what holds now.
        .task { model.siteAccessModel(for: engine)?.refresh() }
    }

    private func manageExtensions() {
        dismiss()
        model.openBrowserPage(.extensions)
    }

    // MARK: Share, Boost, Capture

    private var quickActions: some View {
        HStack(spacing: Self.spacing) {
            ForEach(SiteControlCenter.quickActions(boostsEligible: BoostScopeMatcher.urlIsEligibleForBoosts(url))) { item in
                if item.action == .share {
                    // Share's own Copy gives the link as Copy URL does: without trackers.
                    ShareLink(item: model.linkForCopying(url).url) { squareLabel(item.action) }
                        .buttonStyle(.plain)
                        .darniHelp(item.action.title)
                } else {
                    Button { run(item.action) } label: { squareLabel(item.action) }
                        .buttonStyle(.plain)
                        .disabled(!item.isEnabled)
                        .opacity(item.isEnabled ? 1 : 0.4)
                        .darniHelp(item.action.title)
                }
            }
        }
    }

    private func run(_ action: SiteControlCenter.QuickAction) {
        dismiss()
        switch action {
        case .share: break
        case .boost: model.newBoost()
        case .capture: _ = model.beginPageCapture(in: window)
        case .captureFullPage: Task { await model.performCapture(scope: .fullPage) }
        }
    }

    private func squareLabel(_ action: SiteControlCenter.QuickAction) -> some View {
        Image(systemName: action.symbol)
            .font(.system(size: 15))
            .foregroundStyle(.primary.opacity(0.8))
            .frame(width: Self.tile.width, height: Self.tile.height)
            .background(SiteControlsTileBackground(raised: true))
            .contentShape(Rectangle())
            .accessibilityLabel(action.title)
    }

    /// Arc's section titles: 14 pt, their capitals 14 pt under the buttons
    /// and 19 pt under the grid (2026-11-14 captures).
    private func header(_ title: String, top: CGFloat, bottom: CGFloat) -> some View {
        Text(title)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.primary.opacity(0.8))
            .padding(.top, top)
            .padding(.bottom, bottom)
    }

    // MARK: Secure and ⋯

    /// "Secure" opens the connection and its certificate, here in the panel
    /// (Arc's lock); ⋯ is Arc's menu.
    private var footer: some View {
        let footer = model.siteControlsFooter(for: engine)
        return VStack(alignment: .leading, spacing: 8) {
            if showsConnection {
                SiteControlsConnectionView(info: model.siteConnectionInfo(for: engine, site: site)) {
                    dismiss()
                    // The certificate's sheet opens once the panel has closed.
                    let window = anchor?.window
                    DispatchQueue.main.async { model.showSiteCertificate(for: engine, site: site, in: window) }
                }
            }
            HStack {
                Button { showsConnection.toggle() } label: {
                    Label(footer.title, systemImage: footer.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(footer.isWarning ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.primary.opacity(0.85)))
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(SiteControlsTileBackground(raised: showsConnection))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .darniHelp(showsConnection ? SiteControlCenter.hideConnectionTitle : SiteControlCenter.showConnectionTitle)
                .accessibilityLabel("\(footer.title), \(showsConnection ? SiteControlCenter.hideConnectionTitle : SiteControlCenter.showConnectionTitle)")
                .accessibilityIdentifier("site-controls-connection-button")
                Spacer(minLength: 8)
                SiteControlsMoreButton(model: model, engine: engine, site: site, dismiss: dismiss)
            }
        }
    }
}

/// What the Secure button opens: the connection in a sentence, the
/// certificate's lines when the engine handed one over, and the way to the
/// whole certificate.
struct SiteControlsConnectionView: View {
    let info: SiteControlCenter.ConnectionInfo
    let showCertificate: () -> Void

    private static let labelWidth: CGFloat = 64

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(info.title, systemImage: info.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(info.isWarning ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.primary.opacity(0.85)))
            Text(info.detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !info.lines.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(info.lines) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(line.label)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: Self.labelWidth, alignment: .leading)
                            Text(line.value)
                                .font(.system(size: 11))
                                .foregroundStyle(line.isWarning ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.primary.opacity(0.85)))
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, 2)
            }
            if let warning = info.certificateWarning {
                Text(warning)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                    .accessibilityIdentifier("site-controls-certificate-warning")
            }
            if info.hasCertificate {
                Button(action: showCertificate) {
                    Text(SiteControlCenter.showCertificateTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(SiteControlsTileBackground(raised: true))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
                .accessibilityIdentifier("site-controls-show-certificate")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SiteControlsTileBackground(raised: false))
        .accessibilityIdentifier("site-controls-connection")
    }
}

/// Arc's tiles: a light fill with a hairline; the top row's are raised (white).
private struct SiteControlsTileBackground: View {
    var raised: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let dark = colorScheme == .dark
        shape
            .fill(raised ? Color.white.opacity(dark ? 0.10 : 0.75) : Color.primary.opacity(dark ? 0.10 : 0.05))
            .overlay(shape.strokeBorder(Color.primary.opacity(raised ? 0.10 : 0), lineWidth: 0.5))
    }
}

/// The Extensions grid, four across. A pinned extension carries Arc's blue
/// pin button on its tile's corner; an unpinned one shows it faintly under
/// the pointer, and a click on it pins or unpins (as does a right-click).
/// The tile under the pointer names its extension. + opens the Chrome Web
/// Store; every tile's menu has Manage Extensions… (chrome://extensions/).
struct SiteControlsExtensionGrid: View {
    let model: BrowserViewModel
    let engine: (any WebEngine)?
    /// A preview's pointer, by tile (`SiteControlsPreview`).
    var preview: String?
    /// The + tile (the Chrome Web Store). A private window has none: nothing is installed from one.
    var showsAdd = true
    let manage: () -> Void
    let run: (String) -> Void
    let add: () -> Void
    @Environment(\.displayScale) private var displayScale
    /// The pins when the grid opened: its tiles keep that order while it is open.
    @State private var order: ExtensionPins?
    /// The tile under the pointer, and the one whose label shows.
    @State private var hover: SiteControlCenter.TileHover?
    @State private var labelled: SiteControlCenter.TileHover?

    private let columns = Array(repeating: GridItem(.fixed(SiteControlCenterView.tile.width), spacing: SiteControlCenterView.spacing),
                                count: SiteControlCenter.extensionColumns)

    var body: some View {
        let controller = model.extensions
        let tiles = SiteControlCenter.extensionTiles(controller.actions(for: engine), pins: controller.pins, order: order, includesAdd: showsAdd)
        let previewed = preview.flatMap { SiteControlCenter.previewHover($0, in: tiles) }
        let pointer = hover ?? previewed
        LazyVGrid(columns: columns, alignment: .leading, spacing: SiteControlCenterView.spacing) {
            ForEach(tiles) { tile in
                SiteControlsExtensionTileView(tile: tile, pointer: pointer?.id == tile.id ? pointer : nil, manage: manage,
                                              windowsAsTabs: controller.windowsAsTabs.isOn(tile.id)) {
                    switch tile {
                    case .action(let action, _): run(action.id)
                    case .add: add()
                    }
                } togglePin: {
                    controller.togglePin(tile.id)
                } toggleWindowsAsTabs: {
                    controller.toggleWindowsAsTabs(tile.id)
                } pointerMoved: { now in
                    // The next tile's arrival can come before this one's leave.
                    if let now { hover = now } else if hover?.id == tile.id { hover = nil }
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if let shown = labelled ?? previewed, let index = tiles.firstIndex(where: { $0.id == shown.id }) {
                SiteControlsHoverLabel(text: tiles[index].hoverLabel(onPin: shown.onPin), tileIndex: index)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.1), value: labelled != nil)
        .onAppear { order = controller.pins }
        // The list is the tab's last answer. Asked again on opening, so an
        // extension that loaded after the tab first asked shows up (QA 2026-11-08 #20).
        .task { controller.refresh(engine, scale: displayScale) }
        .task(id: hover) {
            if hover == nil {
                // Crossing the gap between two tiles keeps the label up.
                try? await Task.sleep(for: .milliseconds(120))
            } else if labelled == nil {
                try? await Task.sleep(for: .seconds(SiteControlCenter.hoverLabelDelay))
            }
            if !Task.isCancelled { labelled = hover }
        }
    }
}

/// One tile: a click runs the extension (or opens the Web Store), a click
/// on the pin button at its corner pins or unpins.
private struct SiteControlsExtensionTileView: View {
    let tile: SiteControlCenter.ExtensionTile
    /// The pointer, while it is on this tile.
    let pointer: SiteControlCenter.TileHover?
    let manage: () -> Void
    /// The extension's Open New Windows as Tabs (`ExtensionWindowsAsTabs`).
    let windowsAsTabs: Bool
    let click: () -> Void
    let togglePin: () -> Void
    let toggleWindowsAsTabs: () -> Void
    /// Nil: the pointer left.
    let pointerMoved: (SiteControlCenter.TileHover?) -> Void
    @State private var isOverTile = false
    @State private var isOverPin = false

    /// The pin button takes clicks a little past its disc, short of the next tile.
    private static let pinTarget: CGFloat = 20

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            switch tile {
            case .action(let action, let pinned):
                Button(action: click) {
                    ExtensionIcon(action: action, size: 16)
                        .frame(width: SiteControlCenterView.tile.width, height: SiteControlCenterView.tile.height)
                        .background(SiteControlsTileBackground(raised: false))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!action.isEnabled)
                .opacity(action.isEnabled ? 1 : 0.45)
                .accessibilityLabel(action.name)
                if let badge = tile.pinBadge(hovered: pointer != nil) {
                    Button(action: togglePin) {
                        SiteControlsPinBadge(badge: badge)
                            .frame(width: Self.pinTarget, height: Self.pinTarget)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .onHover { isOverPin = $0 }
                    // Arc's disc is centred 4 pt inside the tile's corner.
                    .offset(x: Self.pinTarget / 2 - 4, y: Self.pinTarget / 2 - 4)
                    .accessibilityLabel(pinned ? "Unpin \(action.name)" : "Pin \(action.name)")
                }
            case .add:
                Button(action: click) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.7))
                        .frame(width: SiteControlCenterView.tile.width, height: SiteControlCenterView.tile.height)
                        .background(SiteControlsTileBackground(raised: false))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add Extensions")
            }
        }
        .frame(width: SiteControlCenterView.tile.width, height: SiteControlCenterView.tile.height)
        .onHover { isOverTile = $0 }
        .onChange(of: [isOverTile, isOverPin]) { _, _ in
            pointerMoved(isOverTile || isOverPin ? SiteControlCenter.TileHover(id: tile.id, onPin: isOverPin) : nil)
        }
        .contextMenu {
            Button("Manage Extensions…", action: manage)
            if case .action(let action, let pinned) = tile {
                Divider()
                Button(pinned ? "Unpin \(action.name)" : "Pin \(action.name)", action: togglePin)
                ExtensionWindowsAsTabsToggle(isOn: windowsAsTabs, toggle: toggleWindowsAsTabs)
            }
        }
    }
}

/// Arc's pin button: a 14 pt disc in Arc's blue with a pale pin, the disc
/// at a third of its strength while it only offers to pin.
struct SiteControlsPinBadge: View {
    var badge: SiteControlCenter.PinBadge = .pinned

    /// #1F2AFF, read off Arc's (2026-11-14 captures).
    static let fill = Color(.sRGB, red: 0.122, green: 0.165, blue: 1)
    static let diameter: CGFloat = 14

    var body: some View {
        // Arc's pin takes the tile's grey (a cut-out, or drawn in it): white, a little short of full.
        Image(systemName: "pin.fill")
            .font(.system(size: 8.5, weight: .bold))
            .rotationEffect(.degrees(45))
            .foregroundStyle(.white.opacity(0.92))
            .frame(width: Self.diameter, height: Self.diameter)
            .background(Self.fill.opacity(badge == .pinned ? 1 : 0.33), in: Circle())
    }
}

/// The label over the tile under the pointer: small, dark and rounded, as
/// Arc's own tooltips (`ArcTooltip`), and much sooner than a system one.
/// Centred over its tile, kept inside the panel.
private struct SiteControlsHoverLabel: View {
    let text: String
    let tileIndex: Int
    @Environment(\.colorScheme) private var colorScheme

    private static let font = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let height: CGFloat = 20
    private static let inset: CGFloat = 7
    /// How far past the grid's sides it may reach (the panel's inset is 10).
    private static let overhang: CGFloat = 6

    var body: some View {
        let pitch = CGSize(width: SiteControlCenterView.tile.width + SiteControlCenterView.spacing,
                           height: SiteControlCenterView.tile.height + SiteControlCenterView.spacing)
        let column = CGFloat(tileIndex % SiteControlCenter.extensionColumns)
        let row = CGFloat(tileIndex / SiteControlCenter.extensionColumns)
        let limit = SiteControlCenterView.width + 2 * Self.overhang
        let width = min(ceil((text as NSString).size(withAttributes: [.font: Self.font]).width) + 2 * Self.inset, limit)
        let centre = column * pitch.width + SiteControlCenterView.tile.width / 2
        let x = min(max(centre - width / 2, -Self.overhang), SiteControlCenterView.width + Self.overhang - width)
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Text(text)
            .font(Font(Self.font))
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, Self.inset)
            .frame(width: width, height: Self.height)
            .background(Color(white: colorScheme == .dark ? 0.30 : 0.15), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.12 : 0), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
            .offset(x: x, y: row * pitch.height - Self.height - 4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// `--rearc-site-controls-preview=NAME` opens the site controls on the first
/// web page, as if the pointer rested on that extension's tile (`NAME:pin`:
/// on its pin button; `+`: on the last tile), so the hover states can be
/// looked at without moving the pointer. The preview has its own pins, the
/// extension IDs in `--rearc-site-controls-preview-pins=ID,ID`: the
/// person's are neither shown nor changed, and they are kept in memory only. Like the self-test it runs only
/// where verification may (a development build, or a verification bundle
/// with `REARC_RELEASE_VERIFICATION=1`); a shipped bundle ignores the flags.
enum SiteControlsPreview {
    static let flagPrefix = "--rearc-site-controls-preview="
    static let pinsFlagPrefix = "--rearc-site-controls-preview-pins="
    static let requested: String? = requestedTile()

    static func requestedTile(arguments: [String] = CommandLine.arguments,
                              environment: [String: String] = ProcessInfo.processInfo.environment,
                              infoDictionary: [String: Any]? = Bundle.main.infoDictionary) -> String? {
        guard let argument = arguments.dropFirst().last(where: { $0.hasPrefix(flagPrefix) }),
              EngineLaunchOptions.allowsVerification(infoDictionary: infoDictionary, environment: environment) else { return nil }
        return String(argument.dropFirst(flagPrefix.count))
    }

    static func requestedPins(arguments: [String] = CommandLine.arguments) -> ExtensionPins {
        let list = arguments.dropFirst().last { $0.hasPrefix(pinsFlagPrefix) }?.dropFirst(pinsFlagPrefix.count) ?? ""
        return ExtensionPins(pinnedIDs: list.split(separator: ",").map(String.init))
    }

    @MainActor private static var hasOpened = false

    /// Opens the panel once, when the window shows a web page.
    @MainActor
    static func openWhenReady(in model: BrowserViewModel) async {
        guard requested != nil, !hasOpened else { return }
        hasOpened = true
        model.extensions.usePinsInMemory(requestedPins())
        while SiteControlCenter.site(for: model.store.selectedTab?.url) == nil {
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
        }
        // The toolbar and the tab's extension list need a moment more.
        try? await Task.sleep(for: .seconds(2))
        if !Task.isCancelled { model.showSiteControlCenter() }
    }
}

/// A Settings row: Arc's round taupe icon, the title and the site's state.
/// One action is the click; more open a Darni menu under the row. A row that
/// is a switch (`row.isOn`, "Dark mode on this site") has one action, which
/// turns it the other way, and its icon's disc is filled while it is on.
struct SiteControlsSettingRowView: View {
    let row: SiteControlCenter.SettingRow
    let isDark: Bool
    /// The row has a list under it: a chevron at its right edge opens and
    /// closes it, apart from the row's own click.
    var disclosure: Binding<Bool>?
    let perform: (SiteControlCenter.SettingAction) -> Void
    @State private var opener = DarniMenuOpener()
    @State private var isHovering = false

    private static let disc = Color(.sRGB, red: 0.80, green: 0.76, blue: 0.72)

    /// The icon's disc: the panel's blue (its pin button's) for a switch that is on.
    static func discColor(isOn: Bool?, isDark: Bool) -> Color {
        if isOn == true { return SiteControlsPinBadge.fill }
        return isDark ? Color.white.opacity(0.22) : disc
    }

    /// The row's menu, for a row with more than one action.
    static func menuItems(for row: SiteControlCenter.SettingRow, perform: @escaping (SiteControlCenter.SettingAction) -> Void) -> [DarniMenuItem] {
        row.actions.map { action in DarniMenuItem(action.title) { perform(action) } }
    }

    var body: some View {
        HStack(spacing: 0) {
            rowButton
            if let disclosure {
                let title = disclosure.wrappedValue ? SiteControlCenter.hideBlockedListTitle : SiteControlCenter.showBlockedListTitle
                Button { disclosure.wrappedValue.toggle() } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(disclosure.wrappedValue ? 90 : 0))
                        .frame(width: SiteControlsBlockedListMetrics.disclosureWidth, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .darniHelp(title)
                .accessibilityLabel(title)
                .accessibilityIdentifier("site-controls-blocked-list-disclosure")
            }
        }
    }

    private var rowButton: some View {
        Button(action: click) {
            HStack(spacing: 10) {
                Image(systemName: row.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Self.discColor(isOn: row.isOn, isDark: isDark), in: Circle())
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(row.state)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 4)
            .background(Color.primary.opacity(isHovering && !row.actions.isEmpty ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -4)
        .disabled(row.actions.isEmpty)
        .background(DarniMenuHost(opener: opener).accessibilityHidden(true))
        .onHover { isHovering = $0 }
        .darniHelp(row.actions.count == 1 ? row.actions[0].title : "\(row.title): \(row.state)")
        .accessibilityLabel(row.isOn == nil ? "\(row.title), \(row.state)" : row.title)
        .accessibilityValue(row.isOn == nil ? "" : row.state)
        .accessibilityAddTraits(row.isOn == nil ? [] : .isToggle)
        .accessibilityIdentifier(row.isOn == nil ? "site-controls-setting-row" : "site-controls-switch-row")
    }

    private func click() {
        if row.actions.count == 1 { return perform(row.actions[0]) }
        opener.view?.openBelow(Self.menuItems(for: row, perform: perform), label: "\(row.title), \(row.state)")
    }
}

enum SiteControlsBlockedListMetrics {
    /// Narrow: the row's title only just fits the panel beside it.
    static let disclosureWidth: CGFloat = 16
    static let lineHeight: CGFloat = 22
    /// More lines than this scroll.
    static let visibleLines = 7
    /// The list starts a little inside the row's icon.
    static let inset: CGFloat = 8
    /// A site's name is cut from the left past this many characters, so its registrable domain always shows.
    static let hostLimit = 24
}

/// "Blocked on this page" (CONTENT-BLOCKING.md §3): under the blocking row,
/// the sites whose requests were blocked in this tab's page, each with its
/// tag and count, most blocked first. Under the pointer a line offers Allow,
/// which adds one line to the person's own rules and reloads the tab; what
/// was allowed that way on this site is listed below with Remove. A site that
/// is allowed and was blocked all the same has no Allow, and a note under the
/// lines says why.
///
/// The list is the engine's, read while this view is on screen. Nothing of
/// it is kept here once the panel closes.
struct SiteControlsBlockedListView: View {
    let model: BrowserViewModel
    let engine: any WebEngine
    let site: SiteControlCenter.Site
    /// The row's disclosure. The hosts allowed on this site show either way:
    /// once a host is allowed nothing of it is counted, and Remove must stay in reach.
    let isOpen: Bool

    var body: some View {
        // One reading of the engine gives the lines and the site they are for, and only while
        // the tab is on the page this panel was drawn for. Allow and Remove carry the site this
        // drew, not the tab's address at the click.
        if let list = model.blockedList(for: engine, drawnFor: site) {
            let canAllow = model.canAllowBlockedHosts(for: engine, on: list)
            let pageSite = list.pageSite
            let allowed = pageSite.map { model.allowedBlockedHosts(for: engine, pageSite: $0) } ?? []
            if (isOpen && !list.isEmpty) || !allowed.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    if isOpen, !list.isEmpty {
                        SiteControlsBlockedLinesView(list: list, canAllow: canAllow, allowed: allowed) { host in
                            if let pageSite { model.setBlockedHost(host, allowed: true, on: pageSite, of: engine) }
                        }
                        if let note = list.stillBlockedNote(allowed: allowed) {
                            Text(note)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 3)
                                .accessibilityIdentifier("site-controls-blocked-list-note")
                        }
                    }
                    if let pageSite, !allowed.isEmpty {
                        Text(SiteControlCenter.allowedOnSiteTitle)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(height: SiteControlsBlockedListMetrics.lineHeight)
                        ForEach(allowed, id: \.self) { host in
                            SiteControlsBlockedLine(host: host, tag: "", count: nil,
                                                    action: canAllow ? (title: "Remove", help: SiteControlCenter.removeAllowedHostTitle(host)) : nil,
                                                    actionAlwaysShows: true) {
                                model.setBlockedHost(host, allowed: false, on: pageSite, of: engine)
                            }
                        }
                    }
                }
                .padding(.leading, SiteControlsBlockedListMetrics.inset)
                .accessibilityIdentifier("site-controls-blocked-list")
            }
        }
    }
}

/// The blocked sites' lines. Made when the list opens, so the order by count
/// is taken then: while it is open a line stays where it is, its count
/// changes in place and new sites go underneath. The page decides the counts,
/// and lines that sorted themselves could change places under the pointer as
/// the person clicks Allow (security BL-03).
private struct SiteControlsBlockedLinesView: View {
    let list: ContentBlockingBlockedList
    let canAllow: Bool
    /// The hosts already allowed on this site: a line of one has no Allow.
    let allowed: [String]
    /// With the name the line showed.
    let allow: (String) -> Void
    /// The hosts shown, top to bottom.
    @State private var order: [String] = []

    var body: some View {
        let entries = list.entries(keeping: order)
        let stillBlocked = Set(list.stillBlocked(allowed: allowed).map(\.host))
        let lines = VStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { entry in
                SiteControlsBlockedLine(host: entry.host, tag: entry.tagText, count: entry.count, spoken: entry.spokenText,
                                        action: canAllow && entry.canBeAllowed && !stillBlocked.contains(entry.host)
                                            ? (title: "Allow", help: SiteControlCenter.allowHostTitle(entry.host)) : nil) {
                    allow(entry.host)
                }
            }
            if let more = list.uncountedText {
                Text(more)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(height: SiteControlsBlockedListMetrics.lineHeight)
            }
        }
        let count = entries.count + (list.uncountedText == nil ? 0 : 1)
        Group {
            if count > SiteControlsBlockedListMetrics.visibleLines {
                ScrollView { lines }
                    .frame(height: CGFloat(SiteControlsBlockedListMetrics.visibleLines) * SiteControlsBlockedListMetrics.lineHeight)
            } else {
                lines
            }
        }
        .onChange(of: entries.map(\.host), initial: true) { _, hosts in order = hosts }
    }
}

/// One line of the blocked list: the site, never cut on its right; then its
/// tag and count, or under the pointer its button's title.
///
/// The button is in the line from the start, with one size, and only what it
/// shows changes under the pointer. It used to be made when the hover event
/// arrived: a click that came before that event, or between it and the
/// release, found text where the button was about to be and did nothing,
/// with no sign (Darni 2026.1120.1105: a click 250 ms after the pointer
/// arrived did nothing, one after 700 ms worked).
///
/// A click acts only on a line that shows the button's title
/// (`SiteControlCenter.blockedLineClick`, security BL-13). On a line that
/// still shows its tag and count it makes the title show, and the next click
/// acts.
private struct SiteControlsBlockedLine: View {
    let host: String
    let tag: String
    let count: Int?
    var spoken: String?
    /// nil: the line only reports (a private window).
    let action: (title: String, help: String)?
    var actionAlwaysShows = false
    let perform: () -> Void
    @State private var isHovering = false
    /// A click showed the title where no hover event had (BL-13). Until the pointer leaves the line.
    @State private var titleShownByClick = false

    private var showsTitle: Bool { actionAlwaysShows || isHovering || titleShownByClick }

    private func click() {
        switch SiteControlCenter.blockedLineClick(titleShows: showsTitle) {
        case .perform: perform()
        case .showTitle: titleShownByClick = true
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(PageOrigin.shortenedHost(host, limit: SiteControlsBlockedListMetrics.hostLimit))
                .font(.system(size: 12))
                .foregroundStyle(.primary.opacity(0.85))
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 0)
            if let action {
                Button(action: click) {
                    // Both are laid out always, so the button is as wide as the wider one and
                    // does not change size, or place, when the pointer comes.
                    ZStack(alignment: .trailing) {
                        Text(action.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .opacity(showsTitle ? 1 : 0)
                        report.opacity(showsTitle ? 0 : 1)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .darniHelp(action.help)
                .accessibilityLabel(action.help)
            } else {
                report
            }
        }
        .frame(height: SiteControlsBlockedListMetrics.lineHeight)
        .contentShape(Rectangle())
        .onHover { inside in
            isHovering = inside
            if !inside { titleShownByClick = false }
        }
        .contextMenu { if let action { Button(action.help, action: perform) } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spoken ?? host)
        // The button's title shows under the pointer only: VoiceOver gets the action on the line.
        .accessibilityActions { if let action { Button(action.help, action: perform) } }
    }

    /// What the line reports: its tag and its count.
    private var report: some View {
        HStack(spacing: 6) {
            Text(tag)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let count {
                Text("\(count)")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
    }
}

/// Arc's ⋯ at the footer's right, with Arc's menu: Clear Cache and Clear
/// Cookies for this site, the Boosts library and a new boost, the extensions
/// page and the Web Store, and the engine's Site Settings.
private struct SiteControlsMoreButton: View {
    let model: BrowserViewModel
    let engine: any WebEngine
    let site: SiteControlCenter.Site
    let dismiss: () -> Void
    @State private var opener = DarniMenuOpener()

    var body: some View {
        Button(action: showMenu) {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.75))
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.06), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background(DarniMenuHost(opener: opener).accessibilityHidden(true))
        .darniHelp(SiteControlsMoreMenu.label)
        .accessibilityLabel(SiteControlsMoreMenu.label)
        .accessibilityAction(.showMenu, showMenu)
        .accessibilityIdentifier("site-controls-more")
    }

    /// Built at the click, so the panel observes none of it.
    private func showMenu() {
        opener.view?.openBelow(SiteControlsMoreMenu.items(model: model, engine: engine, site: site, dismiss: dismiss),
                               label: SiteControlsMoreMenu.label)
    }
}

/// The ⋯ menu's rows, as a Darni menu: Arc's seven in Arc's four groups.
@MainActor
enum SiteControlsMoreMenu {
    static let label = "More Site Controls"

    /// Every row closes the panel first: what it opens, or the toast that
    /// says what was cleared, shows where the panel hangs.
    static func items(model: BrowserViewModel, engine: any WebEngine, site: SiteControlCenter.Site,
                      dismiss: @escaping () -> Void) -> [DarniMenuItem] {
        var items: [DarniMenuItem] = []
        for (index, section) in model.siteControlsMenu(for: engine, site: site).enumerated() {
            if index > 0 { items.append(.separator) }
            for entry in section {
                items.append(DarniMenuItem(entry.item.title, isEnabled: entry.isEnabled, help: entry.help) {
                    dismiss()
                    model.performSiteControlsMenuItem(entry.item, engine: engine, site: site)
                })
            }
        }
        return items
    }
}
