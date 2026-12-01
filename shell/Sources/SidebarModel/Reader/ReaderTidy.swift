import Foundation

/// What the reader's own header already says is not said again in the article
/// (1615 clips, on a magazine's feature: the title read "… | Hakai Magazine"
/// under the site's name, and the headline came a second time under the lead
/// photo's caption).
///
/// Both rules work on text that is already checked (`ReaderExtraction.plain`,
/// `ReaderSanitiser`): they only leave things out.
public enum ReaderTidy {
    /// What parts a title from the site's name: a bar, a dash, a dot, a guillemet, a colon pair.
    static let separators: [String] = ["|", "–", "—", "-", "·", "•", "»", "::", "/"]

    /// The title without the site's name at its end: "The Tide Mill | The
    /// Coastal Review" is "The Tide Mill" when the site is The Coastal Review.
    ///
    /// Only a suffix after a separator with a space on each side, and only
    /// when what follows the separator is the site's name (as the page gave
    /// it, or the host's own name: "coastalreview" for coastalreview.org).
    /// A title that only looks like it has a suffix ("Sense - and Sensibility")
    /// is left as it is, and so is one that would have nothing left.
    public static func headline(_ title: String, siteName: String?, host: String?) -> String {
        let sites = siteKeys(siteName: siteName, host: host)
        guard !sites.isEmpty else { return title }
        var best: String?
        for separator in separators {
            let marker = " \(separator) "
            // Every place the separator is: the site's own name may hold one ("News | Views").
            var searchEnd = title.endIndex
            while let found = title.range(of: marker, options: .backwards, range: title.startIndex..<searchEnd) {
                let suffix = String(title[found.upperBound...]), head = String(title[..<found.lowerBound])
                if sites.contains(key(suffix)), !key(head).isEmpty {
                    let cut = head.trimmingCharacters(in: .whitespaces)
                    if best == nil || cut.count < (best?.count ?? 0) { best = cut }
                }
                searchEnd = found.lowerBound
            }
        }
        return best ?? title
    }

    /// The article without its headline said again near its top: a heading, a
    /// paragraph or a caption among the first `leadingBlocks` blocks whose
    /// whole text is the title. A caption that only repeats the headline is
    /// left out wherever it is. Anything with more to say stays.
    public static func withoutRepeatedHeadline(_ nodes: [ReaderNode], title: String) -> [ReaderNode] {
        let wanted = key(title)
        guard wanted.count >= 3 else { return nodes }
        var result: [ReaderNode] = []
        for (index, node) in nodes.enumerated() {
            guard case .element(var element) = node else {
                result.append(node)
                continue
            }
            let leading = index < leadingBlocks
            if leading, repeatsWhenLeading.contains(element.tag), text(of: node) == wanted { continue }
            if element.tag == .figure {
                element.children = element.children.filter { child in
                    guard case .element(let inner) = child, inner.tag == .figcaption else { return true }
                    return text(of: child) != wanted
                }
                // A figure that was only that caption has nothing left.
                if element.children.isEmpty { continue }
                result.append(.element(element))
                continue
            }
            result.append(node)
        }
        return result
    }

    /// How far into the article a repeated headline is looked for.
    public static let leadingBlocks = 8
    static let repeatsWhenLeading: Set<ReaderTag> = [.h1, .h2, .h3, .h4, .h5, .h6, .p]

    // MARK: Comparing

    /// Letters and digits only, in lower case: "The Fleet-Winged Ghosts" and
    /// "the fleet‑winged ghosts " are the same line.
    static func key(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.lowercased().unicodeScalars where scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
            result.append(scalar)
        }
        return String(result)
    }

    private static func text(of node: ReaderNode) -> String {
        var text = ""
        node.appendText(to: &text)
        return key(text)
    }

    /// The names a title's suffix may be: the page's name for itself, and the host's.
    static func siteKeys(siteName: String?, host: String?) -> Set<String> {
        var keys: Set<String> = []
        if let siteName {
            let name = key(siteName)
            if name.count >= 2 { keys.insert(name) }
        }
        if let host = host?.lowercased(), !host.isEmpty {
            let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            let whole = key(bare)
            if whole.count >= 2 { keys.insert(whole) }
            // "coastalreview" of coastalreview.org: the host without its last label.
            let labels = bare.split(separator: ".")
            if labels.count >= 2 {
                let name = key(labels.dropLast().joined())
                if name.count >= 3 { keys.insert(name) }
            }
        }
        return keys
    }
}
