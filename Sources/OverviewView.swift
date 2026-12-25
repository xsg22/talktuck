import SwiftUI

/// 概览页：把 TalkTuck iPhone 首页「日期 + 今日回顾 + 今天的足迹 + 使用概览入口」搬上桌面，
/// 用衬线字标、圆角面板与明暗双主题重新组织；不照搬 Auday 的周日历条。
struct OverviewView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    @Binding var selectedDay: Date
    @ObservedObject private var cloudModels = CloudModelSettings.shared
    @ObservedObject private var localModels = SharedModelStores.optionalModels
    @ObservedObject private var voiceprintModels = VoiceprintModelStore.shared
    @ObservedObject private var voiceprints: VoiceprintLibrary
    let openRecord: (UUID) -> Void
    let openReview: (Date) -> Void
    let openRecordings: () -> Void
    let startRecording: () -> Void
    let importAudio: () -> Void
    let showTextModels: () -> Void
    let showSpeechModels: () -> Void
    let showVoiceprints: () -> Void
    let showHotwords: () -> Void
    let showSyncSettings: () -> Void
    let searchRecordings: () -> Void

    init(state: AppState, selectedDay: Binding<Date>, openRecord: @escaping (UUID) -> Void, openReview: @escaping (Date) -> Void,
         openRecordings: @escaping () -> Void, startRecording: @escaping () -> Void, importAudio: @escaping () -> Void,
         showTextModels: @escaping () -> Void, showSpeechModels: @escaping () -> Void, showVoiceprints: @escaping () -> Void,
         showHotwords: @escaping () -> Void, showSyncSettings: @escaping () -> Void, searchRecordings: @escaping () -> Void) {
        self.state = state
        self._selectedDay = selectedDay
        self.openRecord = openRecord; self.openReview = openReview; self.openRecordings = openRecordings
        self.startRecording = startRecording; self.importAudio = importAudio
        self.showTextModels = showTextModels; self.showSpeechModels = showSpeechModels; self.showVoiceprints = showVoiceprints
        self.showHotwords = showHotwords; self.showSyncSettings = showSyncSettings; self.searchRecordings = searchRecordings
        self._voiceprints = ObservedObject(wrappedValue: state.voiceprints)
    }

    @State private var hoveredFootprint: UUID?
    @State private var hoveredService: String?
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
                        usageCard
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
        .onAppear { if selectedDay == today || recordsByDay[selectedDay] == nil { selectDefaultDay() } }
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

    // MARK: Date header（iPhone 首页：日期 + 星期 + 已录制；右侧搜索 / 导入 / 开始新录音）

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
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22)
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

    private var reviewDigest: DailyReviewDigest {
        DailyReviewDigest(day: selectedDay, records: dayRecords, synced: state.syncediPhoneReview(for: selectedDay))
    }
    private var reviewHeadline: String {
        let digest = reviewDigest
        guard digest.hasContent, !digest.headline.isEmpty else {
            return L10n.text(selectedDayIsToday ? "今天的足迹还没开始" : "这一天没有痕迹")
        }
        return digest.headline
    }
    private var reviewFooter: String {
        if dayRecords.isEmpty {
            if reviewDigest.hasContent { return L10n.text("来自 iPhone") }
            return L10n.text(selectedDayIsToday ? "开始录音后，这里会整理出今天的回顾。" : "换个日期，或者回到今天。")
        }
        return L10n.format("共 {0} 段录音 · 总时长 {1}", String(dayRecords.count), recordingDurationText(dayDuration))
    }

    /// 回顾卡与「今天的足迹」同宽（铺满左列）。上下布局：标题在上、2:1 像素场景在下。
    /// 场景高度固定 240pt，宽度随左列宽度横向拉伸（放大窗口时图片横向变宽、不再停在固定宽），
    /// 整卡高度恒定约 350pt，不裁切画面，右缘与足迹对齐。

    @ViewBuilder
    private var reviewCard: some View {
        let hasContent = reviewDigest.hasContent
        Group {
            if hasContent {
                Button { openReview(selectedDay) } label: {
                    reviewCardSurface(hasContent: true)
                }
                .buttonStyle(.plain)
                .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .accessibilityLabel(L10n.text("打开每日回顾") + ", " + reviewHeadline)
                .onHover { inside in
                    guard reviewHovered != inside else { return }
                    reviewHovered = inside
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
            } else {
                reviewCardSurface(hasContent: false)
                    .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reviewCardSurface(hasContent: Bool) -> some View {
        let key = DailyReviewDigest.dayKey(for: selectedDay)
        let digest = reviewDigest
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Label(L10n.text(selectedDayIsToday ? "今日回顾" : "当日回顾"), systemImage: "sparkles")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                    Spacer(minLength: 4)
                    if hasContent { Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink) }
                }
                Text(reviewHeadline).font(.system(size: 22, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                    .lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                Text(reviewFooter).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
                if !hasContent && selectedDayIsToday {
                    // 空态里右上角已有主按钮「开始新录音」，卡内入口改用次级样式，避免同屏两个主按钮抢焦点。
                    Button { startRecording() } label: { Label(L10n.text("开始录音"), systemImage: "mic") }
                        .buttonStyle(TalkTuckSecondaryButtonStyle()).disabled(!state.canStartNewRecording).padding(.top, 4)
                }
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 12)
            // 与每日回顾页同一张像素场景（不显影，只播放云、鸟、行人等动态）。
            // 标准尺寸 480×160（3:1 横幅）：窗口小于标准宽度时整张场景等比缩小（保持 3:1）；
            // 窗口大于标准宽度时高度保持 160pt、宽度随卡片横向拉伸铺满。
            ReviewSceneBanner(scene: digest.scene,
                              seed: key, hasContent: hasContent)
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
            .stroke(reviewHovered && hasContent ? TalkTuckTheme.ink.opacity(0.22) : TalkTuckTheme.border.opacity(0.6), lineWidth: 1))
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
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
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
                            if record.isStarred { Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(TalkTuckTheme.highlightInk) }
                        }.padding(.top, 2)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(hoveredFootprint == record.id ? TalkTuckTheme.selection.opacity(0.8) : .clear,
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

    // MARK: 使用概览（7 天柱状，右列常驻显示）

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
                    let weekday = weekdayShort(day)
                    let countText = L10n.format("共 {0} 段", String(count))
                    let helpText = monthDay(day) + " · " + countText + " · " + recordingDurationText(total)
                    let accessibilityText = monthDay(day) + ", " + countText
                    Button { selectedDay = day } label: {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(barColor)
                                .frame(width: 14, height: barHeight)
                                .frame(height: 62, alignment: .bottom)
                            Text(weekday).font(.system(size: 10, weight: labelWeight))
                                .foregroundStyle(labelColor)
                        }.frame(maxWidth: .infinity).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .help(helpText)
                    .accessibilityLabel(accessibilityText)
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

    // MARK: 模型与配置（右列信息面板：模型、声纹、热词、同步的当前状态，点击进入对应设置）

    private enum ServiceTone { case ok, busy, off }

    private var textModelSummary: (detail: String, status: String, tone: ServiceTone) {
        if let provider = cloudModels.enabledTextProvider {
            return (provider.displayName + " · " + cloudModels.model(for: provider), L10n.text("已启用"), .ok)
        }
        if let id = localModels.activeID, let spec = OptionalModelSpec.all.first(where: { $0.id == id }) {
            let short = spec.name.components(separatedBy: " · ").first ?? spec.name
            return (L10n.text("本地") + " · " + short, L10n.text("已启用"), .ok)
        }
        return (L10n.text("选择要用的文本模型"), L10n.text("未配置"), .off)
    }

    private var transcriptionSummary: (detail: String, status: String, tone: ServiceTone) {
        if let provider = cloudModels.enabledSpeechProvider {
            return (L10n.text("云端") + " · " + provider.title, L10n.text("已启用"), .ok)
        }
        let detail = L10n.text("本地") + " · Qwen3-ASR"
        if state.speechModels.ready { return (detail, L10n.text("已就绪"), .ok) }
        if state.speechModels.busy { return (detail, L10n.format("下载中 {0}%", String(Int(state.speechModels.progress * 100))), .busy) }
        return (detail, L10n.text("未下载"), .off)
    }

    private var voiceprintSummary: (detail: String, status: String, tone: ServiceTone) {
        let usable = voiceprints.usableCount
        if usable > 0 {
            let detail = L10n.format("{0} 位人物 · {1} 个样本", String(usable), String(voiceprints.totalSampleCount))
            if !voiceprintModels.installed { return (detail, L10n.text("模型未下载"), .off) }
            return (detail, voiceprints.automatic ? L10n.text("已启用") : L10n.text("已关闭"), voiceprints.automatic ? .ok : .off)
        }
        if voiceprintModels.downloading {
            return (L10n.text("本机声纹匹配"), L10n.format("下载中 {0}%", String(Int(voiceprintModels.progress * 100))), .busy)
        }
        if voiceprintModels.installed {
            return (L10n.text("录制或同步声纹后自动匹配"), L10n.text("未配置"), .off)
        }
        return (L10n.text("本机区分说话人 · 录制或同步声纹"), L10n.text("未配置"), .off)
    }

    private var hotwordSummary: (detail: String, status: String, tone: ServiceTone) {
        let count = state.hotwords.words.count
        let corrections = state.hotwords.corrections.count
        guard count > 0 || corrections > 0 else {
            return (L10n.text("识别时优先套用个人热词"), L10n.text("未配置"), .off)
        }
        var detail = L10n.format("{0} 个热词", String(count))
        if corrections > 0 { detail += " · " + L10n.format("{0} 条替换", String(corrections)) }
        return (detail, L10n.text("已启用"), .ok)
    }

    private var syncSummary: (detail: String, status: String, tone: ServiceTone) {
        let names = state.lanSyncChannel.trustedDevices.values.sorted()
        guard let first = names.first else {
            return (L10n.text("配对后自动同步"), L10n.text("未配对"), .off)
        }
        let detail = names.count > 1 ? L10n.format("{0} 等 {1} 台", first, String(names.count)) : first
        return (detail, L10n.text("已配对"), .ok)
    }

    private var serviceCard: some View {
        let rows: [(id: String, symbol: String, title: String, detail: String, status: String, tone: ServiceTone, action: () -> Void)] = [
            ("text", "key", L10n.text("文本模型"), textModelSummary.detail, textModelSummary.status, textModelSummary.tone, showTextModels),
            ("speech", "waveform", L10n.text("转写模型"), transcriptionSummary.detail, transcriptionSummary.status, transcriptionSummary.tone, showSpeechModels),
            ("voiceprint", "person.wave.2", L10n.text("声纹配置"), voiceprintSummary.detail, voiceprintSummary.status, voiceprintSummary.tone, showVoiceprints),
            ("hotwords", "text.badge.plus", L10n.text("热词配置"), hotwordSummary.detail, hotwordSummary.status, hotwordSummary.tone, showHotwords),
            ("sync", "iphone", L10n.text("iPhone 同步"), syncSummary.detail, syncSummary.status, syncSummary.tone, showSyncSettings),
        ]
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.text("模型与配置")).font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink)
                Spacer()
                Text(L10n.text("本机状态")).font(.system(size: 11)).foregroundStyle(TalkTuckTheme.muted)
            }.padding(.horizontal, 6).padding(.bottom, 8)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider().overlay(TalkTuckTheme.border).padding(.vertical, 2) }
                Button(action: row.action) {
                    serviceRow(id: row.id, symbol: row.symbol, title: row.title, detail: row.detail, status: row.status, tone: row.tone)
                }.buttonStyle(.plain)
                .accessibilityLabel(row.title + ", " + row.detail + ", " + row.status)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
    }

    private func serviceRow(id: String, symbol: String, title: String, detail: String, status: String, tone: ServiceTone) -> some View {
        let foreground: Color = tone == .ok ? TalkTuckTheme.positive : (tone == .busy ? TalkTuckTheme.accent : TalkTuckTheme.warning)
        let iconColor: Color = tone == .ok ? TalkTuckTheme.positive : (tone == .busy ? TalkTuckTheme.accent : TalkTuckTheme.muted)
        let hovered = hoveredService == id
        return HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(iconColor)
                .frame(width: 30, height: 30)
                .background(tone == .ok ? TalkTuckTheme.highlight : TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
                Text(detail).font(.system(size: 11)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(status).font(.system(size: 11, weight: .semibold)).foregroundStyle(foreground)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(foreground.opacity(0.1), in: Capsule())
                .fixedSize()
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted.opacity(0.7))
        }
        .padding(.horizontal, 6).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovered ? TalkTuckTheme.selection.opacity(0.8) : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onHover { inside in
            if inside { hoveredService = id; NSCursor.pointingHand.push() }
            else { if hoveredService == id { hoveredService = nil }; NSCursor.pop() }
        }
    }
}

/// 回顾卡像素场景：标准 480×160（3:1 横幅取景）。
/// 可用宽度 < 480 时整张场景等比例整体缩小（保持 3:1）；>= 480 时高度固定 160，宽度横向拉伸铺满。
/// 宽度完全弹性（maxWidth 撑满 + background 测量），不产生最小宽度，窗口可自由放大缩小。
private struct ReviewSceneBanner: View {
    let scene: LittleTDailyScene
    let seed: String
    let hasContent: Bool
    private let baseWidth: CGFloat = 480
    private let baseHeight: CGFloat = 160
    private let contentWidth: CGFloat = 320
    private let contentHeight: CGFloat = 160
    @State private var availableWidth: CGFloat = 0

    var body: some View {
        let width = availableWidth > 0 ? availableWidth : baseWidth
        let uniform = min(1, width / baseWidth)
        let height = baseHeight * uniform
        // 外层用无固有宽度的 Color.clear 占位，像素场景放到 overlay 里再缩放：
        // 否则固定尺寸的场景会反过来把左列顶宽，窗口再缩小也缩不动。
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay(alignment: .topLeading) {
                DailySceneView(scene: scene, seed: seed, detail: false, hasContent: hasContent, cropRatio: 2)
                    .aspectRatio(2, contentMode: .fit)
                    .frame(width: contentWidth, height: contentHeight)
                    .scaleEffect(x: width / contentWidth, y: height / contentHeight, anchor: .topLeading)
            }
            .clipped()
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { availableWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, newWidth in availableWidth = newWidth }
            })
    }
}
