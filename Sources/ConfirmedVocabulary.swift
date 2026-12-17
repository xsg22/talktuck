import Foundation

/// The worker selects up to 12 hints per window. Only promote literal
/// occurrences of confirmed words, never guesses based on pronunciation.
enum ConfirmedVocabulary {
    struct Suggestion: Equatable, Sendable {
        let original: String
        let replacement: String
    }

    static func hints(_ words: [String], title: String, prior: String = "", preview: String = "",
                      language: String) -> [String] {
        guard !words.isEmpty else { return [] }
        let committed = String(prior.suffix(1800))
        let live = String(preview.suffix(2000))
        var priority: [String] = []
        let recent = words.reversed()
        contexts: for context in [title, committed, live] where !context.isEmpty {
            for word in recent where !priority.contains(word) && context.localizedCaseInsensitiveContains(word) {
                priority.append(word)
                if priority.count == 12 { break contexts }
            }
        }
        // Avoid biasing the decoder toward a different spelling already
        // contradicted by this meeting. Preserve the existing recency fallback
        // when there is no usable context, e.g. a new audio import.
        let promoted = Set(priority)
        let remaining = recent.lazy.filter { !promoted.contains($0) }.prefix(12)
        let context = [title, String(committed.suffix(500)), String(live.suffix(600))].joined(separator: " ")
        let conflicting = Set(suggestions(in: context, words: Array(remaining), language: language,
                                          limit: 12, includeNearMatches: true).map(\.replacement))
        // worker.select_hotwords matches the running transcript first, then
        // fills from the end. Keep older terms available for later windows.
        return words.filter { !promoted.contains($0) && !conflicting.contains($0) } + priority.reversed()
    }

    /// A suggestion can only change the draft after a click. Keep homophones
    /// out of automatic corrections, including ambiguous common place names.
    static func suggestions(in text: String, words: [String], language: String,
                            limit: Int = 3, includeNearMatches: Bool = false) -> [Suggestion] {
        guard language == "zh" || language == "auto", !words.isEmpty, !text.isEmpty else { return [] }
        func syllables(_ text: String) -> [Substring] {
            (text.applyingTransform(.mandarinToLatin, reverse: false) ?? "")
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "zh_CN"))
                .split(separator: " ")
        }
        func isHan(_ c: Character) -> Bool {
            c.unicodeScalars.count == 1 && (0x4e00...0x9fff).contains(c.unicodeScalars.first!.value)
        }
        let spans = text.prefix(1800).split(whereSeparator: { !isHan($0) }).compactMap { part -> ([Character], [Substring])? in
            guard part.count >= 3 else { return nil }
            let sounds = syllables(String(part))
            return sounds.count == part.count ? (Array(part), sounds) : nil
        }
        guard !spans.isEmpty else { return [] }
        var found: [Suggestion] = []
        for word in words {
            if Task.isCancelled || found.count >= limit { break }
            let size = word.count
            guard (3...16).contains(size), word.allSatisfy(isHan), !text.contains(word) else { continue }
            let key = syllables(word)
            guard key.count == size else { continue }
            search: for (characters, sounds) in spans where sounds.count >= size {
                for start in 0...(sounds.count - size) {
                    let range = start..<(start + size)
                    let close = includeNearMatches && size >= 5
                    if !close && sounds[start] != key[0] { continue }
                    var differences = 0
                    for i in key.indices where key[i] != sounds[start + i] {
                        differences += 1
                        if !close || differences > 1 { break }
                    }
                    guard differences == 0 || (close && differences == 1) else { continue }
                    let original = String(characters[range])
                    guard !words.contains(original) || includeNearMatches else { continue }
                    found.append(Suggestion(original: original, replacement: word))
                    break search
                }
            }
        }
        return found
    }
}
