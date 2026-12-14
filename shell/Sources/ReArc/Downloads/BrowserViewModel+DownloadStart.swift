import AppKit
import SidebarModel

/// What Darni says when a download starts, beside the Library button's cue
/// (owner report 2026-12-08: with nothing shown, one file was clicked seven
/// times and saved seven times).
extension BrowserViewModel {
    /// `DownloadsController.onStarted`.
    func installDownloadStartNotes() {
        downloads.onStarted = { [weak self] cue, origin in self?.downloadStarted(cue, origin: origin) }
        // A private window's downloads are its session's alone (PD-01). An off-the-record page of no
        // private window (a Peek's) downloads into the shared list, as before.
        downloads.isPrivateWindowSession = { [weak self] session in
            self?.privateWindows.values.contains { $0.session == session } ?? false
        }
    }

    /// The toast for a start, or nil for none: only a repeat gets one (the
    /// same file started a moment ago), and nothing from a private window, or
    /// from a page whose window is not known, is named on screen.
    static func downloadStartNote(for cue: DownloadStartCue, origin: DownloadOrigin?) -> String? {
        guard cue.isRepeat, let origin, !origin.isPrivate else { return nil }
        return DownloadStartCues.repeatNote(fileName: cue.fileName)
    }

    func downloadStarted(_ cue: DownloadStartCue, origin: DownloadOrigin?) {
        // The cue is a picture: VoiceOver hears it. A private window's file is not named.
        let spoken = origin?.isPrivate == false ? "Downloading \(cue.fileName)" : "Download started"
        DownloadStartAnnouncer.announce(spoken)
        if let note = Self.downloadStartNote(for: cue, origin: origin) {
            showToast(note, systemImage: "arrow.down.circle")
        }
    }
}

/// Speaks a download's start to VoiceOver (a test listens here instead).
enum DownloadStartAnnouncer {
    static var announce: (String) -> Void = { text in
        guard let element = NSApp?.mainWindow ?? NSApp?.keyWindow else { return }
        NSAccessibility.post(element: element, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }
}
