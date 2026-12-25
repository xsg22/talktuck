import SwiftUI

struct LiveWaveformView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    let samples: [Float]
    var tint: Color = .red
    var body: some View {
        Canvas { context, size in
            let count = max(1, samples.count)
            let step = size.width / CGFloat(count)
            for (index, sample) in samples.enumerated() {
                let height: CGFloat = max(2, size.height * CGFloat(sqrt(max(0, min(1, sample)))))
                let rect = CGRect(x: CGFloat(index) * step, y: (size.height - height) / 2,
                                  width: max(1, min(4, step - 1)), height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(tint))
            }
        }.accessibilityLabel(L10n.text("实时录音声波")).accessibilityValue(L10n.text(samples.last.map { $0 > 0.005 ? "检测到声音" : "静音" } ?? "等待音频"))
    }
}

struct PlaybackWaveformView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    let audio: URL
    @State private var waveform: AudioWaveform?
    @State private var issue: String?
    @State private var loading = true
    @FocusState private var seeking: Bool
    private let accent = TalkTuckTheme.accent
    private var duration: Double { max(0.001, state.playbackDuration > 0 ? state.playbackDuration : waveform?.duration ?? 0.001) }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Canvas { context, size in
                        let count = max(1, Int(size.width / 5))
                        let step = size.width / CGFloat(count)
                        for index in 0..<count {
                            let peaks = waveform?.peaks ?? []
                            let start = index * peaks.count / count, end = (index + 1) * peaks.count / count
                            let value = start < end ? peaks[start..<end].max() ?? 0 : peaks.isEmpty ? 0 : peaks[min(start, peaks.count - 1)]
                            let height: CGFloat = max(2, size.height * CGFloat(sqrt(value)))
                            let rect = CGRect(x: CGFloat(index) * step, y: (size.height - height) / 2,
                                              width: max(1, step - 2), height: height)
                            context.fill(Path(roundedRect: rect, cornerRadius: 2),
                                with: .color(Double(index) / Double(count) < state.playbackTime / duration ? TalkTuckTheme.primaryFill : TalkTuckTheme.waveformRest))
                        }
                    }.accessibilityHidden(true)
                    Rectangle().fill(accent).frame(width: 2)
                        .offset(x: max(0, min(geometry.size.width - 2, geometry.size.width * state.playbackTime / duration)))
                        .accessibilityHidden(true)
                    Text(clock(state.playbackTime)).font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(TalkTuckTheme.onPrimary)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(TalkTuckTheme.primaryFill, in: RoundedRectangle(cornerRadius: 4))
                        .position(x: max(23, min(geometry.size.width - 23, geometry.size.width * state.playbackTime / duration)), y: -16)
                        .accessibilityHidden(true)
                    Slider(value: Binding(get: { min(duration, max(0, state.playbackTime)) }, set: { state.seek($0) }), in: 0...duration)
                        .labelsHidden().focused($seeking).opacity(0.015).accessibilityLabel(L10n.text("音频波形播放进度"))
                        .accessibilityValue(L10n.text("\(Int(state.playbackTime)) 秒，共 \(Int(duration)) 秒"))
                        .disabled(!state.canPlayCurrentRecording)
                }
                .overlay {
                    Color.clear.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                            guard state.canPlayCurrentRecording, geometry.size.width > 0 else { return }
                            let fraction = min(1, max(0, value.location.x / geometry.size.width))
                            state.seek(Double(fraction) * duration)
                        })
                        .accessibilityHidden(true)
                }
            }.frame(height: 78).overlay(RoundedRectangle(cornerRadius: 6).stroke(seeking ? accent : .clear, lineWidth: 2))
            if loading { Text(L10n.text("声波正在生成，可直接播放")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted) }
            if let issue { Text(L10n.text(issue)).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).lineLimit(2) }
        }
        .task(id: audio, priority: .utility) {
            waveform = nil; issue = nil; loading = true
            do {
                let loaded = try await AudioWaveformStore.shared.load(audio)
                try Task.checkCancellation()
                waveform = loaded
                if state.audio == audio && state.playbackDuration <= 0 { state.playbackDuration = loaded.duration }
            } catch is CancellationError { return }
            catch { issue = "声波暂不可用，仍可回放或拖动定位" }
            loading = false
        }
    }
    private func clock(_ seconds: Double) -> String {
        let value = Int(max(0, seconds))
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
}
