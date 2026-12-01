import Foundation

/// 权重下载到稳定的数据目录，升级 App 不重复下载。
enum ASRResources {
    static var root: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TalkTuck/Models/ASR", isDirectory: true) }
    static var qwen: URL? { checked("Qwen3ASR", files: ["config.json", "model.safetensors", "vocab.json", "merges.txt"]) }
    static var sortformer: URL? { checked("Sortformer", files: ["config.json", "model.safetensors"]) }
    static var aligner: URL? { checked("QwenAligner", files: ["config.json", "model.safetensors", "vocab.json", "merges.txt"]) }
    static var paraformer: URL? { checked("Paraformer", files: ["encoder.int8.onnx", "decoder.int8.onnx", "tokens.txt", "silero_vad.onnx"]) }
    static func validLiveHotwordModel(_ url: URL) -> Bool {
        let sizes = ["encoder.onnx": 155278641, "decoder.onnx": 11309084, "joiner.onnx": 2581422, "tokens.txt": 58806, "bpe.vocab": 69594]
        guard FileManager.default.isWritableFile(atPath: url.path) else { return false }
        return sizes.allSatisfy { name, size in
            let file = url.appendingPathComponent(name)
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]) else { return false }
            return values.isRegularFile == true && values.fileSize == size && FileManager.default.isReadableFile(atPath: file.path)
        }
    }
    static func executable(_ name: String) -> URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("Engine/ASR/" + name),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }
    /// 启动前探测内置运行时能否在本机加载：引擎若因系统版本过低而 dyld 失败，
    /// 每次定稿都会以 255 退出。提前发现就能在录音前说明，而不是录完才失败。
    static let qwenRuntimeIssue: String? = {
        guard let target = executable("qwen-asr") else { return L10n.text("安装包缺少转录引擎，请重新安装 App。") }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = target
        process.arguments = []
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return L10n.text("语音引擎无法启动，请重新安装 App。") }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return TranscriptionError.runtimeIssue(in: String(decoding: output, as: UTF8.self))
    }()
    private static func checked(_ directory: String, files: [String]) -> URL? {
        let url = root.appendingPathComponent(directory, isDirectory: true)
        guard let manifest = try? ASRModelManifest.load(),
              manifest.isInstalled(at: root),
              files.allSatisfy({ FileManager.default.fileExists(atPath: url.appendingPathComponent($0).path) }) else { return nil }
        return url
    }
}
