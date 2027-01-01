import AppKit
import Combine
import CryptoKit
import Foundation

struct UpdateFailure: LocalizedError {
    let message: String

    init(_ message: String) { self.message = message }

    var errorDescription: String? { message }
}

/// `delta.json` inside a delta archive. Mirrors `Scripts/update-delta.py`.
struct UpdateDeltaManifest: Decodable {
    struct Entry: Decodable {
        let type: String?
        let path: String
        let size: Int64?
        let sha256: String?
        let mode: Int?
        let target: String?
    }

    let schema: Int
    let fromBuild: Int
    let toBuild: Int
    let files: [Entry]
    let removed: [String]
}

/// Pure file operations used by the updater. Kept outside the main actor so hashing can run off the UI thread
/// and the smoke tests can exercise the full apply path without an NSApplication.
enum UpdateFileOperations {
    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func safeRelativeComponents(_ relative: String) throws -> [String] {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains("\\"), !relative.contains("\0") else {
            throw UpdateFailure("更新包包含不安全的路径：\(relative)")
        }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw UpdateFailure("更新包包含不安全的路径：\(relative)")
        }
        if parts.starts(with: ["Contents", "_CodeSignature"]) || parts.first == "_CodeSignature" {
            throw UpdateFailure("更新包包含不安全的路径：\(relative)")
        }
        return parts
    }

    static func targetURL(app: URL, relative path: String) throws -> URL {
        try safeRelativeComponents(path).reduce(app) { $0.appendingPathComponent($1) }
    }

    static func bundleVersion(at app: URL) throws -> (version: String, build: Int) {
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = plist["CFBundleShortVersionString"] as? String,
              let buildString = plist["CFBundleVersion"] as? String,
              let build = Int(buildString) else {
            throw UpdateFailure("无法读取更新后的版本信息。")
        }
        return (version, build)
    }

    /// Overlay `manifest` files from `extracted/files` onto `app`, verify each file's size and SHA-256,
    /// delete removed paths, and never touch `Contents/_CodeSignature` (rebuilt when re-signing).
    static func applyDelta(_ manifest: UpdateDeltaManifest, extracted: URL, to app: URL, expectedBuild: Int, currentBuild: Int) throws {
        guard manifest.schema == 1 else { throw UpdateFailure("更新包格式不受支持。") }
        guard manifest.fromBuild == currentBuild, manifest.toBuild == expectedBuild else {
            throw UpdateFailure("更新包与当前版本不匹配。")
        }
        let fm = FileManager.default
        let filesRoot = extracted.appendingPathComponent("files", isDirectory: true)
        for entry in manifest.files {
            let destination = try targetURL(app: app, relative: entry.path)
            if entry.type == "symlink" {
                guard let target = entry.target, !target.isEmpty else {
                    throw UpdateFailure("更新包缺少符号链接目标。")
                }
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: destination.path) || (try? fm.destinationOfSymbolicLink(atPath: destination.path)) != nil {
                    try fm.removeItem(at: destination)
                }
                try fm.createSymbolicLink(atPath: destination.path, withDestinationPath: target)
                continue
            }
            guard entry.type == nil || entry.type == "file", let expectedSize = entry.size, let expectedHash = entry.sha256 else {
                throw UpdateFailure("更新包条目格式不正确。")
            }
            let source = try targetURL(app: filesRoot, relative: entry.path)
            guard fm.fileExists(atPath: source.path) else {
                throw UpdateFailure("更新包缺少文件：\(entry.path)")
            }
            let attributes = try fm.attributesOfItem(atPath: source.path)
            let actualSize = (attributes[.size] as? NSNumber)?.int64Value ?? -1
            guard actualSize == expectedSize, try sha256Hex(of: source) == expectedHash.lowercased() else {
                throw UpdateFailure("更新包文件校验失败：\(entry.path)")
            }
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) || (try? fm.destinationOfSymbolicLink(atPath: destination.path)) != nil {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: source, to: destination)
            try fm.setAttributes([.posixPermissions: NSNumber(value: (entry.mode ?? 0o644) & 0o777)], ofItemAtPath: destination.path)
        }
        for relative in manifest.removed {
            let destination = try targetURL(app: app, relative: relative)
            if fm.fileExists(atPath: destination.path) || (try? fm.destinationOfSymbolicLink(atPath: destination.path)) != nil {
                try fm.removeItem(at: destination)
            }
        }
    }
}

/// Downloads a single update payload with progress. Delegate callbacks run on a private serial queue;
/// the closures are invoked from there and the caller hops back to the main actor.
private final class UpdateDownloadClient: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Int64, Int64) -> Void
    private let completion: @Sendable (Result<Void, Error>) -> Void
    private let lock = NSLock()
    private var session: URLSession!
    private var finished = false
    private var lastReportedAt = 0.0

    init(destination: URL, progress: @escaping @Sendable (Int64, Int64) -> Void,
         completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        self.destination = destination
        self.progress = progress
        self.completion = completion
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func start(_ url: URL) {
        session.downloadTask(with: URLRequest(url: url)).resume()
    }

    func cancel() {
        lock.lock()
        let alreadyFinished = finished
        lock.unlock()
        if !alreadyFinished { session.invalidateAndCancel() }
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        session.finishTasksAndInvalidate()
        completion(result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastReportedAt >= 0.1 || totalBytesWritten == totalBytesExpectedToWrite {
            lastReportedAt = now
            progress(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(UpdateFailure("下载更新失败（HTTP \(http.statusCode)）。")))
            return
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: location, to: destination)
            finish(.success(()))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }
}

/// In-app update: prefers a small delta archive for the exact installed build, otherwise downloads
/// the full DMG. Both are verified against the SHA-256 in the signed-off version feed, applied to a
/// cloned bundle next to the installed app, re-signed ad-hoc, then swapped in by a detached helper
/// after this process exits. Any failure leaves the installed app untouched.
@MainActor
final class AppUpdater: ObservableObject {
    enum Mode: Equatable { case delta, full }

    enum Phase: Equatable {
        case idle
        case preparing
        case downloading(progress: Double, received: Int64, total: Int64)
        case verifying
        case applying
        case readyToRelaunch
        case failed(String)
    }

    static let shared = AppUpdater()

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var mode: Mode?
    @Published private(set) var targetTag: String?
    @Published private(set) var lastRelaunchFailure: String?

    private var runTask: Task<Void, Never>?
    private var activeDownload: UpdateDownloadClient?

    private init() {}

    var isBusy: Bool {
        switch phase {
        case .idle, .failed: return false
        default: return true
        }
    }

    var statusSummary: String? {
        switch phase {
        case .idle, .failed: return nil
        case .preparing: return L10n.text("正在准备更新…")
        case .downloading(let progress, _, _): return L10n.format("正在下载更新 {0}%", "\(Int((progress * 100).rounded()))")
        case .verifying: return L10n.text("正在校验更新…")
        case .applying: return L10n.text("正在安装更新…")
        case .readyToRelaunch: return L10n.text("更新已就绪，正在重新启动…")
        }
    }

    /// Delta only when it targets the installed build and is smaller than the full package;
    /// otherwise use the full DMG. `nil` means this feed has no in-app update path (legacy behaviour).
    static func preferredMode(for release: UpdateChecker.AvailableRelease, currentBuild: Int? = nil) -> Mode? {
        let installedBuild = currentBuild ?? UpdateChecker.currentBuild
        let delta = release.delta.flatMap { $0.fromBuild == installedBuild && $0.package.size > 0 ? $0 : nil }
        let full = release.full.flatMap { $0.size > 0 ? $0 : nil }
        if let delta, full == nil || delta.package.size < full!.size { return .delta }
        if full != nil { return .full }
        return nil
    }

    func start(_ release: UpdateChecker.AvailableRelease) {
        guard !isBusy else { return }
        guard release.build > UpdateChecker.currentBuild else { return }
        guard let chosen = Self.preferredMode(for: release) else {
            phase = .failed(L10n.text("当前版本不支持应用内更新，请手动下载安装包。"))
            return
        }
        mode = chosen
        targetTag = release.tag
        phase = .preparing
        runTask = Task { [weak self] in
            await self?.perform(release: release, mode: chosen)
        }
    }

    func cancel() {
        runTask?.cancel()
        activeDownload?.cancel()
        runTask = nil
        activeDownload = nil
        mode = nil
        targetTag = nil
        phase = .idle
    }

    /// Read the helper's swap result from the previous session. Called once when the main window appears.
    func consumeRelaunchResult() {
        let url = Self.resultFileURL()
        guard let data = try? Data(contentsOf: url) else { return }
        try? FileManager.default.removeItem(at: url)
        struct SavedResult: Decodable { let status: String }
        guard let result = try? JSONDecoder().decode(SavedResult.self, from: data) else { return }
        if result.status != "ok" {
            lastRelaunchFailure = L10n.text("上次更新没有完成安装，已保留原版本。请重试或手动下载安装包。")
        }
    }

    func dismissRelaunchFailure() { lastRelaunchFailure = nil }

    // MARK: - Workflow

    private func perform(release: UpdateChecker.AvailableRelease, mode: Mode) async {
        var workspace: URL?
        var handedOff = false
        do {
            let installed = Bundle.main.bundleURL.standardizedFileURL
            let work = try Self.makeWorkspace(nextTo: installed)
            workspace = work
            let staging = work.appendingPathComponent("TalkTuck.app", isDirectory: true)
            try Self.cloneBundle(from: installed, to: staging)
            switch mode {
            case .delta: try await applyDelta(release: release, staging: staging, workspace: work)
            case .full: try await applyFull(release: release, staging: staging, workspace: work)
            }
            phase = .verifying
            let staged = try UpdateFileOperations.bundleVersion(at: staging)
            guard staged.version == release.version, staged.build == release.build else {
                throw UpdateFailure("更新包版本与应用不匹配。")
            }
            phase = .applying
            try await Task.detached(priority: .userInitiated) { try Self.resignAndVerify(staging) }.value
            phase = .readyToRelaunch
            try launchSwapHelper(installed: installed, staging: staging, workspace: work, build: release.build)
            handedOff = true
            try? await Task.sleep(nanoseconds: 500_000_000)
            NSApp.terminate(nil)
            return
        } catch {
            if let workspace, !handedOff { try? FileManager.default.removeItem(at: workspace) }
            self.mode = nil
            let cancelled = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
            if cancelled {
                phase = .idle
            } else {
                phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    nonisolated private static func makeWorkspace(nextTo installed: URL) throws -> URL {
        let parent = installed.deletingLastPathComponent()
        guard !installed.path.contains("/AppTranslocation/") else {
            throw UpdateFailure("应用正在系统隔离目录中运行，请先移到「应用程序」后再更新。")
        }
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateFailure("没有写入应用目录的权限，请手动下载安装包。")
        }
        let workspace = parent.appendingPathComponent(".TalkTuck-update-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        return workspace
    }

    nonisolated private static func cloneBundle(from source: URL, to destination: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        do {
            try runTool("/bin/cp", ["-cR", source.path, destination.path])
        } catch {
            try runTool("/usr/bin/ditto", [source.path, destination.path])
        }
    }

    nonisolated private static func resignAndVerify(_ app: URL) throws {
        try runTool("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        try runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
    }

    @discardableResult
    nonisolated private static func runTool(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        process.waitUntilExit()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            let detail = text.split(separator: "\n").last.map(String.init) ?? ""
            throw UpdateFailure(detail.isEmpty ? "更新文件处理失败。" : detail)
        }
        return text
    }

    /// 依次尝试 feed 给出的候选地址（按地区偏好排序的国内/海外顺序）；只有当前地址下载、大小和 SHA-256 都通过才停止，
    /// 任一地址失败会清理半成品并自动回退下一个来源，全部失败才把最后一次错误交给 UI。
    private func download(_ package: UpdateChecker.AvailableRelease.Package, to destination: URL) async throws {
        var lastError: Error?
        for url in package.urls {
            do {
                try await downloadOnce(from: url, package: package, to: destination)
                phase = .verifying
                let attributes = try? FileManager.default.attributesOfItem(atPath: destination.path)
                let actualSize = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
                guard actualSize == package.size else {
                    throw UpdateFailure("更新包大小校验失败，请重试。")
                }
                let expectedHash = package.sha256.lowercased()
                try await Task.detached(priority: .userInitiated) {
                    let hash = try UpdateFileOperations.sha256Hex(of: destination)
                    guard hash == expectedHash else { throw UpdateFailure("更新包校验失败，请重试。") }
                }.value
                return
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw error
                }
                lastError = error
                try? FileManager.default.removeItem(at: destination)
            }
        }
        throw lastError ?? UpdateFailure("没有可用的下载地址。")
    }

    private func downloadOnce(from url: URL, package: UpdateChecker.AvailableRelease.Package, to destination: URL) async throws {
        let total = package.size
        defer { activeDownload = nil }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let client = UpdateDownloadClient(destination: destination, progress: { [weak self] received, expected in
                    Task { @MainActor in
                        guard let self, self.isBusy else { return }
                        let denominator = expected > 0 ? expected : total
                        let fraction = denominator > 0 ? min(1, Double(received) / Double(denominator)) : 0
                        self.phase = .downloading(progress: fraction, received: received, total: denominator)
                    }
                }, completion: { result in
                    continuation.resume(with: result)
                })
                self.activeDownload = client
                client.start(url)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.activeDownload?.cancel() }
        }
    }

    private func applyDelta(release: UpdateChecker.AvailableRelease, staging: URL, workspace: URL) async throws {
        guard let delta = release.delta else { throw UpdateFailure("缺少增量更新信息。") }
        let archive = workspace.appendingPathComponent("delta.zip")
        try await download(delta.package, to: archive)
        let extracted = workspace.appendingPathComponent("extracted", isDirectory: true)
        try Self.runTool("/usr/bin/ditto", ["-x", "-k", archive.path, extracted.path])
        let manifestData = try Data(contentsOf: extracted.appendingPathComponent("delta.json"))
        let manifest = try JSONDecoder().decode(UpdateDeltaManifest.self, from: manifestData)
        try UpdateFileOperations.applyDelta(manifest, extracted: extracted, to: staging,
                                            expectedBuild: release.build, currentBuild: UpdateChecker.currentBuild)
        try? FileManager.default.removeItem(at: archive)
        try? FileManager.default.removeItem(at: extracted)
    }

    private func applyFull(release: UpdateChecker.AvailableRelease, staging: URL, workspace: URL) async throws {
        guard let full = release.full else { throw UpdateFailure("缺少完整更新信息。") }
        let image = workspace.appendingPathComponent("update.dmg")
        try await download(full, to: image)
        let mount = workspace.appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try Self.runTool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, image.path])
        defer { _ = try? Self.runTool("/usr/bin/hdiutil", ["detach", mount.path]) }
        let sourceApp = mount.appendingPathComponent("TalkTuck.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: sourceApp.path) else {
            throw UpdateFailure("更新包内没有找到 TalkTuck 应用。")
        }
        try Self.runTool("/usr/bin/ditto", [sourceApp.path, staging.path])
    }

    // MARK: - Swap helper

    nonisolated private static func supportDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TalkTuck", isDirectory: true)
            .appendingPathComponent("Update", isDirectory: true)
    }

    nonisolated private static func resultFileURL() -> URL {
        supportDirectory().appendingPathComponent("last-result.json")
    }

    private func launchSwapHelper(installed: URL, staging: URL, workspace: URL, build: Int) throws {
        let fm = FileManager.default
        let support = Self.supportDirectory()
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        let resultURL = Self.resultFileURL()
        let logURL = support.appendingPathComponent("last-update.log")
        try? fm.removeItem(at: resultURL)
        let backup = installed.deletingLastPathComponent().appendingPathComponent(".TalkTuck-\(UpdateChecker.currentBuild)-replaced.app")
        let helperURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("talktuck-update-\(UUID().uuidString.prefix(8)).sh")
        let script = """
        #!/bin/sh
        pid="$1"; old="$2"; new="$3"; backup="$4"; work="$5"; result="$6"; log="$7"; build="$8"
        i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 1200 ]; do
          sleep 0.1
          i=$((i+1))
        done
        if kill -0 "$pid" 2>/dev/null; then
          printf '{"status":"failed","toBuild":%s,"message":"timeout"}\\n' "$build" > "$result"
          exit 1
        fi
        rm -rf "$backup" >>"$log" 2>&1
        if mv "$old" "$backup" >>"$log" 2>&1 && mv "$new" "$old" >>"$log" 2>&1; then
          xattr -dr com.apple.quarantine "$old" >>"$log" 2>&1 || true
          printf '{"status":"ok","toBuild":%s}\\n' "$build" > "$result"
          rm -rf "$work"
          open "$old"
        else
          if [ ! -d "$old" ] && [ -d "$backup" ]; then mv "$backup" "$old"; fi
          printf '{"status":"failed","toBuild":%s,"message":"replace failed"}\\n' "$build" > "$result"
          open "$old"
        fi
        rm -f "$0"
        """
        try script.write(to: helperURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperURL.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [helperURL.path, String(ProcessInfo.processInfo.processIdentifier), installed.path, staging.path,
                             backup.path, workspace.path, resultURL.path, logURL.path, String(build)]
        try process.run()
    }
}
