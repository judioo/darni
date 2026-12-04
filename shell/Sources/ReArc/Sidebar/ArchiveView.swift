import SwiftUI
import SidebarModel

/// The Library's Archived Tabs column (View Archive): closed and
/// auto-archived tabs by time bucket, searchable, with restore and Clear
/// Archive (SIDEBAR-SPEC §2.9, DATA-SCHEMA §3).
struct ArchiveView: View {
    let model: BrowserViewModel
    @State private var query = ""
    @State private var confirmingClear = false

    var body: some View {
        let store = model.store
        let now = Date()
        let records = store.archivedTabs.filter { model.archiveFilter.includes($0, now: now) }
        let groups = TabArchivePolicy.grouped(records, matching: query, now: now)
        VStack(spacing: 0) {
            LibraryColumnHeader(prompt: LibrarySection.archive.searchPrompt ?? "", text: $query) {
                ArchiveLibraryFilterMenu(model: model)
            }

            VStack(alignment: .leading, spacing: 2) {
                Menu("Archive Today Tabs After: \(store.autoArchiveThreshold().title)") {
                    ForEach(AutoArchiveThreshold.allCases, id: \.self) { threshold in
                        Button(threshold.title) { model.setAutoArchiveThreshold(threshold) }
                    }
                }
                .darniHelp(store.autoArchiveThreshold() == .never
                    ? "Today tabs in \(store.activeProfile.name) are never moved here by the clock"
                    : "Today tabs in \(store.activeProfile.name) not selected for this long move here. Right-click a tab to keep it from Auto-Archive")
                if model.engineHost.supportsTabFreezing {
                    Menu("Freeze Inactive Tabs: \(model.tabFreezeThreshold.title)") {
                        ForEach(TabFreezeThreshold.allCases, id: \.self) { threshold in
                            Button(threshold.title) { model.tabFreezeThreshold = threshold }
                        }
                    }
                    .darniHelp("Tabs not shown for this long stop running in the background: they stay loaded and go on at once when shown")
                }
                Menu("Unload Inactive Tabs: \(model.tabUnloadThreshold.title)") {
                    ForEach(TabUnloadThreshold.allCases, id: \.self) { threshold in
                        Button(threshold.title) { model.tabUnloadThreshold = threshold }
                    }
                }
                .darniHelp("Tabs not shown for this long are unloaded: they stay in the sidebar and reload when shown")
            }
            .menuStyle(.borderlessButton)
            .font(.caption)
            .fixedSize()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, LibraryColumnMetrics.inset + 4)
            .padding(.bottom, 8)

            if groups.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "archivebox").font(.system(size: 30)).foregroundStyle(.tertiary)
                    Text(query.isEmpty && !model.archiveFilter.isActive ? "Closed and archived tabs appear here." : "No matches.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups, id: \.bucket) { group in
                        Section(group.bucket.title) {
                            ForEach(group.records) { record in
                                row(record)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }

            HStack {
                Button("Clear Archive…", role: .destructive) { confirmingClear = true }
                    .disabled(store.archivedTabs.isEmpty)
                Spacer()
                Text("\(store.archivedTabs.count) tab\(store.archivedTabs.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(LibraryColumnMetrics.inset + 4)
        }
        .confirmationDialog("Clear the archive?", isPresented: $confirmingClear) {
            Button("Clear Archive", role: .destructive) { store.clearArchive() }
        } message: {
            Text("Archived tabs cannot be restored after this.")
        }
    }

    private func row(_ record: ArchivedTabRecord) -> some View {
        HStack(spacing: 10) {
            SiteIconView(image: model.faviconStore.image(for: record.tab.url), token: record.tab.faviconToken, size: 16, customIcon: record.tab.customIcon)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(record.tab.displayTitle).lineLimit(1)
                Text(record.tab.url.host() ?? WelcomePageAddress.displayAddress(for: record.tab.url))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if record.reason == .auto {
                Text("Auto").font(.caption2).foregroundStyle(.secondary)
            }
            Text(record.archivedAt, style: .time)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Button { model.restoreArchivedTab(record.id) } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(.borderless)
                .darniHelp("Restore")
                .accessibilityLabel("Restore")
        }
        .contextMenu {
            Button("Restore") { model.restoreArchivedTab(record.id) }
            Button("Copy Link") { model.copyLink(record.tab.url) }
            Divider()
            Button("Remove from Archive") { model.store.removeArchivedTab(record.id) }
        }
    }
}
