import SwiftUI
import AppKit

/// macOS 端「iCloud 同步」设置：默认使用 App 自己的 iCloud 云盘容器目录（与 iPhone 的 iCloud 云盘/TalkTuck 是同一个文件夹），
/// 打开开关即可同步；也保留自定义其他文件夹的可选项。页面只保留开关、状态和文件夹设置。
/// 偏好键与 iPhone 端 `ICloudSyncSettings` 保持一致：icloudSync.enabled / icloudSync.folderPath。
struct ICloudSyncSettingsSection: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject private var coordinator = ICloudSyncCoordinator.shared
    @AppStorage("icloudSync.enabled") private var isEnabled = false
    @AppStorage("icloudSync.folderPath") private var folderPath = ""
    @AppStorage("icloudSync.lastErrorCode") private var lastErrorCode = ""
    @State private var folderState: FolderState = .unknown
    @State private var showGuide = false

    private enum FolderState { case unknown, accessible, missing, notDirectory, iCloudUnavailable, storageFull, uploadFailed }

    var body: some View {
        TalkTuckPageHeader(title: L10n.text("iCloud 同步"), subtitle: L10n.text("默认使用 iCloud 云盘/TalkTuck，与 iPhone 自动双向同步和相互备份。")) { EmptyView() }
        TalkTuckCard(spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("开启 iCloud 同步")).font(AppTypography.heading)
                    Text(statusText)
                        .font(AppTypography.secondary)
                        .foregroundStyle(statusIsWarning ? TalkTuckTheme.warning : TalkTuckTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("icloud-sync-status")
                    if let detail = statusDetail {
                        Text(detail)
                            .font(AppTypography.secondary)
                            .foregroundStyle(statusIsWarning ? TalkTuckTheme.warning : TalkTuckTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if isEnabled, coordinator.isSyncing || coordinator.lastSyncedAt != nil {
                        HStack(spacing: 6) {
                            if coordinator.isSyncing {
                                ProgressView().controlSize(.mini)
                                Text(L10n.text("正在同步…"))
                            } else if let date = coordinator.lastSyncedAt {
                                Image(systemName: "clock").font(.system(size: 11))
                                Text(L10n.format("上次同步：{0}", date.formatted(date: .abbreviated, time: .shortened)))
                            }
                        }
                        .font(AppTypography.secondary)
                        .foregroundStyle(TalkTuckTheme.muted)
                        .accessibilityIdentifier("icloud-sync-last-synced")
                    }
                    if isEnabled, statusIsWarning {
                        Button(L10n.text("立即同步")) {
                            Task {
                                await ICloudSyncCoordinator.shared.syncNow()
                                refreshFolderState()
                            }
                        }
                        .disabled(coordinator.isSyncing)
                        .accessibilityIdentifier("icloud-sync-retry")
                    }
                }
                Spacer(minLength: 12)
                Toggle("", isOn: $isEnabled)
                    .labelsHidden().toggleStyle(.switch).tint(TalkTuckTheme.positive)
                    .accessibilityLabel(L10n.text("开启 iCloud 同步"))
                    .accessibilityIdentifier("icloud-sync-enabled")
            }
            Divider().overlay(TalkTuckTheme.border)
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("同步文件夹")).font(.system(size: 12, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
                TextField("", text: $folderPath, prompt: Text(L10n.text("留空使用 iCloud 云盘/TalkTuck")))
                    .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.ink)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                    .accessibilityLabel(L10n.text("iCloud 文件夹地址"))
                    .accessibilityIdentifier("icloud-sync-folder-path")
                HStack(spacing: 10) {
                    Button(L10n.text("更换文件夹…")) { chooseFolder() }
                        .accessibilityIdentifier("icloud-sync-choose-folder")
                    if !trimmedPath.isEmpty {
                        Button(L10n.text("恢复默认文件夹")) { folderPath = ""; refreshFolderState() }
                            .accessibilityIdentifier("icloud-sync-default-folder")
                    }
                }
                Text(L10n.text("留空使用 iCloud 云盘/TalkTuck；只有更换为其他文件夹时，两端才需要指向同一个文件夹。"))
                    .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        TalkTuckCard(quiet: true, spacing: 10) {
            Text(L10n.text("同步内容：录音音频、标题、转写、AI 总结和照片。"))
                .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.ink.opacity(0.86)).fixedSize(horizontal: false, vertical: true)
            Text(L10n.text("打开开关后两端自动双向备份；修改会先合并再写回，一边修改、另一边删除时会保留修改过的那份。"))
                .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            Button {
                showGuide = true
            } label: {
                Label(L10n.text("查看使用教学"), systemImage: "book")
            }
            .accessibilityIdentifier("icloud-sync-guide")
        }
        .sheet(isPresented: $showGuide) { ICloudSyncGuideSheet() }
        .task { refreshFolderState() }
        .onChange(of: folderPath) { _, _ in refreshFolderState() }
        .onChange(of: isEnabled) { _, enabled in
            if enabled { UsageAnalytics.shared.record("feature_use", ["feature": "icloud_sync"]) }
        }
    }

    // MARK: - 状态

    private var trimmedPath: String { folderPath.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var expandedFolderURL: URL? {
        guard !trimmedPath.isEmpty else { return nil }
        return URL(fileURLWithPath: (trimmedPath as NSString).expandingTildeInPath, isDirectory: true)
    }

    private var usesDefaultFolder: Bool { trimmedPath.isEmpty }

    /// 协调器检测到空间满/上传失败时优先显示它记录的错误；否则使用文件夹检查结果。
    private var displayState: FolderState {
        if isEnabled {
            if lastErrorCode == CloudSyncICloudIssue.storageFull.code { return .storageFull }
            if lastErrorCode == CloudSyncICloudIssue.uploadFailed.code { return .uploadFailed }
        }
        return folderState
    }

    private var statusText: String {
        guard isEnabled else { return L10n.text("iCloud 同步已关闭") }
        switch displayState {
        case .storageFull: return L10n.text("iCloud 存储空间已满")
        case .uploadFailed: return L10n.text("iCloud 上传失败")
        case .iCloudUnavailable: return L10n.text("无法访问 iCloud 云盘")
        case .notDirectory: return L10n.text("文件夹不可用")
        case .missing:
            return usesDefaultFolder ? L10n.text("iCloud 同步已开启") : L10n.text("文件夹尚不存在，开启后会自动创建")
        case .accessible, .unknown: return L10n.text("iCloud 同步已开启")
        }
    }

    private var statusDetail: String? {
        guard isEnabled else { return nil }
        switch displayState {
        case .storageFull: return L10n.text("请清理 iCloud 存储空间或升级储存方案后再试。")
        case .uploadFailed: return L10n.text("请检查 iCloud 登录、网络和储存空间后重试。")
        case .iCloudUnavailable: return L10n.text("请确认已登录 iCloud 并开启 iCloud 云盘。")
        case .notDirectory: return L10n.text("这个地址指向的是文件，不是文件夹。")
        case .accessible, .missing, .unknown: return nil
        }
    }

    private var statusIsWarning: Bool {
        guard isEnabled else { return false }
        switch displayState {
        case .storageFull, .uploadFailed, .iCloudUnavailable, .notDirectory: return true
        case .accessible, .missing, .unknown: return false
        }
    }

    private func refreshFolderState() {
        let url: URL
        let base: FolderState
        if let custom = expandedFolderURL {
            url = custom
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                base = isDirectory.boolValue ? .accessible : .notDirectory
            } else {
                base = .missing
            }
        } else {
            guard Self.iCloudDriveDirectoryExists else {
                folderState = .iCloudUnavailable
                return
            }
            url = Self.defaultFolderURL
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                base = isDirectory.boolValue ? .accessible : .notDirectory
            } else {
                base = .missing
            }
        }
        folderState = base
        guard base == .accessible else { return }
        let expected = url.standardizedFileURL.path
        Task {
            let issue = await CloudSyncICloudHealth.issueAsync(at: url)
            await MainActor.run {
                let current = (expandedFolderURL ?? Self.defaultFolderURL).standardizedFileURL.path
                guard current == expected else { return }
                if let issue {
                    folderState = issue == .storageFull ? .storageFull : .uploadFailed
                } else {
                    if folderState == .storageFull || folderState == .uploadFailed { folderState = base }
                    if lastErrorCode == CloudSyncICloudIssue.storageFull.code || lastErrorCode == CloudSyncICloudIssue.uploadFailed.code {
                        lastErrorCode = ""
                    }
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let url = expandedFolderURL, FileManager.default.fileExists(atPath: url.path) {
            panel.directoryURL = url
        } else if FileManager.default.fileExists(atPath: Self.defaultFolderURL.deletingLastPathComponent().path) {
            panel.directoryURL = Self.defaultFolderURL
        } else if FileManager.default.fileExists(atPath: Self.iCloudDriveURL.path) {
            panel.directoryURL = Self.iCloudDriveURL
        }
        if panel.runModal() == .OK, let url = panel.url {
            folderPath = (url.path as NSString).abbreviatingWithTildeInPath
            refreshFolderState()
        }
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

    /// iCloud 云盘总目录存在才认为本机已开启 iCloud 云盘。
    static var iCloudDriveDirectoryExists: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: iCloudDriveURL.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}


/// macOS 端「iCloud 同步使用教学」：与 iPhone 对应的图示、步骤与默认文件夹说明。
private struct ICloudSyncGuideSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center) {
                Text(L10n.text("iCloud 同步使用教学"))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(TalkTuckTheme.ink)
                Spacer()
                Button(L10n.text("关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    flowDiagram
                    VStack(alignment: .leading, spacing: 14) {
                        step(1, title: L10n.text("确认 iCloud 云盘已开启"),
                             detail: L10n.text("在系统「设置 → Apple ID → iCloud」里打开「iCloud 云盘」，并确认 iCloud 空间充足。"))
                        step(2, title: L10n.text("打开 iCloud 同步"),
                             detail: L10n.text("回到这里打开开关，默认使用 iCloud 云盘/TalkTuck，不需要选择文件夹。"))
                        step(3, title: L10n.text("在 Mac 上打开 TalkTuck"),
                             detail: L10n.text("Mac 端同样打开 iCloud 同步并留空文件夹地址，就会同步同一份内容。"))
                        step(4, title: L10n.text("需要时更换文件夹"),
                             detail: L10n.text("点「更换文件夹…」选择其他 iCloud 云盘文件夹；iPhone 和 Mac 需要指向同一个文件夹。"))
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(24)
        .frame(width: 560, height: 500)
        .background(TalkTuckTheme.surface)
    }

    private var flowDiagram: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                deviceBadge(icon: "iphone", title: "iPhone")
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(TalkTuckTheme.muted)
                    .accessibilityHidden(true)
                VStack(spacing: 4) {
                    Image(systemName: "icloud.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(TalkTuckTheme.ink)
                    Text(L10n.text("iCloud 云盘/TalkTuck"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TalkTuckTheme.ink)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(TalkTuckTheme.muted)
                    .accessibilityHidden(true)
                deviceBadge(icon: "laptopcomputer", title: "Mac")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
            Text(L10n.text("开启后，两端的录音和文字会自动双向同步。"))
                .font(AppTypography.secondary)
                .foregroundStyle(TalkTuckTheme.muted)
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)
        }
    }

    private func deviceBadge(icon: String, title: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(TalkTuckTheme.ink)
            Text(verbatim: title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(TalkTuckTheme.ink)
        }
        .frame(maxWidth: .infinity)
    }

    private func step(_ number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(TalkTuckTheme.ink)
                .frame(width: 24, height: 24)
                .background(TalkTuckTheme.quiet, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(TalkTuckTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(AppTypography.secondary)
                    .foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
