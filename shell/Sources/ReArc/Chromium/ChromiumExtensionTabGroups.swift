#if REARC_CHROMIUM
import Foundation
import ReArcEngine
import SidebarModel

/// tab/116 (ABI 1.81 `extension_tab_groups_host`; security PRE-extension-tab-groups.md): the
/// engine tells the shell of the tab groups extensions make, and `ExtensionTabGroupMirror` shows
/// them as Darni tab groups. The person's edits go back through the engine's calls, which post no
/// event back. An engine tab is mapped to the sidebar's by its engine's shell ID; a tab the sidebar
/// does not list (Little Darni, a private window) is not mapped. Main thread only.
@MainActor
final class ChromiumExtensionTabGroups {
    private static weak var current: ChromiumExtensionTabGroups?
    private weak var model: BrowserViewModel?
    private let runtime: ChromiumRuntime
    private var mirror: ExtensionTabGroupMirror?

    init(model: BrowserViewModel, runtime: ChromiumRuntime) {
        self.model = model
        self.runtime = runtime
    }

    func install() {
        guard runtime.capabilities.extensionTabGroupsHost, let model else { return }
        Self.current = self
        let runtime = runtime
        mirror = ExtensionTabGroupMirror(store: model.store, send: { command in
            switch command {
            case .setProperties(let group, let title, let color, let collapsed):
                _ = ReArcTabGroupSetProperties(group, title, color, collapsed)
            case .setTab(let tabID, let group):
                guard let engineTab = runtime.engineTabIDs[tabID] else { return }
                _ = ReArcTabSetGroup(engineTab, group)
            case .remove(let group):
                _ = ReArcTabGroupRemove(group)
            }
        }, toast: { [weak model] extensionID in
            guard let model else { return }
            model.showToast("\(model.extensionToastName(extensionID)) changed tab groups too often; Darni stopped it",
                            systemImage: "hand.raised")
        })
        ReArcEngineSetTabGroupCallback({ _, event in
            guard let event else { return }
            let copy = event.pointee
            let title = copy.title.map { String(cString: $0) } ?? ""
            let extensionID = copy.extension_id.map { String(cString: $0) } ?? ""
            MainActor.assumeIsolated { ChromiumExtensionTabGroups.current?.handle(copy, title: title, extensionID: extensionID) }
        }, nil)
        // Groups made before the shell set its callback.
        _ = ReArcTabGroupsGet({ _, event in
            guard let event else { return }
            let copy = event.pointee
            let title = copy.title.map { String(cString: $0) } ?? ""
            let extensionID = copy.extension_id.map { String(cString: $0) } ?? ""
            MainActor.assumeIsolated { ChromiumExtensionTabGroups.current?.handle(copy, title: title, extensionID: extensionID) }
        }, nil)
    }

    private func handle(_ event: ReArcTabGroupEvent, title: String, extensionID: String) {
        guard let mirror, let kind = ExtensionTabGroupMirror.Event.Kind(rawValue: event.kind) else { return }
        let tabID = event.tab_id == 0 ? nil : runtime.engine(forTab: event.tab_id)?.shellID
        mirror.handle(.init(kind: kind, group: event.group_id, tab: tabID, title: title, color: event.color,
                            collapsed: event.collapsed, extensionID: extensionID))
    }
}
#endif
