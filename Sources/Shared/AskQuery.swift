import Foundation

/// Pure text helpers for ask mode: tokenizing the prompt, finding literal
/// matches over full entries, and building candidate snippets that keep the
/// part of a long entry the query is about.
enum AskQuery {
    /// Words too common to mean anything on their own. English and German,
    /// since a prompt in either language should still find English entries.
    private static let stopwords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "about", "have",
        "has", "was", "were", "are", "you", "your", "not", "but", "all",
        "der", "die", "das", "und", "oder", "ein", "eine", "einen", "einem",
        "einer", "mit", "von", "zu", "im", "am", "ist", "sind", "ich", "mein",
        "meine", "meinen", "es", "den", "dem", "des", "auf", "für", "über",
        "nicht", "auch", "wie", "wo", "was", "wer",
    ]

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    /// Distinct folded words of the prompt, without stopwords or one-letter
    /// fragments.
    static func tokens(_ prompt: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        let folded = fold(prompt)
        let words = folded.split { !$0.isLetter && !$0.isNumber }
        for word in words {
            let token = String(word)
            guard token.count >= 2, !stopwords.contains(token) else { continue }
            guard seen.insert(token).inserted else { continue }
            result.append(token)
        }
        // If every word was a stopword, fall back to the folded prompt so a
        // two-letter query is not silently ignored.
        return result.isEmpty && !folded.isEmpty ? [folded] : result
    }

    static func matches(_ text: String, tokens: [String]) -> Bool {
        guard !tokens.isEmpty else { return false }
        let folded = fold(text)
        return tokens.contains { tokenMatches(folded, $0) }
    }

    /// Literal match for one folded token. Long tokens match anywhere; short
    /// ones (2–3 characters, e.g. "son") must sit on word boundaries so
    /// "json" or "person" do not count as a match.
    static func tokenMatches(_ folded: String, _ token: String) -> Bool {
        guard !token.isEmpty else { return false }
        if token.count > 3 { return folded.contains(token) }
        var searchStart = folded.startIndex
        while let range = folded.range(of: token, range: searchStart..<folded.endIndex) {
            let before = range.lowerBound > folded.startIndex
                ? folded[folded.index(before: range.lowerBound)] : nil
            let after = range.upperBound < folded.endIndex
                ? folded[range.upperBound] : nil
            let beforeOK = before.map { !$0.isLetter && !$0.isNumber } ?? true
            let afterOK = after.map { !$0.isLetter && !$0.isNumber } ?? true
            if beforeOK && afterOK { return true }
            searchStart = folded.index(after: range.lowerBound)
        }
        return false
    }

    /// Same as `tokenMatches` over prefolded bytes (`CopyRow.searchBytes`), so
    /// a filter pass does not have to refold the full copy.
    static func matchesBytes(_ data: Data, tokens: [String]) -> Bool {
        tokens.contains { token in
            let needle = Data(fold(token).utf8)
            guard !needle.isEmpty else { return false }
            if token.count > 3 { return data.range(of: needle) != nil }
            var searchStart = data.startIndex
            while let range = data.range(of: needle, options: [], in: searchStart..<data.endIndex) {
                let before = range.lowerBound > data.startIndex
                    ? data[data.index(before: range.lowerBound)] : nil
                let after = range.upperBound < data.endIndex
                    ? data[range.upperBound] : nil
                let beforeOK = before.map { !isAlphanumeric($0) } ?? true
                let afterOK = after.map { !isAlphanumeric($0) } ?? true
                if beforeOK && afterOK { return true }
                searchStart = data.index(after: range.lowerBound)
            }
            return false
        }
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
    }

    /// A bounded excerpt of `text`: head-plus-tail when nothing relevant is
    /// found, or a window centred on the first literal hit for one of
    /// `keywords`. That is what keeps a mention at char 321 of a 341-char copy
    /// in front of the model instead of clipping it away.
    static func snippet(of text: String, limit: Int = 200, keywords: [String]) -> String {
        let flat = collapse(text)
        guard flat.count > limit else { return flat }

        var hitOffset: Int?
        for keyword in keywords where !keyword.isEmpty {
            if let range = text.range(
                of: keyword,
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            ) {
                hitOffset = text.distance(from: text.startIndex, to: range.lowerBound)
                break
            }
        }

        let chars = Array(text)
        if let hitOffset {
            let half = limit / 4
            let start = max(0, min(hitOffset - half, max(0, chars.count - limit)))
            let end = min(chars.count, start + limit)
            let window = collapse(String(chars[start..<end]))
            let prefix = start > 0 ? "… " : ""
            let suffix = end < chars.count ? " …" : ""
            return prefix + window + suffix
        }

        let headCount = limit * 2 / 3
        let tailCount = max(0, limit - headCount)
        let head = collapse(String(chars.prefix(headCount)))
        let tail = collapse(String(chars.suffix(tailCount)))
        guard !tail.isEmpty else { return head }
        return head + " … " + tail
    }

    static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
