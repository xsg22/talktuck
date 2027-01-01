import AppKit
import SwiftUI

/// 单一视觉语言：明色取 TalkTuck iOS 的纸白 / 墨黑 / 浅灰；暗色取 Auday Desktop 的炭黑 / 薄荷。
/// 明色用纸灰画布托出纯白卡面；暗色是石墨灰（接近 macOS 深色约 15–20% 明度），不是纯黑：侧栏略沉、画布居中、卡片再抬一档，让三层在暗色里也分得开。
enum TalkTuckTheme {
    /// 内容画布。
    static let window = adaptive(light: 0xfaf9f5, dark: 0x2a2d30)
    /// 侧栏轨道（内嵌圆角面板的外围）。
    static let sidebarTop = adaptive(light: 0xf7f6f2, dark: 0x2e3134)
    static let sidebarBottom = adaptive(light: 0xf1efe9, dark: 0x25282b)
    static let sidebar = adaptive(light: 0xf3f1ec, dark: 0x282b2e)
    /// 卡片、输入框与浮层。
    static let surface = adaptive(light: 0xffffff, dark: 0x34383b)
    /// 卡内静区、hover 底与弱填充。
    static let quiet = adaptive(light: 0xf4f3ef, dark: 0x2e3235)
    static let ink = adaptive(light: 0x171614, dark: 0xf4f3ee)
    static let muted = adaptive(light: 0x66655f, dark: 0xbcc3bf)
    static let border = adaptive(light: 0xdfdbd3, dark: 0x51565a)
    /// 强调色：明色延续 iOS 的墨黑，暗色取 Auday 的薄荷绿（用于选中、焦点与强调，不承担成功语义）。
    static let accent = adaptive(light: 0x171614, dark: 0xb8d8c4)
    static let radius: CGFloat = 14
    static let primaryFill = adaptive(light: 0x171614, dark: 0xf0eee8)
    static let onPrimary = adaptive(light: 0xffffff, dark: 0x2a2d30)
    static let secondaryFill = adaptive(light: 0xffffff, dark: 0x34383b)
    /// 分段控件里浮起的选中片，比 surface 再亮一档，暗色下也能一眼看出选中。
    static let raised = adaptive(light: 0xffffff, dark: 0x43484c)
    static let selection = adaptive(light: 0xe9e7e1, dark: 0x454a4e)
    static let highlight = adaptive(light: 0xe8f0ea, dark: 0x2f4139)
    static let highlightInk = adaptive(light: 0x2a5a41, dark: 0xbfe0cc)
    /// 成功 / 就绪：与「已启用」徽标同一档绿，和薄荷强调色区分开。
    static let positive = adaptive(light: 0x137a46, dark: 0x5cdb98)
    /// 「已启用」徽标：实心高饱和绿，确保在列表中一眼可见。
    static let activeBadge = adaptive(light: 0x137a46, dark: 0x5cdb98)
    static let onActiveBadge = adaptive(light: 0xffffff, dark: 0x0d2017)
    static let warning = adaptive(light: 0x8a5a17, dark: 0xf2c680)
    static let danger = adaptive(light: 0xbd2637, dark: 0xf7969d)
    static let recording = adaptive(light: 0xbd2637, dark: 0xf7969d)
    static let waveformRest = adaptive(light: 0xd9d5cd, dark: 0x575c5a)
    static let tabs = adaptive(light: 0xf1efe9, dark: 0x232629)
    static let avatar = adaptive(light: 0xeeece6, dark: 0x3d4340)
    static let quietInk = adaptive(light: 0x3b3a36, dark: 0xdadfdb)
    static let selectionInk = adaptive(light: 0x171614, dark: 0xb8d8c4)
    static let waveStart = adaptive(light: 0xf0eee8, dark: 0x2e3235)
    static let waveEnd = adaptive(light: 0xf8f7f3, dark: 0x272a2d)
    static let barIdle = adaptive(light: 0xdedbd4, dark: 0x4e5452)
    static let dangerSoft = adaptive(light: 0xfbeaea, dark: 0x533235)
    /// 暗色下侧栏品牌标的底砖。
    static let logoTile = adaptive(light: 0xffffff, dark: 0x383c3c)

    /// 导航图标选中态优先用系统填充变体；没有填充版本的符号（如 waveform）保持原形。
    static func iconName(_ name: String, active: Bool) -> String {
        guard active else { return name }
        let filled = name + ".fill"
        return NSImage(systemSymbolName: filled, accessibilityDescription: nil) != nil ? filled : name
    }

    static func adaptive(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
        })
    }
}

struct TalkTuckLogo: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @Environment(\.colorScheme) private var colorScheme
    var size: CGFloat = 44
    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
               let icon = NSImage(contentsOf: url) {
                if colorScheme == .dark {
                    // 暗色下不再贴白底 AppIcon：反相后以 screen 叠在深炭底砖上，得到「炭底 + 骨白 tt」的暗色 lockup。
                    ZStack {
                        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                            .fill(TalkTuckTheme.logoTile)
                        Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().scaleEffect(1.2)
                            .colorInvert()
                            .opacity(0.9)
                            .blendMode(.screen)
                    }
                    .compositingGroup()
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                } else {
                    Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().scaleEffect(1.2)
                }
            } else {
                Image(systemName: "waveform").font(.system(size: size * 0.5, weight: .bold))
                    .foregroundStyle(TalkTuckTheme.onPrimary).frame(width: size, height: size)
                    .background(TalkTuckTheme.primaryFill, in: RoundedRectangle(cornerRadius: size * 0.24))
            }
        }.frame(width: size, height: size).clipped().accessibilityLabel("TalkTuck")
    }
}

/// 菜单栏常驻图标：沿用 App 图标的「tt + 声波」标，模板图随系统明暗自动反色。
/// 资源由 `Scripts/menu-bar-icon.swift` 从 `Resources/AppIcon.png` 生成，18pt 高（@2x）。
/// 录音 / 暂停态在标记右侧加对应状态标，因为 MenuBarExtra 的 label 只渲染单个 Image。
enum TalkTuckMenuBarIcon {
    static let idle = load("MenuBarIconTemplate")
    static let recording = load("MenuBarIconRecordingTemplate")
    static let paused = load("MenuBarIconPausedTemplate")

    private static func load(_ name: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: image.size.width / 2, height: image.size.height / 2)
        image.isTemplate = true
        return image
    }
}

/// 衬线字标，对应 Auday Desktop 侧栏顶部的产品名。
struct TalkTuckWordmark: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    var size: CGFloat = 27
    var body: some View {
        Text(verbatim: "TalkTuck").font(AppTypography.wordmark(size))
            .foregroundStyle(TalkTuckTheme.ink).lineLimit(1).fixedSize()
            .accessibilityAddTraits(.isHeader)
    }
}

struct TalkTuckWindowDragArea: NSViewRepresentable {
    final class DragView: NSView { override var mouseDownCanMoveWindow: Bool { true } }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) { }
}

struct TalkTuckSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    /// 危险操作（如「永久删除」）用红色文字与红调描边，和普通次级按钮区分开。
    var destructive = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 14).padding(.vertical, 9)
            .foregroundStyle(enabled ? (destructive ? TalkTuckTheme.danger : TalkTuckTheme.ink.opacity(0.86)) : TalkTuckTheme.muted.opacity(0.55))
            .background(configuration.isPressed ? TalkTuckTheme.quiet : TalkTuckTheme.secondaryFill, in: Capsule())
            .overlay(Capsule().stroke(destructive ? TalkTuckTheme.danger.opacity(enabled ? 0.38 : 0.2) : TalkTuckTheme.border, lineWidth: 1))
            .contentShape(Capsule())
    }
}

struct TalkTuckCard<Content: View>: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    var quiet = false
    var spacing: CGFloat = 16
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(quiet ? TalkTuckTheme.quiet : TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(quiet ? TalkTuckTheme.border.opacity(0.6) : TalkTuckTheme.border, lineWidth: 1))
    }
}

struct TalkTuckPageHeader<Trailing: View>: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    let title: String
    var subtitle = ""
    @ViewBuilder let trailing: Trailing
    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(AppTypography.displaySmall).tracking(0.2)
                if !subtitle.isEmpty { Text(subtitle).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            trailing
        }.padding(.bottom, 18)
    }
}

struct TalkTuckSettingRow<Content: View>: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    let title: String
    var minimumHeight: CGFloat = 62
    @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing: 20) {
            Text(title).font(AppTypography.body)
            Spacer(minLength: 20)
            content.frame(maxWidth: 190)
        }.padding(.vertical, 8).frame(minHeight: minimumHeight)
    }
}

struct TalkTuckInfo: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    let text: String
    var warning = false
    var success = false
    private var color: Color { warning ? TalkTuckTheme.warning : success ? TalkTuckTheme.positive : TalkTuckTheme.accent }
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: warning ? "exclamationmark.triangle" : success ? "checkmark.circle" : "info.circle")
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.font(AppTypography.secondary).foregroundStyle(color)
            .padding(17).frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// 胶囊分段控件，暗色下用 Auday 的薄荷色作为选中态。
struct TalkTuckSegmentedPicker<Value: Hashable>: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @Environment(\.colorScheme) private var colorScheme
    let items: [(String, Value)]
    @Binding var selection: Value
    var body: some View {
        HStack(spacing: 4) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                Button { selection = item.1 } label: {
                    Text(item.0).font(AppTypography.secondary.weight(selection == item.1 ? .semibold : .regular))
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                        .foregroundStyle(selection == item.1 ? TalkTuckTheme.accent : .secondary)
                        .background {
                            if selection == item.1 {
                                Capsule().fill(TalkTuckTheme.raised).shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.08), radius: 3, y: 1)
                            }
                        }.contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityValue(L10n.text(selection == item.1 ? "已选择" : "未选择"))
            }
        }.padding(4).background(TalkTuckTheme.tabs, in: Capsule())
    }
}

/// 页面级页签：等宽铺满面板，选中项为墨黑（暗色为骨白）实心胶囊 + 反白文字，一眼可见；
/// 与 TalkTuck iOS 的黑色胶囊主按钮同一套语言。文本模型 / 语音模型 / 连接器的分节共用此组件。
struct TalkTuckPageTab<Value: Hashable>: Identifiable {
    let id: String
    let value: Value
    let title: String
    let symbol: String
    /// 分节状态徽标（如「已启用」「已连接」），用实心高饱和绿色，不依赖颜色单独表意。
    var badge: String? = nil
}

struct TalkTuckPageTabs<Value: Hashable>: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    let tabs: [TalkTuckPageTab<Value>]
    @Binding var selection: Value
    var body: some View {
        HStack(spacing: 4) {
            ForEach(tabs) { tab in
                TalkTuckPageTabButton(tab: tab, selected: selection == tab.value) { selection = tab.value }
            }
        }
        .padding(4)
        .background(TalkTuckTheme.tabs, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
    }
}

private struct TalkTuckPageTabButton<Value: Hashable>: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @Environment(\.colorScheme) private var colorScheme
    let tab: TalkTuckPageTab<Value>
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: tab.symbol).font(.system(size: 13, weight: .semibold))
                Text(tab.title).font(.system(size: 14, weight: selected ? .semibold : .medium))
                if let badge = tab.badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(TalkTuckTheme.onActiveBadge)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(TalkTuckTheme.activeBadge, in: Capsule())
                        .fixedSize()
                        .accessibilityIdentifier(tab.id + "-active-badge")
                }
            }
            .foregroundStyle(selected ? TalkTuckTheme.onPrimary : TalkTuckTheme.ink.opacity(hovered ? 0.95 : 0.72))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(TalkTuckTheme.primaryFill)
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.16), radius: 4, y: 2)
                } else if hovered {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(TalkTuckTheme.selection.opacity(0.6))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .onHover { inside in hovered = inside }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(tab.badge.map { L10n.format("{0}，{1}", tab.title, $0) } ?? tab.title)
        .accessibilityIdentifier(tab.id)
    }
}

/// A menu keeps native keyboard navigation while matching the design's field surface.
struct TalkTuckChoicePicker<Value: Hashable>: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    let title: String
    let items: [(String, Value)]
    @Binding var selection: Value
    var body: some View {
        Menu {
            ForEach(items.indices, id: \.self) { i in
                Button { selection = items[i].1 } label: {
                    if selection == items[i].1 { Label(items[i].0, systemImage: "checkmark") }
                    else { Text(items[i].0) }
                }
            }
        } label: {
            Text(items.first { $0.1 == selection }?.0 ?? title).font(AppTypography.secondary)
        }.menuStyle(.borderlessButton).menuIndicator(.visible)
            .tint(TalkTuckTheme.ink).foregroundStyle(TalkTuckTheme.ink)
            .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(TalkTuckTheme.border))
            .accessibilityLabel(L10n.text(title))
    }
}