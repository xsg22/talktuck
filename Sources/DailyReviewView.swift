import SwiftUI
import AppKit
import CoreText

// MARK: - 文本整理（摘要在库里以富文本 HTML 保存，回顾页与概览统一先转成纯文本）

enum ReviewText {
    private static let blockBreak = try! NSRegularExpression(
        pattern: "(?i)</(p|h[1-6]|li|div|tr|blockquote|section|ul|ol)>|<br\\s*/?>")
    private static let anyTag = try! NSRegularExpression(pattern: "</?[a-zA-Z][^>]*>|<!--[\\s\\S]*?-->|<!DOCTYPE[^>]*>")

    private static func decodeEntities(_ text: String) -> String {
        var result = text
        let map: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
            ("&#39;", "'"), ("&apos;", "'"), ("&mdash;", "—"), ("&ndash;", "–"), ("&hellip;", "…"),
            ("&ldquo;", "“"), ("&rdquo;", "”"), ("&lsquo;", "‘"), ("&rsquo;", "’"), ("&middot;", "·"),
        ]
        for (entity, value) in map { result = result.replacingOccurrences(of: entity, with: value) }
        // 数字实体（&#8217; / &#x2019;）也一并解码。
        if let numeric = try? NSRegularExpression(pattern: "&#([xX][0-9a-fA-F]+|[0-9]+);") {
            let matches = numeric.matches(in: result, range: NSRange(result.startIndex..., in: result))
            for match in matches.reversed() {
                guard let full = Range(match.range, in: result), let codeRange = Range(match.range(at: 1), in: result) else { continue }
                let raw = String(result[codeRange])
                let scalarValue = raw.lowercased().hasPrefix("x") ? UInt32(raw.dropFirst(), radix: 16) : UInt32(raw)
                if let scalarValue, let scalar = Unicode.Scalar(scalarValue) {
                    result.replaceSubrange(full, with: String(Character(scalar)))
                }
            }
        }
        return result
    }

    private static func stripTags(_ source: String) -> String {
        let full = NSRange(source.startIndex..., in: source)
        let broken = blockBreak.stringByReplacingMatches(in: source, range: full, withTemplate: "\n")
        let afterBreak = NSRange(broken.startIndex..., in: broken)
        return anyTag.stringByReplacingMatches(in: broken, range: afterBreak, withTemplate: " ")
    }

    /// 把一段（可能带 HTML 的）文字拆成干净的段落：块级标签与 `<br>` 视为换行，其余标签去掉，实体解码，空白折叠。
    /// 摘要偶尔会被二次转义（`&lt;h2&gt;…`）：解码后若又出现标签，再清洗一轮，保证卡片和回顾页永远不露出原始标签。
    static func paragraphs(_ source: String) -> [String] {
        var text = source
        for _ in 0..<3 {
            let cleaned = stripTags(text)
            let decoded = decodeEntities(cleaned)
            if decoded == text { break }
            text = decoded
        }
        return text
            .components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func plain(_ source: String) -> String { paragraphs(source).joined(separator: " ") }

    /// 按中英文句末标点/换行断句，标点留在句尾。
    static func sentences(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        let terminators: Set<Character> = ["。", "！", "？", "!", "?"]
        for ch in text {
            if ch == "\n" {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { result.append(trimmed) }
                current = ""
                continue
            }
            current.append(ch)
            if terminators.contains(ch) {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { result.append(trimmed) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { result.append(tail) }
        return result
    }

    static func firstSentence(_ text: String) -> String { sentences(text).first ?? text }

    /// 摘要开头的一段（标题行或首句）：概览卡这样的单行摘要用。
    static func lead(_ source: String) -> String? {
        guard let first = paragraphs(source).first else { return nil }
        return firstSentence(first)
    }

    static func restAfterFirstSentence(_ text: String) -> String {
        sentences(text).dropFirst().joined()
    }

    static func excerpt(_ text: String, limit: Int) -> String {
        let flat = plain(text)
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit)) + "…"
    }
}

// MARK: - 回顾数据（由当日录音推导，与 iPhone 每日回顾同样的阅读结构）

struct DailyReviewDeadline: Identifiable {
    let id: String
    let title: String
    let meta: String
    /// 指向本机一条可打开的录音；同步来的回顾里某条待办没有对应录音时为 nil。
    let recordID: UUID?
    let timeText: String
    let dateText: String
}

struct DailyReviewItem: Identifiable {
    let id: String
    let title: String
    let text: String
    let recordID: UUID?
    let timeText: String
    let dateText: String
}

struct DailyReviewChapter: Identifiable {
    let id: String
    let title: String
    let items: [DailyReviewItem]
}

struct DailyReviewDigest {
    /// 内容来源：已配对 iPhone 同步来的每日回顾，或用本机录音推导的回顾。
    enum Origin { case local, iphone }

    let day: Date
    let dayKey: String
    let origin: Origin
    let scene: LittleTDailyScene
    let hasContent: Bool
    let records: [MeetingRecord]
    let duration: Double
    let highlightCount: Int
    let headline: String
    let introduction: String?
    let care: String?
    let notices: [String]
    let deadlines: [DailyReviewDeadline]
    let chapters: [DailyReviewChapter]

    static let importantChapterTitle = "重要事项"
    static let memoryChapterTitle = "其他值得记住"
    static let questionsChapterTitle = "待跟进与确认"

    private static let keyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func dayKey(for day: Date) -> String {
        keyFormatter.string(from: day)
    }

    private static func scene(from value: LANSyncDailyScene?) -> LittleTDailyScene? {
        guard let value,
              let mode = LittleTDailyScene.Mode(rawValue: value.mode),
              let tone = LittleTDailyScene.Tone(rawValue: value.tone),
              let weather = LittleTDailyScene.Weather(rawValue: value.weather) else { return nil }
        return LittleTDailyScene(mode: mode, tone: tone, weather: weather, horizon: min(0.8, max(0.5, value.horizon)))
    }

    init(day: Date, records: [MeetingRecord], synced: LANSyncDailyReview? = nil, calendar: Calendar = .current) {
        let sorted = records.sorted { $0.created < $1.created }
        self.day = day
        self.records = sorted
        let key = Self.dayKey(for: day)
        self.dayKey = key
        self.duration = sorted.reduce(0) { $0 + max(0, $1.duration) }
        // 与 iPhone 同一套确定性场景：当天的录音小时段多数决定昼夜色调。
        let hours = sorted.map { calendar.component(.hour, from: $0.created) }
        let derivedScene = LittleTDailyScene.resolved(nil, day: key, previous: [], recordingHours: hours)

        if let synced {
            // 已配对 iPhone 同步来的每日回顾：展示 iPhone 写的那份，不重新加工文字。
            self.origin = .iphone
            self.scene = Self.scene(from: synced.scene) ?? derivedScene
            let byID = Dictionary(sorted.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            func timeText(_ record: MeetingRecord) -> String {
                record.created.formatted(.dateTime.hour().minute().locale(L10n.locale))
            }
            let headline = synced.headline?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let introduction = synced.introduction?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let care = synced.care?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.headline = headline.isEmpty ? (synced.items.first?.title ?? L10n.text("今天暂无可提炼的重点")) : headline
            self.introduction = introduction.isEmpty ? nil : introduction
            self.care = care.isEmpty ? nil : care
            self.deadlines = synced.deadlines.map { deadline in
                let record = deadline.recordingID.flatMap { byID[$0] }
                return DailyReviewDeadline(
                    id: "iphone-deadline-\(deadline.text)",
                    title: deadline.text,
                    meta: "",
                    recordID: record?.id,
                    timeText: record.map(timeText) ?? "",
                    dateText: L10n.text("查看录音"))
            }
            let groups: [(id: String, title: String, sections: Set<String>)] = [
                ("important", Self.importantChapterTitle, ["overview", "progress", "continuity", "decisions"]),
                ("questions", Self.questionsChapterTitle, ["questions"]),
                ("memory", Self.memoryChapterTitle, ["suggestions", "memory"]),
            ]
            var grouped = Array(repeating: [DailyReviewItem](), count: groups.count)
            for (index, item) in synced.items.enumerated() {
                let group = groups.firstIndex { $0.sections.contains(item.section) } ?? 0
                let record = item.recordingIDs.compactMap { byID[$0] }.first
                grouped[group].append(DailyReviewItem(
                    id: "iphone-\(index)",
                    title: item.title,
                    text: item.text,
                    recordID: record?.id,
                    timeText: record.map(timeText) ?? "",
                    dateText: L10n.text("查看录音")))
            }
            self.chapters = zip(groups, grouped).compactMap { spec, items in
                items.isEmpty ? nil : DailyReviewChapter(id: spec.id, title: spec.title, items: items)
            }
            // 与 iPhone 的 epigraph 一致：重点数就是当天回顾的事项条数。
            self.highlightCount = synced.items.count
            let hasText = !headline.isEmpty || !introduction.isEmpty || !care.isEmpty || !synced.items.isEmpty || !synced.deadlines.isEmpty
            self.hasContent = !sorted.isEmpty || hasText
            let unfinished = sorted.contains { $0.status != .completed && $0.status != .recorded }
            self.notices = unfinished ? [L10n.text("部分录音仍在同步、转写或等待恢复，完成后继续整理。")] : []
            return
        }

        self.origin = .local
        self.hasContent = !sorted.isEmpty
        self.scene = derivedScene
        self.care = nil

        // 摘要来源：优先当日最后一条带摘要的录音。
        let summarized = sorted.compactMap { record -> (record: MeetingRecord, paragraphs: [String])? in
            guard let summary = record.summary else { return nil }
            let paragraphs = ReviewText.paragraphs(summary)
            return paragraphs.isEmpty ? nil : (record, paragraphs)
        }
        let headlineRecord = summarized.last

        if sorted.isEmpty {
            self.headline = ""
            self.introduction = nil
        } else if let headlineRecord {
            let first = headlineRecord.paragraphs[0]
            self.headline = ReviewText.firstSentence(first)
            let restOfFirst = ReviewText.restAfterFirstSentence(first)
            let restParagraphs = Array(headlineRecord.paragraphs.dropFirst())
            let introParts = ([restOfFirst] + restParagraphs).filter { !$0.isEmpty }
            self.introduction = introParts.isEmpty ? nil : introParts.joined(separator: "\n")
        } else {
            self.headline = L10n.format("今天记录了 {0} 段声音", String(sorted.count))
            self.introduction = nil
        }

        // 待办：当日录音里尚未完成的行动项。
        var deadlines: [DailyReviewDeadline] = []
        for record in sorted {
            for (index, item) in record.actionItems.enumerated() where !item.isDone {
                let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                var metaParts: [String] = []
                let assignee = item.assignee.trimmingCharacters(in: .whitespacesAndNewlines)
                if !assignee.isEmpty { metaParts.append(assignee) }
                if let due = item.dueDate {
                    metaParts.append(L10n.format("{0} 前", due.formatted(.dateTime.month(.abbreviated).day().locale(L10n.locale))))
                }
                deadlines.append(DailyReviewDeadline(
                    id: "\(record.id.uuidString)-\(index)",
                    title: title,
                    meta: metaParts.joined(separator: " · "),
                    recordID: record.id,
                    timeText: record.created.formatted(.dateTime.hour().minute().locale(L10n.locale)),
                    dateText: L10n.text("查看录音")))
            }
        }
        self.deadlines = deadlines

        // 章节：带摘要的录音 →「重要事项」；只有逐字稿的录音 →「其他值得记住」。
        var important: [DailyReviewItem] = []
        for entry in summarized where entry.record.id != headlineRecord?.record.id {
            let first = entry.paragraphs[0]
            let title = ReviewText.firstSentence(first)
            let restOfFirst = ReviewText.restAfterFirstSentence(first)
            let restParagraphs = Array(entry.paragraphs.dropFirst())
            let body = ([restOfFirst] + restParagraphs).filter { !$0.isEmpty }.joined(separator: "\n")
            important.append(DailyReviewItem(
                id: entry.record.id.uuidString,
                title: title,
                text: body,
                recordID: entry.record.id,
                timeText: entry.record.created.formatted(.dateTime.hour().minute().locale(L10n.locale)),
                dateText: L10n.text("查看录音")))
        }
        var memory: [DailyReviewItem] = []
        for record in sorted where record.summary == nil || ReviewText.paragraphs(record.summary ?? "").isEmpty {
            let text = ReviewText.excerpt(record.text, limit: 96)
            memory.append(DailyReviewItem(
                id: record.id.uuidString,
                title: record.title,
                text: text,
                recordID: record.id,
                timeText: record.created.formatted(.dateTime.hour().minute().locale(L10n.locale)),
                dateText: L10n.text("查看录音")))
        }
        var chapters: [DailyReviewChapter] = []
        if !important.isEmpty {
            chapters.append(DailyReviewChapter(id: "important", title: Self.importantChapterTitle, items: important))
        }
        if !memory.isEmpty {
            chapters.append(DailyReviewChapter(id: "memory", title: Self.memoryChapterTitle, items: memory))
        }
        self.chapters = chapters

        // 重点数：总览（有摘要）算一项，其余每项章节条目各算一项。
        self.highlightCount = (headlineRecord == nil ? 0 : 1) + important.count + memory.count

        // 提示：当天有没走完处理流程的录音。
        let unfinished = sorted.contains { $0.status != .completed && $0.status != .recorded }
        self.notices = unfinished ? [L10n.text("部分录音仍在同步、转写或等待恢复，完成后继续整理。")] : []
    }
}

// MARK: - 回顾页

struct DailyReviewPage: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    let digest: DailyReviewDigest
    let back: () -> Void
    let openRecord: (UUID) -> Void

    @State private var appeared = false

    private let calendar = Calendar.current

    private var isToday: Bool { calendar.isDateInToday(digest.day) }
    private var dayTitle: String { digest.day.formatted(.dateTime.month(.wide).day().locale(L10n.locale)) }
    private var weekdayTitle: String { digest.day.formatted(.dateTime.weekday(.wide).locale(L10n.locale)) }

    private var epigraph: String {
        guard digest.hasContent else { return "" }
        var parts: [String] = []
        if !digest.records.isEmpty {
            var recorded = L10n.format("录制 {0}", L10n.format("{0} 分钟", String(max(1, Int((digest.duration / 60).rounded())))))
            if digest.duration < 60 && digest.duration > 0 {
                recorded = L10n.format("录制 {0}", L10n.format("{0} 秒", String(max(1, Int(digest.duration.rounded())))))
            }
            parts.append(recorded)
            parts.append(L10n.format("{0} 条录音", String(digest.records.count)))
        }
        parts.append(L10n.format("{0} 项重点", String(digest.highlightCount)))
        return parts.joined(separator: "  ·  ")
    }

    var body: some View {
        VStack(spacing: 0) {
            chrome
            Divider().overlay(TalkTuckTheme.border)
            GeometryReader { viewport in
                // Mac 阅读列比 iPhone 宽得多：封面按 2.4:1 会把高度撑到约 350pt。
                // 限制封面最高 260pt，宽屏时只加宽取景比例，不拉伸像素、不裁掉左右。
                let contentWidth = max(1, min(viewport.size.width, 920) - 68)
                let heroRatio = max(2.4, contentWidth / 260)
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        if digest.hasContent {
                            DailySceneView(scene: digest.scene, seed: digest.dayKey, detail: true, hasContent: true, cropRatio: heroRatio)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(TalkTuckTheme.border, lineWidth: 1))
                                .padding(.bottom, 26)
                        }
                        dayHeading
                        if digest.hasContent {
                            epigraphLine.padding(.top, 8)
                            overviewBlock.padding(.top, 30)
                            deadlinesBlock.padding(.top, 26)
                            noticesBlock.padding(.top, 22)
                            chaptersBlock.padding(.top, 26)
                            careBlock.padding(.top, 26)
                            DailyReviewClosing(day: digest.day, dayKey: digest.dayKey, viewportHeight: viewport.size.height)
                                .padding(.top, 46)
                        } else {
                            emptyState.padding(.top, 20)
                        }
                    }
                    .padding(.horizontal, 34)
                    .padding(.top, 26)
                    .padding(.bottom, 56)
                    .frame(maxWidth: 920, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                .coordinateSpace(name: "dailyReviewScroll")
            }
        }
        .background(TalkTuckTheme.window)
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 10)
        .onAppear {
            withAnimation(.easeOut(duration: 0.28)) { appeared = true }
        }
    }

    // MARK: 顶栏（返回概览）

    private var chrome: some View {
        ZStack {
            HStack(spacing: 10) {
                Button(action: back) {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        Text(L10n.text("概览")).font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(TalkTuckTheme.accent)
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .background(TalkTuckTheme.accent.opacity(0.09), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help(L10n.text("返回概览"))
                Spacer()
                if digest.origin == .iphone {
                    Text(L10n.text("来自 iPhone"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(TalkTuckTheme.muted)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(TalkTuckTheme.quiet, in: Capsule())
                        .overlay(Capsule().stroke(TalkTuckTheme.border, lineWidth: 1))
                }
            }
            Text(L10n.text("每日回顾"))
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
        }
        .padding(.horizontal, 22).padding(.vertical, 11)
    }

    // MARK: 日期

    private var dayHeading: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(dayTitle).font(AppTypography.displayTitle(40)).fontWeight(.bold).foregroundStyle(TalkTuckTheme.ink)
                Text(weekdayTitle).font(.system(size: 15, weight: .medium)).foregroundStyle(TalkTuckTheme.muted)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(dayTitle).font(AppTypography.displayTitle(34)).fontWeight(.bold).foregroundStyle(TalkTuckTheme.ink)
                Text(weekdayTitle).font(.system(size: 14, weight: .medium)).foregroundStyle(TalkTuckTheme.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var epigraphLine: some View {
        Text(epigraph)
            .font(.system(size: 12))
            .tracking(0.6)
            .foregroundStyle(TalkTuckTheme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 总览（标题 + 导语）

    private var overviewBlock: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(digest.headline)
                .font(.system(size: 23, weight: .semibold))
                .lineSpacing(4)
                .foregroundStyle(TalkTuckTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let intro = digest.introduction {
                Text(intro)
                    .font(.system(size: 15))
                    .lineSpacing(7)
                    .foregroundStyle(TalkTuckTheme.ink.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.leading, 15)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(TalkTuckTheme.border).frame(width: 1)
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 待办

    private var deadlinesBlock: some View {
        Group {
            if !digest.deadlines.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.text("待办"))
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(digest.deadlines) { deadline in
                            HStack(alignment: .firstTextBaseline, spacing: 9) {
                                Image(systemName: "clock")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(TalkTuckTheme.muted)
                                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(deadline.title)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(TalkTuckTheme.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if !deadline.meta.isEmpty {
                                        Text(deadline.meta)
                                            .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                                    }
                                }
                                Spacer(minLength: 12)
                                if let recordID = deadline.recordID {
                                    sourceButton(recordID: recordID, timeText: deadline.timeText)
                                }
                            }
                        }
                    }
                    .padding(.leading, 15)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(TalkTuckTheme.border).frame(width: 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: 提示

    private var noticesBlock: some View {
        Group {
            if !digest.notices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(digest.notices, id: \.self) { notice in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Image(systemName: "info.circle").font(.system(size: 11))
                            Text(notice).font(.system(size: 13))
                        }
                        .foregroundStyle(TalkTuckTheme.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: 分章节要点

    private var chaptersBlock: some View {
        Group {
            if digest.chapters.isEmpty {
                Text(L10n.text("这次回顾暂无重点内容。"))
                    .font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(digest.chapters) { chapter in
                        let showsHeader = chapter.title != DailyReviewDigest.importantChapterTitle
                        if showsHeader {
                            Text(L10n.text(chapter.title))
                                .font(.system(size: 12, weight: .semibold))
                                .tracking(2)
                                .foregroundStyle(TalkTuckTheme.muted)
                                .padding(.top, 26).padding(.bottom, 10)
                        }
                        ForEach(Array(chapter.items.enumerated()), id: \.element.id) { index, item in
                            reviewItem(item)
                                .padding(.vertical, 13)
                                .overlay(alignment: .top) {
                                    if index > 0 || showsHeader {
                                        Rectangle().fill(TalkTuckTheme.border.opacity(0.8)).frame(height: 1)
                                    }
                                }
                        }
                    }
                }
            }
        }
    }

    private func reviewItem(_ item: DailyReviewItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(TalkTuckTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if !item.text.isEmpty {
                Text(item.text)
                    .font(.system(size: 15))
                    .lineSpacing(7)
                    .foregroundStyle(TalkTuckTheme.ink.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let recordID = item.recordID {
                sourceButton(recordID: recordID, timeText: item.timeText, label: item.dateText)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var careBlock: some View {
        if let care = digest.care {
            Text(care)
                .font(.system(size: 13))
                .lineSpacing(6)
                .foregroundStyle(TalkTuckTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sourceButton(recordID: UUID, timeText: String, label: String? = nil) -> some View {
        Button { openRecord(recordID) } label: {
            HStack(spacing: 5) {
                Image(systemName: "waveform").font(.system(size: 10, weight: .medium))
                Text(timeText).font(.system(size: 12, weight: .medium)).monospacedDigit()
                if let label {
                    Text(label).font(.system(size: 12))
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                }
            }
            .foregroundStyle(TalkTuckTheme.accent)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(TalkTuckTheme.accent.opacity(0.07), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(L10n.text("查看录音")) \(timeText)")
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("这一天没有录音"))
                .font(.system(size: 14, weight: .medium)).foregroundStyle(TalkTuckTheme.muted)
            Text(L10n.text("有录音的当天，这里会出现当天的回顾。"))
                .font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
        }
        .padding(18)
        .frame(maxWidth: 460, alignment: .leading)
        .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - 合上今天（页脚仪式 + 印章）

private struct DailyReviewClosing: View {
    let day: Date
    let dayKey: String
    let viewportHeight: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inked = false
    @State private var fired = false

    private var sealText: String {
        day.formatted(.dateTime.month(.twoDigits).day(.twoDigits).locale(Locale(identifier: "en_US_POSIX")))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Rectangle().fill(TalkTuckTheme.border).frame(height: 1)
                Text(L10n.text("合上今天"))
                    .font(.system(size: 11, weight: .semibold)).tracking(3)
                    .foregroundStyle(TalkTuckTheme.muted)
                Rectangle().fill(TalkTuckTheme.border).frame(height: 1)
            }
            .padding(.bottom, 22)
            Text(L10n.text("今天到这里。"))
                .font(.custom("Iowan Old Style", size: 24).weight(.semibold))
                .foregroundStyle(TalkTuckTheme.ink)
            Text(L10n.text("明天继续。"))
                .font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
                .padding(.top, 6)
            seal
                .padding(.top, 22)
        }
        .frame(maxWidth: .infinity)
        .background(GeometryReader { proxy in
            let y = proxy.frame(in: .named("dailyReviewScroll")).minY
            Color.clear
                .onAppear { evaluate(y) }
                .onChange(of: y) { _, next in evaluate(next) }
        })
        .onAppear {
            if DailyReviewRitual.hasSeen(.seal, day: dayKey) { inked = true }
        }
    }

    private var seal: some View {
        VStack(spacing: 3) {
            Text(sealText)
                .font(.system(size: 16, weight: .bold)).monospacedDigit()
            Text(L10n.text("已收好"))
                .font(.system(size: 9, weight: .semibold)).tracking(2.4)
        }
        .foregroundStyle(TalkTuckTheme.ink.opacity(0.86))
        .frame(width: 76, height: 76)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(TalkTuckTheme.ink.opacity(0.72), lineWidth: 1.6)
                .padding(1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .stroke(TalkTuckTheme.ink.opacity(0.34), lineWidth: 0.7)
                .padding(5)
        )
        .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 4))
        .rotationEffect(.degrees(inked ? -6 : -16))
        .scaleEffect(inked ? 1 : 1.42)
        .opacity(inked ? 0.92 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.format("{0} 的回顾已收好", sealText))
    }

    private func evaluate(_ minY: CGFloat) {
        guard !fired else { return }
        guard minY > 0, minY < viewportHeight - 120 else { return }
        fired = true
        guard !DailyReviewRitual.hasSeen(.seal, day: dayKey) else {
            inked = true
            return
        }
        // 先让用户看见未盖印的状态，再落下印章（与 iPhone 的滚动显影一致）。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            DailyReviewRitual.markSeen(.seal, day: dayKey)
            if reduceMotion {
                withAnimation(.easeOut(duration: 0.2)) { inked = true }
            } else {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.58)) { inked = true }
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            }
        }
    }
}