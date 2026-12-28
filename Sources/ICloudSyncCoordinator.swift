import Foundation
import Combine

/// 把 iCloud 文件夹双向同步接到 macOS App：
/// - 启动（`AppState.startICloudSync()`）时挂到 `MeetingLibrary`，监听 `didChange` 与设置变化并防抖触发同步；
/// - App 激活时立即检查一次；前台期间每 45 秒轮询一次，接住 iPhone 写入 iCloud Drive 后的新文件；
/// - 同步进行中屏蔽自己写入引发的 `didChange`，结束后有用户新改动再补跑一轮。
@MainActor final class ICloudSyncCoordinator: ObservableObject {
    static let shared = ICloudSyncCoordinator()

    private enum Keys {
        static let enabled = "icloudSync.enabled"
        static let folderPath = "icloudSync.folderPath"
        static let lastErrorCode = "icloudSync.lastErrorCode"
        static let lastSyncedAt = "icloudSync.lastSyncedAt"
    }

    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var lastErrorCode: String?
    @Published private(set) var isSyncing = false

    private final class Session {
        let folderPath: String
        let ledger: CloudSyncLedger
        let localStore: MacCloudSyncLocalStore
        let transport: CloudSyncVaultTransport
        let engine: CloudSyncEngine

        init(folderPath: String, ledger: CloudSyncLedger, localStore: MacCloudSyncLocalStore,
             transport: CloudSyncVaultTransport, engine: CloudSyncEngine) {
            self.folderPath = folderPath
            self.ledger = ledger
            self.localStore = localStore
            self.transport = transport
            self.engine = engine
        }
    }

    private var library: MeetingLibrary?
    private var storageRoot: URL?
    private var defaults: UserDefaults = .standard
    private var session: Session?
    private var isActive = true
    private var suppressChanges = false
    private var pendingChange = false
    private var debounce: Task<Void, Never>?
    private var timer: Timer?
    private var defaultsObserver: NSObjectProtocol?
    private var lastConfigSignature: String?
    private var started = false

    // MARK: - 挂载

    func attach(library: MeetingLibrary, storageRoot: URL, defaults: UserDefaults = .standard) {
        self.library = library
        self.storageRoot = storageRoot
        self.defaults = defaults
        if let timestamp = defaults.object(forKey: Keys.lastSyncedAt) as? Double, timestamp > 0 {
            lastSyncedAt = Date(timeIntervalSince1970: timestamp)
        }
        guard !started else { return }
        started = true
        lastConfigSignature = configSignature()
        library.didChange = { [weak self] in
            self?.libraryDidChange()
        }
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.defaultsMayHaveChanged() }
        }
        let polling = Timer(timeInterval: 45, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncIfNeeded() }
        }
        timer = polling
        RunLoop.main.add(polling, forMode: .common)
        scheduleSync(after: 1.5)
    }

    func setActive(_ active: Bool) {
        isActive = active
        if active { scheduleSync(after: 0.5) } else { cancelDebounce() }
    }

    /// 立即检查一次（供调试或后续「立即同步」按钮调用）。
    func syncNow() async {
        await syncIfNeeded()
    }

    // MARK: - 触发

    private func libraryDidChange() {
        if suppressChanges {
            pendingChange = true
            return
        }
        scheduleSync(after: 4.0)
    }

    private func configSignature() -> String {
        let enabled = defaults.bool(forKey: Keys.enabled)
        let path = (defaults.string(forKey: Keys.folderPath) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (enabled ? "1" : "0") + "|" + path
    }

    private func defaultsMayHaveChanged() {
        let signature = configSignature()
        guard signature != lastConfigSignature else { return }
        lastConfigSignature = signature
        if !defaults.bool(forKey: Keys.enabled) {
            cancelDebounce()
            updateError(nil)
            return
        }
        scheduleSync(after: 0.5)
    }

    private func cancelDebounce() {
        debounce?.cancel()
        debounce = nil
    }

    private func scheduleSync(after seconds: TimeInterval) {
        guard defaults.bool(forKey: Keys.enabled) else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.syncIfNeeded()
        }
    }

    private func syncIfNeeded() async {
        guard !isSyncing, isActive, let library, let storageRoot else { return }
        guard defaults.bool(forKey: Keys.enabled) else { return }
        let rawPath = (defaults.string(forKey: Keys.folderPath) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let folderURL: URL
        if rawPath.isEmpty {
            guard Self.iCloudDriveDirectoryExists else {
                updateError("icloud_unavailable")
                return
            }
            folderURL = Self.defaultFolderURL
        } else {
            let expanded = (rawPath as NSString).expandingTildeInPath
            folderURL = URL(fileURLWithPath: expanded, isDirectory: true)
        }
        let active = session(for: folderURL, storageRoot: storageRoot, library: library)
        isSyncing = true
        suppressChanges = true
        defer {
            isSyncing = false
            suppressChanges = false
            if pendingChange {
                pendingChange = false
                scheduleSync(after: 1.5)
            }
        }
        do {
            // iCloud 与 Wi‑Fi 局域网通道共用本地库和 local-state.json，同一时间只允许一轮引擎改本地库。
            // 删除墓碑不按单通道账本清理：另一条通道可能还没把这次删除同步给对端。
            let report = try await CloudSyncRunGate.shared.run { try await active.engine.sync() }
            let issue = await CloudSyncICloudHealth.issueAsync(at: folderURL)
            if let issue {
                // 本地已写入，但 iCloud 上传失败（常见于储存空间已满）；不能当作同步成功。
                updateError(issue.code)
                scheduleUploadHealthCheck(folderURL: folderURL)
                if report.deferred > 0 { scheduleSync(after: 30) }
                return
            }
            if report.deferred > 0 {
                // 本机有录音正在录制/转写/合并：本轮已同步其他实体，不记成功时间，稍后自动重试。
                updateError(nil)
                scheduleSync(after: 30)
                scheduleUploadHealthCheck(folderURL: folderURL)
                return
            }
            markSynced()
            updateError(nil)
            // 上传错误由系统异步写入，稍后再复查一次，接住延迟出现的空间满提示。
            scheduleUploadHealthCheck(folderURL: folderURL)
        } catch {
            let code = CloudSyncError.code(for: error)
            if code == CloudSyncError.downloadPendingCode {
                // iCloud 占位文件仍在下载：不是失败，也不记成功时间，稍后自动续跑。
                scheduleSync(after: 15)
            } else {
                updateError(code)
            }
        }
    }

    private func updateError(_ code: String?) {
        if lastErrorCode != code { lastErrorCode = code }
        if let code {
            if defaults.string(forKey: Keys.lastErrorCode) != code { defaults.set(code, forKey: Keys.lastErrorCode) }
        } else if defaults.object(forKey: Keys.lastErrorCode) != nil {
            defaults.removeObject(forKey: Keys.lastErrorCode)
        }
    }

    /// iCloud 上传错误是系统异步回写的；同步结束几秒后再检查一次。
    private func scheduleUploadHealthCheck(folderURL: URL) {
        let path = folderURL.standardizedFileURL.path
        for delay in [4.0, 15.0] {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, self.defaults.bool(forKey: Keys.enabled), self.session?.folderPath == path else { return }
                let issue = await CloudSyncICloudHealth.issueAsync(at: folderURL)
                if let issue {
                    if self.lastErrorCode != issue.code { self.updateError(issue.code) }
                } else if self.lastErrorCode == CloudSyncICloudIssue.storageFull.code || self.lastErrorCode == CloudSyncICloudIssue.uploadFailed.code {
                    // 清理空间后系统重新上传成功；延后复查确认无错误后清除旧提示并记下成功时间。
                    self.markSynced()
                    self.updateError(nil)
                }
            }
        }
    }

    private func markSynced(_ date: Date = Date()) {
        lastSyncedAt = date
        defaults.set(date.timeIntervalSince1970, forKey: Keys.lastSyncedAt)
    }

    private func session(for folderURL: URL, storageRoot: URL, library: MeetingLibrary) -> Session {
        let path = folderURL.standardizedFileURL.path
        if let session, session.folderPath == path { return session }
        let directory = storageRoot.appendingPathComponent("CloudSync", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        CloudSyncLocalFile.excludeFromBackup(directory)
        let scope = "icloud-vault:" + path
        let stateStore = CloudSyncLocalStateStore.shared(directory: directory)
        let ledger = CloudSyncLedger(directory: directory, scope: scope)
        let transport = CloudSyncVaultTransport(configuration: .init(
            root: folderURL, createIfMissing: true, migrateLegacyLayout: false))
        let localStore = MacCloudSyncLocalStore(library: library, stateStore: stateStore)
        let engine = CloudSyncEngine(transport: transport, store: localStore, ledger: ledger)
        let created = Session(folderPath: path, ledger: ledger, localStore: localStore, transport: transport, engine: engine)
        session = created
        return created
    }

    /// iCloud 云盘总目录存在才认为本机已开启 iCloud 云盘。
    static var iCloudDriveDirectoryExists: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: iCloudDriveURL.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    static var iCloudDriveURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    /// 与 iPhone 的 iCloud 云盘/TalkTuck 对应的本机目录：~/Library/Mobile Documents/iCloud~com~talktuck~app/Documents
    static var defaultFolderURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/iCloud~com~talktuck~app/Documents", isDirectory: true)
    }
}