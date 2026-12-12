import Foundation

/// One value for each profile, kept in a `UserDefaults` under one key: the shared way to write
/// the per-profile choices both apps keep (consistency's should 2 on iOS 7i).
///
/// Three stored shapes, so a caller that adopts it keeps the shape it already had and nothing
/// saved by earlier builds is read differently:
/// - `dictionary`: `[profile id: encoded value]`;
/// - `ids`: a sorted list of the profile ids whose value is true;
/// - `json`: one JSON value, `{profile id: value}`, for a `Codable` value.
///
/// Only a profile's id and a value `decode` accepts are read back. With no defaults (a test,
/// a private tab) the values live in memory only.
///
/// Callers: in iOS's `DarniSettings`, the search engine, the app link sites, the sites' own
/// settings (7e, the JSON shape), and four lists of ids (the profiles that keep their Archive
/// when cleared, that delete their downloads, that keep their site settings, and that turned on
/// "Summaries from Google"); on the Mac, `ClearBrowsingDataPreferences`' two lists of ids (the
/// profiles that keep their Archive, and their Always use Reader sites, when cleared), byte for
/// byte as earlier builds wrote them.
public struct ProfileKeyedDefaults<Value: Equatable> {
    private enum Shape {
        case dictionary(encode: (Value) -> Any)
        case ids
        case json(encode: ([String: Value]) -> Data?)
    }

    public let key: String
    private let defaults: UserDefaults?
    private let shape: Shape
    public private(set) var values: [Profile.ID: Value]

    /// `[profile id: encoded value]`. A value `decode` refuses is left out.
    public static func dictionary(key: String, defaults: UserDefaults?, decode: (Any) -> Value?,
                                  encode: @escaping (Value) -> Any) -> Self {
        let saved = defaults?.dictionary(forKey: key) ?? [:]
        let values = saved.reduce(into: [Profile.ID: Value]()) { all, entry in
            guard let profile = UUID(uuidString: entry.key), let value = decode(entry.value) else { return }
            all[profile] = value
        }
        return Self(key: key, defaults: defaults, shape: .dictionary(encode: encode), values: values)
    }

    public subscript(profile: Profile.ID) -> Value? { values[profile] }

    /// Sets or removes a profile's value, and writes the whole key at once. Nothing is written
    /// when the value is the one already there.
    public mutating func set(_ value: Value?, for profile: Profile.ID) {
        // A list of ids holds only what is true. A false there would be written as an id
        // and read back as true, so it is kept as absent.
        var value = value
        if case .ids = shape, (value as? Bool) == false { value = nil }
        guard values[profile] != value else { return }
        values[profile] = value
        save()
    }

    private func save() {
        switch shape {
        case .dictionary(let encode):
            defaults?.set(values.reduce(into: [String: Any]()) { $0[$1.key.uuidString] = encode($1.value) }, forKey: key)
        case .ids:
            // Only the true ones, whatever is held.
            let ids = values.filter { ($0.value as? Bool) == true }.keys
            defaults?.set(ids.map(\.uuidString).sorted(), forKey: key)
        case .json(let encode):
            defaults?.set(encode(values.reduce(into: [String: Value]()) { $0[$1.key.uuidString] = $1.value }), forKey: key)
        }
    }

    private init(key: String, defaults: UserDefaults?, shape: Shape, values: [Profile.ID: Value]) {
        self.key = key
        self.defaults = defaults
        self.shape = shape
        self.values = values
    }
}

extension ProfileKeyedDefaults where Value == Bool {
    /// A sorted list of the profile ids that are true. A profile that is not in it is false.
    public static func ids(key: String, defaults: UserDefaults?) -> Self {
        let ids = (defaults?.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:))
        return Self(key: key, defaults: defaults, shape: .ids,
                    values: Dictionary(ids.map { ($0, true) }, uniquingKeysWith: { first, _ in first }))
    }

    /// The profiles that are true.
    public var trueProfiles: Set<Profile.ID> { Set(values.filter(\.value).keys) }

    /// True puts the profile in the list, false takes it out.
    public mutating func set(_ isOn: Bool, for profile: Profile.ID) {
        set(isOn ? true : nil, for: profile)
    }
}

extension ProfileKeyedDefaults where Value: Codable {
    /// One JSON value, `{profile id: value}`. A key that is not a profile id, or a value
    /// `accept` turns down (nil), is left out; a value that is not JSON of that shape reads as
    /// empty.
    public static func json(key: String, defaults: UserDefaults?, accept: (Value) -> Value? = { $0 }) -> Self {
        let saved = defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Value].self, from: $0) } ?? [:]
        let values = saved.reduce(into: [Profile.ID: Value]()) { all, entry in
            guard let profile = UUID(uuidString: entry.key), let value = accept(entry.value) else { return }
            all[profile] = value
        }
        return Self(key: key, defaults: defaults, shape: .json(encode: { try? JSONEncoder().encode($0) }), values: values)
    }
}
