import Foundation

// The owner's report of 2026-12-08 (docs/bugs/DOWNLOADS-NO-INDICATOR-2026-12-08.md):
// a click on a download showed nothing, so it was clicked seven times and
// saved seven copies. What the sidebar shows when a download starts and
// while it runs is decided here, pure, and drawn by the bottom bar.

/// A download that started in this session, as the person sees it start:
/// once it has a place to be saved (after Save, when each file is asked for).
public struct DownloadStartCue: Equatable, Sendable {
    /// Counts the session's starts; each cue has its own.
    public var serial: Int
    public var id: String
    public var fileName: String
    /// The same file started a moment ago too (`DownloadStartCues.repeatWindow`).
    public var isRepeat: Bool

    public init(serial: Int, id: String, fileName: String, isRepeat: Bool = false) {
        self.serial = serial
        self.id = id
        self.fileName = fileName
        self.isRepeat = isRepeat
    }
}

/// Turns the download list's changes into start cues.
///
/// A new download is first reported with no destination: the engine has not
/// chosen one, or the save panel is still open. Its cue waits for the
/// destination, so a file icon drops into the Library button after Save, as
/// in Arc, and a cancelled panel shows nothing. A row restored from history
/// (not in progress when it arrives) never cues.
public struct DownloadStartCues: Sendable {
    /// A second start of the same file within this long is a repeat.
    public static let repeatWindow: TimeInterval = 10

    private var waiting: Set<String> = []
    private var recent: [(key: String, url: String, at: Date)] = []
    private var serial = 0

    public init() {}

    /// Rows inserted in progress that have no destination yet.
    public var waitingCount: Int { waiting.count }

    /// Whether a change to the list can matter here: a row the event made
    /// while its download was in progress, or a row still waiting for its
    /// destination. A history the engine replays (thousands of finished rows)
    /// is neither, so nothing is looked up for it.
    public func wants(inserted: Bool, id: String, state: DownloadState) -> Bool {
        (inserted && state == .inProgress) || waiting.contains(id)
    }

    /// One change to the list that `wants` asked for. `started`: the event
    /// made a new row and its download was in progress. `record`: the row as
    /// it is now (later events of the same batch applied), nil when it is gone.
    public mutating func note(started: Bool, record: DownloadRecord?, now: Date) -> DownloadStartCue? {
        guard let record else { return nil }
        if started { waiting.insert(record.id) }
        guard waiting.contains(record.id) else { return nil }
        switch record.state {
        case .cancelled, .interrupted:
            waiting.remove(record.id)
            return nil
        case .inProgress, .complete:
            guard !record.targetPath.isEmpty else { return nil }
        }
        waiting.remove(record.id)
        serial += 1
        recent.removeAll { now.timeIntervalSince($0.at) > Self.repeatWindow }
        let key = Self.fileKey(forPath: record.targetPath)
        let isRepeat = recent.contains { $0.key == key || (!record.url.isEmpty && $0.url == record.url) }
        recent.append((key, record.url, now))
        return DownloadStartCue(serial: serial, id: record.id, fileName: record.fileName, isRepeat: isRepeat)
    }

    /// The row is gone before it had a destination.
    public mutating func forget(_ id: String) {
        waiting.remove(id)
    }

    /// The file a path names, whichever copy it is: its folder and its name
    /// without the " (2)" an engine adds to a name that is taken. A page that
    /// makes its file anew for each click gives each copy its own address, so
    /// the address alone does not tell a repeat.
    public static func fileKey(forPath path: String) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        return folder + "/" + originalName(of: (path as NSString).lastPathComponent)
    }

    /// "Report (2).docx" → "Report.docx".
    public static func originalName(of fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension
        var stem = (fileName as NSString).deletingPathExtension
        if stem.hasSuffix(")"), let open = stem.lastIndex(of: "("), open > stem.startIndex,
           stem[stem.index(before: open)] == " " {
            let digits = stem[stem.index(after: open) ..< stem.index(before: stem.endIndex)]
            if !digits.isEmpty, digits.allSatisfy(\.isNumber) {
                stem = String(stem[..<stem.index(before: open)])
            }
        }
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    /// The note for a repeat: the file's own name, shortened in the middle.
    public static func repeatNote(fileName: String, limit: Int = 36) -> String {
        var name = originalName(of: fileName)
        if name.count > limit, limit > 8 {
            let head = (limit - 1) / 2
            name = "\(name.prefix(head))…\(name.suffix(limit - 1 - head))"
        }
        return "Another copy of “\(name)” is downloading"
    }
}

/// The start cue's motion: a file icon shows above the Library button,
/// rests long enough to be seen, and drops into the box, which then bounces.
/// Under Reduce Motion it fades in and out above the button and does not move.
public enum DownloadStartCueMotion {
    /// The icon's side, and how far above the button's centre it starts.
    public static let iconSize: Double = 28
    public static let rise: Double = 58
    public static let appear: TimeInterval = 0.12
    public static let hold: TimeInterval = 0.2
    public static let drop: TimeInterval = 0.3
    /// When the icon reaches the box.
    public static var duration: TimeInterval { appear + hold + drop }
    /// Under Reduce Motion the icon stays this long in all.
    public static let stillDuration: TimeInterval = 0.9
    public static let stillFade: TimeInterval = 0.15

    public struct Pose: Equatable, Sendable {
        /// Points from the button's centre; negative is above it.
        public var offset: Double
        public var scale: Double
        public var opacity: Double

        public static let gone = Pose(offset: 0, scale: 0.4, opacity: 0)
    }

    public static func duration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? stillDuration : duration
    }

    public static func pose(elapsed: TimeInterval, reduceMotion: Bool) -> Pose {
        let t = max(elapsed, 0)
        if reduceMotion {
            guard t < stillDuration else { return Pose(offset: -rise, scale: 1, opacity: 0) }
            let fade = min(t / stillFade, (stillDuration - t) / stillFade, 1)
            return Pose(offset: -rise, scale: 1, opacity: fade)
        }
        if t < appear {
            let p = t / appear
            let eased = 1 - (1 - p) * (1 - p)
            return Pose(offset: -rise, scale: 0.6 + 0.4 * eased, opacity: p)
        }
        if t < appear + hold { return Pose(offset: -rise, scale: 1, opacity: 1) }
        guard t < duration else { return .gone }
        let q = (t - appear - hold) / drop
        // Falls faster as it goes, and is drawn into the box at the end.
        let fall = q * q
        return Pose(offset: -rise * (1 - fall), scale: 1 - 0.6 * fall, opacity: q < 0.7 ? 1 : 1 - (q - 0.7) / 0.3)
    }
}

/// What the Library button shows of the downloads that are running.
public enum LibraryButtonProgress: Equatable, Sendable {
    case none
    /// Running, total size not known.
    case indeterminate
    /// 0…1 of every running download together.
    case fraction(Double)

    /// A download that has just started still shows a little of the ring.
    public static let minimumFraction = 0.03

    public init(activeCount: Int, activeFraction: Double?) {
        guard activeCount > 0 else {
            self = .none
            return
        }
        if let activeFraction {
            self = .fraction(min(max(activeFraction, Self.minimumFraction), 1))
        } else {
            self = .indeterminate
        }
    }

    /// VoiceOver's value for the Library button; nil while nothing runs.
    public func accessibilityValue(activeCount: Int) -> String? {
        let count = activeCount == 1 ? "1 download in progress" : "\(activeCount) downloads in progress"
        switch self {
        case .none: return nil
        case .indeterminate: return count
        case .fraction(let fraction): return "\(count), \(Int((fraction * 100).rounded())) percent"
        }
    }
}

/// Settings › Profiles › Download location, as Arc's pop-up: the folder,
/// Other…, and Ask every time under a line.
public enum DownloadLocationChoice: Hashable, Sendable {
    /// Save to the folder without asking.
    case folder
    /// Choose another folder, and save there without asking.
    case other
    /// A save panel for each download.
    case askEveryTime
}

public enum DownloadLocationMenu {
    public struct Row: Equatable, Sendable {
        public var choice: DownloadLocationChoice
        public var title: String
        public var isChecked: Bool
        public var isEnabled: Bool
        /// A line is drawn above this row.
        public var startsGroup: Bool
        /// The folder's row has the folder's symbol.
        public var systemImage: String?
        /// Why the row is off, for VoiceOver.
        public var help: String?
    }

    /// The control's name, in Settings and in the downloads tray.
    public static let label = "Download location"
    public static let otherTitle = "Other…"
    public static let askTitle = "Ask every time"
    /// The folder's row when the folder has no name (a volume's root).
    public static let unnamedFolder = "Download folder"
    public static let folderSymbol = "folder"
    public static let cannotAskHelp = "This engine cannot ask where to save a download"
    /// The downloads tray's first row, above the choices: the folder in Finder.
    public static let showFolderTitle = "Show Download Folder"

    public static func folderTitle(_ folderName: String) -> String {
        folderName.isEmpty ? unnamedFolder : folderName
    }

    /// `canAsk`: the engine can show a save panel for a download.
    public static func rows(folderName: String, asks: Bool, canAsk: Bool) -> [Row] {
        let asking = asks && canAsk
        return [
            Row(choice: .folder, title: folderTitle(folderName), isChecked: !asking, isEnabled: true, startsGroup: false,
                systemImage: folderSymbol),
            Row(choice: .other, title: otherTitle, isChecked: false, isEnabled: true, startsGroup: false),
            Row(choice: .askEveryTime, title: askTitle, isChecked: asking, isEnabled: canAsk, startsGroup: true,
                help: canAsk ? nil : cannotAskHelp),
        ]
    }

    /// What the closed pop-up shows: the choice in effect.
    public static func buttonTitle(folderName: String, asks: Bool, canAsk: Bool) -> String {
        asks && canAsk ? askTitle : folderTitle(folderName)
    }
}
