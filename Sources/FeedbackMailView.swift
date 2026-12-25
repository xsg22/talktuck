import SwiftUI
import AppKit
import UniformTypeIdentifiers
import OSLog

struct FeedbackMailView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var appLanguage = AppLanguage.shared
    /// 内嵌在主窗口右侧面板时：不带外框和「关闭」按钮，内容更舒展。
    var embedded = false
    @State private var message = ""
    @State private var includeLogs = true
    @State private var images: [URL] = []
    @State private var error: String?
    @State private var sharingService: NSSharingService?

    var body: some View {
        Group {
            if embedded {
                // 内嵌页：标题 + 一张与设置页同语言的表单卡，阅读宽度收在 820pt 内并左对齐，
                // 提交按钮跟随表单内容，不再被 Spacer 推到整页最右侧。
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(L10n.text("意见反馈")).font(.system(size: 23, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                        Text(L10n.text("描述遇到的问题，可附上截图和客户端日志，通过邮件发送。"))
                            .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                    }
                    TalkTuckCard(spacing: 14) {
                        fields
                        HStack(spacing: 12) {
                            Button(L10n.text("打开邮件")) { openMail() }
                                .buttonStyle(TalkTuckPrimaryButtonStyle())
                                .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Spacer(minLength: 0)
                        }.padding(.top, 2)
                    }
                    .frame(maxWidth: 820, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L10n.text("意见反馈")).font(.system(size: 22, weight: .semibold))
                    fields
                    HStack(spacing: 12) {
                        Button(L10n.text("关闭")) { dismiss() }
                        Spacer()
                        Button(L10n.text("打开邮件")) { openMail() }
                            .buttonStyle(TalkTuckPrimaryButtonStyle())
                            .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }.padding(.top, 4)
                }
                .padding(24)
                .frame(width: 540, alignment: .leading)
            }
        }
        .font(AppTypography.body)
        .buttonStyle(TalkTuckSecondaryButtonStyle())
        .tint(TalkTuckTheme.accent)
        .accessibilityIdentifier("feedback-form")
    }

    @ViewBuilder private var fields: some View {
        Text(L10n.text("问题描述")).font(.system(size: 14, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
        TextEditor(text: $message)
            .font(.system(size: 14))
            .scrollContentBackground(.hidden)
            .padding(12)
            .frame(height: embedded ? 200 : 120)
            .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
            .accessibilityIdentifier("feedback-description")
        HStack(spacing: 12) {
            Button(L10n.text("选择图片")) { selectImages() }
            Text(L10n.format("已选择 {0} 张图片", String(images.count))).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
            if !images.isEmpty { Button(L10n.text("清除")) { images = [] } }
        }
        VStack(alignment: .leading, spacing: 6) {
            Toggle(L10n.text("附带客户端日志"), isOn: $includeLogs).toggleStyle(.checkbox)
                .font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.ink)
            if includeLogs { Text(L10n.text("附带最近 24 小时内保留的脱敏诊断，可能不完整；不包含录音或逐字稿。")) .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted) }
        }
        if let error { Text(error).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.recording).fixedSize(horizontal: false, vertical: true) }
    }
    private func selectImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]; panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { images = panel.urls }
    }
    private func openMail() {
        do {
            guard images.count <= 3 else { error = L10n.text("最多选择 3 张图片。"); return }
            for image in images {
                guard let size = try image.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 8_000_000 else { error = L10n.text("每张图片不能超过 8 MB。"); return }
            }
            var items: [Any] = [message]
            items.append(contentsOf: images)
            if includeLogs {
                let store = try OSLogStore(scope: .currentProcessIdentifier)
                let position = store.position(date: Date().addingTimeInterval(-24 * 3600))
                let entries = try store.getEntries(at: position).compactMap { $0 as? OSLogEntryLog }.filter { $0.subsystem == (Bundle.main.bundleIdentifier ?? "com.xsg.talktuck") && $0.category == "audio-import" }
                let lines = entries.map { "\($0.date) [\($0.subsystem)] [\($0.category)] [\(String(describing: $0.level))] \($0.composedMessage)" }
                let header = "TalkTuck macOS \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") · \(ProcessInfo.processInfo.operatingSystemVersionString)\nScope: filtered import-queue current-process unified logs from the last 24 hours; earlier processes are not included. Redacted persistent events and worker summaries are in accompanying JSONL files.\n"
                let data = Data((header + (lines.isEmpty ? "No application log entries available.\n" : lines.joined(separator: "\n"))).utf8)
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("talktuck-feedback-\(UUID().uuidString).log")
                try data.write(to: file, options: [.atomic, .completeFileProtectionUnlessOpen]); items.append(file)
                let eventsFile = FileManager.default.temporaryDirectory.appendingPathComponent("talktuck-events-\(UUID().uuidString).jsonl")
                QueueDiagnostics.shared.flush()
                try FeedbackDiagnostics.shared.safeSnapshot().write(to: eventsFile, options: [.atomic, .completeFileProtectionUnlessOpen]); items.append(eventsFile)
                let workerFile = FileManager.default.temporaryDirectory.appendingPathComponent("talktuck-workers-\(UUID().uuidString).jsonl")
                try FeedbackDiagnostics.workers.safeSnapshot().write(to: workerFile, options: [.atomic, .completeFileProtectionUnlessOpen]); items.append(workerFile)
            }
            guard let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: items) else {
                error = L10n.text("无法打开邮件，请配置邮件应用后重试；反馈内容仍会保留。收件人：xsgnzb1@gmail.com")
                return
            }
            service.recipients = ["xsgnzb1@gmail.com"]; service.subject = L10n.text("TalkTuck 意见反馈 (Mac)")
            sharingService = service; error = nil; service.perform(withItems: items)
        } catch { self.error = L10n.text("图片或客户端日志准备失败，请重试，或取消勾选日志后发送。") }
    }
}
