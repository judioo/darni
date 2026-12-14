import AppKit
import SwiftUI
import SidebarModel

/// Edit Space sheet: name, theme (Arc's style editor: colours or a
/// gradient, grain and appearance, SIDEBAR-SPEC §4.6), icon (SF Symbols, an emoji or a picture),
/// profile and boosts. Changes apply live, like Arc's editor, except a profile change,
/// which asks first; Done closes the sheet. Done and Delete Space… are
/// Darni's sheet buttons (`DarniSheetButtons`; Return is Done, and no key
/// reaches Delete Space…), and the profile is a Darni pop-up.
struct SpaceEditorView: View {
    let model: BrowserViewModel
    let spaceID: Space.ID
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    /// A profile change waiting for confirmation (the sheet has its own alert).
    @State private var profileChange: SpaceProfileChange?

    var body: some View {
        let store = model.store
        let space = store.space(withID: spaceID)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                SpaceIconView(iconName: space?.iconName ?? "circle.fill", picture: space?.iconPicture, size: 16)
                    .frame(width: 34, height: 34)
                    .background(color(space?.theme ?? .default).opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
                TextField("Space name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
                    // Return in the name is Done (the row gives Return to a field that has the keyboard).
                    .onSubmit(done)
            }

            if let space {
                profileRow(space)
                boostsRow(space)
            }

            ChooseThemeRow(theme: Binding(
                get: { model.store.space(withID: spaceID)?.theme ?? .default },
                set: { model.store.setSpaceTheme(spaceID, theme: $0) }
            ), title: "Edit Theme Color")

            VStack(alignment: .leading, spacing: 6) {
                Text("Icon").font(.headline)
                SpaceIconPicker(iconName: space?.iconName ?? "", picture: space?.iconPicture,
                                setIcon: { store.setSpaceIcon(spaceID, iconName: $0) },
                                setPicture: { store.setSpacePicture(spaceID, picture: $0) })
            }

            DarniSheetButtons(
                primary: DarniSheetButton("Done", action: done),
                destructive: DarniSheetButton("Delete Space…", isEnabled: model.canDeleteSpaces) {
                    dismiss()
                    model.pendingDeletion = .space(spaceID)
                }
            )
        }
        .padding(20)
        .frame(width: 360)
        .modifier(SessionCrossingPrompt(
            text: profileChange.map(model.spaceProfileChangeMessage),
            isPresented: { profileChange != nil },
            cancel: { profileChange = nil },
            confirm: {
                if let change = profileChange { model.changeSpaceProfile(change.spaceID, to: change.profileID) }
                profileChange = nil
            }
        ))
        .onAppear {
            name = space?.name ?? ""
        }
        // Last: the question's card (`SessionCrossingPrompt`) takes the sheet's inks too.
        .darniSheetChrome()
    }

    static let profileLabel = "Profile"
    static let newProfileTitle = "New Profile…"
    static let newContainerTitle = "New Container for This Space"

    /// The profile pop-up's choices: every profile, the space's own checked
    /// and off (`SpaceProfileChoices`' rows, as a Darni pop-up's).
    static func profileOptions(for space: Space, store: SidebarStore) -> (options: [(value: Profile.ID, title: String)], current: Profile.ID) {
        (store.profileMenuRows(active: space.profileID).map { ($0.id, $0.title) }, store.owningProfileID(of: space.profileID))
    }

    /// What the pop-up offers besides a profile, as the space's Change Profile menu does.
    @MainActor
    static func profileActions(for space: Space, model: BrowserViewModel) -> [DarniMenuItem] {
        var items = [DarniMenuItem(newProfileTitle) { model.beginProfileCreation(forSpace: space.id) }]
        // A container's space shows Container: On in the space menu instead.
        if model.store.container(ofSpace: space.id) == nil {
            items.append(DarniMenuItem(newContainerTitle) { model.createContainerForSpace(space.id) })
        }
        return items
    }

    private func profileRow(_ space: Space) -> some View {
        let choices = Self.profileOptions(for: space, store: model.store)
        return HStack {
            Text(Self.profileLabel).font(.headline)
            Spacer()
            // Darni's pop-up, the Settings pop-ups' look: never a stock menu. A choice asks first (`profileChange`).
            SettingsPopUp(label: Self.profileLabel, selection: Binding(
                get: { choices.current },
                set: { profileChange = SpaceProfileChange(spaceID: space.id, profileID: $0) }
            ), options: choices.options, unavailable: [choices.current], more: Self.profileActions(for: space, model: model))
            .darniHelp("Choose this space's session container")
        }
    }

    /// Off here overrides the profile's boosts for this space only; with the profile's switch off there is nothing to override.
    private func boostsRow(_ space: Space) -> some View {
        let profileOn = model.store.boostLibrary(for: space.profileID).masterEnabled
        return Toggle(isOn: Binding(
            get: { model.store.space(withID: spaceID)?.boostsEnabled ?? true },
            set: { model.setSpaceBoostsEnabled($0, for: spaceID) }
        )) {
            Text("Boosts").font(.headline)
        }
        .toggleStyle(.switch)
        .disabled(!profileOn)
        .help(profileOn ? "Run this profile's boosts in this space" : "Boosts are off for this profile")
    }

    private func color(_ theme: SpaceTheme) -> Color {
        Color(red: theme.red, green: theme.green, blue: theme.blue)
    }

    private func done() {
        commitName()
        dismiss()
    }

    private func commitName() {
        model.store.renameSpace(spaceID, to: name)
    }
}
