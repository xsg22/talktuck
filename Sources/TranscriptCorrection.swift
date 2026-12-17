import Foundation

/// Apply only unambiguous changes of Latin letter case or spacing. Preserve
/// the original spelling and the time of every surviving recognition token.
struct TechnicalSpellings: Sendable {
    private let forms: [String: String]
    private let longest: Int
    private static let token = try! NSRegularExpression(pattern: "[A-Za-z0-9]+")
    private static func key(_ s: String) -> String { s.lowercased().replacingOccurrences(of: " ", with: "") }

    init(_ words: [String]) {
        let latin = words.filter { word in
            word.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 32 }
        }
        let groups = Dictionary(grouping: latin, by: Self.key)
        forms = groups.compactMapValues { values in
            guard values.count == 1, let word = values.first, Self.key(word).count >= 4,
                  word.filter(\.isUppercase).count >= 2 else { return nil }
            return word
        }
        longest = forms.keys.map(\.count).max() ?? 0
    }

    func normalized(_ text: String) -> String {
        guard longest > 0 else { return text }
        let ns = text as NSString
        let tokens = Self.token.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
        var output = "", cursor = 0, i = 0
        func protected(_ pos: Int) -> Bool {
            guard pos >= 0 && pos < ns.length, let scalar = UnicodeScalar(ns.character(at: pos)) else { return false }
            return "_/@-+#".unicodeScalars.contains(scalar)
        }
        while i < tokens.count {
            let start = tokens[i].location
            if protected(start-1) { i += 1; continue }
            var key = "", last = start
            var best: (Int, String)?
            for j in i..<tokens.count {
                let part = tokens[j]
                guard NSMaxRange(part) - start <= 80, key.count + part.length <= longest,
                      ns.substring(with: NSRange(location: last, length: part.location-last)).allSatisfy({ $0 == " " }) else { break }
                key += ns.substring(with: part).lowercased()
                last = NSMaxRange(part)
                if let word = forms[key], !protected(last) { best = (j, word) }
            }
            guard let (j, word) = best else { i += 1; continue }
            output += ns.substring(with: NSRange(location: cursor, length: start-cursor)) + word
            cursor = NSMaxRange(tokens[j])
            i = j + 1
        }
        return output + ns.substring(from: cursor)
    }

    func apply(to paragraph: inout TranscriptParagraph) {
        let updated = normalized(paragraph.text)
        guard updated != paragraph.text else { return }
        paragraph.applyCorrection(updated)
    }
}

extension TranscriptParagraph {
    /// Keep reliable offsets outside an edit. For equal-length Chinese names
    /// and Latin spacing/case fixes, preserve word boundaries inside it too.
    mutating func applyCorrection(_ value: String) {
        guard value != text else { return }
        if let saved = beforeCorrection, saved.text == value {
            text = saved.text
            wordStarts = saved.wordStarts
            return
        }
        let saved = beforeCorrection ?? Original(text: text, wordStarts: wordStarts)
        let previous = text
        let old = Array(text.utf8), new = Array(value.utf8)
        let anchors = wordStarts
        text = value
        beforeCorrection = saved
        guard let anchors, anchors.count.isMultiple(of: 2) else { return }
        var offsets = [Int: Int]()
        let oldLetters = old.indices.filter { old[$0] != 32 }
        let newLetters = new.indices.filter { new[$0] != 32 }
        func fold(_ b: UInt8) -> UInt8 { (65...90).contains(b) ? b+32 : b }
        if oldLetters.count == newLetters.count && zip(oldLetters, newLetters).allSatisfy({ fold(old[$0]) == fold(new[$1]) }) {
            offsets = Dictionary(uniqueKeysWithValues: zip(oldLetters, newLetters))
        } else {
            let a = Array(previous), b = Array(value)
            var prefix = 0, suffix = 0
            while prefix < min(a.count, b.count) && a[prefix] == b[prefix] { prefix += 1 }
            while suffix < min(a.count, b.count)-prefix && a[a.count-1-suffix] == b[b.count-1-suffix] { suffix += 1 }
            let left = String(a.prefix(prefix)).utf8.count
            let right = String(a.suffix(suffix)).utf8.count
            let narrow = a.count == b.count && a.count-prefix-suffix <= 16 &&
                (a[prefix..<(a.count-suffix)] + b[prefix..<(b.count-suffix)]).allSatisfy {
                    $0.unicodeScalars.count == 1 && (0x4e00...0x9fff).contains($0.unicodeScalars.first!.value)
                }
            for i in stride(from: 0, to: anchors.count, by: 2) {
                let pos = anchors[i]
                guard old.indices.contains(pos) else { continue }
                if pos < left || narrow { offsets[pos] = pos }
                else if pos >= old.count-right { offsets[pos] = pos + new.count-old.count }
            }
        }
        var mapped: [Int] = []
        for i in stride(from: 0, to: anchors.count, by: 2) {
            if let pos = offsets[anchors[i]], new.indices.contains(pos) { mapped += [pos, anchors[i+1]] }
        }
        wordStarts = mapped.isEmpty ? nil : mapped
    }
}

extension TechnicalSpellings {
    func correcting(_ output: TranscriptionOutput) -> TranscriptionOutput {
        guard !forms.isEmpty, output.paragraphs.map({ $0.separator + $0.text }).joined() == output.text else { return output }
        var rows = output.paragraphs
        for i in rows.indices { apply(to: &rows[i]) }
        return TranscriptionOutput(text: rows.map { $0.separator + $0.text }.joined(), subtitles: output.subtitles,
                                   paragraphs: rows, originalCandidates: output.originalCandidates, fallbackCount: output.fallbackCount)
    }

    func apply(to record: inout MeetingRecord, files: Set<String>) {
        guard !forms.isEmpty, record.hasCurrentParagraphs else { return }
        for i in record.transcriptParagraphs.indices where files.contains(record.transcriptParagraphs[i].audioFile ?? "") {
            apply(to: &record.transcriptParagraphs[i])
        }
        record.text = record.paragraphText
    }
}
