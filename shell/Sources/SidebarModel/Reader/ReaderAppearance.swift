import Foundation

/// How the reader looks: Darni settings, the same for every profile and
/// window. They say nothing about a page (docs/FEATURE-SPECS/READER-VIEW.md §8).
public struct ReaderAppearance: Equatable, Sendable {
    public enum Font: String, CaseIterable, Sendable {
        case serif, sans

        public var title: String { self == .serif ? "Serif" : "Sans" }
    }

    public enum Width: String, CaseIterable, Sendable {
        case narrow, medium, wide

        public var title: String {
            switch self {
            case .narrow: return "Narrow"
            case .medium: return "Medium"
            case .wide: return "Wide"
            }
        }
    }

    public enum Theme: String, CaseIterable, Sendable {
        /// Follows the window's light or dark appearance.
        case auto, light, sepia, dark

        public var title: String {
            switch self {
            case .auto: return "Auto"
            case .light: return "Light"
            case .sepia: return "Sepia"
            case .dark: return "Dark"
            }
        }
    }

    public static let sizeRange = 1...7
    public static let defaultSize = 3

    public var font: Font = .serif
    /// A step in `sizeRange`; the stylesheet has one text size per step.
    public var size: Int = ReaderAppearance.defaultSize
    public var width: Width = .medium
    public var theme: Theme = .auto

    public init() {}

    public init(font: Font, size: Int, width: Width, theme: Theme) {
        self.font = font
        self.size = min(max(size, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
        self.width = width
        self.theme = theme
    }

    public var canGrow: Bool { size < Self.sizeRange.upperBound }
    public var canShrink: Bool { size > Self.sizeRange.lowerBound }

    public func resized(by steps: Int) -> ReaderAppearance {
        ReaderAppearance(font: font, size: size + steps, width: width, theme: theme)
    }

    /// The theme as drawn: `auto` follows the window's light or dark appearance.
    public func resolvedTheme(isDark: Bool) -> Theme {
        theme == .auto ? (isDark ? .dark : .light) : theme
    }

    /// Each drawn theme's page colour, as the stylesheet's `--bg` writes it
    /// (`ReaderHTML.stylesheet`) and the toolbar takes it: one place for both.
    public static func backgroundHex(_ theme: Theme) -> String {
        switch theme {
        case .sepia: return "#f6efe0"
        case .dark: return "#1c1c1e"
        case .light, .auto: return "#fbfbf9"
        }
    }

    /// The reader's page colour (`--bg` in `ReaderHTML.stylesheet`): what the
    /// toolbar takes while the reader is open, in place of the page's colour.
    public func backgroundColor(isDark: Bool) -> PageColor {
        let value = UInt32(Self.backgroundHex(resolvedTheme(isDark: isDark)).dropFirst(), radix: 16) ?? 0
        return PageColor(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    /// The attributes the stylesheet's selectors read on the page's root element.
    public var rootAttributes: [(name: String, value: String)] {
        [("data-font", font.rawValue), ("data-size", String(size)), ("data-width", width.rawValue), ("data-theme", theme.rawValue)]
    }
}

// MARK: The stored form

extension ReaderAppearance {
    /// The field names of a stored look, in `stored` and `init(stored:)`.
    public enum StoredField: String, CaseIterable, Sendable {
        case font, size, width, theme
    }

    /// A look as it is kept: each field's raw value (the size a number). The
    /// one place a stored look is written, for the app's look and a site's.
    public var stored: [String: Any] {
        [StoredField.font.rawValue: font.rawValue, StoredField.size.rawValue: size,
         StoredField.width.rawValue: width.rawValue, StoredField.theme.rawValue: theme.rawValue]
    }

    /// A look read back. A value this build does not know (a newer build's
    /// font, a size out of `sizeRange`, a damaged value) reads as that
    /// setting's default, and a missing one too. The one place a stored look is read.
    public init(stored: [String: Any]) {
        let standard = ReaderAppearance()
        let size = (stored[StoredField.size.rawValue] as? Int).flatMap { Self.sizeRange.contains($0) ? $0 : nil }
        self.init(
            font: (stored[StoredField.font.rawValue] as? String).flatMap(Font.init(rawValue:)) ?? standard.font,
            size: size ?? standard.size,
            width: (stored[StoredField.width.rawValue] as? String).flatMap(Width.init(rawValue:)) ?? standard.width,
            theme: (stored[StoredField.theme.rawValue] as? String).flatMap(Theme.init(rawValue:)) ?? standard.theme
        )
    }

    /// The fields whose stored values differ between two looks.
    public func storedFieldsChanged(from previous: ReaderAppearance) -> [StoredField] {
        let now = stored, before = previous.stored
        return StoredField.allCases.filter { "\(now[$0.rawValue] ?? "")" != "\(before[$0.rawValue] ?? "")" }
    }
}

/// Reads and writes `ReaderAppearance` in the app's defaults, one key per
/// setting. A value this build does not know (written by a newer build, or
/// damaged) reads as that setting's default and is left as it is until the
/// person changes the setting.
public struct ReaderAppearanceStore {
    public static let fontKey = "rearc.reader.font"
    public static let sizeKey = "rearc.reader.textSize"
    public static let widthKey = "rearc.reader.width"
    public static let themeKey = "rearc.reader.theme"

    public let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Each field's own key in the defaults.
    static func key(_ field: ReaderAppearance.StoredField) -> String {
        switch field {
        case .font: return fontKey
        case .size: return sizeKey
        case .width: return widthKey
        case .theme: return themeKey
        }
    }

    public func load() -> ReaderAppearance {
        var fields: [String: Any] = [:]
        for field in ReaderAppearance.StoredField.allCases {
            if let value = defaults.object(forKey: Self.key(field)) { fields[field.rawValue] = value }
        }
        return ReaderAppearance(stored: fields)
    }

    /// Writes only what differs from `previous`, so a setting this build could
    /// not read keeps its stored value until that setting is changed.
    public func save(_ appearance: ReaderAppearance, replacing previous: ReaderAppearance) {
        let fields = appearance.stored
        for field in appearance.storedFieldsChanged(from: previous) {
            defaults.set(fields[field.rawValue], forKey: Self.key(field))
        }
    }
}
