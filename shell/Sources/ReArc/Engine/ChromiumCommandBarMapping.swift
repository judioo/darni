import Foundation
import SidebarModel

/// Owned copy of one `ReArcHistoryEntry` (ABI 1.23).
struct ChromiumHistoryRow: Equatable {
    var title: String
    var url: String
    /// Microseconds since the Unix epoch.
    var visitTimeUS: Int64
    var visitCount: Int32

    /// The row as a command-bar visit record; nil for pages the command bar never suggests.
    var record: VisitRecord? {
        guard let url = URL(string: url), VisitHistory.isRecordable(url) else { return nil }
        let date = Date(timeIntervalSince1970: Double(visitTimeUS) / 1_000_000)
        return VisitRecord(url: url, title: title, visitCount: max(Int(visitCount), 1), firstVisit: date, lastVisit: date)
    }
}

/// Pure mapping of the engine's search results to the command bar's
/// models, unit-tested without Chromium.
enum ChromiumSearchMapping {
    /// `ReArcSearchProvider` as a `SearchProvider`; nil without a usable search template.
    static func provider(name: String, keyword: String, searchURL: String, suggestURL: String) -> SearchProvider? {
        guard !name.isEmpty, SearchProvider.isValidTemplate(searchURL) else { return nil }
        return SearchProvider(
            id: "chromium:\(keyword.isEmpty ? name : keyword)",
            name: name,
            keyword: keyword,
            searchTemplate: searchURL,
            suggestTemplate: SearchProvider.isValidTemplate(suggestURL) ? suggestURL : nil
        )
    }

    /// `ReArcInputClassification`: kind 1 navigates, 2 searches, 0 decides nothing.
    static func classification(kind: UInt32, destination: String) -> InputClassification? {
        guard let url = URL(string: destination), url.scheme != nil else { return nil }
        switch kind {
        case 1: return .url(url)
        case 2: return .search(url)
        default: return nil
        }
    }
}
