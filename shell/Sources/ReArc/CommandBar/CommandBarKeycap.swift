import SwiftUI
import SidebarModel

/// A key's cap in the command bar: the field's "Search …  Tab", a row's
/// "Tab", a command's keys ("⇧⌘P") and the Tab Groups hint ("Tab", "↩").
/// One drawing for all of them: medium text on a rounded fill. Each place
/// gives its own size, ink and fill, as it drew them before.
struct CommandBarKeycap: View {
    enum Size: Equatable {
        /// Exactly this size.
        case fixed(width: CGFloat, height: CGFloat)
        /// As wide as its keys need, with this much beside them, and at least this size.
        case fitted(minWidth: CGFloat, minHeight: CGFloat, padding: CGFloat)

        /// The field's and a row's "Tab" (Arc's, COMMAND-BAR §10.1).
        static let tab = Size.fixed(width: 31, height: 24)
        /// A command's keys.
        static let keys = Size.fitted(minWidth: 24, minHeight: 22, padding: 7)
        /// The Tab Groups header's hint.
        static let hint = Size.fitted(minWidth: 22, minHeight: 18, padding: 6)
    }

    let title: String
    let size: Size
    var fontSize: CGFloat = 12
    var cornerRadius: CGFloat = 5
    let ink: Color
    let fill: Color

    var body: some View {
        sized(Text(title)
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(ink))
            .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    @ViewBuilder
    private func sized(_ text: some View) -> some View {
        switch size {
        case .fixed(let width, let height):
            text.frame(width: width, height: height)
        case .fitted(let minWidth, let minHeight, let padding):
            text.padding(.horizontal, padding).frame(minWidth: minWidth, minHeight: minHeight)
        }
    }

    /// The cap's ink where it is not on a selected row: the bar's text, a little quieter.
    static func restingInk(dark: Bool) -> Color {
        Color(CommandBarInk.primaryText(dark: dark)).opacity(0.75)
    }
}
