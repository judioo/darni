import SidebarModel
import SwiftUI

/// Settings › Account's iCloud box: "Save a Copy of What's in iCloud", how the last one
/// went, and the copies kept, each with Delete (security/PRE-mac-icloud-save-a-copy.md).
/// It shows when a copy was saved and how many items it has: never what is in one.
struct CloudCopyRows: View {
    let model: BrowserViewModel
    /// Asks before a copy is deleted (the pane's own confirmation).
    let delete: (SidebarBackup.CloudCopyFile) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(CloudSidebarCopy.button) { model.saveCloudCopy() }
                .controlSize(.small)
                .disabled(!model.canSaveCloudCopy)
            status
            ForEach(model.cloudCopies) { file in
                let saved = Self.savedText(file)
                HStack(spacing: 8) {
                    Text(saved).font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(CloudSidebarCopy.deleteButton, role: .destructive) { delete(file) }
                        .controlSize(.small)
                        .accessibilityLabel(CloudSidebarCopy.deleteLabel(saved: saved))
                }
            }
            Text(CloudSidebarCopy.keptText(backupFolder: model.sidebarBackupFolderName))
                .font(.system(size: 11)).foregroundStyle(SettingsColors.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// When a copy was saved, as its row and its question say it.
    static func savedText(_ file: SidebarBackup.CloudCopyFile) -> String {
        file.savedAt.formatted(date: .abbreviated, time: .shortened)
    }

    @ViewBuilder
    private var status: some View {
        switch model.cloudCopy {
        case .idle:
            if !model.isSyncEnabled { line(CloudSidebarCopy.syncOffNote) }
        case .saving(let count):
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                line(CloudSidebarCopy.readingText(count))
            }
        case .stalled(let message):
            line(message)
        case .saved(let count):
            line(CloudSidebarCopy.savedText(count))
        case .failed(let message):
            Text(message).font(.system(size: 11)).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
