import AppKit
import SwiftUI

/// 单一视觉语言：明色取 TalkTuck iOS 的纸白 / 墨黑 / 浅灰；暗色取 Auday Desktop 的炭黑 / 薄荷。
enum TalkTuckTheme {
    static let window = adaptive(light: 0xffffff, dark: 0x111213)
    static let sidebarTop = adaptive(light: 0xf7f6f2, dark: 0x202122)
    static let sidebarBottom = adaptive(light: 0xf1efe9, dark: 0x191b1a)
    static let sidebar = adaptive(light: 0xf3f1ec, dark: 0x1b1d1c)
    static let surface = adaptive(light: 0xffffff, dark: 0x1d1f1e)
    static let quiet = adaptive(light: 0xf4f3ef, dark: 0x171918)
    static let ink = adaptive(light: 0x171614, dark: 0xf4f4f1)
    static let muted = adaptive(light: 0x71706b, dark: 0xafb5b1)
    static let border = adaptive(light: 0xe7e4de, dark: 0x2e3230)
    static let accent = adaptive(light: 0x171614, dark: 0xb8d8c4)
    static let accentSoft = adaptive(light: 0xeeece6, dark: 0x26332e)
    static let radius: CGFloat = 14
    static let primaryFill = adaptive(light: 0x171614, dark: 0xf4f3ef)
    static let onPrimary = adaptive(light: 0xffffff, dark: 0x111213)
    static let secondaryFill = adaptive(light: 0xffffff, dark: 0x242726)
    static let selection = adaptive(light: 0xe9e7e1, dark: 0x2e322f)
    static let highlight = adaptive(light: 0xe8f0ea, dark: 0x26332e)
    static let highlightInk = adaptive(light: 0x2a5a41, dark: 0xb8d8c4)
    static let positive = adaptive(light: 0x2a5a41, dark: 0xb8d8c4)
    /// 「已启用」徽标：实心高饱和绿，确保在列表中一眼可见。
    static let activeBadge = adaptive(light: 0x15804a, dark: 0x4ed08d)
    static let onActiveBadge = adaptive(light: 0xffffff, dark: 0x0d2017)
    static let warning = adaptive(light: 0x8a5a17, dark: 0xe0b370)
    static let recording = adaptive(light: 0xbd2637, dark: 0xee8b8f)
    static let waveformRest = adaptive(light: 0xd9d5cd, dark: 0x3a3e3b)
    static let tabs = adaptive(light: 0xf1efe9, dark: 0x161817)
    static let avatar = adaptive(light: 0xeeece6, dark: 0x262a28)
    static let quietInk = adaptive(light: 0x3b3a36, dark: 0xc9cfcb)
    static let selectionInk = adaptive(light: 0x171614, dark: 0xb8d8c4)
    static let waveStart = adaptive(light: 0xf0eee8, dark: 0x171918)
    static let waveEnd = adaptive(light: 0xf8f7f3, dark: 0x171918)
    static let heroStart = adaptive(light: 0xefede7, dark: 0x282830)
    static let heroEnd = adaptive(light: 0xf6f5f1, dark: 0x18191d)
    static let barIdle = adaptive(light: 0xdedbd4, dark: 0x2b2f2d)
    static let dangerSoft = adaptive(light: 0xfbeaea, dark: 0x3a2325)

    static func adaptive(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
        })
    }
}

struct TalkTuckLogo: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    var size: CGFloat = 44
    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
               let icon = NSImage(contentsOf: url) {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().scaleEffect(1.2)
            } else {
                Image(systemName: "waveform").font(.system(size: size * 0.5, weight: .bold))
                    .foregroundStyle(TalkTuckTheme.onPrimary).frame(width: size, height: size)
                    .background(TalkTuckTheme.primaryFill, in: RoundedRectangle(cornerRadius: size * 0.24))
            }
        }.frame(width: size, height: size).clipped().accessibilityLabel("TalkTuck")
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
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 14).padding(.vertical, 9)
            .foregroundStyle(enabled ? TalkTuckTheme.ink.opacity(0.86) : TalkTuckTheme.muted.opacity(0.55))
            .background(configuration.isPressed ? TalkTuckTheme.quiet : TalkTuckTheme.secondaryFill, in: Capsule())
            .overlay(Capsule().stroke(TalkTuckTheme.border, lineWidth: 1))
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
            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(quiet ? .clear : TalkTuckTheme.border, lineWidth: 1))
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
                if !subtitle.isEmpty { Text(subtitle).font(AppTypography.secondary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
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
                                Capsule().fill(TalkTuckTheme.surface).shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                            }
                        }.contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityValue(L10n.text(selection == item.1 ? "已选择" : "未选择"))
            }
        }.padding(4).background(TalkTuckTheme.tabs, in: Capsule())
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