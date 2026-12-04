import AppKit
import SwiftUI
import SidebarModel

/// A single text-row tab (pinned, today or in a folder). Hover reveals the
/// close button; the context menu comes from the caller (`SidebarItemMenu`).
struct TabRowView<Menu: View>: View {
    let tab: Tab
    let favicon: NSImage?
    let isSelected: Bool
    let showsAudibleIndicator: Bool
    var isMuted = false
    var isDropTarget = false
    /// Unloaded (discarded) until shown again: the icon dims.
    var isUnloaded = false
    /// Its video plays in the Picture in Picture window; the badge brings it back.
    var isInPictureInPicture = false
    /// An extension's debugger is attached (DB-01): the tooltip names it.
    var debuggerHelp: String? = nil
    /// Loading (a progress ring on the icon) or crashed (a warning glyph).
    var activity: TabActivity = .idle
    let onSelect: () -> Void
    let onClose: () -> Void
    var onMute: (() -> Void)? = nil
    var onPictureInPicture: (() -> Void)? = nil
    var onCloseOption: (() -> Void)? = nil
    /// Set for a pinned tab away from its saved URL: shows "Back to pinned URL".
    var onReset: (() -> Void)? = nil
    /// A second line under the title (Arc's "3 Recent"), 11 pt grey.
    var subtitle: String? = nil
    /// What the ✕ does here: it names the button and its tooltip.
    var closeKind: TabCloseKind = .archive
    /// Double-click: the rename the context menu's Rename… starts.
    var onRename: (() -> Void)? = nil
    /// Set while the title is being renamed in place.
    var rename: SidebarRowRename? = nil
    /// In a multi-row selection without being the active row: Arc's grey row.
    var isMultiSelected = false
    /// A Today tab marked "Keep from Auto-Archive": a small quiet glyph says so.
    var isKeptFromAutoArchive = false
    /// False while a question of Darni's dims the row's window (`DarniConfirm`): the row
    /// shows no tooltip over the dimming, as it shows no hover card (`SidebarHoverPreview`).
    var showsHelp = true
    @ViewBuilder let menu: () -> Menu

    @State private var isHovering = false
    @Environment(\.themeChrome) private var chrome

    /// The tooltip over the icon and title (the icon has none of its own,
    /// to keep one region there). The hover buttons keep their own: a
    /// `.help` on the whole row hid the ✕'s "Archive this tab ⌘W".
    private var tooltip: String {
        let url = tab.customTitle == nil ? tab.url.absoluteString : "\(tab.title)\n\(tab.url.absoluteString)"
        return isUnloaded ? "Unloaded — reloads when you open it\n\(url)" : url
    }

    var body: some View {
        // Arc (THEMES.md §4.6): 16 pt favicon at x 18, 14 pt title at x 45,
        // on a 41 pt pitch; selected and hovered rows use the theme's
        // near-white roles.
        HStack(spacing: SidebarMetrics.iconToText) {
            HStack(spacing: SidebarMetrics.iconToText) {
                TabActivityIcon(activity: activity) {
                    SiteIconView(image: favicon, token: tab.faviconToken, size: SidebarMetrics.iconSize, customIcon: tab.customIcon)
                        .saturation(isUnloaded ? 0 : 1)
                        .opacity(isUnloaded ? 0.4 : 1)
                }
                .frame(width: SidebarMetrics.iconSize, height: SidebarMetrics.iconSize)

                VStack(alignment: .leading, spacing: 0) {
                    if let rename {
                        rename.field()
                    } else {
                        Text(tab.displayTitle)
                            .font(.system(size: SidebarMetrics.titleSize))
                            .foregroundStyle(isMultiSelected && !isSelected ? chrome.multiSelectedTitle : chrome.title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    if let subtitle, rename == nil {
                        Text(subtitle)
                            .font(.system(size: SidebarMetrics.subtitleSize))
                            .foregroundStyle(chrome.secondaryText)
                            .lineLimit(1)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.3), value: subtitle)

                if tab.isUnread {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                        .rowHelp(showsHelp, "New activity since you last looked")
                        .accessibilityLabel("Unread")
                }

                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .rowHelp(showsHelp, tooltip)

            if let debuggerHelp {
                Image(systemName: DebuggerMarker.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DebuggerMarker.color)
                    .rowHelp(showsHelp, debuggerHelp)
                    .accessibilityLabel(debuggerHelp)
            }

            // Quieter than the buttons beside it: a mark, not a control. It stays
            // under the pointer, so its tooltip can be read.
            if isKeptFromAutoArchive, rename == nil {
                Image(systemName: AutoArchiveKeepChoice.indicatorSymbol)
                    .font(.system(size: AutoArchiveKeepMark.pointSize, weight: .medium))
                    .foregroundStyle(chrome.secondaryText)
                    .opacity(AutoArchiveKeepMark.opacity)
                    .rowHelp(showsHelp, AutoArchiveKeepChoice.indicatorHelp)
                    .accessibilityLabel(AutoArchiveKeepChoice.indicatorHelp)
            }

            if isInPictureInPicture {
                Button {
                    onPictureInPicture?()
                } label: {
                    Image(systemName: "pip.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .rowHelp(showsHelp, "Playing in Picture in Picture — click to bring the video back")
                .accessibilityLabel("Picture in Picture")
            }

            if showsAudibleIndicator {
                Button {
                    onMute?()
                } label: {
                    Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .rowHelp(showsHelp, isMuted ? "Unmute tab" : "Mute tab")
            }

            if isHovering, let onReset {
                Button(action: onReset) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .rowHelp(showsHelp, "Back to the pinned URL (\(tab.savedURL?.host() ?? "saved page"))")
            }

            // Arc keeps ✕ up while the row is being renamed, pointer or not.
            if isHovering || rename != nil {
                Button {
                    if NSEvent.modifierFlags.contains(.option), let onCloseOption {
                        onCloseOption()
                    } else {
                        onClose()
                    }
                } label: {
                    // Arc: a 22 pt rounded chip under the glyph; the dash is wider than the ✕.
                    Image(systemName: closeKind.buttonSymbol)
                        .font(.system(size: closeKind == .unloadPinned ? 12 : 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(chrome.title.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding(.trailing, -3)
                }
                .buttonStyle(.plain)
                .rowHelp(showsHelp, "\(closeKind.buttonLabel) ⌘W")
                .accessibilityLabel(closeKind.buttonLabel)
            }
        }
        .padding(.leading, SidebarMetrics.iconLeading)
        .padding(.trailing, 8)
        .frame(height: SidebarMetrics.rowHeight)
        .background {
            let shape = RoundedRectangle(cornerRadius: rename == nil ? 8 : SidebarRowRename.cornerRadius, style: .continuous)
            if isDropTarget {
                shape.fill(Color.accentColor.opacity(0.22))
            } else if isSelected || rename != nil {
                shape.fill(chrome.rowSelected)
                    .shadow(color: .black.opacity(chrome.isDark ? 0.3 : 0.08), radius: 1.5, y: 0.5)
            } else if isMultiSelected {
                // Arc keeps the grey under the pointer.
                shape.fill(chrome.rowMultiSelected)
            } else if isHovering {
                shape.fill(chrome.rowHover)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .padding(.vertical, (SidebarMetrics.rowPitch - SidebarMetrics.rowHeight) / 2)
        // Off while renaming, so clicks in the field place the caret.
        .gesture(TapGesture().onEnded(onSelect), including: rename == nil ? .all : .subviews)
        // Simultaneous, so a single click selects at once rather than
        // waiting to see whether a second follows.
        .simultaneousGesture(TapGesture(count: 2).onEnded { onRename?() }, including: rename == nil ? .all : .subviews)
        .onHover { isHovering = $0 }
        .contextMenu { menu() }
        // One accessibility element per row: its title and badges read as
        // one label, the hover buttons become its actions. A rename field
        // stays its own element.
        .accessibilityElement(children: rename == nil ? .combine : .contain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

extension View {
    /// A row's tooltip, or none while `shown` is false (`TabRowView.showsHelp`,
    /// `TabGroupRowView.showsHelp`).
    func rowHelp(_ shown: Bool, _ text: String) -> some View {
        help(shown ? text : "")
    }
}
