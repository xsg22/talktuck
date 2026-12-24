import SwiftUI

/// macOS 使用系统字体（中文由系统匹配），按会议阅读任务提供清晰的字号层级。
/// 这些是产品字号，不冒充Apple规定的统一最低字号；系统控件仍保持原生键鼠与焦点行为。
/// 展示层（字标、大号日期）沿用 Auday Desktop 的衬线风格；中文回退到苹方。
enum AppTypography {
    static let body = Font.system(size: 15)
    static let secondary = Font.system(size: 13)
    static let heading = Font.system(size: 16, weight: .semibold)
    static let transcript = Font.system(size: 18)
    static let sidebar = Font.system(size: 14, weight: .medium)

    static func wordmark(_ size: CGFloat = 27) -> Font {
        .custom("Iowan Old Style", size: size).weight(.bold)
    }
    static func displayNumber(_ size: CGFloat = 64) -> Font {
        .custom("Iowan Old Style", size: size).weight(.semibold)
    }
    static func displayTitle(_ size: CGFloat = 28) -> Font {
        .custom("Iowan Old Style", size: size).weight(.semibold)
    }
    static let displaySmall = Font.system(size: 22, weight: .semibold)
}

/// Shared meeting metadata for the library and recovery views.
func recordingDurationText(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return L10n.text("0 秒") }
    if seconds < 60 { return L10n.text("\(Int(seconds)) 秒") }
    let minutes = Int(min(seconds / 60, Double(Int.max / 2)))
    return L10n.text(minutes >= 60 ? "\(minutes / 60)小时\(minutes % 60)分钟" : "\(minutes) 分钟")
}

struct TalkTuckPrimaryButtonStyle: ButtonStyle {
    var showsProgress = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 18).padding(.vertical, 11)
            .foregroundStyle(TalkTuckTheme.onPrimary.opacity(enabled || showsProgress ? 1 : 0.7))
            .background(enabled || showsProgress ? TalkTuckTheme.primaryFill.opacity(configuration.isPressed ? 0.82 : 1) : TalkTuckTheme.muted.opacity(0.4), in: Capsule())
            .contentShape(Capsule())
    }
}