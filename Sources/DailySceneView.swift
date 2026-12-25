import SwiftUI
import AppKit

/// 记住哪一天的「显影」「印章」仪式已经播放过。纯展示状态，不影响回顾内容。
/// 键名与 iPhone 端分开，避免同一台机器上的两份实现互相吃掉对方的首次动画。
enum DailyReviewRitual {
    enum Mark: String { case develop, seal }
    private static let prefix = "talktuck.daily.review.ritual."

    static func seenDays(_ mark: Mark, defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: prefix + mark.rawValue) ?? []
    }
    static func hasSeen(_ mark: Mark, day: String, defaults: UserDefaults = .standard) -> Bool {
        seenDays(mark, defaults: defaults).contains(day)
    }
    static func markSeen(_ mark: Mark, day: String, defaults: UserDefaults = .standard) {
        var days = defaults.stringArray(forKey: prefix + mark.rawValue) ?? []
        guard !days.contains(day) else { return }
        days.append(day)
        if days.count > 90 { days.removeFirst(days.count - 90) }
        defaults.set(days, forKey: prefix + mark.rawValue)
    }
    static func reset(defaults: UserDefaults = .standard) {
        for mark in [Mark.develop, .seal] { defaults.removeObject(forKey: prefix + mark.rawValue) }
    }
}

/// 与 iPhone 端 PixelSceneView 相同的策略：
/// - 2:1 的 224×112 像素画格按 `cropRatio` 裁切而不拉伸像素；
/// - 详情页（`detail: true`）进入时按 9 级曝光逐级「显影」，每天只显影一次，之后停在完整画面上；
/// - 显影完成后逐帧播放云、鸟、行人、水面等动态（125ms 一帧）；
/// - 减少动态效果、低电量模式、窗口不在前台或滚出视野时停在静态帧，不空转时钟。
struct DailySceneView: View {
    let scene: LittleTDailyScene
    let seed: String
    var detail = false
    var hasContent = true
    var cropRatio: CGFloat = 2

    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        let animate = !reduceMotion && !lowPower
        let dark = colorScheme == .dark
        Color.clear
            .aspectRatio(cropRatio, contentMode: .fit)
            .overlay(alignment: scene.mode == .train ? .bottom : .center) {
                DailyPixelPrint(plate: SceneRenderer.plate(scene: scene, seed: seed, hasContent: hasContent, dark: dark),
                                day: detail ? seed : nil, active: visible && phase == .active, animate: animate)
                    .id(seed + (dark ? "-dark" : "-light"))
                    .aspectRatio(2, contentMode: .fill)
            }
            .clipped()
            .accessibilityHidden(true)
            .onAppear { visible = true }
            .onDisappear { visible = false }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
    }
}

private struct DailyPixelPrint: View {
    let plate: SceneRenderer.Plate
    let day: String?
    let active: Bool
    let animate: Bool

    @State private var tick = 0
    @State private var exposure: Int?

    var body: some View {
        let running = active && animate
        Image(decorative: animate ? plate.image(tick: tick, exposure: exposure ?? 8) : plate.still, scale: 1)
            .resizable()
            .interpolation(.none)
            .onAppear {
                guard let day, exposure == nil, animate, !DailyReviewRitual.hasSeen(.develop, day: day) else { return }
                exposure = 0
            }
            .task(id: running) {
                guard running else {
                    if !animate { exposure = 8 }
                    return
                }
                if let day, var step = exposure, step < 8 {
                    while step < 8 {
                        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                        step += 1
                        exposure = step
                    }
                    DailyReviewRitual.markSeen(.develop, day: day)
                }
                // 只让这一张图失效：滚出视野、窗口切后台、减少动态时都不会空转。
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(day == nil ? 166 : 125)) } catch { return }
                    tick += 1
                }
            }
    }
}