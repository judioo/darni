import Foundation

/// Chooses which tab receives hardware media keys / Now Playing updates.
public enum MediaSessionRouting {

    /// The selected tab when it plays or sounds; else the tab that started
    /// most recently among those that do (`order`, the strips' own:
    /// `MediaControlsModel.order`); else the lowest tab id. Never whichever
    /// the dictionary happens to give first: that changed from one launch to
    /// the next, and looked like a preference for a site.
    public static func primaryMediaTab(
        mediaByTab: [Tab.ID: WebMediaState],
        selectedTabID: Tab.ID?,
        order: [Tab.ID] = []
    ) -> Tab.ID? {
        func sounds(_ id: Tab.ID) -> Bool {
            guard let state = mediaByTab[id] else { return false }
            return state.isPlaying || state.isAudible
        }
        if let selectedTabID, sounds(selectedTabID) { return selectedTabID }
        if let recent = order.first(where: sounds) { return recent }
        return mediaByTab.keys.filter(sounds).min { $0.uuidString < $1.uuidString }
    }
}
