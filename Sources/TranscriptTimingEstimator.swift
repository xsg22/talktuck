import Foundation

/// 逐词对齐失败时，用可靠锚点为每一段补一个单调的估算时间。
/// 只处理有音频归属的段落；没有音频的旧正文保持无时间。
/// 估算只保证顺序和大致位置，不伪装成逐词对齐结果，调用方需用 ≈ 标记。
enum TranscriptTimingEstimator {
    private static let minimumDuration = 0.35
    private static let maximumDuration = 20.0
    private static let interGap = 0.12
    /// 前后锚点跨度小于该值时在窗口内按字数分配；更大时贴着后一个锚点排布，
    /// 不把几句短话摊到整段静音里。
    private static let proportionalLimit = 30.0

    static func fill(_ rows: inout [TranscriptParagraph], duration: Double?) {
        guard !rows.isEmpty else { return }
        let limit: Double? = {
            guard let duration, duration.isFinite, duration > 0 else { return nil }
            return duration
        }()
        var index = 0
        while index < rows.count {
            if rows[index].audioFile == nil || isSettled(rows[index]) {
                index += 1
                continue
            }
            let first = index
            while index < rows.count, rows[index].audioFile != nil, !isSettled(rows[index]) {
                index += 1
            }
            fill(rows: &rows, range: first..<index, limit: limit)
        }
        normalize(&rows, limit: limit)
    }

    private static func isSettled(_ row: TranscriptParagraph) -> Bool {
        if row.timingEstimated == true { return true }
        guard let start = row.start, let end = row.end else { return false }
        return start.isFinite && end.isFinite && end > start
    }

    private static func fill(rows: inout [TranscriptParagraph], range: Range<Int>, limit: Double?) {
        var left = 0.0
        if range.lowerBound > 0 {
            for index in stride(from: range.lowerBound - 1, through: 0, by: -1) where rows[index].audioFile != nil {
                left = rows[index].end ?? rows[index].start ?? 0
                break
            }
        }
        var right: Double? = nil
        for index in range.upperBound..<rows.count where rows[index].audioFile != nil {
            right = rows[index].start
            break
        }
        if right == nil { right = limit }
        var cursor = left
        var pending: [Int] = []
        for index in range {
            guard let anchor = anchor(rows[index]) else {
                pending.append(index)
                continue
            }
            place(rows: &rows, indices: pending, from: cursor, to: anchor.start)
            var fixedStart = anchor.start
            if let right, right.isFinite, fixedStart > right { fixedStart = right }
            let estimatedEnd = anchor.end > anchor.start ? anchor.end : anchor.start + estimatedDuration(rows[index].text)
            rows[index].start = fixedStart
            rows[index].end = max(fixedStart + 0.05, estimatedEnd)
            rows[index].timingEstimated = true
            cursor = rows[index].end ?? estimatedEnd
            pending.removeAll()
        }
        place(rows: &rows, indices: pending, from: cursor, to: right)
    }

    /// 粗略对齐边界优先；只有单个词的真实锚点也能确定位置，但时长仍要估算。
    private static func anchor(_ row: TranscriptParagraph) -> (start: Double, end: Double)? {
        if let start = row.alignedStart, let end = row.alignedEnd,
           start.isFinite, end.isFinite, start >= 0, end >= start {
            return (start, end)
        }
        if let point = row.timingAnchor, point.isFinite, point >= 0 {
            return (point, point)
        }
        return nil
    }

    private static func place(rows: inout [TranscriptParagraph], indices: [Int], from: Double, to: Double?) {
        guard !indices.isEmpty else { return }
        let weights = indices.map { max(1, rows[$0].text.filter { $0.isLetter || $0.isNumber }.count) }
        let totalWeight = weights.reduce(0, +)
        let durations = indices.map { estimatedDuration(rows[$0].text) }
        let totalDuration = durations.reduce(0, +) + interGap * Double(indices.count - 1)

        if let to, to.isFinite {
            let span = to - from
            if span <= 0 {
                // 前后锚点已经重叠（现场抢话或原有时间交叉），只能把起点对齐到后一个锚点。
                for index in indices {
                    rows[index].start = to
                    rows[index].end = to + estimatedDuration(rows[index].text)
                    rows[index].timingEstimated = true
                }
                return
            }
            if span <= proportionalLimit {
                // 窄缝内按字数分配，留出一句话之间的最小间隔。
                let available = max(Double(indices.count) * 0.05, span - interGap * Double(indices.count - 1))
                var cursor = from
                for (offset, index) in indices.enumerated() {
                    let share = available * Double(weights[offset]) / Double(totalWeight)
                    let end = min(to, cursor + max(0.05, share))
                    rows[index].start = cursor
                    rows[index].end = max(cursor + 0.05, end)
                    rows[index].timingEstimated = true
                    cursor = rows[index].end ?? cursor
                }
                return
            }
            if span > proportionalLimit {
                // 长静音里不横向拉伸：整组贴着后一个锚点排，最多回退到前一个锚点。
                var cursor = max(from, to - totalDuration)
                if cursor >= to { cursor = from }
                for (offset, index) in indices.enumerated() {
                    let end = min(to, cursor + durations[offset])
                    rows[index].start = cursor
                    rows[index].end = max(cursor + 0.05, end)
                    rows[index].timingEstimated = true
                    cursor = (rows[index].end ?? cursor) + interGap
                }
                return
            }
        }
        // 没有后继锚点时从上一句往后顺排。
        var cursor = from
        for (offset, index) in indices.enumerated() {
            let end = cursor + durations[offset]
            rows[index].start = cursor
            rows[index].end = max(cursor + 0.05, end)
            rows[index].timingEstimated = true
            cursor = (rows[index].end ?? cursor) + interGap
        }
    }

    /// 统一收敛：估算段的起点不早于上一段起点；结束不越过音频时长。
    /// 已对齐的真实时间保持原样，相邻语音允许重叠（现场多人抢话时真实存在）。
    private static func normalize(_ rows: inout [TranscriptParagraph], limit: Double?) {
        var previousStart = 0.0
        for index in rows.indices where rows[index].audioFile != nil {
            guard let start = rows[index].start, let end = rows[index].end else { continue }
            if rows[index].timingEstimated != true {
                previousStart = start
                continue
            }
            var fixedStart = max(start, previousStart)
            var fixedEnd = max(end, fixedStart + 0.05)
            if let limit {
                if fixedStart > limit { fixedStart = limit }
                if fixedEnd > limit { fixedEnd = limit }
                if fixedEnd < fixedStart { fixedEnd = fixedStart }
            }
            if index + 1 < rows.count, let next = rows[index + 1].start, next.isFinite, next > fixedStart {
                if fixedEnd > next { fixedEnd = max(fixedStart + 0.05, next) }
            }
            rows[index].start = fixedStart
            rows[index].end = fixedEnd
            previousStart = fixedStart
        }
    }

    private static func estimatedDuration(_ text: String) -> Double {
        let scalars = text.unicodeScalars
        let ascii = scalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "'") }
        let asciiWordCount = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).count
        let units: Double
        let rate: Double
        if ascii.count > text.unicodeScalars.count / 3, asciiWordCount > 0 {
            units = Double(asciiWordCount)
            rate = 2.6
        } else {
            units = Double(max(1, text.filter { $0.isLetter || $0.isNumber }.count))
            rate = 4.5
        }
        return min(maximumDuration, max(minimumDuration, units / rate))
    }
}
