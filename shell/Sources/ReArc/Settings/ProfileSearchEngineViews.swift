import SidebarModel
import SwiftUI

/// Settings › Profiles' Search engine row for one profile, as the pop-up
/// shows it: the profile's engines, its default, and whether it can change.
/// Nil when no engine source exists (Chromium before `search_engines`).
struct ProfileSearchEngineRow: Equatable {
    var options: [SearchEngineChoice]
    var selection: SearchEngineChoice.ID?
    /// False while the list loads, and while policy manages the default.
    var isEditable: Bool

    init?(model: BrowserViewModel, profileID: Profile.ID) {
        guard let search = model.activeSearchEngineSettings else { return nil }
        options = search.engines(for: profileID)
        selection = search.defaultEngine(for: profileID)
        isEditable = !options.isEmpty && search.isEditable(for: profileID)
    }
}

/// Settings › Profiles' "Search suggestions" switch for one profile, as the row shows it:
/// whether the command bar asks the profile's search engine as the person types, and the
/// line that names the engine. Off until the person turns it on. A private window never
/// asks, whatever it says.
struct ProfileSearchSuggestionsRow: Equatable {
    var isOn: Bool
    /// What the switch sends, and to which engine.
    var note: String
    /// False for an engine Darni has no suggest address for: the switch then changes nothing.
    var hasSuggestions: Bool

    init(model: BrowserViewModel, profileID: Profile.ID) {
        // The engine the pop-up above it shows. Nil while its list loads.
        let engine = model.activeSearchEngineSettings?.defaultProvider(for: profileID)
        isOn = model.asksForSearchSuggestions(in: profileID)
        note = SearchSuggestionsPreference.note(engine: engine)
        hasSuggestions = engine.map { SearchSuggestionRules.pinnedEngine(for: $0) != nil } ?? true
    }
}

/// The row's box. The pop-up is Darni's own (`SettingsPopUp`); the engine's
/// search settings page is never opened from here.
struct ProfileSearchEngineGroup: View {
    let model: BrowserViewModel
    let profile: Profile

    static let label = "Search engine"

    var body: some View {
        if let row = ProfileSearchEngineRow(model: model, profileID: profile.id) {
            let suggestions = ProfileSearchSuggestionsRow(model: model, profileID: profile.id)
            SettingsGroup {
                SettingsLabeledRow(label: Self.label) {
                    SettingsPopUp(label: Self.label, selection: Binding(
                        get: { row.selection ?? "" },
                        set: { model.setDefaultSearchEngine($0, for: profile.id) }
                    ), options: row.options.map { ($0.id, $0.name) })
                    .disabled(!row.isEditable)
                }
                SettingsSwitchRow(label: SearchSuggestionsPreference.title, detail: suggestions.note, isOn: Binding(
                    get: { suggestions.isOn },
                    set: { model.setAsksForSearchSuggestions($0, in: profile.id) }
                ))
                .disabled(!suggestions.hasSuggestions)
            }
        }
    }
}

/// Settings › Profiles' Download location, as Arc's pop-up: the folder
/// downloads are saved to, Other… (Darni's own folder chooser) and, under a
/// line, Ask every time (a save panel for each download). One choice for
/// every profile. Until 2026-12-08 the row had the folder and Change… only,
/// and Ask every time was in the downloads tray's folder menu, which shows
/// only while a download runs.
struct DownloadLocationRow: View {
    let downloads: DownloadsController

    static let label = "Download location"

    var body: some View {
        DownloadLocationRowContent(folderName: DownloadLocationText.folderName(downloads.directory),
                                   asks: downloads.askWhereToSave, canAsk: downloads.canAskWhereToSave) {
            downloads.chooseLocation($0)
        }
    }
}

/// The row for a folder's name, in the 341 pt box beside the profile list
/// (`ProfilesSettingsPane.detailWidth`). The pop-up keeps its own width and
/// goes first; a long folder name is shortened in the middle (its tooltip has
/// it whole), so the label and its detail line each keep one line.
struct DownloadLocationRowContent: View {
    let folderName: String
    var asks = false
    var canAsk = true
    let choose: (DownloadLocationChoice) -> Void
    @State private var opener = DarniMenuOpener()

    static let detail = "Shared by every profile."
    /// The most the pop-up's title takes: beside the pop-up, "Download
    /// location" still has its 112 pt in the 341 pt box.
    static let titleMaxWidth: CGFloat = 104

    /// The pop-up's rows as a Darni menu's (`DownloadLocationMenu`).
    static func items(folderName: String, asks: Bool, canAsk: Bool, choose: @escaping (DownloadLocationChoice) -> Void) -> [DarniMenuItem] {
        var items: [DarniMenuItem] = []
        for row in DownloadLocationMenu.rows(folderName: folderName, asks: asks, canAsk: canAsk) {
            if row.startsGroup { items.append(.separator) }
            let systemImage: String? = row.choice == .folder ? "folder" : nil
            items.append(DarniMenuItem(row.title, systemImage: systemImage, isEnabled: row.isEnabled, isChecked: row.isChecked,
                                       help: row.isEnabled ? nil : "This engine cannot ask where to save a download") {
                choose(row.choice)
            })
        }
        return items
    }

    var body: some View {
        let title = DownloadLocationMenu.buttonTitle(folderName: folderName, asks: asks, canAsk: canAsk)
        SettingsLabeledRow(label: DownloadLocationRow.label, detail: Self.detail) {
            // Darni's own menu under Darni's own button, as `SettingsPopUp`: never a stock pop-up.
            Button(action: open) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: Self.titleMaxWidth, alignment: .leading)
                        .fixedSize()
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .frame(minWidth: 110, minHeight: 24)
                .background(SettingsColors.button, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(DarniMenuHost(opener: opener).accessibilityHidden(true))
            .onKeyPress(.downArrow) { open(); return .handled }
            .onKeyPress(.upArrow) { open(); return .handled }
            .help(title)
            .accessibilityLabel(DownloadLocationRow.label)
            .accessibilityValue(title)
            .accessibilityAction(.showMenu, open)
            .fixedSize()
            .layoutPriority(1)
        }
    }

    private func open() {
        opener.view?.openBelow(Self.items(folderName: folderName, asks: asks, canAsk: canAsk, choose: choose), label: DownloadLocationRow.label)
    }
}
