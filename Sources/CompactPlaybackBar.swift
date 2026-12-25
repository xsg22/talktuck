import SwiftUI

/// 录音详情页底部的紧凑播放条——对齐 iPhone `CompactPlaybackBar`：
/// 细声波即时定位 + 五个等宽控制位（倍速 / 后退 15 秒 / 播放与当前时间 / 前进 15 秒 / 重点列表）。
struct CompactPlaybackBar: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    @State private var showingMarkers = false

    private let rates: [Float] = [1, 1.25, 1.5, 1.75, 2, 0.75]
    private var highlights: [MeetingRecordingEvent] { state.current?.highlightedRecordingEvents ?? [] }
    private var hasMultipleSegments: Bool { (state.current?.audioFiles.count ?? 0) > 1 }

    var body: some View {
        VStack(spacing: 0) {
            if let record = state.current, hasMultipleSegments {
                HStack {
                    Picker(L10n.text("播放片段"), selection: Binding(get: { state.playbackSegment }, set: { state.selectPlaybackSegment($0) })) {
                        ForEach(record.audioFiles.indices, id: \.self) { index in Text(L10n.text("第 \(index + 1) 段录音")).tag(index) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                    .disabled(!state.canPlayCurrentRecording)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 2)
            }
            if let audio = state.audio {
                CompactPlaybackWaveform(state: state, audio: audio)
                    .id(audio)
                    .frame(height: 20)
                    .padding(.horizontal, 16)
                    .padding(.top, hasMultipleSegments ? 4 : 10)
                    .opacity(state.canPlayCurrentRecording ? 1 : 0.55)
            }
            HStack(spacing: 0) {
                controlButton(icon: "speedometer", label: state.playbackRate.formatted() + "×",
                              accessibility: L10n.text("播放速度"), value: String(state.playbackRate), identifier: "player-rate") {
                    advanceRate()
                }
                controlButton(icon: "gobackward.15", label: L10n.text("后退15秒"),
                              accessibility: L10n.text("后退15秒"), identifier: "player-back-15") {
                    state.seek(state.playbackTime - 15)
                }
                Button {
                    state.togglePlayback()
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: state.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(TalkTuckTheme.onPrimary)
                            .frame(width: 42, height: 42)
                            .background(state.canPlayCurrentRecording ? TalkTuckTheme.primaryFill : TalkTuckTheme.muted, in: Circle())
                        Text(clock(state.playbackTime))
                            .font(.system(size: 11.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(TalkTuckTheme.ink)
                            .accessibilityIdentifier("player-position")
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!state.canPlayCurrentRecording)
                .help(L10n.text(state.playing ? "暂停回放" : "播放录音"))
                .accessibilityLabel(L10n.text(state.playing ? "暂停播放" : "播放"))
                .accessibilityIdentifier("player-toggle")
                .accessibilityValue(state.playing ? "playing" : "paused")
                controlButton(icon: "goforward.15", label: L10n.text("前进15秒"),
                              accessibility: L10n.text("前进15秒"), identifier: "player-forward-15") {
                    state.seek(state.playbackTime + 15)
                }
                Button { showingMarkers = true } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "bookmark").font(.system(size: 17)).frame(height: 30)
                            .overlay(alignment: .topTrailing) {
                                if !highlights.isEmpty {
                                    Text("\(highlights.count)").font(.system(size: 8.5, weight: .bold)).foregroundStyle(TalkTuckTheme.onPrimary)
                                        .padding(3).background(TalkTuckTheme.accent, in: Circle()).offset(x: 8, y: 0)
                                }
                            }
                        Text(L10n.text("重点列表")).font(.system(size: 10))
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("重点列表"))
                .accessibilityLabel(L10n.text("重点列表"))
                .accessibilityIdentifier("player-marker-list")
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .foregroundStyle(TalkTuckTheme.muted)
        .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(TalkTuckTheme.border, lineWidth: 0.75))
        .shadow(color: Color.black.opacity(0.16), radius: 18, y: 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("compact-player")
        .sheet(isPresented: $showingMarkers) {
            RecordingHighlightsSheetMac(highlights: highlights, audioRemoved: state.current?.audioRemoved ?? false,
                                        disabled: !state.canPlayCurrentRecording) { marker in
                state.seek(Double(marker.timeMs) / 1000)
            }
        }
    }

    private func controlButton(icon: String, label: String, accessibility: String, value: String? = nil,
                               identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 17)).frame(height: 30)
                Text(label).font(.system(size: 10)).monospacedDigit()
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .disabled(!state.canPlayCurrentRecording)
        .help(accessibility)
        .accessibilityLabel(accessibility)
        .accessibilityValue(value ?? "")
        .accessibilityIdentifier(identifier)
    }

    private func advanceRate() {
        let current = state.playbackRate
        let next = rates.first(where: { $0 > current + 0.001 }) ?? rates[0]
        state.playbackRate = next
    }

    private func clock(_ value: Double) -> String {
        let seconds = Int(max(0, value))
        return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

/// 紧凑播放条顶部的细声波：已播放部分为墨色，未播放为浅灰，点击或拖动即可定位。
struct CompactPlaybackWaveform: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    let audio: URL
    @State private var waveform: AudioWaveform?

    private var duration: Double { max(0.001, state.playbackDuration > 0 ? state.playbackDuration : waveform?.duration ?? 0.001) }
    private var progress: Double { min(1, max(0, state.playbackTime / duration)) }

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let peaks = waveform?.peaks ?? []
                let count = max(1, Int(size.width / 4))
                let step = size.width / CGFloat(count)
                for index in 0..<count {
                    let value: Float
                    if peaks.isEmpty {
                        value = 0.1
                    } else {
                        let start = index * peaks.count / count
                        let end = max(start + 1, (index + 1) * peaks.count / count)
                        value = start < peaks.count ? peaks[start..<min(end, peaks.count)].max() ?? 0 : 0
                    }
                    let height: CGFloat = max(2, size.height * CGFloat(sqrt(max(0, min(1, value)))))
                    let rect = CGRect(x: CGFloat(index) * step, y: (size.height - height) / 2,
                                      width: max(1, step - 1.5), height: height)
                    let played = Double(index) / Double(count) < progress
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.5),
                                 with: .color(played ? TalkTuckTheme.ink.opacity(0.85) : TalkTuckTheme.waveformRest))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard state.canPlayCurrentRecording, geometry.size.width > 0 else { return }
                let fraction = min(1, max(0, value.location.x / geometry.size.width))
                state.seek(Double(fraction) * duration)
            })
        }
        .task(id: audio, priority: .utility) {
            waveform = nil
            do {
                let loaded = try await AudioWaveformStore.shared.load(audio)
                try Task.checkCancellation()
                waveform = loaded
                if state.audio == audio && state.playbackDuration <= 0 { state.playbackDuration = loaded.duration }
            } catch is CancellationError { return }
            catch { /* 声波不可用时保留占位条，仍可拖动定位 */ }
        }
        .help(L10n.text("点击或拖动定位播放位置"))
        .accessibilityElement()
        .accessibilityLabel(L10n.text("音频波形播放进度"))
        .accessibilityValue(L10n.text("\(Int(state.playbackTime)) 秒，共 \(Int(duration)) 秒"))
        .accessibilityIdentifier("player-waveform")
        .accessibilityAdjustableAction { direction in
            guard state.canPlayCurrentRecording else { return }
            switch direction {
            case .increment: state.seek(state.playbackTime + 5)
            case .decrement: state.seek(state.playbackTime - 5)
            @unknown default: break
            }
        }
    }
}