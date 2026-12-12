import AppKit
import SidebarModel
import SwiftUI

/// The glyph size of the page buttons at an address's end (Reader, zoom):
/// one size per kind of address bar, so they read as one row of buttons.
enum AddressBarGlyph {
    /// The sidebar's URL field and a private window's sidebar field.
    static let field: CGFloat = 12
    /// The card toolbar, a split pane's row, a private popup's row.
    static let toolbar: CGFloat = 13
    static let weight: Font.Weight = .medium
}

/// The reader button in the address field: there only when the page looks
/// like an article (or its reader is open). It only shows what is known of
/// the page: the page itself is asked from its own view (`ReaderLook`), which
/// is there whether the button is or not.
struct ReaderAddressButton: View {
    let model: BrowserViewModel
    /// The page the button is for: a tab's id, or a private window's tab's.
    let pageID: UUID?
    let engine: (any WebEngine)?
    var ink: Color = .secondary
    var size: CGFloat = AddressBarGlyph.toolbar
    @State private var hovering = false

    static func help(showing: Bool) -> String {
        showing ? "Hide Reader (⌥⌘R)" : "Show Reader (⌥⌘R). Read this page without the clutter."
    }

    /// The button while its reader is being made: dimmed, and pulsing.
    static let openingOpacity = 0.6

    var body: some View {
        let state = model.readerButtonState(forPage: pageID, engine: engine)
        Group {
            if state != .hidden {
                Button { model.toggleReader(pageID: pageID) } label: {
                    Image(systemName: state == .showing ? "doc.plaintext.fill" : "doc.plaintext")
                        .font(.system(size: size, weight: AddressBarGlyph.weight))
                        .foregroundStyle(state == .showing ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(ink))
                        // The article is being read out of the page, which may be loading its
                        // pictures for up to three seconds: the button breathes, so it is seen to work.
                        .symbolEffect(.pulse, options: .repeating, isActive: state == .opening)
                        .opacity(state == .opening ? ReaderAddressButton.openingOpacity : 1)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(hovering && state != .opening ? 0.10 : 0),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .addressBarControlFocus()
                .onHover { hovering = $0 }
                .disabled(state == .opening)
                .darniHelp(Self.help(showing: state == .showing))
                .accessibilityLabel(state == .showing ? "Hide Reader" : "Show Reader")
                .accessibilityIdentifier("reader-button")
            }
        }
    }
}

/// The look at a shown page: is it an article? It starts by itself each time the page's
/// load changes (its address, or whether it is on its way: a link, a reload, a tab opened
/// again after an unload), and a page too busy to answer is asked again while it is the
/// page shown (`BrowserViewModel.keepLookingForReaderArticle`).
///
/// It hangs on the page's own view, which is in the window for as long as the page is
/// shown. Until 2501 it hung on the address field's button, a `Group` whose only child
/// was the button: with no article known yet the `Group` was empty, an empty `Group`
/// runs no task, and so no page was asked until its reader had been opened by hand
/// (docs/releases/next/reader-detect-fix.md).
struct ReaderLook: ViewModifier {
    let model: BrowserViewModel
    let pageID: UUID
    let engine: any WebEngine

    /// One load of one page.
    struct PageKey: Equatable {
        var pageID: UUID
        var url: URL?
        /// Loading, or asked for and not committed yet (`BrowserViewModel.pageIsOnItsWay`).
        var isOnItsWay: Bool
    }

    func body(content: Content) -> some View {
        content.task(id: PageKey(pageID: pageID, url: engine.currentURL, isOnItsWay: BrowserViewModel.pageIsOnItsWay(engine))) {
            await model.keepLookingForReaderArticle(forPage: pageID, engine: engine)
        }
    }
}

extension View {
    /// A page (a tab's, by the tab's id, or a private window's, by the window's)
    /// with its reader over it while one is open. The page stays where it is
    /// underneath, so leaving the reader shows it as it was left. The page is
    /// also asked from here whether it is an article (`ReaderLook`).
    func readerOverlay(_ model: BrowserViewModel, tabID: UUID, engine: any WebEngine) -> some View {
        modifier(ReaderOverlayModifier(model: model, tabID: tabID, engine: engine))
    }
}

private struct ReaderOverlayModifier: ViewModifier {
    let model: BrowserViewModel
    let tabID: UUID
    let engine: any WebEngine

    func body(content: Content) -> some View {
        content
            .overlay {
                // A reader whose page has not drawn yet is here too, unseen: a web view draws
                // only in a window, and the reader is shown once its article is drawn.
                if let session = model.reader.mounted(for: tabID) {
                    ReaderSurface(model: model, session: session, isShown: model.reader.isShowing(tabID))
                        .id(session.id)
                }
            }
            // The tab went somewhere else (a link, Back, a redirect): the reader was that page's.
            .onChange(of: engine.currentURL) { _, url in model.reader.pageChanged(tabID: tabID, url: url) }
            // The one place a page is asked from: every shown page has this modifier (a tab's
            // card, a split's pane, a private window's page), and no page not shown has it.
            .modifier(ReaderLook(model: model, pageID: tabID, engine: engine))
    }
}

/// The open reader: the article's page, and Darni's own controls over its top corner.
/// Under the page is the reader's own background, so no frame of it is white or
/// blank. Not `isShown`: it is in the card unseen while its page draws
/// (`ReaderCenter.staged`), and takes no click and no keyboard.
struct ReaderSurface: View {
    let model: BrowserViewModel
    let session: ReaderCenter.Session
    var isShown = true
    @State private var showsSettings = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.addressBarOverlayInset) private var topInset

    var body: some View {
        let appearance = model.reader.look(forReaderOf: session.tabID)
        let palette = ReaderPalette(theme: appearance.theme, isDark: colorScheme == .dark)
        ZStack(alignment: .topTrailing) {
            palette.background
            ReaderPageView(page: session.page, isShown: isShown)
            HStack(spacing: 2) {
                ReaderChromeButton(symbol: "textformat.size", label: "Reader appearance", palette: palette) {
                    showsSettings.toggle()
                }
                .popover(isPresented: $showsSettings, arrowEdge: .bottom) {
                    ReaderSettingsView(model: model, pageID: session.tabID)
                }
                ReaderChromeButton(symbol: "xmark", label: "Hide Reader (⌥⌘R)", palette: palette) {
                    model.closeReader(tabID: session.tabID)
                }
                .accessibilityIdentifier("reader-close")
            }
            .padding(3)
            .background(palette.chrome, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.ink.opacity(0.10)))
            .padding(.top, 12 + topInset)
            .padding(.trailing, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reader: \(session.article.title)")
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
    }
}

/// The reader's colours outside its page (the page's own are in `ReaderHTML.stylesheet`, the same values).
struct ReaderPalette {
    let background: Color
    let ink: Color
    let chrome: Color

    init(theme: ReaderAppearance.Theme, isDark: Bool) {
        let appearance = ReaderAppearance(font: .serif, size: ReaderAppearance.defaultSize, width: .medium, theme: theme)
        background = Color(appearance.backgroundColor(isDark: isDark))
        switch appearance.resolvedTheme(isDark: isDark) {
        case .sepia:
            ink = Color(.sRGB, red: 0x3D / 255, green: 0x32 / 255, blue: 0x26 / 255)
            chrome = Color(.sRGB, red: 0xED / 255, green: 0xE3 / 255, blue: 0xCF / 255)
        case .dark:
            ink = Color(.sRGB, red: 0xE6 / 255, green: 0xE6 / 255, blue: 0xE3 / 255)
            chrome = Color(.sRGB, red: 0x2A / 255, green: 0x2A / 255, blue: 0x2D / 255)
        default:
            ink = Color(.sRGB, red: 0x1F / 255, green: 0x1F / 255, blue: 0x1D / 255)
            chrome = Color(.sRGB, red: 0xF0 / 255, green: 0xF0 / 255, blue: 0xEB / 255)
        }
    }
}

private struct ReaderChromeButton: View {
    let symbol: String
    let label: String
    let palette: ReaderPalette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.ink.opacity(hovering ? 0.95 : 0.62))
                .frame(width: 28, height: 24)
                .background(palette.ink.opacity(hovering ? 0.08 : 0), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .darniHelp(label)
        .accessibilityLabel(label)
    }
}

/// Reader's quick menu: font, text size, width and theme, and "Always use
/// Reader" for the page's site. Each change is kept and shows at once: in the
/// site's own look when the site has the rule, else in every reader's.
struct ReaderSettingsView: View {
    let model: BrowserViewModel
    /// The page whose reader the menu is for.
    var pageID: UUID?

    private func change(_ edit: (inout ReaderAppearance) -> Void) {
        var look = model.reader.look(forReaderOf: pageID)
        edit(&look)
        model.reader.setLook(look, forReaderOf: pageID)
    }

    var body: some View {
        let appearance = model.reader.look(forReaderOf: pageID)
        VStack(alignment: .leading, spacing: 12) {
            row("Font") {
                ReaderChoiceRow(options: ReaderAppearance.Font.allCases, selected: appearance.font, title: \.title) { font in
                    change { $0.font = font }
                }
            }
            row("Size") {
                HStack(spacing: 6) {
                    ReaderStepButton(symbol: "textformat.size.smaller", label: "Smaller text", enabled: appearance.canShrink) {
                        change { $0 = $0.resized(by: -1) }
                    }
                    Text("\(appearance.size) of \(ReaderAppearance.sizeRange.upperBound)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                    ReaderStepButton(symbol: "textformat.size.larger", label: "Larger text", enabled: appearance.canGrow) {
                        change { $0 = $0.resized(by: 1) }
                    }
                }
            }
            row("Width") {
                ReaderChoiceRow(options: ReaderAppearance.Width.allCases, selected: appearance.width, title: \.title) { width in
                    change { $0.width = width }
                }
            }
            row("Theme") {
                ReaderChoiceRow(options: ReaderAppearance.Theme.allCases, selected: appearance.theme, title: \.title) { theme in
                    change { $0.theme = theme }
                }
            }
            if let pageID, model.canSetAlwaysUseReader(forPage: pageID), let site = model.readerSiteName(forPage: pageID) {
                Divider()
                ReaderAlwaysRow(site: site, isOn: Binding(
                    get: { model.alwaysUsesReader(forPage: pageID) },
                    set: { model.setAlwaysUseReader($0, forPage: pageID) }
                ))
            }
        }
        .padding(14)
        .frame(width: 286)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)
            content()
        }
    }
}

/// "Always use Reader on example.com": the site's pages that read as articles
/// open in Reader, in the look set above. Per Mac; listed in Settings › General.
struct ReaderAlwaysRow: View {
    let site: String
    @Binding var isOn: Bool

    static func title(_ site: String) -> String { "Always use Reader on \(site)" }

    static func detail(isOn: Bool) -> String {
        isOn ? "Its articles open in Reader, in this look. Remove it here or in Settings, General."
             : "Open this site's articles in Reader, with this look."
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(site))
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(Self.detail(isOn: isOn))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Toggle(Self.title(site), isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.title(site))
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { isOn.toggle() }
    }
}

/// One choice of several, drawn as Darni draws its own controls (no stock segmented control).
private struct ReaderChoiceRow<Option: Hashable>: View {
    let options: [Option]
    let selected: Option
    let title: KeyPath<Option, String>
    let choose: (Option) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selected
                Button { choose(option) } label: {
                    Text(option[keyPath: title])
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background(Color.primary.opacity(isSelected ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct ReaderStepButton: View {
    let symbol: String
    let label: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 44, height: 24)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
        .disabled(!enabled)
        .darniHelp(label)
        .accessibilityLabel(label)
    }
}

/// Settings › General: the sites with "Always use Reader", each with its
/// remove button. The only reader settings that name a site, so they are
/// listed where they can be read and taken off.
struct ReaderSitesSettingsGroup: View {
    let model: BrowserViewModel

    static let label = "Always use Reader on"
    static func detail(isEmpty: Bool) -> String {
        isEmpty
            ? "No sites yet. In Reader, open its Aa menu and turn on Always use Reader for the site."
            : "These sites' articles open in Reader, each in its own look. Only on this Mac."
    }

    var body: some View {
        let sites = model.reader.siteRules.sites
        SettingsGroup {
            SettingsLabeledRow(label: Self.label, detail: Self.detail(isEmpty: sites.isEmpty),
                               icon: SettingsIconTile(systemImage: "doc.plaintext", color: .orange)) {
                EmptyView()
            }
            ForEach(sites, id: \.self) { site in
                HStack(spacing: 10) {
                    Text(site)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 12)
                    Button { model.reader.removeAlwaysUseReader(site: site) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .darniHelp("Stop using Reader by itself on \(site)")
                        .accessibilityLabel("Remove \(site)")
                }
                .padding(.horizontal, SettingsMetrics.rowInset)
                .frame(minHeight: SettingsMetrics.rowHeight)
            }
        }
    }
}
