import Foundation

// tab/116 (security PRE-extension-tab-groups.md): an extension's tab group shown as a Darni
// group. What the shell takes from the engine is cleaned here.

public enum ExtensionTabGroupText {
    public static let titleLimit = 64

    /// A title as the sidebar shows it: no control characters or newlines, no bidirectional
    /// override or isolate (U+202A to U+202E, U+2066 to U+2069), no zero-width character (so a title
    /// cannot reorder or hide text), trimmed, at most 64 characters.
    public static func title(_ raw: String) -> String {
        let hidden: Set<UInt32> = [0x200B, 0x200C, 0x200D, 0x200E, 0x200F, 0x2060, 0xFEFF]
        let scalars = raw.unicodeScalars.filter { scalar in
            let v = scalar.value
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) { return false }
            if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) || hidden.contains(v) { return false }
            return true
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return String(cleaned.prefix(titleLimit))
    }

    /// Chromium's nine colours (tab_groups::TabGroupColorId order: grey, blue, red, yellow, green,
    /// pink, purple, cyan, orange) are Darni's nine; anything else is grey.
    public static func color(chromiumIndex: UInt32) -> TabGroupColor {
        let all = TabGroupColor.allCases
        return Int(chromiumIndex) < all.count ? all[Int(chromiumIndex)] : .grey
    }

    /// A Chromium extension ID: 32 letters a to p.
    public static func isExtensionID(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (UInt8(ascii: "a")...UInt8(ascii: "p")).contains($0) }
    }

    public static func chromiumIndex(_ color: TabGroupColor) -> UInt32 {
        UInt32(TabGroupColor.allCases.firstIndex(of: color) ?? 0)
    }

    /// The header's tooltip: the extension's name and ID (a name alone is the extension's own claim).
    public static func headerHelp(extensionName: String, extensionID: String) -> String {
        "Made by \(extensionName.isEmpty ? "an extension" : extensionName) (\(extensionID)). "
            + "Share it into another space or pin it to make it yours."
    }
}
