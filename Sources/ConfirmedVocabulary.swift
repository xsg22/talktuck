import Foundation

/// These associations stay in the local, account-scoped dictionary. Only
/// independently confirmed spellings are eligible for the decoder.
struct VocabularyCorrection: Codable, Equatable, Identifiable, Sendable {
    var original: String
    var replacement: String
    var confirmations = 1
    var lastUsed = Date()
    var id: String { original.lowercased() }
}

enum ConfirmedVocabulary {
    struct Suggestion: Equatable, Hashable, Sendable {
        let original: String
        let replacement: String
    }

    private static func sounds(_ text: String) -> [String] {
        (text.applyingTransform(.mandarinToLatin, reverse: false) ?? "")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "zh_CN"))
            .split(separator: " ").map(String.init)
    }

    private static func isHan(_ c: Character) -> Bool {
        c.unicodeScalars.count == 1 && (0x4e00...0x9fff).contains(c.unicodeScalars.first!.value)
    }

    // A single initial or nasal-final variation can propose a correction.
    // It is never sufficient evidence to rewrite a name.
    private static func relaxed(_ sound: String) -> String {
        var s = sound
        if s.hasSuffix("ng") { s.removeLast() }
        if s.hasPrefix("zh") || s.hasPrefix("ch") || s.hasPrefix("sh") { s.remove(at: s.index(after: s.startIndex)) }
        return s
    }

    // Language data for Mandarin input, independent of the interface locale.
    private enum Cues {
        static let personBefore = """
            发给 转给 邀请 联系 交给 请 由 通知 和 叫 对接 找到 同事 主讲 参会人
            """.split(separator: " ").map(String.init)
        static let personAfter = """
            老师 同学 先生 女士 负责 经理 同事 教授 主讲
            """.split(separator: " ").map(String.init)
        static let products = """
            平台 计划 项目 系统 公司 科技 工作室
            """.split(separator: " ").map(String.init)
        static let productBefore = """
            演示 上线 开发 部署 发布 启动 测试 评审
            """.split(separator: " ").map(String.init)
        static let productAfter = """
            的交付 的版本 发布 上线 的开发
            """.split(separator: " ").map(String.init)
        static let places = """
            流域 河道 水质 地铁 火车站 行政区
            """.split(separator: " ").map(String.init)
        static let placeBefore = """
            位于 路过 前往 到达
            """.split(separator: " ").map(String.init)
    }

    struct Match {
        var pair: Suggestion
        var exact: Bool
        var supported: Bool
        var conflicting: Bool
    }

    /// Build once on the inference queue, never during the first audio callback.
    /// First and last syllable buckets also find a single error in a long term.
    struct Index: Sendable {
        private struct Key: Hashable { let size: Int; let sound: String }
        private struct Entry: Sendable { let word: String; let sounds: [String]; let loose: [String] }
        private var first: [Key: [Int]] = [:]
        private var last: [Key: [Int]] = [:]
        private var sizes: [Int] = []
        private var entries: [Entry] = []
        private let known: Set<String>
        private let words: [String]
        private let corrections: [VocabularyCorrection]
        private let mandarin: Bool

        init(_ words: [String], language: String, corrections: [VocabularyCorrection] = []) {
            self.words = words
            known = Set(words)
            self.corrections = corrections.filter { words.contains($0.replacement) }
            mandarin = language == "zh" || language == "auto"
            guard mandarin else { return }
            for word in words where (2...16).contains(word.count) && word.allSatisfy(isHan) {
                let syllables = sounds(word)
                guard syllables.count == word.count else { continue }
                let loose = syllables.map(relaxed)
                let n = loose.count
                if !sizes.contains(n) { sizes.append(n) }
                first[Key(size: n, sound: loose[0]), default: []].append(entries.count)
                if n >= 5 { last[Key(size: n, sound: loose[n-1]), default: []].append(entries.count) }
                entries.append(Entry(word: word, sounds: syllables, loose: loose))
            }
            sizes.sort(by: >)
        }

        func matches(_ text: String, near: Bool, maximum: Int = 64) -> [Match] {
            guard !sizes.isEmpty, !text.isEmpty else { return [] }
            var found: [Match] = []
            var seen = Set<Suggestion>()
            for part in text.split(whereSeparator: { !isHan($0) }) where part.count >= 2 {
                let chars = Array(part), spoken = sounds(String(part))
                guard spoken.count == chars.count else { continue }
                let loose = spoken.map(relaxed)
                for start in chars.indices {
                    if Task.isCancelled || found.count >= maximum { return found }
                    for n in sizes where start + n <= chars.count {
                        let range = start..<(start+n)
                        let a = first[Key(size: n, sound: loose[start])] ?? []
                        let b = n >= 5 && near ? last[Key(size: n, sound: loose[start+n-1])] ?? [] : []
                        guard !a.isEmpty || !b.isEmpty else { continue }
                        let original = String(chars[range])
                        if known.contains(original) { continue }
                        for id in a + b {
                            let e = entries[id]
                            var changes = 0, similar = true
                            for j in 0..<n where spoken[start+j] != e.sounds[j] {
                                changes += 1
                                if loose[start+j] != e.loose[j] { similar = false }
                                if changes > 1 { break }
                            }
                            guard changes == 0 || (near && changes == 1 && (n >= 5 || (n >= 3 && similar))) else { continue }
                            let pair = Suggestion(original: original, replacement: e.word)
                            guard seen.insert(pair).inserted else { continue }
                            let left = String(chars[max(0,start-8)..<start])
                            let right = String(chars[(start+n)..<min(chars.count,start+n+8)])
                            let person = Cues.personBefore.contains(where: left.hasSuffix)
                                || Cues.personAfter.contains(where: right.hasPrefix)
                            let project = n >= 4 && Cues.products.contains(where: e.word.hasSuffix)
                                && (Cues.productBefore.contains(where: left.hasSuffix)
                                    || Cues.productAfter.contains(where: right.hasPrefix))
                            let geography = Cues.places.contains(where: text.contains)
                                || Cues.placeBefore.contains(where: left.hasSuffix)
                            let competing = known.contains(String(original.prefix(2))) || geography
                            found.append(Match(pair: pair, exact: changes == 0, supported: person || project, conflicting: competing))
                            if found.count >= maximum { return found }
                        }
                    }
                }
            }
            return found
        }

        func hints(title: String, prior: String = "", preview: String = "") -> [String] {
            guard !words.isEmpty else { return [] }
            let previous = String(prior.suffix(1800)), live = String(preview.suffix(2000))
            let evidence = [String(title.prefix(500)), String(previous.suffix(500)), live].joined(separator: " ")
            guard !evidence.trimmingCharacters(in: .whitespaces).isEmpty else { return words }
            let candidates = matches(evidence, near: true)
            let grouped = Dictionary(grouping: candidates, by: { $0.pair.original })
            var suppressed = Set<String>()
            var score: [String: Int] = [:]
            let learned = Dictionary(grouping: corrections, by: \.original)
            for (source, group) in grouped {
                for hit in group {
                    let word = hit.pair.replacement
                    let remembered = learned[source]?.contains(where: { $0.replacement == word }) == true
                    if !hit.conflicting && (remembered || (group.count == 1 && hit.supported && word.count >= 3 && (hit.exact || word.count >= 5))) {
                        score[word] = max(score[word] ?? 0, remembered ? 95 : hit.exact ? 70 : 55)
                    } else { suppressed.insert(word) }
                }
            }
            for rule in corrections where evidence.localizedCaseInsensitiveContains(rule.original) {
                guard !suppressed.contains(rule.replacement),
                      mandarin || !rule.original.contains(where: isHan) else { continue }
                score[rule.replacement] = 95 + min(4, rule.confirmations)
            }
            for w in words {
                if title.localizedCaseInsensitiveContains(w) { score[w] = 120 }
                else if previous.localizedCaseInsensitiveContains(w) { score[w] = max(score[w] ?? 0, 90) }
                else if live.localizedCaseInsensitiveContains(w) { score[w] = max(score[w] ?? 0, 85) }
            }
            // Python checks literal running context first, then reads from
            // the end. Preserve unselected terms for later import windows.
            return words.enumerated().filter { !suppressed.contains($0.element) || score[$0.element] != nil }
                .sorted { (score[$0.element] ?? 0, $0.offset) < (score[$1.element] ?? 0, $1.offset) }.map(\.element)
        }
    }

    static func hints(_ words: [String], title: String, prior: String = "", preview: String = "",
                      language: String, corrections: [VocabularyCorrection] = []) -> [String] {
        Index(words, language: language, corrections: corrections).hints(title: title, prior: prior, preview: preview)
    }

    /// A short editable proposal only. The user explicitly confirms both fields.
    static func editedPair(from original: String, to updated: String) -> Suggestion? {
        let a = Array(original), b = Array(updated)
        guard a != b, !a.isEmpty, !b.isEmpty else { return nil }
        var start = 0, suffix = 0
        while start < min(a.count,b.count), a[start] == b[start] { start += 1 }
        while suffix < min(a.count,b.count)-start, a[a.count-1-suffix] == b[b.count-1-suffix] { suffix += 1 }
        if a.count == b.count, a.count-start-suffix == 1, isHan(a[start]), isHan(b[start]) {
            if start > 0, isHan(a[start-1]) { start -= 1 }
            if suffix > 0, isHan(a[a.count-suffix]) { suffix -= 1 }
        }
        let source = String(a[start..<(a.count-suffix)])
        let target = String(b[start..<(b.count-suffix)])
        guard (2...16).contains(source.count), (2...16).contains(target.count) else { return nil }
        return Suggestion(original: source, replacement: target)
    }

    static func suggestions(in text: String, words: [String], language: String,
                            limit: Int = 3, includeNearMatches: Bool = true,
                            corrections: [VocabularyCorrection] = []) -> [Suggestion] {
        guard limit > 0, !words.isEmpty else { return [] }
        let index = Index(words, language: language)
        let matches = index.matches(String(text.prefix(1800)), near: includeNearMatches)
        var result: [Suggestion] = []
        for rule in corrections.reversed() where words.contains(rule.replacement) && text.contains(rule.original) {
            if language != "zh" && language != "auto" && rule.original.contains(where: isHan) { continue }
            result.append(Suggestion(original: rule.original, replacement: rule.replacement))
        }
        for m in matches where !result.contains(m.pair) && (m.exact || m.supported) {
            result.append(m.pair)
        }
        return Array(result.prefix(limit))
    }
}
