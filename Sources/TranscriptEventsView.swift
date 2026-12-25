import AppKit
import SwiftUI

/// 重点标记与照片在转写里的公共计算：按最近段落分组、时间格式与「定位到文字」的目标段落。
enum TranscriptEvents {
    static func grouped(_ events: [MeetingRecordingEvent], record: MeetingRecord) -> [UUID: [MeetingRecordingEvent]] {
        guard !events.isEmpty else { return [:] }
        let paragraphs = record.transcriptParagraphs
        guard !paragraphs.isEmpty else { return [:] }
        let ranges: [(UUID, Int, Int)] = paragraphs.compactMap { paragraph in
            guard let start = paragraph.start else { return nil }
            let begin = Int((start * 1000).rounded())
            let finish = paragraph.end.map { Int((max(start, $0) * 1000).rounded()) } ?? begin
            return (paragraph.id, begin, finish)
        }
        guard !ranges.isEmpty else { return [paragraphs[0].id: events.sorted { $0.timeMs < $1.timeMs }] }
        var grouped: [UUID: [MeetingRecordingEvent]] = [:]
        for event in events {
            let nearest = ranges.min { left, right in
                func distance(_ range: (UUID, Int, Int)) -> Int {
                    event.timeMs < range.1 ? range.1 - event.timeMs : event.timeMs > range.2 ? event.timeMs - range.2 : 0
                }
                let a = distance(left), b = distance(right)
                return a == b ? left.1 < right.1 : a < b
            }
            if let id = nearest?.0 { grouped[id, default: []].append(event) }
        }
        for id in grouped.keys { grouped[id]?.sort { left, right in left.timeMs == right.timeMs ? left.id.uuidString < right.id.uuidString : left.timeMs < right.timeMs } }
        return grouped
    }

    static func nearestParagraphID(to timeMs: Int, in record: MeetingRecord) -> UUID? {
        var best: (id: UUID, distance: Int, begin: Int)?
        for paragraph in record.transcriptParagraphs {
            guard let start = paragraph.start else { continue }
            let begin = Int((start * 1000).rounded())
            let finish = paragraph.end.map { Int((max(start, $0) * 1000).rounded()) } ?? begin
            let distance = timeMs < begin ? begin - timeMs : timeMs > finish ? timeMs - finish : 0
            if let current = best {
                if distance < current.distance || (distance == current.distance && begin < current.begin) { best = (paragraph.id, distance, begin) }
            } else { best = (paragraph.id, distance, begin) }
        }
        return best?.id ?? record.transcriptParagraphs.first?.id
    }

    static func clock(_ timeMs: Int) -> String {
        let seconds = max(0, timeMs) / 1000
        if seconds >= 3600 { return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

/// 段落下方的一组重点胶囊和照片缩略图——对齐 iPhone 的 `RecordingEventsStrip`。
struct TranscriptEventsStrip: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    let events: [MeetingRecordingEvent]
    let record: MeetingRecord
    let onHighlight: (MeetingRecordingEvent) -> Void
    let onPhoto: (MeetingRecordingEvent) -> Void

    private var accent: Color { TalkTuckTheme.accent }

    var body: some View {
        TranscriptEventFlowLayout(spacing: 8) {
            ForEach(events) { event in
                switch event.kind {
                case .highlight:
                    Button { onHighlight(event) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "bookmark.fill").font(.system(size: 10.5, weight: .semibold))
                            Text(TranscriptEvents.clock(event.timeMs)).font(.system(size: 12, weight: .medium)).monospacedDigit()
                        }
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(accent.opacity(0.1), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(state.audio == nil ? L10n.text("定位到这段文字") : L10n.text("跳到这个时间点播放"))
                    .accessibilityLabel(L10n.text("重点标记 ") + TranscriptEvents.clock(event.timeMs))
                    .accessibilityIdentifier("transcript-highlight-" + event.id.uuidString)
                case .photo:
                    Button { onPhoto(event) } label: {
                        if let url = state.recordingPhotoURL(for: event), let image = NSImage(contentsOf: url) {
                            Image(nsImage: image).resizable().scaledToFill()
                                .frame(width: 88, height: 88)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
                        } else {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                                .frame(width: 88, height: 88)
                                .overlay(Image(systemName: "photo").font(.system(size: 22)).foregroundStyle(TalkTuckTheme.muted))
                        }
                    }
                    .buttonStyle(.plain)
                    .help(L10n.text("查看照片"))
                    .accessibilityLabel(L10n.text("查看照片"))
                    .accessibilityIdentifier("transcript-photo-" + event.id.uuidString)
                }
            }
        }
    }
}

/// 音频已删除时的底部提示，替换紧凑播放条——对齐 iPhone 的红色「音频已删除」。
struct TranscriptAudioRemovedFooter: View {
    @ObservedObject private var appLanguage = AppLanguage.shared

    var body: some View {
        Text(L10n.text("音频已删除"))
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(TalkTuckTheme.danger)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 16)
            .padding(.bottom, 14)
            .background(TalkTuckTheme.surface)
            .accessibilityIdentifier("audio-removed-footer")
    }
}

/// 重点列表浮层——播放条和「音频已删除」右下角浮动按钮共用。
struct RecordingHighlightsSheetMac: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    let highlights: [MeetingRecordingEvent]
    var audioRemoved = false
    var disabled = false
    let onSelect: (MeetingRecordingEvent) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.text("重点列表")).font(.system(size: 16, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                Spacer()
                Button(L10n.text("关闭")) { dismiss() }
                    .buttonStyle(TalkTuckSecondaryButtonStyle())
                    .controlSize(.regular)
                    .focusEffectDisabled()
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("marker-sheet-close")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            Divider()
            if highlights.isEmpty {
                Text(L10n.text("暂无重点标记"))
                    .font(AppTypography.body).foregroundStyle(TalkTuckTheme.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if audioRemoved {
                            Text(L10n.text("音频已删除，仅定位文字"))
                                .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 4)
                                .accessibilityIdentifier("marker-sheet-audio-removed-note")
                        }
                        ForEach(Array(highlights.enumerated()), id: \.element.id) { index, marker in
                            Button {
                                onSelect(marker)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "bookmark.fill").foregroundStyle(TalkTuckTheme.accent)
                                    Text(L10n.format("重点 {0}", String(index + 1))).foregroundStyle(TalkTuckTheme.ink)
                                    Spacer()
                                    Text(TranscriptEvents.clock(marker.timeMs)).monospacedDigit().foregroundStyle(TalkTuckTheme.muted)
                                }
                                .font(.system(size: 14))
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(disabled)
                            .accessibilityIdentifier("marker-list-item-" + marker.id.uuidString)
                            Divider()
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, audioRemoved ? 0 : 10)
                }
            }
        }
        .frame(width: 340, height: min(480, max(200, CGFloat(highlights.count) * 47 + (audioRemoved ? 152 : 108))))
        .background(TalkTuckTheme.surface)
        .accessibilityIdentifier("player-marker-sheet")
    }
}

/// 照片查看层：只显示照片本身 + 遮罩，点击遮罩关闭，不套黑色窗口或关闭按钮。
struct TranscriptPhotoLightboxView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    let url: URL?

    var body: some View {
        GeometryReader { proxy in
            let available = CGSize(width: max(80, proxy.size.width - 120), height: max(80, proxy.size.height - 120))
            ZStack {
                if let url, let image = NSImage(contentsOf: url) {
                    let source = CGSize(width: max(1, image.size.width), height: max(1, image.size.height))
                    let scale = min(available.width / source.width, available.height / source.height)
                    let fitted = CGSize(width: source.width * scale, height: source.height * scale)
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fitted.width, height: fitted.height)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: .black.opacity(0.28), radius: 26, y: 12)
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .onTapGesture { }
                        .imagePreviewContextMenu {
                            ImageLightboxExport.copy(image)
                        } save: {
                            let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
                            ImageLightboxExport.saveFile(url, suggestedName: L10n.text("照片") + "." + ext)
                        }
                        .accessibilityLabel(L10n.text("查看照片"))
                        .accessibilityIdentifier("transcript-photo-lightbox")
                } else {
                    Label(L10n.text("照片文件不可用"), systemImage: "photo")
                        .foregroundStyle(.white.opacity(0.85))
                        .onTapGesture { }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// 从左到右排列、放不下时换行的行布局（与 iPhone 的 `WrappingRowLayout` 一致）。
struct TranscriptEventFlowLayout: Layout {
    private let spacing: CGFloat
    init(spacing: CGFloat = 8) { self.spacing = spacing }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? .greatestFiniteMagnitude
        return arrange(subviews, width: width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(subviews, width: bounds.width)
        for (index, frame) in layout.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = ideal.width > width ? subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) : ideal
            if x > 0 && x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            rowHeight = max(rowHeight, size.height)
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
        }
        return (CGSize(width: min(width, usedWidth), height: y + rowHeight), frames)
    }
}