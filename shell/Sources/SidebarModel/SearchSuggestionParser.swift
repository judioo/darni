import Foundation

/// How a search engine's suggest endpoint writes its answer.
public enum SearchSuggestionFormat: Equatable, Sendable {
    /// `["typed", ["suggestion", …], …]`, as OpenSearch suggestions are written.
    case openSearch
    /// Google's toolbar XML: `<suggestion data="…"/>` for each one.
    case googleToolbar

    /// The format a suggest address asks for. The one fixed key beside the typed text names
    /// it: `output=toolbar` asks Google for its XML, and every other address answers as
    /// OpenSearch does.
    public static func of(template: String) -> SearchSuggestionFormat {
        let items = URLComponents(string: template.replacingOccurrences(of: "%s", with: "q"))?.queryItems ?? []
        return items.contains { $0.name == "output" && $0.value == "toolbar" } ? .googleToolbar : .openSearch
    }
}

extension SearchProvider {
    /// How this engine's suggest endpoint answers.
    public var suggestFormat: SearchSuggestionFormat {
        suggestTemplate.map(SearchSuggestionFormat.of(template:)) ?? .openSearch
    }
}

/// Reads a search engine's answer to a suggest request: the Mac's command bar
/// (`WebKitCommandBarServices`) reads every answer here, and an engine's format is read here
/// and nowhere else. The iOS apps' reader (`EngineSuggestions`, milestone 7g) is where the two
/// formats and `decodeEntities` come from, word for word, so it can call these in their place.
///
/// What comes out is text for a row and nothing more. Nothing in an answer is run, opened or
/// followed.
public enum SearchSuggestionParser {
    /// Most suggestions returned for one answer.
    public static let limit = 6
    /// The longest answer read. A longer one is not read at all.
    public static let answerLimit = 64 * 1024

    /// The rows of an answer: trimmed, none blank, none twice whatever its case, `limit` at
    /// most. An answer that is too long or can't be read gives none. `encoding` is the one the
    /// response named, for a format that is text (`googleToolbarSuggestions`).
    public static func parse(_ data: Data, format: SearchSuggestionFormat = .openSearch,
                             encoding: String.Encoding? = nil, limit: Int = limit) -> [String] {
        var seen: Set<String> = []
        var output: [String] = []
        for raw in suggestions(in: data, format: format, encoding: encoding) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, seen.insert(text.lowercased()).inserted else { continue }
            output.append(text)
            if output.count == limit { break }
        }
        return output
    }

    /// Every suggestion in an answer, as the engine wrote it and in its order. None for an
    /// answer longer than `answerLimit`.
    public static func suggestions(in data: Data, format: SearchSuggestionFormat,
                                   encoding: String.Encoding? = nil) -> [String] {
        guard data.count <= answerLimit else { return [] }
        switch format {
        case .openSearch: return openSearchSuggestions(in: data)
        case .googleToolbar: return googleToolbarSuggestions(in: data, encoding: encoding)
        }
    }

    /// `["typed", ["one", "two", ...], ...]`
    public static func openSearchSuggestions(in data: Data) -> [String] {
        guard let answer = try? JSONSerialization.jsonObject(with: data) as? [Any], answer.count >= 2,
              let list = answer[1] as? [Any] else { return [] }
        return list.compactMap { $0 as? String }
    }

    /// `<suggestion data="one"/>` for each one. Google writes it in Latin-1
    /// (`Content-Type: text/xml; charset=ISO-8859-1`, seen 2026-12-05), with a numeric
    /// reference (`&#x43F;`) for every character outside it. With no `encoding` from the
    /// response, UTF-8 is tried first and Latin-1 reads whatever is not UTF-8.
    public static func googleToolbarSuggestions(in data: Data, encoding: String.Encoding? = nil) -> [String] {
        let read = encoding.flatMap { String(data: data, encoding: $0) }
            ?? String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        guard let text = read,
              let pattern = try? NSRegularExpression(pattern: #"<suggestion data="([^"]*)"\s*/>"#) else { return [] }
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { decodeEntities(String(text[$0])) }
        }
    }

    /// XML's five entities and numeric ones.
    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            let after = rest[amp...]
            guard let semi = after.firstIndex(of: ";"), after.distance(from: amp, to: semi) <= 10 else {
                result += "&"
                rest = rest[rest.index(after: amp)...]
                continue
            }
            let name = String(after[after.index(after: amp)..<semi])
            let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"]
            if let value = named[name] {
                result += value
            } else if name.hasPrefix("#"), let code = name.hasPrefix("#x") ? UInt32(name.dropFirst(2), radix: 16) : UInt32(name.dropFirst()),
                      let scalar = Unicode.Scalar(code) {
                result.unicodeScalars.append(scalar)
            } else {
                result += after[amp...semi]
            }
            rest = rest[rest.index(after: semi)...]
        }
        return result + rest
    }
}
