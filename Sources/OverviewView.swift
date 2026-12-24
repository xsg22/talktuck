import SwiftUI

/// 概览页：Auday Desktop 的「大号衬线日期 + 一周日期条 + 24 小时柱 + 今日回顾」结构，
/// 配色与插画语言取自 TalkTuck iOS（纸白 / 墨黑 / 浅灰 + 像素插画）。
struct OverviewView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    let openRecord: (UUID) -> Void
    let openRecordings: () -> Void
    let startRecording: () -> Void
    let importAudio: () -> Void
    let showModels: () -> Void
    let showSyncSettings: () -> Void
    let searchRecordings: () -> Void

    @State private var selectedDay = Calendar.current.startOfDay(for: Date())
    @State private var weekOffset = 0

    private let calendar = Calendar.current

    private var today: Date { calendar.startOfDay(for: Date()) }
    private var records: [MeetingRecord] { state.history }
    private var recordsByDay: [Date: [MeetingRecord]] {
        Dictionary(grouping: records) { calendar.startOfDay(for: $0.created) }
    }
    private var dayRecords: [MeetingRecord] {
        (recordsByDay[selectedDay] ?? []).sorted { $0.created > $1.created }
    }
    private var dayDuration: Double { dayRecords.reduce(0) { $0 + max(0, $1.duration) } }
    private var latestRecord: MeetingRecord? {
        records.max { $0.created < $1.created }
    }
    private var selectedDayIsToday: Bool { selectedDay == today }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                dateHeader
                weekStrip
                hourBars
                heroCard
                HStack(alignment: .top, spacing: 18) {
                    recentCard
                    serviceCard.frame(width: 330)
                }
            }
            .padding(.horizontal, 34).padding(.top, 30).padding(.bottom, 34)
            .frame(maxWidth: 1180, alignment: .leading).frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(TalkTuckTheme.window)
        .onAppear { selectDefaultDay() }
        .onChange(of: state.history.count) { _, _ in
            if let newest = latestRecord, calendar.isDateInToday(newest.created) { selectedDay = today; weekOffset = 0 }
            else if selectedDay != today, recordsByDay[selectedDay] == nil { selectDefaultDay() }
        }
    }

    private func selectDefaultDay() {
        if recordsByDay[today] != nil { selectedDay = today }
        else if let latest = latestRecord { selectedDay = calendar.startOfDay(for: latest.created) }
        else { selectedDay = today }
        let days = calendar.dateComponents([.day], from: selectedDay, to: today).day ?? 0
        weekOffset = max(0, days / 7)
    }

    // MARK: Date header

    private var dateHeader: some View {
        HStack(alignment: .center, spacing: 18) {
            Text(dayNumber(selectedDay)).font(AppTypography.displayNumber(62)).foregroundStyle(TalkTuckTheme.ink)
                .monospacedDigit().fixedSize()
            VStack(alignment: .leading, spacing: 6) {
                Text(monthYear(selectedDay)).font(AppTypography.displayTitle(26)).foregroundStyle(TalkTuckTheme.ink)
                HStack(spacing: 8) {
                    Text(weekdayName(selectedDay)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                    Text("·").foregroundStyle(TalkTuckTheme.muted)
                    Text(selectedDayIsToday ? L10n.text("今天") : L10n.format("共 {0} 段录音", String(dayRecords.count)))
                        .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                }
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

    private func dayNumber(_ date: Date) -> String {
        String(calendar.component(.day, from: date))
    }
    private func monthYear(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.locale = L10n.locale
        formatter.dateFormat = L10n.text("yyyy年M月")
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

    // MARK: Week strip

    private var weekDates: [Date] {
        let end = calendar.date(byAdding: .day, value: -7 * weekOffset, to: today) ?? today
        let start = calendar.date(byAdding: .day, value: -6, to: end) ?? end
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    private var weekStrip: some View {
        HStack(spacing: 8) {
            weekNavButton("chevron.left") { weekOffset += 1 }
            ForEach(weekDates, id: \.self) { date in
                let selected = calendar.isDate(date, inSameDayAs: selectedDay)
                let hasRecords = recordsByDay[calendar.startOfDay(for: date)] != nil
                Button { selectedDay = calendar.startOfDay(for: date) } label: {
                    VStack(spacing: 6) {
                        Text(weekdayShort(date)).font(.system(size: 11, weight: .medium))
                            .foregroundStyle(selected ? TalkTuckTheme.onPrimary.opacity(0.7) : TalkTuckTheme.muted)
                        Text(String(calendar.component(.day, from: date)))
                            .font(.system(size: 15, weight: selected ? .semibold : .regular)).monospacedDigit()
                            .foregroundStyle(selected ? TalkTuckTheme.onPrimary : TalkTuckTheme.ink)
                        Circle().fill(selected ? TalkTuckTheme.onPrimary : TalkTuckTheme.highlightInk)
                            .frame(width: 4, height: 4).opacity(hasRecords ? (selected ? 0.8 : 1) : 0)
                    }
                    .frame(maxWidth: .infinity).frame(height: 62)
                    .background(selected ? TalkTuckTheme.primaryFill : TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 15))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.format("{0}月{1}日", String(calendar.component(.month, from: date)), String(calendar.component(.day, from: date))))
            }
            weekNavButton("chevron.right", disabled: weekOffset == 0) { weekOffset = max(0, weekOffset - 1) }
            if !dayRecords.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("录音时长")).font(.system(size: 11)).foregroundStyle(TalkTuckTheme.muted)
                    Text(recordingDurationText(dayDuration)).font(.system(size: 15, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(TalkTuckTheme.ink)
                }.padding(.leading, 6).fixedSize()
            }
        }
    }

    private func weekNavButton(_ symbol: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 28)
                .foregroundStyle(disabled ? TalkTuckTheme.muted.opacity(0.4) : TalkTuckTheme.ink)
                .background(TalkTuckTheme.secondaryFill, in: Circle())
                .overlay(Circle().stroke(TalkTuckTheme.border, lineWidth: 1))
                .contentShape(Circle())
        }.buttonStyle(.plain).disabled(disabled).opacity(disabled ? 0.55 : 1)
    }

    // MARK: Hour bars

    private var hourTotals: [Double] {
        var totals = Array(repeating: 0.0, count: 24)
        for record in dayRecords {
            let hour = calendar.component(.hour, from: record.created)
            totals[max(0, min(23, hour))] += max(0, record.duration)
        }
        return totals
    }

    private var hourBars: some View {
        let totals = hourTotals
        let peak = max(totals.max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(0..<24, id: \.self) { hour in
                    Capsule()
                        .fill(totals[hour] > 0 ? TalkTuckTheme.accent : TalkTuckTheme.barIdle)
                        .frame(width: 8, height: max(4, CGFloat(totals[hour] / peak) * 46))
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: 48, alignment: .bottom)
            HStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { hour in
                    Text(hour % 6 == 0 ? String(format: "%02d", hour) : "")
                        .font(.system(size: 10)).monospacedDigit().foregroundStyle(TalkTuckTheme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: Hero

    private var heroHeadline: String {
        if dayRecords.isEmpty {
            return L10n.text(selectedDayIsToday ? "把重要的事，留在今天。" : "这一天没有录音。")
        }
        if let summary = dayRecords.compactMap({ $0.summary }).first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let first = trimmed.split(whereSeparator: { "。！？\n".contains($0) }).first.map(String.init) ?? trimmed
            return first
        }
        return L10n.format("记录了 {0} 段录音", String(dayRecords.count))
    }
    private var heroMeta: String {
        if dayRecords.isEmpty {
            return selectedDayIsToday ? L10n.text("点开麦克风，开始今天的记录。") : L10n.text("切换到有录音的日期看看。")
        }
        return L10n.format("共 {0} 段录音 · 总时长 {1}", String(dayRecords.count), recordingDurationText(dayDuration))
    }

    private var heroCard: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 13) {
                Text(L10n.text(selectedDayIsToday ? "今日回顾" : "当日回顾"))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(TalkTuckTheme.highlightInk)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(TalkTuckTheme.highlightInk.opacity(0.1), in: Capsule())
                Text(heroHeadline).font(.system(size: 27, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                    .lineLimit(2).minimumScaleFactor(0.78).fixedSize(horizontal: false, vertical: true)
                Text(heroMeta).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                HStack(spacing: 8) {
                    if let target = dayRecords.first ?? latestRecord, !dayRecords.isEmpty {
                        Button(L10n.text("查看回顾")) { openRecord(target.id) }.buttonStyle(TalkTuckPrimaryButtonStyle())
                    }
                    Button(L10n.text("全部录音")) { openRecordings() }
                }.padding(.top, 4)
            }
            Spacer(minLength: 8)
            PixelBloom(size: 168).accessibilityHidden(true)
        }
        .padding(.horizontal, 28).padding(.vertical, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [TalkTuckTheme.heroStart, TalkTuckTheme.heroEnd], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
    }

    // MARK: Recent

    private var recentCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.text("最近录音")).font(AppTypography.heading).foregroundStyle(TalkTuckTheme.ink)
                Spacer()
                Button { openRecordings() } label: {
                    HStack(spacing: 3) { Text(L10n.text("查看全部")); Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold)) }
                        .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                }.buttonStyle(.plain)
            }.padding(.bottom, 8)
            if state.canImportAudio && state.shouldQueueImportedAudio {
                Text(L10n.text("新导入的音频将排队转录")).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).padding(.bottom, 6)
            }
            let recent = Array(records.sorted { $0.created > $1.created }.prefix(4))
            if recent.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "waveform").font(.system(size: 22)).foregroundStyle(TalkTuckTheme.muted)
                    Text(L10n.text("还没有录音")).font(AppTypography.body.weight(.medium)).foregroundStyle(TalkTuckTheme.ink)
                    Text(L10n.text("从右上角开始第一段录音，或导入已有音频。")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                }.frame(maxWidth: .infinity).padding(.vertical, 26)
            } else {
                VStack(spacing: 2) {
                    ForEach(recent) { record in
                        Button { openRecord(record.id) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: record.isStarred ? "star.fill" : "waveform")
                                    .font(.system(size: 12, weight: .medium)).foregroundStyle(record.isStarred ? TalkTuckTheme.highlightInk : TalkTuckTheme.muted)
                                    .frame(width: 30, height: 30).background(TalkTuckTheme.quiet, in: Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.title).font(.system(size: 14, weight: .medium)).foregroundStyle(TalkTuckTheme.ink).lineLimit(1)
                                    Text(recentMeta(record)).font(.system(size: 11)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
                                }
                                Spacer(minLength: 6)
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted.opacity(0.7))
                            }
                            .padding(.horizontal, 8).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain)
                        .background(TalkTuckTheme.quiet.opacity(0.01), in: RoundedRectangle(cornerRadius: 11))
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 230, alignment: .top)
        .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
    }

    private func recentMeta(_ record: MeetingRecord) -> String {
        let formatter = DateFormatter(); formatter.locale = L10n.locale
        if calendar.isDateInToday(record.created) { formatter.dateFormat = L10n.text("今天 HH:mm") }
        else if calendar.isDateInYesterday(record.created) { formatter.dateFormat = L10n.text("昨天 HH:mm") }
        else { formatter.dateFormat = L10n.text("M月d日") }
        return formatter.string(from: record.created) + (record.duration > 0 ? " · " + recordingDurationText(record.duration) : "")
    }

    // MARK: Models & sync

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
                           detail: L10n.text(state.lanSyncChannel.trustedDevices.isEmpty ? "在同一局域网内配对后自动同步" : "等待 iPhone 发送录音"),
                           status: L10n.text(state.lanSyncChannel.trustedDevices.isEmpty ? "未配对" : "已配对"),
                           ok: !state.lanSyncChannel.trustedDevices.isEmpty)
            }.buttonStyle(.plain)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 230, alignment: .top)
        .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
    }

    private func serviceRow(symbol: String, title: String, detail: String, status: String, ok: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(ok ? TalkTuckTheme.highlightInk : TalkTuckTheme.muted)
                .frame(width: 34, height: 34)
                .background(ok ? TalkTuckTheme.highlight : TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
                Text(detail).font(.system(size: 11)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(status).font(.system(size: 11, weight: .semibold)).foregroundStyle(ok ? TalkTuckTheme.highlightInk : TalkTuckTheme.warning)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background((ok ? TalkTuckTheme.highlightInk : TalkTuckTheme.warning).opacity(0.1), in: Capsule())
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// 抖动像素五瓣花，作为概览页「回顾」主卡的插画。
struct PixelBloom: View {
    var size: CGFloat = 150
    private let cells = 27
    private let bayer: [[Double]] = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]

    var body: some View {
        Canvas { context, canvasSize in
            let cell = min(canvasSize.width, canvasSize.height) / CGFloat(cells)
            let palette: [Color] = [
                TalkTuckTheme.highlightInk.opacity(0.92),
                TalkTuckTheme.highlightInk.opacity(0.5),
                TalkTuckTheme.accent.opacity(0.45),
                TalkTuckTheme.accent.opacity(0.22)
            ]
            let half = Double(cells - 1) / 2
            for row in 0..<cells {
                for col in 0..<cells {
                    let x = (Double(col) - half) / half * 1.18
                    let y = (Double(row) - half) / half * 1.18
                    let radius = sqrt(x * x + y * y)
                    let angle = atan2(y, x)
                    let outline = 0.60 + 0.30 * cos(angle * 5)
                    let jitter = (sin(Double(col * 37 + row * 17)) + 1) / 2 * 0.18 - 0.09
                    let value = radius - outline + jitter
                    let intensity = min(1, max(0, (0.05 - value) / 0.42))
                    guard intensity > 0 else { continue }
                    let threshold = (bayer[row % 4][col % 4] + 0.5) / 16
                    guard intensity > threshold else { continue }
                    let paletteIndex = min(3, max(0, Int((1 - intensity) * 4)))
                    let rect = CGRect(x: Double(col) * cell, y: Double(row) * cell, width: cell + 0.3, height: cell + 0.3)
                    context.fill(Path(rect), with: .color(palette[paletteIndex]))
                }
            }
        }
        .frame(width: size, height: size)
    }
}