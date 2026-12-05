import SidebarModel
import SwiftUI

/// A load the WebKit engine could not open, in a tab that shows no page (security,
/// MERGE-5f7a44b76..6c061d7f5: a link from another app that fails left the tab blank). Chromium
/// draws its own error page; WebKit draws none, so the shell draws this over the empty page: the
/// failure's plain sentence and the site's name (`LoadFailure`, shared with the iOS app). It is the
/// engine's state only (`WKEngine.loadFailure`): the tab's address and `sidebar.json` never take it.
struct PageLoadFailureView: View {
    let failure: LoadFailure
    @Environment(\.themeChrome) private var chrome

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(chrome.glyph)
            Text(failure.message)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(chrome.title)
                .multilineTextAlignment(.center)
            if !failure.host.isEmpty {
                Text(verbatim: failure.host)
                    .font(.system(size: 13))
                    .foregroundStyle(chrome.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The space's panel under it: its inks are drawn for that, whatever the empty page's colour.
        .background(chrome.panel)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(failure.host.isEmpty ? failure.message : "\(failure.message) \(failure.host)")
    }
}
