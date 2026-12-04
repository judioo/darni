import AppKit
import SidebarModel
import SwiftUI

/// The private window's own look: charcoal and grey with white writing, the
/// same in light and dark appearance, whatever the spaces' colours are (owner,
/// 2026-12-01; it was a violet). One theme: every colour a private window
/// draws is one of these tokens or a role made from them, and the window is
/// in dark appearance (`appearance`), so what macOS draws for it (popovers,
/// menus, sheets, the title bar's buttons) is dark with light text too.
enum PrivateWindowTheme {
    // MARK: The greys, darkest first

    /// Behind a page and on a tab with no page: nearly black.
    static let page = SpaceColor(hex: "#161617")!
    /// The window's bottom right, where its gradient ends.
    static let deep = SpaceColor(hex: "#1F1F21")!
    /// The window's top left: the title bar's strip and the sidebar's top.
    static let charcoal = SpaceColor(hex: "#2C2C2E")!
    /// Separators and outlines (no text is drawn in it).
    static let line = SpaceColor(hex: "#48484B")!
    /// Quiet text: the footer note, a disabled button.
    static let quiet = SpaceColor(hex: "#9C9CA2")!
    /// Secondary text: "Private", "New Tab", the empty page's line.
    static let soft = SpaceColor(hex: "#B8B8BD")!
    /// Toolbar glyphs.
    static let glyph = SpaceColor(hex: "#CFCFD4")!
    /// Titles, the address, the eyes: white.
    static let white = SpaceColor(hex: "#F5F5F7")!
    /// The address field's error line. The system red of a dark window is
    /// under 4.5:1 on the charcoal.
    static let error = SpaceColor(hex: "#FF6961")!

    // MARK: The theme

    /// What the window is drawn on: the charcoal at the top left to the
    /// deeper grey at the bottom right, at full intensity (nothing of the
    /// appearance's underlay shows through) and with no grain.
    static let theme = SpaceTheme(red: charcoal.red, green: charcoal.green, blue: charcoal.blue,
                                  gradientColors: [deep], noise: 0, appearance: .dark, intensity: 1)

    /// The theme's roles, given outright: a space's are derived from its
    /// colour at that colour's hue, and a grey has no hue. Both appearances
    /// hold the same roles.
    static let roles: SpaceThemeRoles = {
        let mid = SpaceColor(hex: "#8E8E93")!
        let primary = ThemePrimaryPalette(tintedLight: white, midTone: mid, shaded: mid, shadedDark: SpaceColor(hex: "#636366")!)
        var roles = SpaceThemeRoles(primary: primary, hueOf: charcoal)
        roles.darkChrome.title = white
        roles.darkChrome.accent = white
        roles.darkChrome.secondaryText = soft
        roles.darkChrome.tertiaryText = quiet
        roles.darkChrome.glyph = glyph
        roles.darkChrome.separator = line
        roles.lightChrome = roles.darkChrome
        roles.light = roles.dark
        return roles
    }()

    /// The sidebar's colours, as a space's are made (`ThemeChromeColors.sidebar`),
    /// from the theme's own roles. Every text role clears 4.5:1 on the
    /// sidebar: the theme system holds its quietest text to 3:1, and here
    /// that role is the footer's note.
    static let chrome: ThemeChromeColors = {
        let backdrop = SidebarBackdrop(theme: theme, dark: true)
        var chrome = ThemeChromeColors(roles: roles, theme: theme, dark: true, windowDark: true, backdrop: backdrop)
        chrome.tertiaryText = Color(backdrop.legible(quiet, floor: SidebarContrast.text, lightInk: true))
        // A space's dark roles veil the selected row darker. On a grey that
        // is next to nothing, so the row is lifted instead, as in a dark Mac sidebar.
        chrome.rowSelected = Color(white).opacity(rowSelectedAlpha)
        chrome.rowHover = Color(white).opacity(rowHoverAlpha)
        return chrome
    }()

    static let rowSelectedAlpha = 0.13
    static let rowHoverAlpha = 0.06

    /// The address field's fill: white washed thin over the charcoal.
    static func fieldAlpha(focused: Bool) -> Double { focused ? 0.12 : 0.07 }
    static func field(focused: Bool) -> Color { Color(white).opacity(fieldAlpha(focused: focused)) }

    /// A private window is in dark appearance whatever the Mac's is.
    static var appearance: NSAppearance? { NSAppearance(named: .darkAqua) }

    /// Whether a colour read back from a drawn window is one of the theme's
    /// surfaces: a dark grey with no colour of its own (a picture is in the
    /// display's colour space, so this is a range, not a value).
    static func isCharcoal(_ color: SpaceColor) -> Bool {
        color.luminance < 0.06 && color.oklab.lch.c < 0.015
    }

    // MARK: By appearance (there is one answer)

    static func theme(dark: Bool) -> SpaceTheme { theme }
    static func chrome(dark: Bool) -> ThemeChromeColors { chrome }
    /// The eyes' ink.
    static func mark(dark: Bool) -> Color { Color(white) }
}

extension View {
    /// The private theme for everything under this view: its chrome colours,
    /// the dark scheme for what SwiftUI draws, and the window's own
    /// appearance for what AppKit draws (a popover, a menu, a sheet).
    func privateWindowLook() -> some View {
        environment(\.themeChrome, PrivateWindowTheme.chrome)
            .environment(\.colorScheme, .dark)
            .background(PrivateWindowAppearance())
    }
}

/// Puts its window in the private theme's appearance as soon as it is in one,
/// before the window's first frame.
struct PrivateWindowAppearance: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { AppearanceView() }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class AppearanceView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let appearance = PrivateWindowTheme.appearance, window.appearance?.name != appearance.name else { return }
            window.appearance = appearance
        }
    }
}

/// Darni's mark for a private window: a pair of round goggle eyes, side by
/// side, their pupils turned aside. Drawn here (it is no system symbol and
/// nobody else's artwork); the pupils are holes, so it takes one ink and
/// shows what it sits on through them.
struct PrivateEyesMark: Shape {
    /// Height over width: two discs and the gap between them.
    static let aspect: CGFloat = 2 / (4 + gap)
    /// The gap between the eyes, in eye radii.
    static let gap: CGFloat = 0.3
    /// The pupil's radius and where it sits, in eye radii from the eye's centre.
    static let pupilRadius: CGFloat = 0.44
    static let pupilOffset = CGSize(width: 0.3, height: 0.16)

    /// The two eyes' centres and their radius in `rect`.
    static func eyes(in rect: CGRect) -> (centres: [CGPoint], radius: CGFloat) {
        let radius = min(rect.height / 2, rect.width / (4 + gap))
        let step = radius * (1 + gap / 2)
        return ([CGPoint(x: rect.midX - step, y: rect.midY), CGPoint(x: rect.midX + step, y: rect.midY)], radius)
    }

    func path(in rect: CGRect) -> Path {
        let (centres, radius) = Self.eyes(in: rect)
        var path = Path()
        for centre in centres {
            path.addEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
            let pupil = radius * Self.pupilRadius
            let at = CGPoint(x: centre.x + radius * Self.pupilOffset.width, y: centre.y + radius * Self.pupilOffset.height)
            path.addEllipse(in: CGRect(x: at.x - pupil, y: at.y - pupil, width: pupil * 2, height: pupil * 2))
        }
        return path
    }
}

/// The eyes at a width, in one ink.
struct PrivateMarkView: View {
    var width: CGFloat = 16
    var ink = PrivateWindowTheme.mark(dark: true)

    var body: some View {
        PrivateEyesMark()
            .fill(ink, style: FillStyle(eoFill: true))
            .frame(width: width, height: (width * PrivateEyesMark.aspect).rounded(.up))
            .accessibilityHidden(true)
    }
}

/// The mark at the trailing end of a private window's address field: the
/// eyes, and the word beside them where the field has room for it (a popup's
/// field; the sidebar's is narrow, and its header says "Private" under it).
struct PrivateAddressMark: View {
    var showsLabel = false
    @Environment(\.themeChrome) private var chrome

    static let label = "Private"
    static let accessibilityLabel = "Browsing privately"
    static let identifier = "private-address-mark"
    static let help = "Private window: cookies and site data are discarded when it closes"

    var body: some View {
        HStack(spacing: 5) {
            if showsLabel {
                Text(Self.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(chrome.secondaryText)
            }
            PrivateMarkView()
        }
        .padding(.horizontal, 2)
        .frame(height: 22)
        .darniHelp(Self.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel)
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier(Self.identifier)
    }
}

/// What a private tab with no page shows in the page's place: the theme's
/// near-black, and one quiet line under the eyes, over the blank page's own
/// white. While its first page is on the way the line is left out, so a link
/// opened in a new tab does not flash it.
struct PrivateEmptyPageView: View {
    var showsLine = true

    static let line = "You're browsing privately"
    static let identifier = "private-empty-page"

    var body: some View {
        ZStack {
            Color(PrivateWindowTheme.page)
            if showsLine {
                VStack(spacing: 14) {
                    PrivateMarkView(width: 38, ink: Color(PrivateWindowTheme.quiet))
                    Text(Self.line)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color(PrivateWindowTheme.soft))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Self.line)
                .accessibilityIdentifier(Self.identifier)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A cover only: a click still goes to the page under it, as before.
        .allowsHitTesting(false)
    }
}
