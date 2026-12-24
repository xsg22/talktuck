import SwiftUI
import AppKit

// 与 TalkTuck iOS `VisualSummaryView.swift` 同一套 AI 总结可视化：信息图封面/海报、脑图切换、结构化正文。
// Mac 端只读展示从 iPhone 同步来的总结，不提供模板重选与重新生成。

/// 固定的「纸张」配色：信息图海报无论在明色还是暗色窗口里都保持白纸黑字，和 iPhone 导出的图片一致。
private enum PosterPaper {
    static let sheet = Color(red: 1, green: 1, blue: 1)
    static let ink = Color(red: 0.09, green: 0.086, blue: 0.078)
    static let muted = Color(red: 0.45, green: 0.443, blue: 0.42)
    static let rule = Color.black.opacity(0.07)
    static let backdrop = TalkTuckTheme.adaptive(light: 0xcccccc, dark: 0x2b2b2b)
}

private extension Color {
    /// 模板 accent 取自 iPhone 浅色画板；macOS 深色模式下向白色提亮，保证文字与图标的对比度。
    func posterAccent(for scheme: ColorScheme) -> Color {
        guard scheme == .dark else { return self }
        let base = NSColor(self).usingColorSpace(.sRGB) ?? NSColor(self)
        let lift: CGFloat = 0.42
        return Color(red: base.redComponent + (1 - base.redComponent) * lift,
                     green: base.greenComponent + (1 - base.greenComponent) * lift,
                     blue: base.blueComponent + (1 - base.blueComponent) * lift)
    }
}

/// 与 iPhone `BYOKSummaryLabel` 一致的标题与来源文案。
enum SyncedSummaryLabel {
    static func heading(model: String?, onDevice: Bool) -> String {
        if onDevice { return L10n.text("本机模型总结") }
        if let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            return L10n.format("{0} 总结", displayName(model))
        }
        return L10n.text("AI 总结")
    }

    static func sourceName(_ source: String?) -> String? {
        guard let source, !source.isEmpty else { return nil }
        if source == "direct" { return L10n.text("云端转写") }
        if source == "formal" { return L10n.text("正式逐字稿") }
        return L10n.text("本地预览")
    }

    static func displayName(_ raw: String) -> String {
        switch raw {
        case "deepseek-flash": return "DeepSeek Flash"
        case "deepseek-v4-pro": return "DeepSeek V4 Pro"
        case "deepseek-chat": return "DeepSeek Chat"
        case "qwen-plus": return "Qwen Plus"
        default: return raw
        }
    }
}

private func calloutWarningIcon(_ title: String) -> String {
    let text = title + " "
    if text.contains("风险") || text.contains("未决") || text.contains("待补充") || text.contains("保留意见") || text.contains("核实") {
        return "exclamationmark.triangle.fill"
    }
    if text.contains("行动") || text.contains("下一步") {
        return "checkmark.circle.fill"
    }
    return "sparkles"
}

// MARK: - Header（模型名 + 模板胶囊；Mac 只读，没有下拉）

struct SummaryVisualHeaderMac: View {
    let template: VisualTemplate
    let heading: String
    let source: String?

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(heading).font(.system(size: 16, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                if let source {
                    Text(source).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                Image(systemName: template.icon).font(.system(size: 11, weight: .semibold))
                Text(template.chipName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(TalkTuckTheme.ink)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(TalkTuckTheme.quiet, in: Capsule())
            .overlay { Capsule().stroke(TalkTuckTheme.border, lineWidth: 0.75) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.text("总结模板"))
            .accessibilityValue(template.name)
            .accessibilityIdentifier("template-chip")
        }
    }
}

// MARK: - Visual card（图片 / 脑图 切换）

struct SummaryVisualCardMac: View {
    let template: VisualTemplate
    let summary: VisualSummary
    @Binding var tab: VisualTab
    let openPicture: () -> Void
    let openMind: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            preview
            VisualTabSwitchMac(tab: $tab).padding(6)
        }
        .frame(minHeight: 252)
        .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 0.75) }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.06), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("summary-visual-card")
    }

    @ViewBuilder private var preview: some View {
        switch tab {
        case .picture:
            Button(action: openPicture) {
                PosterCoverViewMac(template: template, summary: summary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("查看图片"))
            .accessibilityHint(L10n.text("打开完整信息图"))
            .accessibilityIdentifier("visual-preview-picture")
        case .mindmap:
            Button(action: openMind) {
                ImageMindPreview(layout: ImageMindLayout(mind: summary.mind, fontScale: 1))
                    .padding(.top, 34)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("查看脑图"))
            .accessibilityHint(L10n.text("打开完整脑图"))
            .accessibilityIdentifier("visual-preview-mindmap")
        }
    }
}

struct VisualTabSwitchMac: View {
    @Binding var tab: VisualTab

    var body: some View {
        HStack(spacing: 0) {
            segment(.picture, icon: "photo", label: L10n.text("图片"), id: "visual-tab-picture")
            segment(.mindmap, icon: "point.3.connected.trianglepath.dotted", label: L10n.text("脑图"), id: "visual-tab-mindmap")
        }
        .background {
            Capsule().fill(TalkTuckTheme.surface)
                .frame(height: 34)
                .overlay { Capsule().stroke(TalkTuckTheme.border, lineWidth: 0.5).frame(height: 34) }
                .shadow(color: .black.opacity(0.13), radius: 6, y: 2)
        }
    }

    private func segment(_ value: VisualTab, icon: String, label: String, id: String) -> some View {
        Button {
            tab = value
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tab == value ? TalkTuckTheme.onPrimary : TalkTuckTheme.muted)
                .frame(width: 26, height: 26)
                .background(tab == value ? TalkTuckTheme.primaryFill : Color.clear, in: Circle())
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(tab == value ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

// MARK: - Poster cover（卡片里的信息图封面）

struct PosterCoverViewMac: View {
    let template: VisualTemplate
    let summary: VisualSummary
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = template.accent.posterAccent(for: colorScheme)
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.text("AI 总结") + " · " + template.chipName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(accent)
                .lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(accent.opacity(0.10), in: Capsule())
            Text(summary.title)
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(TalkTuckTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 9)
            Text(summary.coverLead)
                .font(.system(size: 12.5))
                .foregroundStyle(TalkTuckTheme.ink.opacity(0.72))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            Spacer(minLength: 6)
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(summary.stats.prefix(3).enumerated()), id: \.element.id) { index, stat in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(stat.value)
                            .font(.system(size: 19, weight: .bold, design: .rounded))
                            .foregroundStyle(TalkTuckTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(stat.label)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(TalkTuckTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, index == 0 ? 0 : 10)
                    .overlay(alignment: .leading) {
                        if index > 0 {
                            Rectangle().fill(accent.opacity(0.16)).frame(width: 1)
                        }
                    }
                }
            }
            .padding(.vertical, 8)
            Rectangle().fill(TalkTuckTheme.border).frame(height: 1)
            if let block = summary.posterBlocks.first, !block.items.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(block.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(accent)
                    ForEach(Array(block.items.prefix(2).enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .top, spacing: 7) {
                            Circle().fill(accent).frame(width: 4.5, height: 4.5).padding(.top, 5)
                            Text(line)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(TalkTuckTheme.ink.opacity(0.82))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 9)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            LinearGradient(colors: [accent.opacity(0.065), Color.clear], startPoint: .topLeading, endPoint: .center)
        }
    }
}

// MARK: - Full-screen poster（macOS 用独立浮层保证与 iPhone 海报同宽阅读）

struct PosterSheetMac: View {
    let template: VisualTemplate
    let summary: VisualSummary
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            PosterPaper.backdrop.ignoresSafeArea()
            ScrollView {
                PosterPageMac(template: template, summary: summary)
                    .frame(maxWidth: 460)
                    .shadow(color: .black.opacity(0.16), radius: 18, y: 8)
                    .padding(.horizontal, 20)
                    .padding(.top, 62)
                    .padding(.bottom, 36)
                    .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            // 顶部渐隐遮罩：滚动时海报从关闭按钮与「信息图」标签下方柔和淡出，避免文字与控件重叠。
            VStack(spacing: 0) {
                PosterPaper.backdrop.frame(height: 46)
                LinearGradient(colors: [PosterPaper.backdrop, PosterPaper.backdrop.opacity(0)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 24)
                Spacer(minLength: 0)
            }
            .allowsHitTesting(false)
            HStack {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(TalkTuckTheme.ink)
                        .frame(width: 38, height: 38)
                        .background(TalkTuckTheme.surface, in: Circle())
                        .overlay(Circle().stroke(TalkTuckTheme.border, lineWidth: 0.75))
                        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(L10n.text("关闭"))
                .accessibilityIdentifier("poster-close")
                Spacer()
                Text(L10n.text("信息图"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TalkTuckTheme.ink)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(TalkTuckTheme.surface, in: Capsule())
                    .overlay(Capsule().stroke(TalkTuckTheme.border, lineWidth: 0.75))
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .background(PosterPaper.backdrop)
    }
}

struct PosterPageMac: View {
    let template: VisualTemplate
    let summary: VisualSummary

    private var accent: Color { template.accent }

    private var usesTwoColumnStats: Bool {
        summary.stats.contains { $0.value.count > 5 }
    }

    private var heroText: String {
        summary.coverLead.isEmpty ? summary.lead : summary.coverLead
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                Text(L10n.text("AI 总结") + " · " + template.chipName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(accent.opacity(0.10), in: Capsule())
                Spacer(minLength: 8)
                Image(systemName: "photo")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
            }
            Text(summary.title)
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(PosterPaper.ink)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            if !summary.meta.isEmpty {
                Text(summary.meta)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PosterPaper.muted)
                    .padding(.top, 4)
            }
            hero.padding(.top, 18)
            if !summary.stats.isEmpty {
                stats.padding(.top, 18)
            }
            keyBlocks.padding(.top, 22)
            Rectangle().fill(PosterPaper.rule).frame(height: 1).padding(.top, 24)
            HStack {
                Text(L10n.text("本内容由 AI 生成，仅供参考。")).font(.system(size: 11)).foregroundStyle(PosterPaper.muted)
                Spacer()
                Text("TalkTuck").font(.system(size: 11, weight: .bold)).foregroundStyle(PosterPaper.muted)
            }
            .padding(.top, 12)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PosterPaper.sheet, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("poster-page")
    }

    private var hero: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(accent).frame(width: 3)
            Text(heroText)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(PosterPaper.ink)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder private var stats: some View {
        Group {
            if usesTwoColumnStats {
                LazyVGrid(columns: [
                    GridItem(.flexible(), alignment: .topLeading),
                    GridItem(.flexible(), alignment: .topLeading)
                ], alignment: .leading, spacing: 14) {
                    ForEach(summary.stats) { stat in
                        posterStat(stat)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(summary.stats.enumerated()), id: \.element.id) { index, stat in
                        posterStat(stat)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, index == 0 ? 0 : 10)
                            .overlay(alignment: .leading) {
                                if index > 0 {
                                    Rectangle().fill(accent.opacity(0.18)).frame(width: 1)
                                }
                            }
                    }
                }
            }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 4)
        .overlay(alignment: .top) { Rectangle().fill(PosterPaper.rule).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(PosterPaper.rule).frame(height: 1) }
    }

    private func posterStat(_ stat: VisualStat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(stat.value)
                .font(.system(size: 25, weight: .bold, design: .rounded))
                .foregroundStyle(PosterPaper.ink)
                .lineLimit(usesTwoColumnStats ? 2 : 1)
                .minimumScaleFactor(0.55)
                .fixedSize(horizontal: false, vertical: true)
            Text(stat.label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(PosterPaper.ink.opacity(0.8))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Text(stat.note)
                .font(.system(size: 10))
                .foregroundStyle(PosterPaper.muted)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var keyBlocks: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(summary.posterBlocks) { block in
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 1.5).fill(accent).frame(width: 3.5, height: 12)
                        Text(block.title)
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(accent)
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(Array(block.items.enumerated()), id: \.offset) { _, line in
                            HStack(alignment: .top, spacing: 9) {
                                Circle()
                                    .fill(accent.opacity(0.9))
                                    .frame(width: 5, height: 5)
                                    .padding(.top, 5.5)
                                Text(line)
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(PosterPaper.ink)
                                    .lineSpacing(3)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(accent.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
    }
}

// MARK: - Native summary body（数据驱动正文，同 iPhone `VisualSummaryBody`）

struct VisualSummaryBodyMac: View {
    let template: VisualTemplate
    let summary: VisualSummary

    @Environment(\.colorScheme) private var colorScheme
    private var accent: Color { template.accent.posterAccent(for: colorScheme) }
    private let ink = TalkTuckTheme.ink

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(summary.title)
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(ink)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("visual-body-title")
            ForEach(summary.sections) { section in
                VStack(alignment: .leading, spacing: 12) {
                    groupLabel(section.title)
                    switch section.kind {
                    case .bullets: bulletsBody(section)
                    case .checks: checksBody(section)
                    case .numbered: numberedBody(section)
                    case .cards: cardsBody(section)
                    case .callout: calloutBody(section)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func groupLabel(_ title: String) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1.5).fill(accent).frame(width: 3, height: 12)
            Text(title).font(.system(size: 12.5, weight: .bold)).foregroundStyle(accent)
        }
    }

    private func metaPill(_ meta: String) -> some View {
        Text(meta)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(accent)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(accent.opacity(0.10), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }

    private func bulletsBody(_ section: VisualSection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(section.items) { item in
                HStack(alignment: .top, spacing: 10) {
                    Circle().fill(accent).frame(width: 5, height: 5).padding(.top, 7)
                    VStack(alignment: .leading, spacing: 3) {
                        if let title = item.title {
                            Text(title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(item.text)
                            .font(.system(size: item.title == nil ? 15 : 14))
                            .foregroundStyle(item.title == nil ? ink : ink.opacity(0.82))
                            .lineSpacing(3.5)
                            .fixedSize(horizontal: false, vertical: true)
                        if let detail = item.detail {
                            Text(detail)
                                .font(.system(size: 12))
                                .foregroundStyle(TalkTuckTheme.muted)
                                .lineSpacing(2.5)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private func checksBody(_ section: VisualSection) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(section.items) { item in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(accent)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        if item.title != nil || item.meta != nil {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                if let title = item.title {
                                    Text(title)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if let meta = item.meta { metaPill(meta) }
                            }
                        }
                        Text(item.text)
                            .font(.system(size: item.title == nil ? 15 : 14))
                            .foregroundStyle(ink)
                            .lineSpacing(3.5)
                            .fixedSize(horizontal: false, vertical: true)
                        if let detail = item.detail {
                            Text(detail)
                                .font(.system(size: 12))
                                .foregroundStyle(TalkTuckTheme.muted)
                                .lineSpacing(2.5)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private func numberedBody(_ section: VisualSection) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                HStack(alignment: .top, spacing: 12) {
                    Text(String(format: "%02d", index + 1))
                        .font(.system(size: 23, weight: .heavy, design: .rounded))
                        .foregroundStyle(accent)
                        .frame(width: 38, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if let title = item.title {
                                Text(title)
                                    .font(.system(size: 15.5, weight: .semibold))
                                    .foregroundStyle(ink)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let meta = item.meta { metaPill(meta) }
                        }
                        Text(item.text)
                            .font(.system(size: 14))
                            .foregroundStyle(ink.opacity(0.78))
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                        if let detail = item.detail {
                            Text(detail)
                                .font(.system(size: 12))
                                .foregroundStyle(TalkTuckTheme.muted)
                                .lineSpacing(2.5)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private func cardsBody(_ section: VisualSection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        if template == .roles, let title = item.title, let first = title.first {
                            Text(String(first))
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(ImageMindPalette.tone(index), in: Circle())
                        }
                        if let title = item.title {
                            Text(title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let meta = item.meta { metaPill(meta) }
                        Spacer(minLength: 0)
                    }
                    Text(item.text)
                        .font(.system(size: 14))
                        .foregroundStyle(ink.opacity(0.86))
                        .lineSpacing(3.5)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = item.detail {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(accent)
                                .padding(.top, 3)
                            Text(detail)
                                .font(.system(size: 12))
                                .foregroundStyle(ink.opacity(0.76))
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .stroke(TalkTuckTheme.border, lineWidth: 0.75)
                }
            }
        }
    }

    private func calloutBody(_ section: VisualSection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(section.items) { item in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: calloutWarningIcon(section.title))
                        .font(.system(size: 13))
                        .foregroundStyle(accent)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        if let title = item.title {
                            Text(title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(item.text)
                            .font(.system(size: 14))
                            .foregroundStyle(ink.opacity(0.84))
                            .lineSpacing(3.5)
                            .fixedSize(horizontal: false, vertical: true)
                        if let detail = item.detail {
                            Text(detail)
                                .font(.system(size: 12))
                                .foregroundStyle(TalkTuckTheme.muted)
                                .lineSpacing(2.5)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Summary panel（AI 总结页里的完整可视化面板）

struct SummaryVisualPanelMac: View {
    let template: VisualTemplate
    let summary: VisualSummary
    let heading: String
    let source: String?

    @State private var tab: VisualTab
    @State private var showPoster = false
    @State private var showMind = false

    init(template: VisualTemplate, summary: VisualSummary, heading: String, source: String?, initialVisualTab: VisualTab = .picture) {
        self.template = template
        self.summary = summary
        self.heading = heading
        self.source = source
        _tab = State(initialValue: initialVisualTab)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SummaryVisualHeaderMac(template: template, heading: heading, source: source)
            SummaryVisualCardMac(template: template, summary: summary, tab: $tab,
                                 openPicture: { showPoster = true }, openMind: { showMind = true })
            VStack(alignment: .leading, spacing: 20) {
                Rectangle()
                    .fill(TalkTuckTheme.border)
                    .frame(height: 0.75)
                    .accessibilityHidden(true)
                VisualSummaryBodyMac(template: template, summary: summary)
            }
            .padding(.top, 10)
            HStack(spacing: 6) {
                Image(systemName: "sparkles").font(.system(size: 10, weight: .semibold))
                Text(L10n.text("本内容由 AI 生成，仅供参考。")).font(.system(size: 11))
            }
            .foregroundStyle(TalkTuckTheme.muted)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $showPoster) {
            PosterSheetMac(template: template, summary: summary) { showPoster = false }
                .frame(width: 540, height: 760)
        }
        .sheet(isPresented: $showMind) {
            ImageMindSheet(mind: summary.mind) { showMind = false }
                .frame(width: 880, height: 640)
        }
    }
}