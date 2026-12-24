import SwiftUI
import Foundation

// MARK: - AI 总结可视化模型（与 TalkTuck iOS `VisualSummary.swift` 同一数据结构，供 LAN 同步与渲染复用）

enum VisualTab: String, CaseIterable {
    case picture, mindmap
}

enum VisualTemplateGroup: String, CaseIterable, Identifiable, Codable {
    case general, meetings, learning, sales

    var id: String { rawValue }

    var name: String {
        switch self {
        case .general: return L10n.text("通用")
        case .meetings: return L10n.text("会议与团队")
        case .learning: return L10n.text("学习与面试")
        case .sales: return L10n.text("销售与访谈")
        }
    }
}

enum VisualTemplate: String, CaseIterable, Identifiable, Codable {
    case brief, roles, pyramid, effectiveMeeting, cornell, spin, mcphee, grai, jobSeeker, okr, smart, firstPrinciples
    case decisionLog, timeline, oneOnOne, retro, standup, flashcards, interviewQA, bant, meddicc, userResearch

    var id: String { rawValue }

    /// Unknown raw values (for example a template added by a newer app version)
    /// decode as the default brief so one new template never breaks a whole record.
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = VisualTemplate(rawValue: raw) ?? .brief
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var group: VisualTemplateGroup {
        switch self {
        case .brief, .pyramid, .smart, .firstPrinciples, .decisionLog, .timeline:
            return .general
        case .roles, .effectiveMeeting, .okr, .oneOnOne, .retro, .standup:
            return .meetings
        case .cornell, .flashcards, .grai, .jobSeeker, .interviewQA:
            return .learning
        case .spin, .bant, .meddicc, .mcphee, .userResearch:
            return .sales
        }
    }

    /// Full template name, shown in the template picker.
    var name: String {
        switch self {
        case .brief: return L10n.text("一页核心纪要")
        case .roles: return L10n.text("多方立场纪要")
        case .pyramid: return L10n.text("结论金字塔（二八法则）")
        case .effectiveMeeting: return L10n.text("贡献导向会议纪要（德鲁克）")
        case .cornell: return L10n.text("三栏复习笔记（康奈尔法）")
        case .spin: return L10n.text("客户需求访谈（SPIN 四问）")
        case .mcphee: return L10n.text("访谈素材编排（主题编码）")
        case .grai: return L10n.text("招聘面试评估（GRAI）")
        case .jobSeeker: return L10n.text("求职面试自检（STAR）")
        case .okr: return L10n.text("目标进度复盘（OKR）")
        case .smart: return L10n.text("行动项体检（SMART 五问）")
        case .firstPrinciples: return L10n.text("根因推演（第一性原理）")
        case .decisionLog: return L10n.text("决策日志（决定·依据·影响）")
        case .timeline: return L10n.text("时间线速览（起因·经过·转折）")
        case .oneOnOne: return L10n.text("一对一沟通（进展·阻碍·反馈）")
        case .retro: return L10n.text("项目复盘（Keep·Drop·Try）")
        case .standup: return L10n.text("站会同步（昨日·今日·阻塞）")
        case .flashcards: return L10n.text("自测问答卡（问题·答案·提示）")
        case .interviewQA: return L10n.text("面试问答实录（问题·回答·追问）")
        case .bant: return L10n.text("客户资格评估（BANT）")
        case .meddicc: return L10n.text("客户拜访纪要（MEDDICC）")
        case .userResearch: return L10n.text("用户调研纪要（场景·痛点·期望）")
        }
    }

    /// Short label for the header chip and cover kicker.
    var chipName: String {
        switch self {
        case .brief: return L10n.text("一页纪要")
        case .roles: return L10n.text("多方立场")
        case .pyramid: return L10n.text("结论金字塔")
        case .effectiveMeeting: return L10n.text("贡献导向会议")
        case .cornell: return L10n.text("三栏复习笔记")
        case .spin: return L10n.text("需求访谈 SPIN")
        case .mcphee: return L10n.text("访谈素材编排")
        case .grai: return L10n.text("面试评估 GRAI")
        case .jobSeeker: return L10n.text("求职面试 STAR")
        case .okr: return L10n.text("目标复盘 OKR")
        case .smart: return L10n.text("行动项体检 SMART")
        case .firstPrinciples: return L10n.text("根因推演")
        case .decisionLog: return L10n.text("决策日志")
        case .timeline: return L10n.text("时间线速览")
        case .oneOnOne: return L10n.text("一对一沟通")
        case .retro: return L10n.text("项目复盘")
        case .standup: return L10n.text("站会同步")
        case .flashcards: return L10n.text("自测问答卡")
        case .interviewQA: return L10n.text("问答实录")
        case .bant: return L10n.text("客户评估 BANT")
        case .meddicc: return L10n.text("客户拜访 MEDDICC")
        case .userResearch: return L10n.text("用户调研")
        }
    }


    var icon: String {
        switch self {
        case .brief: return "text.alignleft"
        case .roles: return "person.3"
        case .pyramid: return "triangle"
        case .effectiveMeeting: return "checklist"
        case .cornell: return "book.closed"
        case .spin: return "megaphone"
        case .mcphee: return "mic"
        case .grai: return "lightbulb"
        case .jobSeeker: return "briefcase"
        case .okr: return "target"
        case .smart: return "calendar.badge.checkmark"
        case .firstPrinciples: return "map"
        case .decisionLog: return "signpost.right"
        case .timeline: return "clock.arrow.circlepath"
        case .oneOnOne: return "person.2"
        case .retro: return "arrow.triangle.2.circlepath"
        case .standup: return "list.bullet.rectangle"
        case .flashcards: return "rectangle.on.rectangle"
        case .interviewQA: return "quote.bubble"
        case .bant: return "dollarsign.circle"
        case .meddicc: return "person.crop.circle.badge.checkmark"
        case .userResearch: return "person.crop.circle.badge.questionmark"
        }
    }

    var accent: Color {
        switch self {
        case .brief: return Color(red: 0.05, green: 0.44, blue: 0.39)
        case .roles: return Color(red: 0.18, green: 0.38, blue: 0.72)
        case .pyramid: return Color(red: 0.20, green: 0.32, blue: 0.68)
        case .effectiveMeeting: return Color(red: 0.00, green: 0.45, blue: 0.52)
        case .cornell: return Color(red: 0.40, green: 0.30, blue: 0.68)
        case .spin: return Color(red: 0.69, green: 0.24, blue: 0.21)
        case .mcphee: return Color(red: 0.10, green: 0.50, blue: 0.30)
        case .grai: return Color(red: 0.70, green: 0.44, blue: 0.08)
        case .jobSeeker: return Color(red: 0.58, green: 0.27, blue: 0.38)
        case .okr: return Color(red: 0.20, green: 0.42, blue: 0.60)
        case .smart: return Color(red: 0.25, green: 0.35, blue: 0.45)
        case .firstPrinciples: return Color(red: 0.49, green: 0.28, blue: 0.57)
        case .decisionLog: return Color(red: 0.53, green: 0.36, blue: 0.14)
        case .timeline: return Color(red: 0.77, green: 0.40, blue: 0.12)
        case .oneOnOne: return Color(red: 0.62, green: 0.31, blue: 0.42)
        case .retro: return Color(red: 0.19, green: 0.46, blue: 0.30)
        case .standup: return Color(red: 0.11, green: 0.43, blue: 0.62)
        case .flashcards: return Color(red: 0.06, green: 0.47, blue: 0.43)
        case .interviewQA: return Color(red: 0.47, green: 0.27, blue: 0.55)
        case .bant: return Color(red: 0.47, green: 0.40, blue: 0.14)
        case .meddicc: return Color(red: 0.13, green: 0.27, blue: 0.51)
        case .userResearch: return Color(red: 0.05, green: 0.40, blue: 0.50)
        }
    }

    static func templates(in group: VisualTemplateGroup) -> [VisualTemplate] {
        orderedCases.filter { $0.group == group }
    }

    static var orderedCases: [VisualTemplate] {
        [.brief, .pyramid, .smart, .firstPrinciples, .decisionLog, .timeline,
         .roles, .effectiveMeeting, .okr, .oneOnOne, .retro, .standup,
         .cornell, .flashcards, .grai, .jobSeeker, .interviewQA,
         .spin, .bant, .meddicc, .mcphee, .userResearch]
    }
}

// MARK: - Persisted content

struct ImageMind: Codable, Equatable {
    struct Branch: Codable, Identifiable, Equatable {
        let id: Int
        let title: String
        let leaves: [String]
    }

    let root: String
    let branches: [Branch]

    init(root: String, branches: [Branch]) {
        self.root = root
        self.branches = branches
    }

    init(root: String, branches titles: [(String, [String])]) {
        self.root = root
        self.branches = titles.enumerated().map { .init(id: $0.offset, title: $0.element.0, leaves: $0.element.1) }
    }
}

struct VisualStat: Codable, Identifiable, Equatable {
    let id: Int
    let value: String
    let label: String
    let note: String
}

struct VisualCoverBlock: Codable, Identifiable, Equatable {
    let id: Int
    let title: String
    let items: [String]
}

struct VisualItem: Codable, Identifiable, Equatable {
    let id: Int
    let title: String?
    let text: String
    let meta: String?
    let detail: String?
}

enum VisualSectionKind: String, Codable {
    case bullets, checks, numbered, cards, callout
}

struct VisualSection: Codable, Identifiable, Equatable {
    let id: Int
    let kind: VisualSectionKind
    let title: String
    let items: [VisualItem]
}

/// Structured summary shared by the picture poster, native mind map and body.
/// Stored alongside the legacy `summary` text so exports and older clients keep a readable fallback.
struct VisualSummary: Codable, Equatable {
    var version: Int = 1
    var template: VisualTemplate
    var title: String
    var meta: String
    var coverLead: String
    var lead: String
    var stats: [VisualStat]
    var coverLines: [String]
    var coverBlocks: [VisualCoverBlock]? = nil
    var sections: [VisualSection]
    var mind: ImageMind
    var source: String
    var transcriptHash: String
    var model: String?
    var createdAt: Date

    /// Grouped key facts for the infographic. New summaries persist `coverBlocks`;
    /// older summaries fall back to compact lines derived from their sections.
    var posterBlocks: [VisualCoverBlock] {
        if let coverBlocks, !coverBlocks.isEmpty { return coverBlocks }
        var derived: [VisualCoverBlock] = []
        for section in sections.prefix(3) {
            let items = section.items.prefix(3).compactMap { item -> String? in
                if let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                    return Self.conciseCoverLine(title, limit: 24)
                }
                return Self.conciseCoverLine(item.text, limit: 28)
            }
            guard !items.isEmpty else { continue }
            derived.append(VisualCoverBlock(id: derived.count, title: section.title, items: items))
        }
        if derived.isEmpty, !coverLines.isEmpty {
            derived = [VisualCoverBlock(id: 0, title: L10n.text("要点"), items: coverLines)]
        }
        return derived
    }

    private static func conciseCoverLine(_ raw: String, limit: Int) -> String {
        let collapsed = raw.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > limit else { return collapsed }
        if let end = collapsed.rangeOfCharacter(from: CharacterSet(charactersIn: "。；！？.!?")) {
            let sentence = String(collapsed[..<end.upperBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if sentence.count >= 8, sentence.count <= limit { return sentence }
        }
        return String(collapsed.prefix(max(1, limit - 1))).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}

/// 旧版独立脑图（iPhone `MindMapCenter` 生成，随录音一并同步；新版的「脑图」在 `VisualSummary.mind` 中）。
struct RecordingMindMap: Codable, Equatable {
    struct Branch: Codable, Equatable {
        var topic: String
        var takeaway: String
        var facts: [String]
    }
    let source: String
    let snapshotID: UUID?
    let transcriptHash: String
    let branches: [Branch]
}
