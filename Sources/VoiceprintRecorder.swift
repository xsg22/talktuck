import AVFoundation
import Foundation

/// 录制一段 16 kHz 单声道声纹朗读：最长 30 秒，实时输出电平供波形显示。
@MainActor final class VoiceprintRecorder: ObservableObject {
    enum Phase { case idle, preparing, recording, finishing }
    static let maximumSeconds = VoiceprintAnalysis.guidedLimitSeconds

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var seconds: Double = 0
    @Published private(set) var marks: [Float] = []
    @Published var error: String?

    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var samples: [Float] = []
        func append(_ values: [Float]) { lock.lock(); samples.append(contentsOf: values); lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return samples.count }
        func take() -> [Float] { lock.lock(); defer { lock.unlock() }; return samples }
        func reset() { lock.lock(); samples.removeAll(keepingCapacity: true); lock.unlock() }
    }

    private let buffer = Buffer()
    private var engine: AVAudioEngine?

    func start() async {
        guard phase == .idle else { return }
        error = nil
        phase = .preparing
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        guard allowed else {
            error = L10n.text("没有麦克风权限。请在系统设置 → 隐私与安全性 → 麦克风中允许 TalkTuck。")
            phase = .idle
            return
        }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else {
            error = L10n.text("麦克风不可用，请检查输入设备。"); phase = .idle; return
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from: format, to: target) else {
            error = L10n.text("麦克风不可用，请检查输入设备。"); phase = .idle; return
        }
        converter.primeMethod = .none
        converter.downmix = true
        buffer.reset()
        seconds = 0; marks = []
        let buffer = self.buffer
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] incoming, _ in
            guard incoming.frameLength > 0 else { return }
            // 实时流式重采样必须用带输入回调的 convert(to:error:withInputFrom:)；
            // 简单版 convert(to:from:) 既不允许采样率转换，输出容量偏小时还会触发 Objective-C 断言直接崩溃。
            let capacity = AVAudioFrameCount(ceil(Double(incoming.frameLength) * target.sampleRate / format.sampleRate)) + 512
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var supplied = false
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
                if supplied { inputStatus.pointee = .noDataNow; return nil }
                supplied = true
                inputStatus.pointee = .haveData
                return incoming
            }
            guard status != .error, conversionError == nil,
                  let channel = output.floatChannelData?[0], output.frameLength > 0 else { return }
            let values = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
            buffer.append(values)
            let peak = values.reduce(Float.zero) { max($0, abs($1)) }
            let total = buffer.count
            Task { @MainActor [weak self] in
                guard let self, self.phase == .recording else { return }
                self.seconds = Double(total) / 16_000
                self.marks.append(min(1, peak * 4))
                if self.marks.count > 90 { self.marks.removeFirst(self.marks.count - 90) }
                if total >= Self.maximumSeconds * 16_000 {
                    self.phase = .finishing
                    self.stopEngine()
                }
            }
        }
        self.engine = engine
        engine.prepare()
        do {
            try engine.start()
            phase = .recording
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
            self.error = L10n.text("无法开始录音，请检查麦克风。")
            phase = .idle
        }
    }

    /// 结束录制并写出 16-bit WAV；录音不足 2 秒时返回 nil 并给出提示。
    func stop() -> URL? {
        guard phase == .recording || phase == .finishing else { return nil }
        stopEngine()
        phase = .idle
        let samples = buffer.take()
        buffer.reset()
        guard samples.count >= 32_000 else {
            error = L10n.text("检测到的说话片段太短，请用平常语速重录。")
            marks = []
            return nil
        }
        do {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TalkTuckVoiceprintCapture", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let url = directory.appendingPathComponent(UUID().uuidString + ".wav")
            try VoiceprintAudio.wavData(from: samples).write(to: url, options: .atomic)
            return url
        } catch {
            self.error = L10n.text("无法保存声纹录音，请重试。")
            return nil
        }
    }

    func cancel() {
        stopEngine()
        buffer.reset()
        phase = .idle; seconds = 0; marks = []; error = nil
    }

    private func stopEngine() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
    }
}