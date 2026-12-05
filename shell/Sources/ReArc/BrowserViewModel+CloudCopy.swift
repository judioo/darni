import Foundation
import SidebarModel

/// "Save a Copy of What's in iCloud" (Settings › Account; security/PRE-mac-icloud-save-a-copy.md):
/// everything in the sidebar's iCloud zone, read as a look reads it and saved as one file in
/// the sidebar's Backups folder. It runs only when the person presses the button, only while
/// Sync Sidebar is on and iCloud is signed in, and changes nothing in iCloud or in the
/// sidebar. What it says afterwards is a count. Nothing here logs: the copy holds the
/// person's titles and addresses.
extension BrowserViewModel {
    /// The button: Sync Sidebar is on, and no copy is being saved.
    var canSaveCloudCopy: Bool { isSyncEnabled && !cloudCopy.isSaving }

    /// The copies kept, newest first (at most `SidebarBackup.cloudCopiesKept`).
    var cloudCopies: [SidebarBackup.CloudCopyFile] {
        _ = cloudCopiesRevision
        return SidebarBackup.cloudCopies(besides: persistence.fileURL)
    }

    /// Reads iCloud and saves the copy. A refusal (sync off, signed out, out of reach, a
    /// test run, nothing there) is said in `cloudCopy`, and no file is made.
    func saveCloudCopy() {
        guard let control = syncControl, !cloudCopy.isSaving else { return }
        cloudCopy = .saving(nil)
        let sidebarFile = persistence.fileURL
        Task { @MainActor [weak self] in
            let read = await control.readCloudSidebarCopy { [weak self] step in
                guard let self, self.cloudCopy.isSaving else { return }
                switch step {
                case .account: break
                case .records(let count): self.cloudCopy = .saving(count)
                case .stalled(let message): self.cloudCopy = .stalled(message)
                }
            }
            guard let self else { return }
            switch read {
            case .refused(let why):
                self.cloudCopy = .failed(why.message)
            case .read(let copy):
                // Encoding and writing a few megabytes stays off the main thread.
                let saved = await Task.detached(priority: .userInitiated) {
                    (try? SidebarBackup.writeCloudCopy(copy, besides: sidebarFile)) != nil
                }.value
                self.cloudCopy = saved ? .saved(copy.records.count) : .failed(CloudSidebarCopyRefusal.notSaved.message)
                self.cloudCopiesRevision += 1
            }
        }
    }

    /// Settings' Delete, once confirmed.
    func deleteCloudCopy(_ file: SidebarBackup.CloudCopyFile) {
        SidebarBackup.deleteCloudCopy(file, besides: persistence.fileURL)
        cloudCopiesRevision += 1
    }
}

/// How saving a copy of iCloud is going, or went.
enum CloudCopyState: Equatable {
    case idle
    /// Reading iCloud: items read so far, once the first batch is in.
    case saving(Int?)
    /// Nothing new for a while; the read carries on.
    case stalled(String)
    /// Saved, with this many items.
    case saved(Int)
    case failed(String)

    var isSaving: Bool {
        switch self {
        case .saving, .stalled: return true
        case .idle, .saved, .failed: return false
        }
    }
}
