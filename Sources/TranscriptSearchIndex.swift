import Foundation

/// Only rejects impossible body matches. Titles, groups and every candidate
/// still use the same locale-aware comparison as the unindexed path.
@MainActor final class TranscriptSearchIndex {
    enum Query {
        case chinese([UInt32])
        case latin(UInt32)

        init?(_ query: String) {
            let scalars = query.unicodeScalars
            guard !scalars.isEmpty else { return nil }
            if scalars.allSatisfy({ han($0.value) }) {
                if scalars.count == 1, let only = scalars.first {
                    self = .chinese([only.value])
                } else {
                    self = .chinese(zip(scalars, scalars.dropFirst()).map { ($0.value << 16) | $1.value })
                }
            } else {
                var letters: UInt32 = 0
                for scalar in scalars {
                    guard let bit = latinLetter(scalar.value) else { return nil }
                    letters |= bit
                }
                self = .latin(letters)
            }
        }
    }

    private struct Filter: Sendable {
        var keys = Set<UInt32>()
        var letters: UInt32 = 0
    }
    private struct Entry: Sendable {
        let text: String
        let filter: Filter?
    }
    private var entries: [UUID: Entry] = [:]
    private var pending: Task<Void, Never>?
    var building: Bool { pending != nil }

    func update(_ records: [MeetingRecord]) {
        pending?.cancel()
        pending = nil
        guard !records.isEmpty else { entries.removeAll(); return }
        let previous = entries
        let bodies = records.map { ($0.id, $0.text) }
        // Drop deleted and signed-out records immediately. Check text identity
        // again on every read so editing never has to wait for indexing.
        let ids = Set(bodies.map { $0.0 })
        entries = entries.filter { ids.contains($0.key) }
        pending = Task { [weak self] in
            let built = await Self.build(bodies, reusing: previous)
            guard !Task.isCancelled else { return }
            self?.entries = built
            self?.pending = nil
        }
    }

    private nonisolated static func build(_ bodies: [(UUID, String)], reusing previous: [UUID: Entry]) async -> [UUID: Entry] {
        var result: [UUID: Entry] = [:]
        // Cap auxiliary memory. Unindexed bodies always use full matching.
        var remaining = 2_000_000
        for (id, text) in bodies {
            if Task.isCancelled { return [:] }
            if remaining <= 0 { break }
            let entry: Entry
            if let old = previous[id], old.text == text {
                entry = old
            } else {
                entry = Entry(text: text, filter: makeFilter(text))
            }
            remaining -= entry.filter?.keys.count ?? 0
            result[id] = entry
        }
        return result
    }

    private nonisolated static func makeFilter(_ text: String) -> Filter? {
        var result = Filter()
        var last: UInt32 = 0
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if han(value) {
                result.keys.insert(value)
                if last != 0 { result.keys.insert((last << 16) | value) }
                if result.keys.count > 8192 { return nil }
                last = value
            } else {
                // Don't exclude a locale-equivalent match across a combining
                // mark, variation selector or compatibility ideograph.
                if let bit = latinLetter(value) {
                    result.letters |= bit
                } else if value > 127 {
                    // Accents, ligatures and full-width letters can also match
                    // Latin text. Let the locale-aware comparison handle them.
                    if scalar.properties.isAlphabetic { result.letters = .max }
                    if scalar.properties.isDefaultIgnorableCodePoint ||
                        scalar.properties.generalCategory == .nonspacingMark ||
                        (0xf900...0xfaff).contains(value) || (0x2f800...0x2fa1f).contains(value) { return nil }
                } else if value < 32 && value != 9 && value != 10 && value != 13 {
                    return nil
                }
                last = 0
            }
        }
        return result
    }

    func mayContain(_ query: Query?, in record: MeetingRecord) -> Bool {
        guard let query, let entry = entries[record.id], entry.text == record.text,
              let filter = entry.filter else { return true }
        switch query {
        case .chinese(let keys): return keys.allSatisfy(filter.keys.contains)
        case .latin(let letters): return filter.letters & letters == letters
        }
    }
}

private func han(_ scalar: UInt32) -> Bool { (0x4e00...0x9fff).contains(scalar) }

private func latinLetter(_ scalar: UInt32) -> UInt32? {
    let lower = scalar | 32
    return (97...122).contains(lower) ? 1 << (lower - 97) : nil
}
