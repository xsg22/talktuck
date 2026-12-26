import AppKit
import Foundation
import SwiftUI

@MainActor
final class OptionalModelStore: ObservableObject {
    @Published var selectedID = OptionalModelSpec.all[0].id
    @Published var licenseAccepted: Bool {
        didSet { defaults.set(licenseAccepted, forKey: Self.licenseKey) }
    }
    @Published private(set) var installed = Set<String>()
    @Published private(set) var activeID: String?
    @Published private(set) var busy = false
    @Published private(set) var downloading = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var completedBytes: Int64 = 0
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var status = "辅助模型默认关闭。选择后点击下载。"
    @Published var error: String?
    let root: URL
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private let defaults: UserDefaults
    private let preferenceKey = "optionalGemma.activeModel.v1"
    private static let licenseKey = "optionalGemma.licenseAccepted.v1"
    var selected: OptionalModelSpec { OptionalModelSpec.all.first { $0.id == selectedID } ?? OptionalModelSpec.all[0] }
    var availableMemoryGB: Int { Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) }

    init(root: URL? = nil, defaults: UserDefaults = .standard) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TalkTuck/AuxiliaryModels", isDirectory: true)
        self.defaults = defaults
        _licenseAccepted = Published(initialValue: defaults.bool(forKey: Self.licenseKey))
        // 不在构造期联网或读取数GB权重，设置窗口出现后再验证已有文件。
    }
    func refreshInstalled() async {
        guard !busy else { return }
        busy = true; status = "正在核验本机已下载模型…"
        defer { busy = false }
        var valid = Set<String>()
        for spec in OptionalModelSpec.all {
            let directory = root.appendingPathComponent(spec.id, isDirectory: true)
            guard let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
                  let manifest = try? JSONDecoder().decode(OptionalModelManifest.self, from: data),
                  manifest.modelID == spec.id, manifest.repository == spec.repository,
                  manifest.files.count == 2 else { continue }
            let checked = (try? await Task.detached(priority: .utility) {
                try manifest.files.allSatisfy { file in
                    guard file.name.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil else { return false }
                    return try OptionalModelIntegrity.verify(directory.appendingPathComponent(file.name), file: file)
                }
            }.value) ?? false
            if checked { valid.insert(spec.id) }
        }
        installed = valid
        if let desired = defaults.string(forKey: preferenceKey), valid.contains(desired) { activeID = desired }
        else { activeID = nil; defaults.removeObject(forKey: preferenceKey) }
        status = installed.isEmpty ? "辅助模型默认关闭。选择后点击下载。" : "已核验 \(installed.count) 个模型；可选择默认辅助模型。"
    }

    func downloadSelected() {
        guard !busy, licenseAccepted else { return }
        let spec = selected
        guard availableMemoryGB >= 8 else { error = "当前内存不足 8 GB，不建议安装此多模态模型。"; return }
        busy = true; downloading = true; progress = 0; completedBytes = 0; totalBytes = 0; error = nil
        let id = UUID(); generation = id
        status = "正在获取 \(spec.name) 的下载清单…"
        task = Task { [self] in
            defer { busy = false; downloading = false; task = nil }
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let directory = root.appendingPathComponent(spec.id, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let manifest = try await OptionalModelCatalog.resolve(spec, onFallback: { [weak self] in
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.status = "Hugging Face暂不可用，正在读取ModelScope备用清单…"
                    }
                })
                try Task.checkCancellation()
                totalBytes = manifest.totalBytes
                let capacity = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
                // 所有文件的安全空间预算，不依赖下载前的估算文案。
                if let capacity, capacity < manifest.totalBytes + 512 * 1024 * 1024 {
                    throw OptionalModelError.message("磁盘空间不足，请至少预留 \(ByteCountFormatter.string(fromByteCount: manifest.totalBytes + 512 * 1024 * 1024, countStyle: .file))。")
                }
                try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
                // 另一个平台的同版本清单若能取到，就两个来源一起测速，快的优先并自动切换。
                let alternate = await OptionalModelCatalog.alternateManifest(spec, primary: manifest)
                try Task.checkCancellation()
                let plan = ModelDownloadPlan(files: manifest.files.map { file in
                    var urls = [OptionalModelCatalog.downloadURL(file, manifest: manifest)]
                    if let alternate { urls.append(OptionalModelCatalog.downloadURL(file, manifest: alternate)) }
                    return ModelDownloadFile(path: file.name, bytes: file.bytes, sha256: file.sha256, urls: urls)
                })
                let total = manifest.totalBytes
                status = alternate == nil ? "正在从\(manifest.source.displayName)下载模型…" : "正在测速并下载模型（Hugging Face / ModelScope）…"
                try await plan.install(at: directory) { [weak self] update in
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.completedBytes = update.bytes
                        self.progress = total > 0 ? min(0.99, Double(update.bytes) / Double(total)) : 0
                        switch update.phase {
                        case .connecting: self.status = "正在选择更快的下载来源…"
                        case .switchingSource: self.status = "正在切换下载来源，继续下载…"
                        case .downloading:
                            let percent = total > 0 ? Int(min(1, Double(update.bytes) / Double(total)) * 100) : 0
                            let speed = update.bytesPerSecond > 0 ? " · " + ByteCountFormatter.string(fromByteCount: update.bytesPerSecond, countStyle: .file) + "/s" : ""
                            self.status = "正在下载模型 · \(percent)%\(speed) · \(update.fileIndex)/\(update.fileCount)"
                        case .verifying: self.status = "正在校验模型文件…"
                        }
                    }
                }
                installed.insert(spec.id); activeID = spec.id
                defaults.set(spec.id, forKey: preferenceKey)
                progress = 1; status = "模型文件下载并校验完成，已设为默认辅助模型。"
            } catch is CancellationError {
                status = "已取消下载。已校验文件会保留，重试时复用。"
            } catch let network as URLError where network.code == .cancelled {
                status = "已取消下载。已校验文件会保留，重试时复用。"
            } catch {
                self.error = (error as? OptionalModelError)?.localizedDescription ?? "模型下载未完成，请检查网络、访问权限和磁盘空间后重试。"
                status = "下载未完成，模型没有启用，可重试。"
            }
        }
    }
    func cancel() { generation = UUID(); task?.cancel() }
    func chooseInstalled(_ id: String) {
        guard installed.contains(id), !busy else { return }
        activeID = id; defaults.set(id, forKey: preferenceKey)
        status = "已选择默认辅助模型；权重保留在本机。"
    }
    func disable() {
        guard !busy else { return }
        activeID = nil; defaults.removeObject(forKey: preferenceKey)
        status = "辅助模型已关闭。已下载文件会保留。"
    }
    func removeSelected() {
        guard !busy else { return }
        let id = selectedID
        let directory = root.appendingPathComponent(id, isDirectory: true)
        do {
            if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.trashItem(at: directory, resultingItemURL: nil) }
            installed.remove(id)
            if activeID == id { disable() }
            status = "模型文件已移入废纸篓。"
        } catch { self.error = "无法移除模型文件：\(error.localizedDescription)" }
    }
    func revealFiles() {
        do { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); NSWorkspace.shared.open(root) }
        catch { self.error = "无法打开模型目录。" }
    }
}
