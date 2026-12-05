import SidebarModel
import SwiftUI

/// A load the WebKit engine could not open, in a tab that shows no page (security,
/// MERGE-5f7a44b76..6c061d7f5: a link from another app that fails left the tab blank). Chromium
/// draws its own error page; WebKit draws none, so the shell draws this line over the empty page.
/// It is the engine's state only: the tab's address and `sidebar.json` never take it.
struct PageLoadFailure: Equatable {
    /// The host that did not answer, shortened from the left so its registrable domain shows
    /// (`PageOrigin.shortenedHost`, security N-06). The whole address for a file or a host-less one.
    let place: String

    init(url: URL) {
        if let host = url.host(), !host.isEmpty, !url.isFileURL {
            place = PageOrigin.shortenedHost(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
        } else {
            place = url.isFileURL ? url.lastPathComponent : url.absoluteString
        }
    }

    static let title = "This page couldn't be opened"
}

/// The line itself: Darni's type and the space's ink, centred on the page's empty space.
struct PageLoadFailureView: View {
    let failure: PageLoadFailure
    @Environment(\.themeChrome) private var chrome

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(chrome.glyph)
            Text(PageLoadFailure.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(chrome.title)
            Text(failure.place)
                .font(.system(size: 13))
                .foregroundStyle(chrome.secondaryText)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The space's panel under it: its inks are drawn for that, whatever the empty page's colour.
        .background(chrome.panel)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(PageLoadFailure.title), \(failure.place)")
    }
}
