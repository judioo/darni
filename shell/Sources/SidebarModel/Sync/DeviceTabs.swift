import CryptoKit
import Foundation

/// One device's open tabs in one space, for "From your Mac" on the phone and the same list
/// on other devices (`SidebarDeviceTabsRecord`, security's PRE for iOS 5b, C2).
///
/// The rules, each tested in `DeviceTabsTests`:
/// - **Its own record kind,** never a new field on another kind. One record per device and
///   space, named from the two (`recordName(device:space:)`). **Each device writes only its
///   own records,** and the others only read them (`SidebarSyncCoordinator.publishDeviceTabs`).
/// - **Encrypted:** like every kind, the whole payload goes in the record's encrypted
///   `payload` field (`CloudKitSyncTransport`). No address or title is ever in a plain field.
/// - **What's in it:** the open Today and pinned tabs' addresses, cleaned (`cleaned(_:)`:
///   http and https only, no `user:password@`, the trackers LinkCleaner removes, no fragment;
///   the query stays), and their titles, with control characters taken out (`cleanedTitle`).
/// - **Never a private tab, and never a private window's tabs.** The contract can't tell a
///   private tab from another: each writer must hand in only its sidebar's own Today and pinned
///   tabs. On the Mac that means never a tab of a private window; on the phone, never a private
///   tab (a private tab has a model and a store of its own, never given to sync).
/// - **The device is the random sync id** (`SyncDeviceIdentity.persistedDeviceID`, lowercased),
///   never a name, a host name or a hardware id. A record whose device isn't such an id is not
///   read or written. Readers label a record by `deviceKind` alone ("From your Mac").
/// - **At most 500 tabs,** and small enough for CloudKit's 1 MB record (`maxPayloadBytes`).
/// - **Stale after 30 days:** readers ignore an older record, and its own device deletes it.
///   A reader never writes another device's record, with one exception the person starts:
///   "Remove" of a device whose every record is stale, in Settings
///   (`SidebarSyncCoordinator.removeStaleDevice`), refused while any of its records is fresh.
/// - **A version of its own.** A reader ignores a record of a newer version than it knows,
///   and an older build drops the whole kind (it can't decode the kind's name).
public struct DeviceTabs: Equatable, Sendable {
    public static let version = 1
    public static let maxTabs = 500
    public static let staleAfter: TimeInterval = 30 * 24 * 3600
    /// The payload is kept under this, well inside CloudKit's 1 MB per record.
    public static let maxPayloadBytes = 600_000
    public static let maxAddressLength = 2048
    public static let maxTitleLength = 300

    /// One open tab.
    public struct Tab: Equatable, Codable, Sendable {
        public var url: URL
        public var title: String
        public var pinned: Bool

        public init(url: URL, title: String, pinned: Bool) {
            self.url = url
            self.title = title
            self.pinned = pinned
        }
    }

    /// The writing device's random sync id (`SyncDeviceIdentity`), lowercased: never a name.
    public var device: String
    /// What kind of device wrote it: the reader says "From your Mac" for `.mac`. Never a name.
    public var deviceKind: SyncDevice
    public var space: UUID
    /// Cleaned and capped, in the writer's order: pinned, then Today.
    public private(set) var tabs: [Tab]
    public var updatedAt: Date

    /// `tabs` are cleaned and capped here: a tab whose address isn't a web page, or is too
    /// long, is left out; titles are cut; at most `maxTabs` stay, then as many as fit
    /// `maxPayloadBytes`.
    public init(device: String, deviceKind: SyncDevice, space: UUID, tabs: [Tab], updatedAt: Date) {
        self.device = device
        self.deviceKind = deviceKind
        self.space = space
        self.updatedAt = updatedAt
        var kept: [Tab] = []
        for tab in tabs {
            guard kept.count < Self.maxTabs, let url = Self.cleaned(tab.url) else { continue }
            kept.append(Tab(url: url, title: Self.cleanedTitle(tab.title), pinned: tab.pinned))
        }
        self.tabs = kept
        while !self.tabs.isEmpty, Self.encodedSize(of: self.tabs) > Self.maxPayloadBytes {
            self.tabs.removeLast(max(1, self.tabs.count / 10))
        }
    }

    // MARK: - Addresses

    /// The address as it may be shown on another device: http or https, with a host, no name
    /// or password, no fragment, without the trackers LinkCleaner removes, and not too long.
    /// Nil for anything else, which is left out.
    public static func cleaned(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        guard var parts = URLComponents(url: LinkCleaner.clean(url).url, resolvingAgainstBaseURL: false),
              let host = parts.host, !host.isEmpty else { return nil }
        parts.user = nil
        parts.password = nil
        parts.fragment = nil
        guard let clean = parts.url, clean.absoluteString.count <= maxAddressLength else { return nil }
        return clean
    }

    /// A title as it may be shown on another device: no control characters (each run of them,
    /// newlines and tabs included, becomes one space), trimmed, and at most `maxTitleLength`.
    public static func cleanedTitle(_ title: String) -> String {
        var out = ""
        var lastWasControl = false
        for scalar in title.unicodeScalars {
            if scalar.properties.generalCategory == .control {
                if !lastWasControl { out.unicodeScalars.append(" ") }
                lastWasControl = true
            } else {
                out.unicodeScalars.append(scalar)
                lastWasControl = false
            }
        }
        return String(out.trimmingCharacters(in: .whitespaces).prefix(maxTitleLength))
    }

    /// Whether `device` is a sync id as `SyncDeviceIdentity` makes it: a UUID, lowercased.
    /// A name or a host name never is.
    public static func isSyncDeviceID(_ device: String) -> Bool {
        UUID(uuidString: device).map { $0.uuidString.lowercased() == device } ?? false
    }

    // MARK: - The record

    public static let kind = SyncRecordKind.deviceTabs

    /// One record per device and space: a name-based id from the two, so a device's next write
    /// for that space replaces its last one.
    public static func recordName(device: String, space: UUID) -> String {
        let digest = SHA256.hash(data: Data("darni-device-tabs\u{0}\(device)\u{0}\(space.uuidString.lowercased())".utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5 style
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        let id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                             bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return kind.recordName(for: id)
    }

    public var recordName: String { Self.recordName(device: device, space: space) }

    /// The record's fields. All of them go in the encrypted payload.
    public var values: [String: SyncValue] {
        [
            "version": .number(Double(Self.version)),
            "device": .string(device),
            "deviceKind": .string(deviceKind.rawValue),
            "space": .string(space.uuidString.lowercased()),
            "updatedAt": .number(updatedAt.timeIntervalSince1970),
            "tabs": .array(tabs.map { tab in
                .object(["url": .string(tab.url.absoluteString), "title": .string(tab.title), "pinned": .bool(tab.pinned)])
            }),
        ]
    }

    public var body: SyncRecordBody { SyncRecordBody(kind: Self.kind, values: values) }

    /// Reads a record. Nil when it isn't a device tabs record, was written by a newer version,
    /// is deleted, isn't named for its own device and space, or doesn't read. Its tabs are
    /// cleaned and capped again: a record from another device is never trusted as written.
    public init?(recordName name: String, payload: SyncRecordPayload) {
        guard payload.kind == Self.kind, payload.isAlive,
              SyncRecordKind.parse(recordName: name)?.kind == Self.kind else { return nil }
        let values = payload.values
        guard case .number(let version)? = values["version"], version >= 1, Int(version) <= Self.version,
              let device = values["device"]?.stringValue, Self.isSyncDeviceID(device),
              let kind = values["deviceKind"]?.stringValue.flatMap(SyncDevice.init(rawValue:)),
              let space = values["space"]?.stringValue.flatMap(UUID.init(uuidString:)),
              case .number(let seconds)? = values["updatedAt"], seconds.isFinite,
              case .array(let items)? = values["tabs"],
              Self.recordName(device: device, space: space) == name else { return nil }
        let tabs = items.compactMap { item -> Tab? in
            guard let object = item.objectValue,
                  let url = object["url"]?.stringValue.flatMap(URL.init(string:)),
                  let title = object["title"]?.stringValue else { return nil }
            if case .bool(let pinned)? = object["pinned"] { return Tab(url: url, title: title, pinned: pinned) }
            return Tab(url: url, title: title, pinned: false)
        }
        self.init(device: device, deviceKind: kind, space: space, tabs: tabs, updatedAt: Date(timeIntervalSince1970: seconds))
    }

    // MARK: - At most 500 per device

    /// One device's records cut to `maxTabs` tabs in all, across its spaces, as
    /// `SidebarSyncCoordinator.publishDeviceTabs` sends them. Every tab is ranked in keep order:
    /// the first space's Today tabs, the second space's Today tabs, and so on, then the first
    /// space's pinned tabs, the second space's pinned tabs, and so on, each in list order. The
    /// first 500 are kept and the rest cut from the end, so the last space's pinned tabs go
    /// first, from the end of its list. Records keep their order and their tabs' order; one left
    /// with no tab is not sent.
    public static func cappedPerDevice(_ records: [DeviceTabs]) -> [DeviceTabs] {
        guard records.reduce(0, { $0 + $1.tabs.count }) > maxTabs else { return records }
        // (record, position in its list) in keep order: Today of each space, then pinned of each.
        var ranked: [(record: Int, position: Int)] = []
        for pinned in [false, true] {
            for (record, item) in records.enumerated() {
                for (position, tab) in item.tabs.enumerated() where tab.pinned == pinned {
                    ranked.append((record, position))
                }
            }
        }
        var keep = Set<[Int]>()
        for entry in ranked.prefix(maxTabs) { keep.insert([entry.record, entry.position]) }
        return records.enumerated().map { record, item in
            var capped = item
            capped.tabs = item.tabs.enumerated().filter { keep.contains([record, $0.offset]) }.map(\.element)
            return capped
        }
    }

    // MARK: - Lifetime

    /// Older than 30 days: readers ignore it, and its own device deletes it.
    public func isStale(now: Date = Date()) -> Bool {
        now.timeIntervalSince(updatedAt) > Self.staleAfter
    }

    private static func encodedSize(of tabs: [Tab]) -> Int {
        (try? JSONEncoder().encode(tabs).count) ?? Int.max
    }
}
