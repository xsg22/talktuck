import Foundation
@main struct TimingEstimateSmoke {
    static func main() throws {
        // 窄缝里按字数分配：所有段落都有时间，且顺序单调。
        var rows = [
            TranscriptParagraph(text: "开头一句。", start: 0, end: 2, audioFile: "a"),
            TranscriptParagraph(text: "没对齐的第一句。", audioFile: "a"),
            TranscriptParagraph(text: "没对齐的第二句。", audioFile: "a"),
            TranscriptParagraph(text: "没对齐的第三句。", audioFile: "a"),
            TranscriptParagraph(text: "结尾一句。", start: 10, end: 12, audioFile: "a")
        ]
        TranscriptTimingEstimator.fill(&rows, duration: 12)
        precondition(rows.allSatisfy { $0.start != nil && $0.end != nil }, "All audio paragraphs get a time")
        precondition(rows[1...3].allSatisfy { $0.timingEstimated == true }, "Only gaps are marked estimated")
        precondition(rows[4].timingEstimated == nil, "Exact rows stay exact")
        let starts = rows.compactMap(\.start)
        precondition(zip(starts, starts.dropFirst()).allSatisfy { $0 <= $1 + 0.001 }, "Timeline is monotonic")
        precondition(rows[1].start! >= 2 && rows[3].end! <= 10, "Estimates stay inside the gap")

        // 长静音不把几句短话摊满整段，贴着后一个锚点排。
        var long = [
            TranscriptParagraph(text: "上一句。", start: 0, end: 2, audioFile: "a"),
            TranscriptParagraph(text: "很晚才说的一句。", audioFile: "a"),
            TranscriptParagraph(text: "下一句。", start: 62, end: 64, audioFile: "a")
        ]
        TranscriptTimingEstimator.fill(&long, duration: 64)
        precondition(long[1].start! > 40 && long[1].end! <= 62, "Long silence packs near the next anchor")

        // 粗略对齐边界可以直接用，单点锚点保留位置。
        var coarse = [
            TranscriptParagraph(text: "粗边界。", audioFile: "a", alignedStart: 5, alignedEnd: 6),
            TranscriptParagraph(text: "单点锚点。", audioFile: "a", timingAnchor: 30),
            TranscriptParagraph(text: "结束。", start: 40, end: 42, audioFile: "a")
        ]
        TranscriptTimingEstimator.fill(&coarse, duration: 42)
        precondition(abs(coarse[0].start! - 5) < 0.01 && abs(coarse[1].start! - 30) < 0.01, "Anchors are honoured")

        // 前后锚点重叠时，估算段退到后一个锚点的起点，不能插到它前面。
        var overlap = [
            TranscriptParagraph(text: "上一句。", start: 0, end: 2, audioFile: "a"),
            TranscriptParagraph(text: "抢话一。", audioFile: "a"),
            TranscriptParagraph(text: "抢话二。", audioFile: "a"),
            TranscriptParagraph(text: "下一句。", start: 2, end: 4, audioFile: "a")
        ]
        TranscriptTimingEstimator.fill(&overlap, duration: 4)
        precondition(overlap[2].start! >= overlap[1].start! && overlap[2].start! == 2, "Overlap keeps start order")
        precondition(overlap[1].end! >= overlap[1].start! + 0.3, "Estimated rows keep a usable duration")

        // 无音频的原有正文保持无时间；估算不会越过音频时长。
        var legacy = [
            TranscriptParagraph(text: "原有正文", audioFile: nil),
            TranscriptParagraph(text: "最后一句。", audioFile: "a"),
            TranscriptParagraph(text: "结尾。", start: 9, end: 10, audioFile: "a")
        ]
        TranscriptTimingEstimator.fill(&legacy, duration: 10)
        precondition(legacy[0].start == nil && legacy[0].timingEstimated == nil, "Legacy text is untouched")
        precondition(legacy[1].start != nil && legacy[1].end! <= 10.001, "Estimate is clamped to duration")

        // 重复执行应该稳定。
        var first = rows
        TranscriptTimingEstimator.fill(&first, duration: 12)
        var second = first
        TranscriptTimingEstimator.fill(&second, duration: 12)
        precondition(first == second, "Estimator is idempotent")
        print("TimingEstimateSmoke OK")
    }
}
