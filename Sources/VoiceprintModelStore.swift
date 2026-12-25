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
    }
    let version: Int
    let bytes: Int64
    let license: String
    let files: [File]

    var fingerprint: String {
        SHA256.hash(data: Data(files.map { "\($0.path):\($0.bytes)" }.joined(separator: "|").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func load() throws -> VoiceprintModelManifest {
        guard let url = Bundle.main.url(forResource: "VoiceprintModels", withExtension: "json") else {
            throw OptionalModelError.message("缺少声纹模型清单，请重新安装 App。")
        }
        return try parse(Data(contentsOf: url))
    }

    static func parse(_ data: Data) throws -> VoiceprintModelManifest {
        let manifest = try JSONDecoder().decode(VoiceprintModelManifest.self, from: data)
        guard manifest.version == 1, !manifest.files.isEmpty, manifest.bytes > 0,
              manifest.files.allSatisfy({ file in
                  let parts = file.path.split(separator: "/", omittingEmptySubsequences: false)
                  guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                        file.bytes >= 0, file.bytes <= 512 * 1024 * 1024,
                        file.sha256.count == 64, file.sha256.allSatisfy(\.isHexDigit),
                        file.url.scheme == "https", ["huggingface.co", "hf-mirror.com"].contains(file.url.host ?? ""),
                        file.mirror.map({ $0.scheme == "https" && ["huggingface.co", "hf-mirror.com"].contains($0.host ?? "") }) ?? true else { return false }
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
    @Published private(set) var error: String?

    let root: URL
    private var task: Task<Void, Never>?
    private var reply: String = ""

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
        task = Task { [weak self] in
            do {
                try await self?.perform(manifest)
                guard let self else { return }
                guard !Task.isCancelled else { self.finish(error: nil); return }
                let receipt = self.root.appendingPathComponent("installed.json")
                try Data(manifest.fingerprint.utf8).write(to: receipt, options: .atomic)
                self.refresh()
                self.finish(error: self.installed ? nil : "声纹模型校验未通过，请重试下载。")
            } catch is CancellationError {
                self?.finish(error: nil)
            } catch {
                self?.finish(error: error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel(); task = nil
        downloading = false
    }

    private func finish(error: String?) {
        downloading = false; task = nil
        if let error { self.error = error }
    }

    private func perform(_ manifest: VoiceprintModelManifest) async throws {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        var completed: Int64 = 0
        for file in manifest.files {
            try Task.checkCancellation()
            let destination = root.appendingPathComponent(file.path)
            if try await verify(destination, file: file) {
                completed += file.bytes
                downloadedBytes = completed
                continue
            }
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let partial = destination.appendingPathExtension("partial")
            try? manager.removeItem(at: partial)
            var lastError: Error?
            for url in [file.url, file.mirror].compactMap({ $0 }) {
                try Task.checkCancellation()
                let base = completed
                let download = OptionalModelDownload(destination: partial, expectedBytes: file.bytes) { [weak self] written in
                    Task { @MainActor in self?.downloadedBytes = base + written }
                }
                do {
                    _ = try await download.fetch(url)
                    guard try await self.verify(partial, file: file) else {
                        throw OptionalModelError.message("声纹模型文件校验失败，请重试下载。")
                    }
                    if manager.fileExists(atPath: destination.path) { try manager.removeItem(at: destination) }
                    try manager.moveItem(at: partial, to: destination)
                    lastError = nil
                    break
                } catch is CancellationError {
                    try? manager.removeItem(at: partial)
                    throw CancellationError()
                } catch {
                    lastError = error
                    try? manager.removeItem(at: partial)
                }
            }
            if let lastError { throw lastError }
            completed += file.bytes
            downloadedBytes = completed
        }
    }

    private func verify(_ url: URL, file: VoiceprintModelManifest.File) async throws -> Bool {
        try await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: url.path),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  (attributes[.size] as? NSNumber)?.int64Value == file.bytes else { return false }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hash = SHA256()
            while let bytes = try handle.read(upToCount: 4 * 1024 * 1024), !bytes.isEmpty {
                try Task.checkCancellation()
                hash.update(data: bytes)
            }
            return hash.finalize().map { String(format: "%02x", $0) }.joined() == file.sha256
        }.value
    }
}