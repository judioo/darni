#if REARC_CHROMIUM
import Foundation
import ReArcEngine
import SidebarModel

/// tab/116 (ABI 1.81 `extension_tab_groups_host`; security PRE-extension-tab-groups.md): the
/// engine tells the shell of the tab groups extensions make, and `ExtensionTabGroupMirror` shows
/// them as Darni tab groups. The person's edits go back through the engine's calls, which post no
/// event back. An engine tab is mapped to the sidebar's by its engine's shell ID; a tab the sidebar
/// does not list (Little Darni, a private window) is not mapped. Main thread only.
///
/// tab/122 (ABI 1.82 `extension_tab_group_ask`; security PRE-tab-122-extension-tab-group-ask.md):
/// before an extension's `tabs.group` or `tabs.ungroup` changes a tab's group, the engine asks
/// the shell, and the shell answers from the sidebar's model: allow, a pane of a split view, or
/// pinned. The engine then fails the whole call with its own fixed text, which names the tab's
/// id and the reason and nothing else. So a split stays together (owner, 2026-12-03).
///
/// The ask is the one callback of the ABI that is synchronous and returns a value: it runs on
/// main, inside the extension's call, inside the engine. The answer reads the model and returns.
/// It calls no engine function, shows nothing, spins no run loop and changes nothing. The
/// person's own acts never reach it: they go to the engine through `ReArcTabSetGroup`.
/// The setter is looked up with `dlsym`, as the other calls newer than this shell's header;
/// scalars only, no struct to mirror. An engine without the feature is not asked, and
/// the mirror's own refusal is then the only line.
@MainActor
final class ChromiumExtensionTabGroups {
    typealias AskCallback = @convention(c) (UnsafeMutableRawPointer?, UInt64, UInt32) -> UInt32
    typealias AskSetter = @convention(c) (AskCallback?, UnsafeMutableRawPointer?) -> Void
    static let askSetterSymbol = "ReArcEngineSetTabGroupAskCallback"
    /// What the shell answers to an action it does not know: no defined value, so the engine
    /// refuses with its reason-free text. (The engine refuses an unknown action itself, without
    /// asking; this is for an engine newer than this shell.)
    static let unknownActionAnswer: UInt32 = .max

    private static weak var current: ChromiumExtensionTabGroups?
    private weak var model: BrowserViewModel?
    private let runtime: ChromiumRuntime
    private var mirror: ExtensionTabGroupMirror?
    /// How often the engine asked, in this process (the self-test checks that an extension's call
    /// is asked and that the person's own drag never is).
    private(set) static var askCount = 0

    init(model: BrowserViewModel, runtime: ChromiumRuntime) {
        self.model = model
        self.runtime = runtime
    }

    func install() {
        guard runtime.capabilities.extensionTabGroupsHost, let model else { return }
        Self.current = self
        let runtime = runtime
        let mirror = ExtensionTabGroupMirror(store: model.store, send: { command in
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
        // The engine says the tab is in the group and the sidebar does not show it there: an
        // engine without the ask, or the person pinned or split the tab between the engine's
        // question and its event. The shell does not move the tab for the engine (security,
        // tab/122 ruling 4). Once per tab, with no address and no title.
        mirror.onJoinNotShown = { tabID, answer in
            ChromiumLog.info("tab group join not shown: tab \(tabID.uuidString.prefix(8)) is \(answer == .pinned ? "pinned" : "a pane of a split view")")
        }
        self.mirror = mirror
        installAsk()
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

    /// Sets the ask before the group events, so no call of an extension's is answered without it.
    private func installAsk() {
        guard runtime.capabilities.extensionTabGroupAsk, let symbol = ChromiumSymbols.address(Self.askSetterSymbol) else {
            ChromiumLog.info("tab group ask: not in this engine; the sidebar refuses a pane's or a pinned tab's join by itself")
            return
        }
        unsafeBitCast(symbol, to: AskSetter.self)({ _, tabID, action in
            // On main, synchronously, inside the engine: answer from the model and return.
            MainActor.assumeIsolated { ChromiumExtensionTabGroups.current?.answer(engineTab: tabID, action: action) ?? ExtensionTabGroupAnswer.allow.rawValue }
        }, nil)
    }

    /// The answer to one question of the engine's. A tab the sidebar does not list (a Little
    /// Darni window, a private window's tab, a tab closing) is allowed: the mirror does not map
    /// it, so nothing is shown. With no model left (shutdown) there is nothing to protect.
    func answer(engineTab: UInt64, action: UInt32) -> UInt32 {
        Self.askCount += 1
        guard let action = ExtensionTabGroupAction(rawValue: action) else { return Self.unknownActionAnswer }
        guard let model, let tabID = runtime.engine(forTab: engineTab)?.shellID else { return ExtensionTabGroupAnswer.allow.rawValue }
        return model.store.extensionTabGroupAnswer(forTab: tabID, action: action).rawValue
    }

    private func handle(_ event: ReArcTabGroupEvent, title: String, extensionID: String) {
        guard let mirror, let kind = ExtensionTabGroupMirror.Event.Kind(rawValue: event.kind) else { return }
        let tabID = event.tab_id == 0 ? nil : runtime.engine(forTab: event.tab_id)?.shellID
        mirror.handle(.init(kind: kind, group: event.group_id, tab: tabID, title: title, color: event.color,
                            collapsed: event.collapsed, extensionID: extensionID))
    }
}
#endif
