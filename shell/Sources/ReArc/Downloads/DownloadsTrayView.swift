import AppKit
import SidebarModel
import SwiftUI
import UniformTypeIdentifiers

/// The sidebar's downloads button: an arrow that fills a progress ring while
/// files transfer, pulses when one starts, and shows an orange dot when a
/// download needs attention. Click for the tray.
struct DownloadsButton: View {
    let downloads: DownloadsController
    let isPresented: Binding<Bool>
    /// Opens Library › Downloads (the popover lists only the newest rows).
    var showAll: (() -> Void)?
    @State private var pulse = false

    var body: some View {
        Button { isPresented.wrappedValue.toggle() } label: {
            ZStack {
                if let fraction = downloads.activeFraction {
                    Circle()
                        .stroke(Color.primary.opacity(0.12), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: max(fraction, 0.03))
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.25), value: fraction)
                } else if downloads.activeCount > 0 {
                    // Unknown total: an indeterminate spinner ring.
                    ProgressView().controlSize(.mini).scaleEffect(0.8)
                }
                Image(systemName: "arrow.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(downloads.activeCount > 0 ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    .offset(y: pulse ? 2 : 0)
            }
            .frame(width: 18, height: 18)
            .overlay(alignment: .topTrailing) {
                if downloads.hasDangerous {
                    Circle().fill(Color.orange).frame(width: 6, height: 6).offset(x: 2, y: -2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .darniHelp(helpText)
        // Without it VoiceOver reads the arrow symbol's name, "Down".
        .accessibilityLabel("Downloads")
        .onChange(of: downloads.startCount) { _, _ in
            withAnimation(.spring(duration: 0.18, bounce: 0.6)) { pulse = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                withAnimation(.spring(duration: 0.3, bounce: 0.4)) { pulse = false }
            }
        }
        .popover(isPresented: isPresented, arrowEdge: .top) {
            DownloadsTrayView(downloads: downloads, showAll: showAll)
        }
    }

    private var helpText: String {
        let active = downloads.activeCount
        return active > 0 ? "Downloads — \(active) in progress" : "Downloads"
    }
}

extension DownloadLocationMenu {
    /// The choices as a Darni menu's rows: the model's rows (`rows`), a line
    /// above each that starts a group. Settings › Profiles › Download
    /// location and the downloads tray both open these.
    static func items(folderName: String, asks: Bool, canAsk: Bool, choose: @escaping (DownloadLocationChoice) -> Void) -> [DarniMenuItem] {
        var items: [DarniMenuItem] = []
        for row in rows(folderName: folderName, asks: asks, canAsk: canAsk) {
            if row.startsGroup { items.append(.separator) }
            items.append(DarniMenuItem(row.title, systemImage: row.systemImage, isEnabled: row.isEnabled, isChecked: row.isChecked,
                                       help: row.help) {
                choose(row.choice)
            })
        }
        return items
    }

    /// The choices for the controller as it is now, acted on through `chooseLocation`.
    static func items(for downloads: DownloadsController) -> [DarniMenuItem] {
        items(folderName: DownloadLocationText.folderName(downloads.directory), asks: downloads.askWhereToSave,
              canAsk: downloads.canAskWhereToSave) { [weak downloads] in downloads?.chooseLocation($0) }
    }

    /// The downloads tray's folder menu: Show Download Folder, then the same choices under a line.
    static func trayItems(for downloads: DownloadsController) -> [DarniMenuItem] {
        [DarniMenuItem(showFolderTitle) { [weak downloads] in downloads?.revealDirectory() }, .separator] + items(for: downloads)
    }
}

/// The tray's top row, also above Library › Downloads' list: the folder
/// downloads are saved to, with its menu, and Clear.
struct DownloadsTrayHeader: View {
    let downloads: DownloadsController
    /// The popover's "Downloads" title; the Library has its own search instead.
    var showsTitle = true
    /// A private window's tray: Clear is for its session's rows.
    var privateSession: UUID?

    var body: some View {
        HStack(spacing: 8) {
            if showsTitle { Text("Downloads").font(.headline) }
            Spacer()
            // Darni's own menu, and the same rows as Settings › Profiles › Download location, acted on the
            // same way (`chooseLocation`). It was a stock menu whose Change Download Folder… left Ask on,
            // where Other… in Settings turns it off (consistency's should 2, review of 9f451c7ac..f423c202a).
            DarniMenuButton(label: DownloadLocationMenu.label, items: { DownloadLocationMenu.trayItems(for: downloads) }) {
                // Its own colour: the tray is never the key window, and a control's own ink fades there.
                HStack(spacing: 3) {
                    Label(downloads.directory.lastPathComponent, systemImage: DownloadLocationMenu.folderSymbol)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .font(.caption)
                .foregroundStyle(Color(nsColor: DownloadsTrayView.folderLabelColor))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityValue(DownloadLocationMenu.buttonTitle(folderName: DownloadLocationText.folderName(downloads.directory),
                                                                 asks: downloads.askWhereToSave, canAsk: downloads.canAskWhereToSave))
            .darniHelp(DownloadLocationText.savedTo(downloads.directory))
            Button("Clear") {
                if let privateSession { downloads.clearFinished(inPrivateSession: privateSession) } else { downloads.clearFinished() }
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .disabled(!(privateSession.map { downloads.privateDownloads.list(in: $0).summary.finished > 0 } ?? downloads.hasFinished))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// The tray popover: recent downloads newest first, with progress and
/// per-row actions; the folder downloads are saved to; Clear. Library ›
/// Downloads lists every row in its own table (`DownloadsLibraryTable`).
struct DownloadsTrayView: View {
    /// Rows the popover lists. It is open while a download starts, which is
    /// when Chromium replays its history: every update copied and diffed a
    /// `ForEach` over the whole list.
    static let popoverLimit = DownloadList.defaultLimit

    let downloads: DownloadsController
    /// The popover's "Show All" (Library › Downloads); nil hides it.
    var showAll: (() -> Void)?
    /// A private window's tray lists its session's downloads and no others
    /// (PD-01); a browser window's lists the shared ones, which have none of a
    /// private window's.
    var privateSession: UUID?

    static let privateEmptyText = "No downloads in this private window"
    static let privateNote = "This list is forgotten when the window closes. The files stay where they were saved."

    /// The rows a tray lists.
    static func records(of downloads: DownloadsController, privateSession: UUID?) -> [DownloadRecord] {
        if let privateSession { return Array(downloads.privateDownloads.list(in: privateSession).records.prefix(popoverLimit)) }
        return Array(downloads.records.prefix(popoverLimit))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DownloadsTrayHeader(downloads: downloads, privateSession: privateSession)
            Divider()
            let records = Self.records(of: downloads, privateSession: privateSession)
            if records.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(privateSession == nil ? "No downloads yet" : Self.privateEmptyText).font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(records) { record in
                            DownloadRowView(record: record, downloads: downloads)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 360)
                if privateSession == nil, let showAll, let title = Self.showAllTitle(total: downloads.historyCount, shown: records.count) {
                    Divider()
                    Button(title, action: showAll)
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
            if privateSession != nil {
                Divider()
                Text(Self.privateNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        }
        .frame(width: 340)
        // Show All counts the engine's whole history, which loads on the
        // session's first download or here (a no-op once it has). A private
        // window's tray has no history to count.
        .onAppear { if privateSession == nil { downloads.loadEngineHistory() } }
    }

    /// The folder menu's label. A borderless menu drew it as inactive,
    /// because the tray never becomes key: light lavender on the tray's grey.
    /// A plain menu draws this instead, at least 4.5:1 on the tray in either
    /// appearance (`DownloadsTrayContrastTests`).
    static let folderLabelColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.72)
            : NSColor(white: 0, alpha: 0.66)
    }

    /// The footer's title: every download in the history, archived rows
    /// included; no count while the engine's history is still loading; nil
    /// when the popover already lists them all.
    static func showAllTitle(total: Int?, shown: Int) -> String? {
        guard let total else { return "Show All Downloads" }
        return total > shown ? "Show All \(total.formatted()) Downloads" : nil
    }
}

struct DownloadRowView: View {
    let record: DownloadRecord
    let downloads: DownloadsController
    @State private var hovering = false
    @State private var confirmingKeep = false

    /// Waiting for Keep or Discard (Chromium's warning, or the danger code).
    private var isWarned: Bool { downloads.needsDecision(record) }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: 3) {
                Text(record.fileName)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .strikethrough(record.state == .cancelled, color: .secondary)
                if record.isActive, !isWarned {
                    ProgressView(value: record.fractionCompleted ?? 0)
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                        .tint(record.isPaused ? .secondary : .accentColor)
                        .opacity(record.fractionCompleted == nil ? 0.4 : 1)
                }
                Text(downloads.warningText(for: record) ?? record.statusText)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(statusStyle)
                    .lineLimit(1)
                if let original = record.originalName {
                    // Max › Tidy Downloads renamed it: the name it came with.
                    Text("Was “\(original)”")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .darniHelp(original)
                }
                if isWarned {
                    dangerActions
                }
            }
            Spacer(minLength: 4)
            if !isWarned { trailingActions }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isWarned ? Color.orange.opacity(0.1) : Color.primary.opacity(hovering ? 0.06 : 0))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // Arc: a click opens the file; drag it out to Finder or another app.
        .onTapGesture { if record.hasFileOnDisk { downloads.perform(.open, on: record.id) } }
        .onDrag { record.hasFileOnDisk ? DownloadDrag.provider(for: record.targetPath) : NSItemProvider() }
        .downloadMenu(for: record, downloads: downloads)
        .darniHelp(record.url)
    }

    private var icon: some View {
        ZStack(alignment: .bottomTrailing) {
            // An image shows itself, as Arc's indicator does; other files their QuickLook preview or icon.
            DownloadFileIcon(fileName: record.fileName, path: record.hasFileOnDisk ? record.targetPath : "", size: 30, kind: .thumbnail)
                .opacity(record.state == .complete || record.isActive ? 1 : 0.5)
            if isWarned {
                badge("exclamationmark.triangle.fill", .orange)
            } else if record.state == .interrupted {
                badge("exclamationmark.circle.fill", .red)
            }
        }
    }

    private func badge(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 11))
            .foregroundStyle(.white, color)
            .offset(x: 3, y: 3)
    }

    private var statusStyle: AnyShapeStyle {
        if isWarned { return AnyShapeStyle(Color.orange) }
        if record.state == .interrupted { return AnyShapeStyle(Color.red) }
        return AnyShapeStyle(.secondary)
    }

    @ViewBuilder
    private var trailingActions: some View {
        HStack(spacing: 2) {
            if record.isActive {
                if record.isPaused {
                    rowButton("play.fill", "Resume", enabled: record.canResume) { downloads.perform(.resume, on: record.id) }
                } else {
                    rowButton("pause.fill", "Pause") { downloads.perform(.pause, on: record.id) }
                }
                rowButton("xmark", "Cancel") { downloads.perform(.cancel, on: record.id) }
            } else if record.state == .interrupted, record.canResume {
                rowButton("arrow.clockwise", "Resume") { downloads.perform(.resume, on: record.id) }
            } else if record.hasFileOnDisk {
                rowButton("magnifyingglass", "Show in Finder") { downloads.perform(.reveal, on: record.id) }
            }
        }
        .opacity(hovering || record.isActive ? 1 : 0.55)
    }

    private var dangerActions: some View {
        HStack(spacing: 8) {
            Button("Discard", role: .destructive) { downloads.discard(record.id) }
                .controlSize(.small)
            if downloads.canKeep(record) {
                Button("Keep…") { confirmingKeep = true }
                    .controlSize(.small)
                    .darniHelp("Save this file even though it may be harmful")
                    .confirmationDialog(
                        "Keep \(record.fileName)?",
                        isPresented: $confirmingKeep
                    ) {
                        Button("Keep Anyway", role: .destructive) { downloads.keep(record.id) }
                        Button("Discard") { downloads.discard(record.id) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("\(downloads.warningText(for: record) ?? "This file may be harmful"). Only keep it if you trust its source.")
                    }
            } else if downloads.canReviewDangerous {
                Button("Review…") { downloads.reviewDangerousPage?() }
                    .controlSize(.small)
                    .darniHelp("Keep or discard it on the Downloads page")
            }
        }
        .padding(.top, 2)
    }

    private func rowButton(_ symbol: String, _ help: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .disabled(!enabled)
        .darniHelp(help)
    }
}

/// A download's menu (`DownloadMenu`), the same in the tray, the bottom
/// bar's recent downloads and Library › Downloads: Darni's items alone. As a
/// SwiftUI `contextMenu` macOS put "Ask Siri" at its head (a row offers its
/// file for dragging), so it is an `NSMenu` that allows no system items.
enum DownloadRowMenu {
    static func menu(for records: [DownloadRecord], downloads: DownloadsController) -> NSMenu {
        let menu = NSMenu.darniContextMenu()
        for item in items(for: records, downloads: downloads) { menu.addItem(item) }
        return menu
    }

    /// The sections with a separator between them; several rows get the actions that apply to each.
    static func items(for records: [DownloadRecord], downloads: DownloadsController) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        let ids = records.map(\.id)
        for (index, section) in DownloadMenu.sections(for: records, isWarned: downloads.needsDecision).enumerated() {
            if index > 0 { items.append(.separator()) }
            for entry in section {
                let item = ClosureMenuItem(entry.item.title(count: records.count)) { [weak downloads] in
                    downloads?.perform(entry.item, on: ids) { moved in
                        if moved == 0 { NSSound.beep() }
                    }
                }
                item.isEnabled = entry.isEnabled
                items.append(item)
            }
        }
        return items
    }
}

/// The menu's actions for VoiceOver's actions rotor, which a SwiftUI
/// `contextMenu` gave a row for free.
private struct DownloadMenuActions: View {
    let record: DownloadRecord
    let downloads: DownloadsController

    var body: some View {
        let entries = DownloadMenu.sections(for: [record], isWarned: downloads.needsDecision).flatMap { $0 }.filter(\.isEnabled)
        ForEach(entries, id: \.item) { entry in
            Button(entry.item.title(count: 1)) {
                downloads.perform(entry.item, on: [record.id]) { moved in
                    if moved == 0 { NSSound.beep() }
                }
            }
        }
    }
}

extension View {
    /// A SwiftUI download row's right-click menu (`DownloadRowMenu`).
    func downloadMenu(for record: DownloadRecord, downloads: DownloadsController) -> some View {
        darniContextMenu { DownloadRowMenu.menu(for: [record], downloads: downloads) }
            .accessibilityActions { DownloadMenuActions(record: record, downloads: downloads) }
    }
}

/// A finished file for a drag, from its path and extension alone:
/// `NSItemProvider(contentsOf:)` reads its type from disk on the main
/// thread, which blocks on a slow or protected volume.
enum DownloadDrag {
    static func provider(for path: String) -> NSItemProvider {
        let url = URL(fileURLWithPath: path)
        let provider = NSItemProvider(object: url as NSURL)
        if let type = UTType(filenameExtension: url.pathExtension) {
            provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { done in
                done(url, false, nil)
                return nil
            }
        }
        provider.suggestedName = url.lastPathComponent
        return provider
    }
}

/// A download's icon: its type's at once, then the file's own (or a
/// QuickLook thumbnail) once `DownloadFileService` has read it off the main
/// thread. An empty `path` (no file yet, or not finished) keeps the type's.
/// Scrolling the row away cancels its read.
struct DownloadFileIcon: View {
    let fileName: String
    let path: String
    let size: CGFloat
    var kind: DownloadFileService.ImageKind = .icon
    @State private var loaded: NSImage?
    @State private var loadedKey: String?
    @Environment(\.displayScale) private var scale

    private var pixels: Int { Int((size * scale).rounded(.up)) }
    private var key: String { "\(path)|\(pixels)|\(kind)" }

    var body: some View {
        let service = DownloadFileService.shared
        let image = (loadedKey == key ? loaded : nil)
            ?? (path.isEmpty ? nil : service.cachedImage(atPath: path, pixels: pixels, kind: kind))
            ?? service.placeholder(forFileName: fileName)
        Image(nsImage: image)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .task(id: key) {
                guard !path.isEmpty else { return }
                let key = key
                let image = await service.image(atPath: path, pixels: pixels, kind: kind)
                guard !Task.isCancelled, let image else { return }
                loaded = image
                loadedKey = key
            }
    }
}
