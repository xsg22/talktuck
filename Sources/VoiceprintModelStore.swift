import CryptoKit
import Foundation

/// 声纹模型清单：CAM++ 说话人向量编码器与 Pyannote 重叠检测模型。
/// 模型不打进安装包，首次需要时从 Hugging Face 下载并按 SHA-256 校验。
struct VoiceprintModelManifest: Decodable {
    struct File: Decodable {
        let path: String
        let bytes: Int64
        let sha256: String
        let url: URL
        let mirror: URL?
        let chinaURL: URL?
    }
    let version: Int
    let bytes: Int64
    let license: String
    let files: [File]

    var fingerprint: String {
        SHA256.hash(data: Data(files.map { "\($0.path):\($0.bytes)" }.joined(separator: "|").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// 国内优先放 ModelScope 镜像，海外优先放 Hugging Face；引擎仍会并发测速择优，这里只是初始顺序。
    func downloadURLs(inChina: Bool, for file: File) -> [URL] {
        let ordered = inChina
            ? [file.chinaURL, file.url, file.mirror]
            : [file.url, file.mirror, file.chinaURL]
        return ordered.compactMap { $0 }.reduce(into: [URL]()) { result, url in
            if !result.contains(url) { result.append(url) }
        }
    }

    static func load() throws -> VoiceprintModelManifest {
        guard let url = Bundle.main.url(forResource: "VoiceprintModels", withExtension: "json") else {
            throw OptionalModelError.message("缺少声纹模型清单，请重新安装 App。")
        }
        return try parse(Data(contentsOf: url))
    }

    static func parse(_ data: Data) throws -> VoiceprintModelManifest {
        let manifest = try JSONDecoder().decode(VoiceprintModelManifest.self, from: data)
        let overseasHosts = ["huggingface.co", "hf-mirror.com"]
        let domesticHosts = ["modelscope.cn", "www.modelscope.cn"]
        guard manifest.version == 1, !manifest.files.isEmpty, manifest.bytes > 0,
              manifest.files.allSatisfy({ file in
                  let parts = file.path.split(separator: "/", omittingEmptySubsequences: false)
                  guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                        file.bytes >= 0, file.bytes <= 512 * 1024 * 1024,
                        file.sha256.count == 64, file.sha256.allSatisfy(\.isHexDigit),
                        file.url.scheme == "https", overseasHosts.contains(file.url.host ?? ""),
                        file.mirror.map({ $0.scheme == "https" && overseasHosts.contains($0.host ?? "") }) ?? true,
                        file.chinaURL.map({ $0.scheme == "https" && domesticHosts.contains($0.host ?? "") }) ?? true else { return false }
                  return true
              }),
              Set(manifest.files.map(\.path)).count == manifest.files.count,
              manifest.files.reduce(Int64(0), { $0 + $1.bytes }) == manifest.bytes else {
            throw OptionalModelError.message("声纹模型清单无效，请重新安装 App。")
        }
        return manifest
    }
}

/// 管理声纹模型的下载、校验与安装状态；与本地语音模型同样落到应用支持目录，升级不重复下载。
@MainActor final class VoiceprintModelStore: ObservableObject {
    static let shared = VoiceprintModelStore()
    @Published private(set) var installed = false
    @Published private(set) var downloading = false
    @Published private(set) var downloadedBytes: Int64 = 0
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var status = ""
    @Published private(set) var error: String?

    let root: URL
    private var task: Task<Void, Never>?
    private var runID = UUID()

    var progress: Double { totalBytes > 0 ? min(1, Double(downloadedBytes) / Double(totalBytes)) : 0 }
    var modelDirectory: URL { root }
    var manifest: VoiceprintModelManifest? { try? VoiceprintModelManifest.load() }

    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TalkTuck/Models/Voiceprint", isDirectory: true)
        refresh()
    }

    func refresh() {
        guard let manifest = manifest else { installed = false; totalBytes = 0; return }
        totalBytes = manifest.bytes
        let receipt = root.appendingPathComponent("installed.json")
        let saved = (try? Data(contentsOf: receipt)).flatMap { String(data: $0, encoding: .utf8) }
        let ready = saved == manifest.fingerprint && manifest.files.allSatisfy { file in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(file.path).path),
                  let size = attributes[.size] as? NSNumber else { return false }
            return size.int64Value == file.bytes
        }
        installed = ready && VoiceprintEncoder.ready(at: root)
    }

    /// 首次使用前下载全部模型文件；已存在且校验通过的文件直接跳过。
    func download() {
        guard !downloading, let manifest = self.manifest else { return }
        error = nil; downloading = true; downloadedBytes = 0; totalBytes = manifest.bytes
        status = "正在选择更快的下载来源…"
        let run = UUID(); runID = run
        task = Task { [weak self] in
            do {
                try await self?.perform(manifest, run: run)
                guard let self, self.runID == run else { return }
                guard !Task.isCancelled else { self.finish(error: nil, run: run); return }
                let receipt = self.root.appendingPathComponent("installed.json")
                try Data(manifest.fingerprint.utf8).write(to: receipt, options: .atomic)
                self.refresh()
                self.finish(error: self.installed ? nil : "声纹模型校验未通过，请重试下载。", run: run)
            } catch is CancellationError {
                self?.finish(error: nil, run: run)
            } catch {
                self?.finish(error: error.localizedDescription, run: run)
            }
        }
    }

    func cancel() {
        // 只取消任务，由任务自己在 catch 里收尾并复位状态；如果这里先复位，旧任务收尾时会把紧接着新开的一轮下载状态清掉。
        task?.cancel()
    }

    private func finish(error: String?, run: UUID) {
        guard runID == run else { return }
        downloading = false; task = nil
        if let error { self.error = error }
    }

    private func perform(_ manifest: VoiceprintModelManifest, run: UUID) async throws {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let inChina = Locale.current.region?.identifier == "CN"
        let plan = ModelDownloadPlan(files: manifest.files.map { file in
            ModelDownloadFile(path: file.path, bytes: file.bytes, sha256: file.sha256,
                              urls: manifest.downloadURLs(inChina: inChina, for: file))
        })
        try await plan.install(at: root) { [weak self] update in
            Task { @MainActor in
                guard let self, self.runID == run, self.downloading else { return }
                self.totalBytes = plan.totalBytes
                self.downloadedBytes = update.bytes
                self.status = Self.describe(update)
            }
        }
        guard runID == run else { return }
        totalBytes = plan.totalBytes
        downloadedBytes = plan.totalBytes
    }

    /// 百分比在下载行右侧单独显示，这里只写阶段、速度和文件序号。
    static func describe(_ update: ModelDownloadProgress) -> String {
        switch update.phase {
        case .connecting: return "正在选择更快的下载来源…"
        case .switchingSource: return "正在切换下载来源，继续下载…"
        case .downloading:
            let speed = update.bytesPerSecond > 0 ? ByteCountFormatter.string(fromByteCount: update.bytesPerSecond, countStyle: .file) + "/s" : ""
            let detail = [speed, "\(update.fileIndex)/\(update.fileCount)"].filter { !$0.isEmpty }.joined(separator: " · ")
            return "正在下载声纹模型 · \(detail)"
        case .verifying: return "正在校验声纹模型文件…"
        }
    }
}