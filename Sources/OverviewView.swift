import SwiftUI

/// 概览页：把 TalkTuck iPhone 首页「日期 + 今日回顾 + 今天的足迹 + 使用概览入口」搬上桌面，
/// 用衬线字标、圆角面板与明暗双主题重新组织；不照搬 Auday 的周日历条。
struct OverviewView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    let openRecord: (UUID) -> Void
    let openReview: (Date) -> Void
    let openRecordings: () -> Void
    let startRecording: () -> Void
    let importAudio: () -> Void
    let showModels: () -> Void
    let showSyncSettings: () -> Void
    let searchRecordings: () -> Void

    @State private var selectedDay = Calendar.current.startOfDay(for: Date())
    @State private var showingUsage = true
    @State private var hoveredFootprint: UUID?
    @State private var reviewHovered = false

    private let calendar = Calendar.current

    private var today: Date { calendar.startOfDay(for: Date()) }
    private var records: [MeetingRecord] { state.history }
    private var recordsByDay: [Date: [MeetingRecord]] {
        Dictionary(grouping: records) { calendar.startOfDay(for: $0.created) }
    }
    private var dayRecords: [MeetingRecord] {
        (recordsByDay[selectedDay] ?? []).sorted { $0.created < $1.created }
    }
    private var latestInDay: MeetingRecord? { dayRecords.last }
    private var dayDuration: Double { dayRecords.reduce(0) { $0 + max(0, $1.duration) } }
    private var latestRecord: MeetingRecord? { records.max { $0.created < $1.created } }
    private var selectedDayIsToday: Bool { selectedDay == today }
    private var latestDayWithRecords: Date? { recordsByDay.keys.max() }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            dayHeader
                .padding(.horizontal, 34).padding(.top, 26).padding(.bottom, 18)
            HStack(alignment: .top, spacing: 20) {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 22) {
                        reviewCard
                        footprintSection
                    }
                    .padding(.horizontal, 34).padding(.bottom, 34)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // 右列独立滚动：足迹再多时「使用概览」「模型与同步」也始终停在顶部可见。
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        if showingUsage { usageCard }
                        serviceCard
                    }
                    .padding(.trailing, 34).padding(.bottom, 34)
                }
                .frame(width: 338)
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: 1180, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TalkTuckTheme.window)
        .onAppear { selectDefaultDay() }
        .onChange(of: state.history.count) { _, _ in
            if let newest = latestRecord, calendar.isDateInToday(newest.created) { selectedDay = today }
            else if selectedDay != today, recordsByDay[selectedDay] == nil { selectDefaultDay() }
        }
    }

    private func selectDefaultDay() {
        if recordsByDay[today] != nil { selectedDay = today }
        else if let latest = latestDayWithRecords { selectedDay = latest }
        else { selectedDay = today }
    }

    // MARK: Date header（iPhone 首页：日期 + 星期 + 已录制；右侧使用概览柱状入口）

    private var dayHeader: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(monthDay(selectedDay)).font(.custom("Iowan Old Style", size: 42).weight(.bold))
                        .foregroundStyle(TalkTuckTheme.ink).lineLimit(1).fixedSize()
                    Text(weekdayName(selectedDay)).font(.system(size: 15, weight: .medium)).foregroundStyle(TalkTuckTheme.muted)
                    daySteppers
                }
                Text(statsLine).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                usageButton
                Button { searchRecordings() } label: {
                    Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium)).frame(width: 34, height: 34)
                }
                .buttonStyle(.plain).foregroundStyle(TalkTuckTheme.ink)
                .background(TalkTuckTheme.secondaryFill, in: Circle())
                .overlay(Circle().stroke(TalkTuckTheme.border, lineWidth: 1))
                .keyboardShortcut("f")
                .help(L10n.text("搜索录音名称或内容…")).accessibilityLabel(L10n.text("搜索录音名称或内容…"))
                Button { importAudio() } label: { Label(L10n.text("导入音频"), systemImage: "doc.badge.plus") }
                    .disabled(!state.canImportAudio)
                Button { startRecording() } label: { Label(L10n.text("开始新录音"), systemImage: "mic") }
                    .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(!state.canStartNewRecording)
            }
        }
    }

    private var statsLine: String {
        if dayRecords.isEmpty { return L10n.text(selectedDayIsToday ? "今天还没有录音" : "这一天没有录音") }
        let duration = recordingDurationText(dayDuration)
        return selectedDayIsToday ? L10n.format("今日已录制 {0}", duration) : L10n.format("当日已录制 {0}", duration)
    }

    private var daySteppers: some View {
        HStack(spacing: 6) {
            stepButton("chevron.left") { shiftDay(-1) }
            stepButton("chevron.right", disabled: selectedDay >= today) { shiftDay(1) }
            if !selectedDayIsToday {
                Button { selectedDay = today } label: {
                    Text(L10n.text("今天")).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(TalkTuckTheme.quiet, in: Capsule())
                        .overlay(Capsule().stroke(TalkTuckTheme.border, lineWidth: 1))
                        .contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityLabel(L10n.text("回到今天")).padding(.leading, 2)
            }
        }
    }

    private func stepButton(_ symbol: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold)).frame(width: 22, height: 22)
                .foregroundStyle(disabled ? TalkTuckTheme.muted.opacity(0.4) : TalkTuckTheme.ink)
                .background(TalkTuckTheme.secondaryFill, in: Circle())
                .overlay(Circle().stroke(TalkTuckTheme.border, lineWidth: 1))
                .contentShape(Circle())
        }.buttonStyle(.plain).disabled(disabled).opacity(disabled ? 0.55 : 1)
    }

    private func shiftDay(_ delta: Int) {
        let next = calendar.date(byAdding: .day, value: delta, to: selectedDay) ?? selectedDay
        selectedDay = min(max(next, calendar.date(byAdding: .day, value: -3650, to: today) ?? next), today)
    }

    /// 日期右侧的柱状图入口（对应 iPhone 首页的「使用概览」按钮）。
    private var usageButton: some View {
        Button { withAnimation(.easeOut(duration: 0.18)) { showingUsage.toggle() } } label: {
            UsageBarsIcon(color: showingUsage ? TalkTuckTheme.onPrimary : TalkTuckTheme.ink).frame(width: 16, height: 14)
                .frame(width: 34, height: 34)
                .background(showingUsage ? TalkTuckTheme.primaryFill : TalkTuckTheme.secondaryFill, in: Circle())
                .overlay(Circle().stroke(showingUsage ? .clear : TalkTuckTheme.border, lineWidth: 1))
                .contentShape(Circle())
        }.buttonStyle(.plain)
            .help(L10n.text("使用概览")).accessibilityLabel(L10n.text("使用概览"))
            .accessibilityValue(L10n.text(showingUsage ? "已展开" : "已收起"))
    }

    private func monthDay(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.locale = L10n.locale
        formatter.dateFormat = L10n.text("M月d日")
        return formatter.string(from: date)
    }
    private func weekdayName(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.locale = L10n.locale
        formatter.dateFormat = "EEEE"
        return formatter.string(from: date)
    }
    private func weekdayShort(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.locale = L10n.locale
        formatter.dateFormat = "EEEEE"
        return formatter.string(from: date)
    }
    private func clockText(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.locale = L10n.locale
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    // MARK: 今日回顾（iPhone 的回顾卡：标题 + 一句回顾 + 像素场景图）

    private var reviewHeadline: String {
        if dayRecords.isEmpty {
            return L10n.text(selectedDayIsToday ? "今天的足迹还没开始" : "这一天没有痕迹")
        }
        if let summary = dayRecords.reversed().compactMap({ $0.summary }).first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            // 摘要以富文本 HTML 保存，卡片上只显示纯文本的第一段。
            if let lead = ReviewText.lead(summary) { return lead }
        }
        return L10n.format("今天记录了 {0} 段声音", String(dayRecords.count))
    }
    private var reviewFooter: String {
        if dayRecords.isEmpty {
            return L10n.text(selectedDayIsToday ? "开始录音后，这里会整理出今天的回顾。" : "换个日期，或者回到今天。")
        }
        return L10n.format("共 {0} 段录音 · 总时长 {1}", String(dayRecords.count), recordingDurationText(dayDuration))
    }

    private var reviewCard: some View {
        let hasContent = !dayRecords.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Label(L10n.text(selectedDayIsToday ? "今日回顾" : "当日回顾"), systemImage: "sparkles")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                    Spacer(minLength: 4)
                    if hasContent { Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink) }
                }
                Text(reviewHeadline).font(.system(size: 26, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                    .lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                Text(reviewFooter).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
                if !hasContent && selectedDayIsToday {
                    Button { startRecording() } label: { Label(L10n.text("开始录音"), systemImage: "mic") }
                        .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(!state.canStartNewRecording).padding(.top, 4)
                }
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 14)
            // 与每日回顾页同一张像素场景（iPhone 首页卡同一策略：不显影，只播放云、鸟、行人等动态）。
            GeometryReader { geo in
                let key = DailyReviewDigest.dayKey(for: selectedDay)
                let hours = dayRecords.map { calendar.component(.hour, from: $0.created) }
                DailySceneView(scene: LittleTDailyScene.resolved(nil, day: key, previous: [], recordingHours: hours),
                               seed: key, detail: false, hasContent: hasContent,
                               cropRatio: max(2, geo.size.width / max(1, geo.size.height)))
                    .frame(width: geo.size.width, height: geo.size.height)
            }
            .frame(height: 156).frame(maxWidth: .infinity).clipped()
                .overlay(alignment: .topLeading) {
                    if !hasContent {
                        Text(L10n.text(selectedDayIsToday ? "正在等待今天的第一段声音" : "还没有内容"))
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(TalkTuckTheme.ink.opacity(0.6))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(TalkTuckTheme.surface.opacity(0.75), in: Capsule()).padding(14)
                    }
                }
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .stroke(TalkTuckTheme.ink.opacity(reviewHovered && hasContent ? 0.22 : 0), lineWidth: 1))
        .overlay {
            if hasContent {
                Button { openReview(selectedDay) } label: { Color.clear }
                    .buttonStyle(.plain).contentShape(RoundedRectangle(cornerRadius: 22))
                    .accessibilityLabel(L10n.text("打开每日回顾") + ", " + reviewHeadline)
                    .onHover { inside in
                        reviewHovered = inside
                        if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                    }
            }
        }
    }

    // MARK: 今天的足迹（iPhone 的足迹时间线）

    private var footprintTitle: String { L10n.text(selectedDayIsToday ? "今天的足迹" : "当日足迹") }

    @ViewBuilder
    private var footprintSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(footprintTitle).font(.system(size: 20, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                if !dayRecords.isEmpty {
                    Text(L10n.format("共 {0} 段", String(dayRecords.count))).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                }
                Spacer(minLength: 0)
                Button { openRecordings() } label: {
                    HStack(spacing: 3) {
                        Text(L10n.text("录音")).font(.system(size: 13, weight: .semibold))
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                    }.foregroundStyle(TalkTuckTheme.ink).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if dayRecords.isEmpty {
                Text(L10n.text("开始录音，记录今天值得留住的时刻。"))
                    .font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
                if let latestDay = latestDayWithRecords, latestDay != selectedDay {
                    recentFootprints()
                }
            } else {
                footprintRows(dayRecords, showsDay: false)
            }
        }
    }

    private func recentFootprints() -> some View {
        let recent = Array(records.sorted { $0.created > $1.created }.prefix(5))
        return VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("最近的足迹")).font(.system(size: 13, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted).padding(.top, 6)
            footprintRows(recent, showsDay: true)
        }
    }

    private func footprintRows(_ items: [MeetingRecord], showsDay: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, record in
                Button { openRecord(record.id) } label: {
                    HStack(alignment: .top, spacing: 14) {
                        VStack(spacing: 0) {
                            Circle().fill(TalkTuckTheme.ink).frame(width: 9, height: 9).padding(.top, 5)
                            if index < items.count - 1 {
                                Rectangle().fill(TalkTuckTheme.border).frame(width: 1).frame(maxHeight: .infinity).padding(.top, 3)
                            }
                        }.frame(width: 10)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(footprintTime(record, showsDay: showsDay))
                                .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(TalkTuckTheme.muted)
                            Text(record.title).font(.system(size: 15, weight: .medium)).foregroundStyle(TalkTuckTheme.ink).lineLimit(1)
                            if let line = excerpt(record) {
                                Text(line).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted).lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(recordingDurationText(record.duration)).font(.system(size: 12)).monospacedDigit().foregroundStyle(TalkTuckTheme.muted)
                            if record.isStarred { Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(TalkTuckTheme.highlightInk) }
                        }.padding(.top, 2)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(hoveredFootprint == record.id ? TalkTuckTheme.quiet : .clear,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, -10)
                    .padding(.bottom, index < items.count - 1 ? 8 : 0)
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }.buttonStyle(.plain)
                .onHover { inside in
                    if inside { hoveredFootprint = record.id; NSCursor.pointingHand.push() }
                    else { if hoveredFootprint == record.id { hoveredFootprint = nil }; NSCursor.pop() }
                }
                .accessibilityLabel(record.title + ", " + recordingDurationText(record.duration))
            }
        }
    }

    private func footprintTime(_ record: MeetingRecord, showsDay: Bool) -> String {
        let time = clockText(record.created)
        guard showsDay else { return time }
        guard !calendar.isDate(record.created, inSameDayAs: selectedDay) else { return time }
        return monthDay(record.created) + " " + time
    }

    private func excerpt(_ record: MeetingRecord) -> String? {
        if let summary = record.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            let plain = ReviewText.plain(summary)
            guard !plain.isEmpty else { return nil }
            return plain.count > 80 ? String(plain.prefix(80)) + "…" : plain
        }
        let text = record.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return firstLine.count > 80 ? String(firstLine.prefix(80)) + "…" : firstLine
    }

    // MARK: 使用概览（7 天柱状，入口是日期旁的柱状图按钮）

    private var lastSevenDays: [Date] {
        (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
    }
    private func totalDuration(on day: Date) -> Double {
        (recordsByDay[day] ?? []).reduce(0) { $0 + max(0, $1.duration) }
    }
    private func totalCount(on day: Date) -> Int { (recordsByDay[day] ?? []).count }

    private var usageCard: some View {
        let days = lastSevenDays
        let totals = days.map { totalDuration(on: $0) }
        let peak = max(totals.max() ?? 0, 1)
        let weekTotal = totals.reduce(0, +)
        let weekCount = days.reduce(0) { $0 + totalCount(on: $1) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.text("使用概览")).font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink)
                Spacer()
                Text(L10n.text("近 7 天")).font(.system(size: 11)).foregroundStyle(TalkTuckTheme.muted)
            }
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(days, id: \.self) { day in
                    let total = totalDuration(on: day)
                    let count = totalCount(on: day)
                    let isToday = calendar.isDate(day, inSameDayAs: today)
                    let isSelected = calendar.isDate(day, inSameDayAs: selectedDay)
                    let emphasized = isToday || isSelected
                    let barColor: Color = total > 0 ? (isToday ? TalkTuckTheme.primaryFill : TalkTuckTheme.accent.opacity(isSelected ? 0.9 : 0.55)) : TalkTuckTheme.barIdle
                    let barHeight = max(4, CGFloat(total / peak) * 62)
                    let labelWeight: Font.Weight = emphasized ? .semibold : .regular
                    let labelColor = emphasized ? TalkTuckTheme.ink : TalkTuckTheme.muted
                    Button { selectedDay = day } label: {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(barColor)
                                .frame(width: 12, height: barHeight)
                                .frame(height: 62, alignment: .bottom)
                            Text(weekdayShort(day)).font(.system(size: 10, weight: labelWeight))
                                .foregroundStyle(labelColor)
                        }.frame(maxWidth: .infinity).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .help(monthDay(day) + " · " + L10n.format("共 {0} 段", String(count)) + " · " + recordingDurationText(total))
                    .accessibilityLabel(monthDay(day) + ", " + L10n.format("共 {0} 段", String(count)))
                }
            }
            Text(weekCount == 0 ? L10n.text("近 7 天 · 还没有录音") : L10n.format("近 7 天 · {0} 段录音 · {1}", String(weekCount), recordingDurationText(weekTotal)))
                .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
    }

    // MARK: 模型与同步

    private var serviceCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text("模型与同步")).font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink).padding(.bottom, 8)
            Button { showModels() } label: {
                serviceRow(symbol: "cpu", title: L10n.text("语音识别"), detail: "Qwen3-ASR",
                           status: state.speechModels.ready ? L10n.text("已就绪") : state.speechModels.busy ? L10n.format("下载中 {0}%", String(Int(state.speechModels.progress * 100))) : L10n.text("未下载"),
                           ok: state.speechModels.ready)
            }.buttonStyle(.plain).disabled(state.locked)
            Divider().overlay(TalkTuckTheme.border).padding(.vertical, 6)
            Button { showSyncSettings() } label: {
                serviceRow(symbol: "iphone", title: L10n.text("iPhone 同步"),
                           detail: L10n.text(state.lanSyncChannel.trustedDevices.isEmpty ? "配对后自动同步" : "等待 iPhone 发送录音"),
                           status: L10n.text(state.lanSyncChannel.trustedDevices.isEmpty ? "未配对" : "已配对"),
                           ok: !state.lanSyncChannel.trustedDevices.isEmpty)
            }.buttonStyle(.plain)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
    }

    private func serviceRow(symbol: String, title: String, detail: String, status: String, ok: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(ok ? TalkTuckTheme.highlightInk : TalkTuckTheme.muted)
                .frame(width: 32, height: 32)
                .background(ok ? TalkTuckTheme.highlight : TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
                Text(detail).font(.system(size: 11)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(status).font(.system(size: 11, weight: .semibold)).foregroundStyle(ok ? TalkTuckTheme.highlightInk : TalkTuckTheme.warning)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background((ok ? TalkTuckTheme.highlightInk : TalkTuckTheme.warning).opacity(0.1), in: Capsule())
        }
        .padding(.horizontal, 6).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// iPhone 首页日期右侧的柱状图入口（四根柱子）。
struct UsageBarsIcon: View {
    var color: Color = TalkTuckTheme.ink
    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width, height = geo.size.height
            let bar = width * 0.17
            let gap = (width - bar * 4) / 3
            let heights: [CGFloat] = [0.5, 0.78, 0.62, 1.0]
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(0..<4, id: \.self) { index in
                    RoundedRectangle(cornerRadius: bar * 0.3).fill(color).frame(width: bar, height: height * heights[index])
                }
            }.frame(width: width, height: height, alignment: .bottom)
        }
    }
}
