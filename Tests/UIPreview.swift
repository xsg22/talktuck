import SwiftUI
import AppKit
import AVFoundation
import CryptoKit
@main struct PreviewApp: App {
    @StateObject private var state: AppState
    private let coldState: AppState
    @State private var modelPreview: String?
    @State private var page = 45
    @State private var presented = 0
    private let envPage = Int(ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_PAGE"] ?? "")
    private let envSection = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_SECTION"]
    private let envUtility = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_UTILITY"] ?? ""
    private let envSettingsSection = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_SETTINGS_SECTION"] ?? "recording"
    /// 预览「有数据的概览」：TALKTUCK_PREVIEW_WARM_OVERVIEW=1 时 01 页用已种入演示录音的状态。
    private let envWarmOverview = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_WARM_OVERVIEW"] == "1"
    private let envModelTab = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_MODEL_TAB"] ?? "local"
    /// 预览连接器页内的分节：TALKTUCK_PREVIEW_CONNECTOR_TAB=access|export。
    private let envConnectorTab = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_CONNECTOR_TAB"] ?? "access"
    /// 预览每日回顾页：TALKTUCK_PREVIEW_REVIEW=1。
    private let envReview = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_REVIEW"] == "1"
    /// 指定预览窗口尺寸（验收窄窗/宽屏自适应）：TALKTUCK_PREVIEW_SIZE=1040x760。
    private let envSize: CGSize = {
        let parts = (ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_SIZE"] ?? "").lowercased().split(separator: "x")
        guard parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]) else { return CGSize(width: 1440, height: 900) }
        return CGSize(width: w, height: h)
    }()
    private var mainState: AppState { page == 1 && !envWarmOverview ? coldState : state }
    private var mainFilter: String { envSection ?? (page == 1 ? "概览" : page == 3 ? "收藏" : page == 5 ? "回收站" : "全部") }
    private var envAppearance: ColorScheme? {
        switch ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_APPEARANCE"] {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
    }
    private let mini: MiniRecordingController
    private let autoPrompt: AutoRecordPromptController
    private let demoID: UUID
    private let recoveryID: UUID
    private let removedID: UUID
    /// 预览「自动录制 + 腾讯会议」完整效果用的示例录音（仅在 TALKTUCK_PREVIEW_AUTORECORD_DEMO=1 时种入并选中）。
    private let autoDemoID: UUID
    private var previewRecordID: UUID {
        if ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_AUTORECORD_DEMO"] == "1" { return autoDemoID }
        return ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_RECORD"] == "audio-removed" ? removedID : demoID
    }
    private let previewRoot: URL
    private let pages = PreviewPage.load()
    init() {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("talktuck-ui-preview-" + UUID().uuidString)
        previewRoot = root
        let library = try! MeetingLibrary(root: root)
        let demoID = UUID(); self.demoID = demoID
        let recoveryID = UUID(); self.recoveryID = recoveryID
        let removedID = UUID(); self.removedID = removedID
        let autoDemoID = UUID(); self.autoDemoID = autoDemoID
        if (try? library.list().isEmpty) == true {
            let paragraphs = [
                "大家好，我们开始今天的产品周会。主要讨论三个议题：上周进展、下个迭代的重点，以及用户反馈的处理情况。",
                "我先同步一下设计侧的进展。新版首页的视觉方案已经完成评审，目前正在进行细节设计，预计本周五可以交付给开发。",
                "后端这边，用户体系的重构已经完成 80%，预计下周可以进入测试。另外，我们已经检查了数据迁移的方案。",
                "好的。接下来看看用户反馈的情况，重点关注离线使用和文件管理的体验。"
            ]
            var record = MeetingRecord(id: demoID, title: "产品周会", text: paragraphs.joined(separator: "\n"), duration: 1234, status: .completed)
            record.summary = "<h2>产品周会：确认设计交付与离线体验</h2><p>本次产品周会同步了设计、开发和用户反馈的进展。</p><p>团队确认新版首页方案，本周完成交付；下个迭代将重点优化离线使用和文件管理体验。</p><ul><li>新版首页方案已通过评审</li><li>用户体系重构完成 80%</li></ul>"
            // 预览 AI 总结页：与从 iPhone 同步过来的结构化总结（信息图 + 脑图 + 正文）同构。
            record.summaryModel = "deepseek-flash"; record.summarySource = "direct"; record.transcriptOrigin = .remote
            record.visualSummary = VisualSummary(
                template: .brief,
                title: "产品周会：确认设计交付与离线体验",
                meta: "产品周会 · 4 位发言人 · 20 分钟",
                coverLead: "新版首页方案已完成评审，本周五交付开发；下个迭代优先优化离线使用和文件管理体验。",
                lead: "本次产品周会同步了设计、开发和用户反馈三方面的进展，并明确了下一阶段的交付节点。",
                stats: [
                    VisualStat(id: 0, value: "80%", label: "用户体系重构", note: "下周进入测试"),
                    VisualStat(id: 1, value: "周五", label: "首页设计交付", note: "视觉方案已评审"),
                    VisualStat(id: 2, value: "3 项", label: "用户反馈重点", note: "离线与文件管理")
                ],
                coverLines: ["新版首页方案通过评审，周五交付", "用户体系重构完成 80%，下周测试", "下个迭代聚焦离线体验与文件管理"],
                coverBlocks: [
                    VisualCoverBlock(id: 0, title: "设计进展", items: ["新版首页视觉方案完成评审", "细节设计本周五交付开发"]),
                    VisualCoverBlock(id: 1, title: "开发进展", items: ["用户体系重构完成 80%，下周进入测试", "数据迁移方案已检查"]),
                    VisualCoverBlock(id: 2, title: "用户反馈", items: ["重点关注离线使用", "文件管理体验待优化"])
                ],
                sections: [
                    VisualSection(id: 0, kind: .callout, title: "风险与待确认", items: [
                        VisualItem(id: 0, title: "交付时间偏紧", text: "设计细节若周五未能交付，将影响下周开发联调。", meta: nil, detail: "建议周三前完成一次中期走查。")
                    ]),
                    VisualSection(id: 1, kind: .numbered, title: "会议结论", items: [
                        VisualItem(id: 0, title: "新版首页按计划交付", text: "视觉方案已通过评审，本周五向开发交付细节设计。", meta: "设计组", detail: nil),
                        VisualItem(id: 1, title: "用户体系下周进入测试", text: "重构已完成 80%，数据迁移方案已检查完毕。", meta: "后端", detail: nil),
                        VisualItem(id: 2, title: "下个迭代聚焦离线体验", text: "结合用户反馈，优先优化离线使用与文件管理。", meta: "产品组", detail: nil)
                    ]),
                    VisualSection(id: 2, kind: .checks, title: "行动项", items: [
                        VisualItem(id: 0, title: "完成首页细节设计交付", text: "本周五前向开发交付可联调的视觉稿。", meta: "设计组 · 周五", detail: nil),
                        VisualItem(id: 1, title: "准备数据迁移验证用例", text: "覆盖老用户数据与新用户体系字段。", meta: "测试组 · 下周", detail: nil),
                        VisualItem(id: 2, title: "整理离线体验用户反馈", text: "汇总通勤、差旅等弱网场景的具体诉求。", meta: "产品组", detail: nil)
                    ]),
                    VisualSection(id: 3, kind: .bullets, title: "讨论要点", items: [
                        VisualItem(id: 0, title: "用户反馈", text: "用户最关注离线使用和文件管理体验，尤其是通勤场景下的稳定性。", meta: nil, detail: nil),
                        VisualItem(id: 1, title: "数据迁移", text: "数据迁移方案已经检查，可在测试环境先跑一轮。", meta: nil, detail: nil)
                    ])
                ],
                mind: ImageMind(root: "产品周会", branches: [
                    ("设计进展", ["新版首页视觉方案完成评审", "细节设计本周五交付开发"]),
                    ("开发进展", ["用户体系重构完成 80%", "下周进入测试", "数据迁移方案已检查"]),
                    ("用户反馈", ["重点关注离线使用", "文件管理体验待优化"]),
                    ("下个迭代", ["优先支持离线体验", "优化文件管理"])
                ]),
                source: "direct", transcriptHash: "preview", model: "deepseek-flash", createdAt: Date()
            )
            record.created = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date()) ?? Date()
            record.isStarred = true
            record.notes = "重点确认：\n• 本周设计交付时间\n• 离线体验验证范围"
            record.actionItems = [MeetingActionItem(title: "完成设计交付", assignee: "设计组", dueDate: Date(timeIntervalSince1970: 1793955600)), MeetingActionItem(title: "验证离线流程", assignee: "测试组", dueDate: Date(timeIntervalSince1970: 1793869200)), MeetingActionItem(title: "整理用户反馈", assignee: "产品组", dueDate: Date(timeIntervalSince1970: 1793696400))]
            record.assistantEntries = [MeetingAssistantEntry(question: "这场会议有哪些后续工作？", answer: "设计组完成首页方案交付；测试组检查离线流程。", isLive: false, citations: [MeetingCitation(id: "1", kind: "final", text: "本周设计方案已经完成评审。")])]
            let directory = library.directory(for: record.id).appendingPathComponent("Audio", isDirectory: true); try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = "demo.wav", url = directory.appendingPathComponent("demo.wav")
            let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 19_744_000)!
            buffer.frameLength = 19_744_000
            for i in 0..<Int(buffer.frameLength) {
                // Real sample amplitudes vary at the scale of the displayed waveform bins.
                let bucket = Double(i * 150 / Int(buffer.frameLength))
                let amplitude = 0.03 + abs(sin(bucket * 1.31) * cos(bucket * 0.21)) * 0.32
                buffer.floatChannelData![0][i] = Float(sin(Double(i) * 0.12) * amplitude)
            }
            if let writer = try? AVAudioFile(forWriting: url, settings: format.settings) { try? writer.write(from: buffer) }
            record.audioFiles = [file]; record.audioDurations = [file: 1234]
            record.transcriptParagraphs = [TranscriptParagraph(text: paragraphs[0], start: 0, end: 28, audioFile: file, speakerIDs: ["1"], localStart: 0), TranscriptParagraph(text: paragraphs[1], separator: "\n", start: 28, end: 54, audioFile: file, speakerIDs: ["2"], localStart: 28), TranscriptParagraph(text: paragraphs[2], separator: "\n", start: 72, end: 104, audioFile: file, speakerIDs: ["3"], localStart: 72), TranscriptParagraph(text: paragraphs[3], separator: "\n", start: 155, end: 185, audioFile: file, speakerIDs: ["1"], localStart: 155)]
            record.subtitles = "1\n00:00:00,000 --> 00:00:28,000\n" + paragraphs[0] + "\n\n2\n00:00:28,000 --> 00:00:54,000\n" + paragraphs[1] + "\n\n3\n00:01:12,000 --> 00:01:44,000\n" + paragraphs[2] + "\n\n4\n00:02:35,000 --> 00:03:05,000\n" + paragraphs[3] + "\n"
            record.speakerNames = ["1": "发言人 1", "2": "发言人 2", "3": "发言人 3"]
            // 预览转写页的重点标记与照片：与 iPhone 同步过来的 `recordingEvents` 同构。
            let photoDirectory = library.directory(for: record.id).appendingPathComponent("Photos", isDirectory: true)
            try? FileManager.default.createDirectory(at: photoDirectory, withIntermediateDirectories: true)
            var whiteboard = MeetingRecordingEvent(kind: .photo, timeMs: 88_000)
            whiteboard.filename = whiteboard.id.uuidString + ".jpg"
            var notes = MeetingRecordingEvent(kind: .photo, timeMs: 160_000)
            notes.filename = notes.id.uuidString + ".jpg"
            if let jpeg = Self.photoJPEG(title: "白板 · 首页流程", subtitle: "设计评审 · 周五交付",
                                         top: NSColor(calibratedRed: 0.33, green: 0.56, blue: 0.92, alpha: 1),
                                         bottom: NSColor(calibratedRed: 0.16, green: 0.31, blue: 0.62, alpha: 1)) {
                try? jpeg.write(to: photoDirectory.appendingPathComponent(whiteboard.id.uuidString + ".jpg"))
            }
            if let jpeg = Self.photoJPEG(title: "便签 · 用户反馈", subtitle: "离线使用 · 文件管理",
                                         top: NSColor(calibratedRed: 0.96, green: 0.68, blue: 0.32, alpha: 1),
                                         bottom: NSColor(calibratedRed: 0.82, green: 0.38, blue: 0.22, alpha: 1)) {
                try? jpeg.write(to: photoDirectory.appendingPathComponent(notes.id.uuidString + ".jpg"))
            }
            record.recordingEvents = [
                MeetingRecordingEvent(kind: .highlight, timeMs: 32_000),
                MeetingRecordingEvent(kind: .highlight, timeMs: 44_000),
                whiteboard,
                MeetingRecordingEvent(kind: .highlight, timeMs: 95_000),
                notes,
                MeetingRecordingEvent(kind: .highlight, timeMs: 170_000)
            ]
            _ = try? library.save(record)
            record.liveUtterances = [LiveUtterance(text: "隔离演示：大家好，我们开始今天的产品周会。", start: 0, end: 5)]
            _ = try? library.save(record)
            let attachment = root.appendingPathComponent("产品需求.txt")
            try? Data("产品周会 · 隔离演示附件".utf8).write(to: attachment)
            _ = try? library.importAttachment(attachment, into: &record)
            for (index, title) in ["用户访谈", "市场策略讨论", "与 Design 团队同步"].enumerated() {
                let other = MeetingRecord(title: title, created: record.created.addingTimeInterval(Double([-68400, -345600, -432000][index])), text: "隔离预览资料", duration: [2880, 3780, 2220][index], status: .completed)
                _ = try? library.save(other)
            }
            let discarded = MeetingRecord(title: "产品方案讨论", created: record.created.addingTimeInterval(-604800), text: "可恢复的演示资料", duration: 2040)
            _ = try? library.save(discarded); try? library.trash(discarded.id)
            let discardedCourse = MeetingRecord(title: "课程录音", created: record.created.addingTimeInterval(-691200), text: "可恢复的隔离演示课程", duration: 2520)
            _ = try? library.save(discardedCourse); try? library.trash(discardedCourse.id)
            let recovery = MeetingRecord(id: recoveryID, title: "待恢复录音", created: record.created.addingTimeInterval(-864000), text: "中断前已保存的文字", status: .interrupted)
            _ = try? library.save(recovery)
            // 预览「音频已删除」的转写页：iPhone 删掉原音后同步过来的文字、重点与照片。
            let removedParagraphs = [
                "我们访谈了三位重度录音用户，了解他们日常记录的习惯。",
                "两位用户提到在地铁和飞机上无法使用云端转写，希望下个版本支持离线识别。",
                "还有用户希望收藏的录音可以按项目分组，并且能快速找到某一天的所有记录。"
            ]
            var removed = MeetingRecord(id: removedID, title: "用户访谈复盘", text: removedParagraphs.joined(separator: "\n"), duration: 642, status: .completed)
            removed.created = record.created.addingTimeInterval(-172800)
            removed.transcriptOrigin = .remote
            removed.audioRemoved = true
            removed.summary = "<h2>离线体验是用户最在意的问题</h2><p>三位受访用户中有两位提到，在地铁和飞机上无法使用云端转写。团队计划下个版本优先支持本地模型离线转写。</p>"
            removed.summaryModel = "deepseek-flash"; removed.summarySource = "direct"; removed.summaryFormat = "html"
            removed.transcriptParagraphs = [
                TranscriptParagraph(text: removedParagraphs[0], start: 0, end: 42, audioFile: nil, speakerIDs: ["1"], localStart: nil),
                TranscriptParagraph(text: removedParagraphs[1], separator: "\n", start: 52, end: 178, audioFile: nil, speakerIDs: ["2"], localStart: nil),
                TranscriptParagraph(text: removedParagraphs[2], separator: "\n", start: 396, end: 512, audioFile: nil, speakerIDs: ["1"], localStart: nil)
            ]
            removed.speakerNames = ["1": "访谈者", "2": "受访用户"]
            let removedPhotoDirectory = library.directory(for: removed.id).appendingPathComponent("Photos", isDirectory: true)
            try? FileManager.default.createDirectory(at: removedPhotoDirectory, withIntermediateDirectories: true)
            var removedPhoto = MeetingRecordingEvent(kind: .photo, timeMs: 120_000)
            removedPhoto.filename = removedPhoto.id.uuidString + ".jpg"
            if let jpeg = Self.photoJPEG(title: "现场照片 · 通勤场景", subtitle: "地铁里离线转写",
                                         top: NSColor(calibratedRed: 0.35, green: 0.68, blue: 0.58, alpha: 1),
                                         bottom: NSColor(calibratedRed: 0.15, green: 0.36, blue: 0.35, alpha: 1)) {
                try? jpeg.write(to: removedPhotoDirectory.appendingPathComponent(removedPhoto.id.uuidString + ".jpg"))
            }
            removed.recordingEvents = [
                MeetingRecordingEvent(kind: .highlight, timeMs: 18_000),
                removedPhoto,
                MeetingRecordingEvent(kind: .highlight, timeMs: 88_000),
                MeetingRecordingEvent(kind: .highlight, timeMs: 420_000)
            ]
            _ = try? library.save(removed)
            if ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_AUTORECORD_DEMO"] == "1" {
                // 预览「自动录制 + 腾讯会议」的完整效果：一场 16 分钟的版本复盘会，
                // 带发言人、转写正文、AI 总结（信息图 + 脑图）与待办，仅用于隔离预览/宣传截图。
                let lines: [(speaker: String, start: Int, end: Int, text: String)] = [
                    ("1", 0, 42, "大家好，我们开始今天的版本复盘会。先对一下进度：自动录制功能已经提测，今天就重点过一遍提醒、转写和 AI 总结的体验，再确认下周三的发版节奏。"),
                    ("2", 48, 118, "设计这边先补充一下。会议开始后的提醒卡片放在屏幕右上角，带 10 秒倒计时，不操作会自动开始；结束提醒换成红色进度条，一眼就能分清楚是开始还是收尾。"),
                    ("3", 124, 196, "研发同步一下：腾讯会议、飞书、钉钉、Zoom、Microsoft Teams 这些桌面端都已经接好了，网页版会议也支持 Chrome、Safari、Edge 和豆包浏览器。判断依据是应用正在占用麦克风，并且窗口标题里出现了会议名称。"),
                    ("1", 202, 238, "那误报的情况呢？比如我在浏览器里用语音输入法，会不会突然弹一个提醒？"),
                    ("3", 244, 310, "不会。只占用麦克风还不够，必须同时命中会议标题才会触发。普通的听写、语音备忘都不会打扰，这一点我们在测试里专门覆盖过。"),
                    ("2", 316, 366, "我再补充一个细节：提醒卡片不会抢焦点，会议窗口全屏共享的时候也能出现在右上角，点按钮也不会把会议切走。"),
                    ("3", 372, 432, "对，我们用的是不激活窗口的浮动面板，并且会跟随到所有桌面空间，切换桌面或者全屏演示时都能正常提醒。"),
                    ("1", 438, 492, "接下来看转写和总结。本地转写现在用的是 Qwen3 的模型，普通话和 22 种中文方言都支持，正常会议场景的字准确率能到 90% 以上。"),
                    ("4", 498, 562, "用户最关心的其实是会后整理。上次内测有用户说，一场两小时的会光整理纪要就要花一个小时；现在录音一结束，信息图、要点和待办直接出来，省了太多时间。"),
                    ("1", 568, 626, "AI 总结的模板我们首批上三个：简报、复盘和访谈。现在演示的这页就是简报，先给结论，再拆行动项，最后才是讨论细节。"),
                    ("3", 632, 700, "技术风险还有一点：本地语音模型首次下载大约 3.9 GB，我们加了断点续传和空闲超时重试，弱网环境下也不会卡死。"),
                    ("1", 706, 764, "好，最后确认上线时间：下周三完成全量回归，周四提交审核，周五正式发版。大家有没有问题？"),
                    ("2", 770, 806, "设计没问题，我这两天把引导弹窗的文案再顺一遍，确保用户一眼能看懂倒计时和自动确认。"),
                    ("4", 812, 856, "运营这边会同步准备一篇使用教程和一条短视频，发版当天一起发出去。"),
                    ("1", 862, 922, "还有一点要提醒：会议里录的是别人的声音，开始前要提示用户确认对方知情，这个说明我们放在自动录制页面的底部。"),
                    ("1", 928, 962, "好，今天的会就到这里。会后我把待办同步到群里，辛苦大家。")
                ]
                let paragraphs = lines.map(\.text)
                var auto = MeetingRecord(id: autoDemoID, title: "示例会议（合成演示）", text: paragraphs.joined(separator: "\n"), duration: 962, status: .completed)
                auto.created = Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 10, minute: 0)) ?? Date()
                auto.summary = "<h2>自动录制进入提测：下周三回归，周五发版</h2><p>本次复盘会确认了自动录制的提醒交互、转写与总结体验，并明确了上线节奏与分工。</p><ul><li>自动录制已提测，桌面端与网页版会议均支持</li><li>右上角倒计时提醒，10 秒无操作自动确认</li><li>下周三全量回归，周五正式发版</li></ul>"
                auto.summaryModel = "deepseek-flash"; auto.summarySource = "formal"; auto.summaryFormat = "html"
                auto.transcriptOrigin = .local
                auto.speakerNames = ["1": "发言人 A", "2": "发言人 B", "3": "发言人 C", "4": "发言人 D"]
                let autoDirectory = library.directory(for: auto.id).appendingPathComponent("Audio", isDirectory: true)
                try? FileManager.default.createDirectory(at: autoDirectory, withIntermediateDirectories: true)
                let autoFile = "demo.wav", autoURL = autoDirectory.appendingPathComponent(autoFile)
                let autoFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
                let autoFrames = 16_000 * 962
                let autoBuffer = AVAudioPCMBuffer(pcmFormat: autoFormat, frameCapacity: AVAudioFrameCount(autoFrames))!
                autoBuffer.frameLength = AVAudioFrameCount(autoFrames)
                for i in 0..<autoFrames {
                    let bucket = Double(i * 150 / autoFrames)
                    let amplitude = 0.03 + abs(sin(bucket * 1.31) * cos(bucket * 0.21)) * 0.32
                    autoBuffer.floatChannelData![0][i] = Float(sin(Double(i) * 0.12) * amplitude)
                }
                if let writer = try? AVAudioFile(forWriting: autoURL, settings: autoFormat.settings) { try? writer.write(from: autoBuffer) }
                auto.audioFiles = [autoFile]; auto.audioDurations = [autoFile: 962]
                auto.transcriptParagraphs = lines.enumerated().map { index, line in
                    TranscriptParagraph(text: line.text, separator: index == 0 ? "" : "\n", start: Double(line.start), end: Double(line.end), audioFile: autoFile, speakerIDs: [line.speaker], localStart: Double(line.start))
                }
                auto.actionItems = [
                    MeetingActionItem(title: "完成全量回归测试", assignee: "发言人 C", dueDate: auto.created.addingTimeInterval(3 * 86400)),
                    MeetingActionItem(title: "顺一遍引导弹窗文案", assignee: "发言人 B", dueDate: auto.created.addingTimeInterval(86400)),
                    MeetingActionItem(title: "准备使用教程与短视频", assignee: "发言人 D", dueDate: auto.created.addingTimeInterval(4 * 86400))
                ]
                auto.visualSummary = VisualSummary(
                    template: .brief,
                    title: "自动录制提测：下周三全量回归，周五发版",
                    meta: "示例会议（合成演示） · 4 位发言人 · 16 分钟",
                    coverLead: "自动录制功能已提测：桌面端与网页版会议均可识别，右上角倒计时提醒、10 秒无操作自动确认；转写与 AI 总结同步就绪，下周三回归、周五发版。",
                    lead: "本次复盘会确认了自动录制的提醒交互、转写与总结体验，并明确了上线节奏与各自分工。",
                    stats: [
                        VisualStat(id: 0, value: "10 秒", label: "提醒倒计时", note: "不操作自动确认"),
                        VisualStat(id: 1, value: "8 款", label: "会议软件监听", note: "桌面端 + 网页版"),
                        VisualStat(id: 2, value: "周五", label: "预计正式发版", note: "周四提交审核")
                    ],
                    coverLines: ["自动录制进入提测：桌面端、网页版会议均支持", "右上角倒计时提醒，10 秒无操作自动开始或结束", "下周三全量回归，周五正式发版"],
                    coverBlocks: [
                        VisualCoverBlock(id: 0, title: "测试进展", items: ["桌面端会议 + 网页版会议识别已接入", "防误报规则测试通过：需占麦且命中标题"]),
                        VisualCoverBlock(id: 1, title: "转写与总结", items: ["本地转写支持普通话与 22 种方言", "AI 总结首批上线简报、复盘、访谈模板"]),
                        VisualCoverBlock(id: 2, title: "上线安排", items: ["下周三完成全量回归，周四提交审核", "运营同步准备使用教程与短视频"])
                    ],
                    sections: [
                        VisualSection(id: 0, kind: .callout, title: "风险与待确认", items: [
                            VisualItem(id: 0, title: "本地模型包体积偏大", text: "首次下载约 3.9 GB，弱网环境耗时较长。", meta: nil, detail: "已加入断点续传与空闲超时重试。")
                        ]),
                        VisualSection(id: 1, kind: .numbered, title: "会议结论", items: [
                            VisualItem(id: 0, title: "自动录制按计划提测", text: "桌面端 8 款会议软件、网页版 4 款浏览器均已支持。", meta: "研发", detail: nil),
                            VisualItem(id: 1, title: "提醒采用右上角倒计时卡片", text: "不抢会议焦点，10 秒不操作自动开始或结束。", meta: "设计", detail: nil),
                            VisualItem(id: 2, title: "下周三回归，周五发版", text: "周四提交审核，运营同步准备教程与短视频。", meta: "产品", detail: nil)
                        ]),
                        VisualSection(id: 2, kind: .checks, title: "行动项", items: [
                            VisualItem(id: 0, title: "完成全量回归测试", text: "覆盖桌面端、网页版会议与提醒交互。", meta: "发言人 C · 下周三", detail: nil),
                            VisualItem(id: 1, title: "顺一遍引导弹窗文案", text: "让用户一眼看懂倒计时与自动确认。", meta: "发言人 B · 周二", detail: nil),
                            VisualItem(id: 2, title: "准备使用教程与短视频", text: "发版当天同步发布。", meta: "发言人 D · 周五", detail: nil)
                        ]),
                        VisualSection(id: 3, kind: .bullets, title: "讨论要点", items: [
                            VisualItem(id: 0, title: "防误报规则", text: "仅当应用占用麦克风且窗口标题命中会议名时提醒，听写与语音备忘不触发。", meta: nil, detail: nil),
                            VisualItem(id: 1, title: "转写与总结", text: "本地转写支持普通话和 22 种方言；AI 总结首批提供简报、复盘、访谈三个模板。", meta: nil, detail: nil)
                        ])
                    ],
                    mind: ImageMind(root: "自动录制发版会", branches: [
                        ("测试进展", ["桌面端 + 网页版会议识别", "防误报规则已验证"]),
                        ("提醒交互", ["右上角倒计时卡片", "10 秒无操作自动确认", "不抢焦点、全屏可见"]),
                        ("转写与总结", ["本地转写：普通话 + 22 种方言", "AI 总结：简报 / 复盘 / 访谈"]),
                        ("上线安排", ["下周三全量回归", "周四提交审核", "周五正式发版"])
                    ]),
                    source: "formal", transcriptHash: "preview-autorecord", model: "deepseek-flash", createdAt: Date()
                )
                _ = try? library.save(auto)
            }
            if ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_REVIEW"] == "1" {
                var interview = MeetingRecord(title: "用户访谈复盘", created: Calendar.current.date(bySettingHour: 14, minute: 20, second: 0, of: Date()) ?? Date(), text: "我们访谈了三位重度录音用户，了解他们日常记录的习惯。", duration: 1645, status: .completed)
                // 预览回归：部分同步来的摘要会被二次转义（&lt;h2&gt;…），也必须按富文本渲染成干净标题。
                interview.summary = "&lt;h2&gt;离线体验是用户最在意的问题&lt;/h2&gt;&lt;p&gt;在三位受访用户里，两位提到在地铁和飞机上无法使用云端转写。团队计划下个版本优先支持本地模型离线转写。&lt;/p&gt;&lt;p&gt;另外，用户希望收藏的录音可以按项目分组，并且能快速找到某一天的所有记录。&lt;/p&gt;"
                interview.actionItems = [MeetingActionItem(title: "整理离线转写需求", assignee: "产品组", dueDate: Calendar.current.date(byAdding: .day, value: 5, to: Date()))]
                _ = try? library.save(interview)
                let memo = MeetingRecord(title: "语音备忘", created: Calendar.current.date(bySettingHour: 16, minute: 45, second: 0, of: Date()) ?? Date(), text: "记得把分享扩展的图标换成新的样式，顺便检查一下 iPad 上的布局，还有首页回顾卡片在窄窗口下的换行。", duration: 86, status: .completed)
                _ = try? library.save(memo)
            }
            let capture = library.directory(for: recoveryID).appendingPathComponent("Capture/" + UUID().uuidString)
            try? FileManager.default.createDirectory(at: capture, withIntermediateDirectories: true)
            let mic = capture.appendingPathComponent("microphone.caf")
            buffer.frameLength = 2_112_000
            if let writer = try? AVAudioFile(forWriting: mic, settings: format.settings) { try? writer.write(from: buffer) }
            let system = capture.appendingPathComponent("system.caf")
            if let writer = try? AVAudioFile(forWriting: system, settings: format.settings) { try? writer.write(from: buffer) }
            let tracks = [MeetingAudioTrack(kind: .microphone, url: mic, offset: 0), MeetingAudioTrack(kind: .system, url: system, offset: 0)]
            try? JSONEncoder().encode(tracks).write(to: capture.appendingPathComponent("recording.json"))
        }
        let namespace = "talktuck-ui-preview-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: namespace)!
        // Small, hash-correct fixture files exercise the same verified-model presentation.
        // They are never usable for inference; the preview bundle contains no speech engines.
        let modelRoot = root.appendingPathComponent("SpeechModels")
        let bytes = Data("isolated-ui-fixture".utf8)
        let sha = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let files = ["Paraformer", "Qwen3ASR", "Sortformer", "QwenAligner"].map { group in
            ASRModelManifest.File(path: group + "/preview.bin", bytes: Int64(bytes.count), sha256: sha,
                url: URL(string: "https://modelscope.cn/preview")!, overseasURL: URL(string: "https://huggingface.co/preview")!)
        }
        let manifest = ASRModelManifest(version: 1, files: files)
        for file in files {
            let destination = modelRoot.appendingPathComponent(file.path)
            try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? bytes.write(to: destination)
        }
        try? manifest.saveReceipt(at: modelRoot)
        let modelStore = ASRModelStore(root: modelRoot, manifest: manifest)
        let accountStub = root.appendingPathComponent("preview-account")
        let stub = """
        #!/bin/sh
        if [ "$1" = "profile" ]; then
          echo '{"profiles":[{"profile":"preview","userName":"演示账号","corpName":"隔离预览","status":"active","isCurrent":true}]}'
        elif [ "$1" = "auth" ] && [ "$2" = "status" ]; then
          echo '{"authenticated":true,"token_valid":true}'
        else
          echo '{"ok":false,"message":"隔离预览不会连接或写入外部服务"}'
        fi
        """
        try? Data(stub.utf8).write(to: accountStub)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: accountStub.path)
        let feishuStub = root.appendingPathComponent("preview-feishu-account")
        let guideState = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_FEISHU_GUIDE"] ?? ""
        let guideConnected = ["app-missing", "authorized", "ready"].contains(guideState)
        let feishuStatus = guideConnected
            ? #"{"appId":"isolated-preview-app","identities":{"user":{"available":true,"openId":"preview-user","userName":"演示用户"}}}"#
            : #"{"appId":"isolated-preview-app","identities":{"user":{"available":false}}}"#
        let feishuScopes = guideState == "app-missing"
            ? #"{"appId":"isolated-preview-app","brand":"feishu","count":0,"tokenType":"user","userScopes":null}"#
            : #"{"appId":"isolated-preview-app","brand":"feishu","count":3,"tokenType":"user","userScopes":["drive:file:upload","drive:drive.metadata:readonly","minutes:minutes.upload:write"]}"#
        let feishuCheck = guideState == "ready"
            ? #"{"ok":true,"granted":["drive:file:upload","drive:drive.metadata:readonly","minutes:minutes.upload:write"],"missing":null}"#
            : #"{"ok":false,"granted":[],"missing":["drive:file:upload","drive:drive.metadata:readonly","minutes:minutes.upload:write"]}"#
        let feishuScript = """
        #!/bin/sh
        if [ "$3" = "auth" ] && [ "$4" = "status" ]; then
          echo '\(feishuStatus)'
        elif [ "$3" = "auth" ] && [ "$4" = "scopes" ]; then
          echo '\(feishuScopes)'
        elif [ "$3" = "auth" ] && [ "$4" = "check" ]; then
          echo '\(feishuCheck)'
          \(guideState == "ready" ? "" : "exit 1")
        else
          echo '{"ok":false,"error":{"type":"network","message":"隔离预览不会打开授权或连接外部服务"}}'
          exit 1
        fi
        """
        try? Data(feishuScript.utf8).write(to: feishuStub)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: feishuStub.path)
        defaults.set(true, forKey: "personalDingTalk.detached")
        let wecomStub = root.appendingPathComponent("preview-wecom-account")
        let qrSource = root.appendingPathComponent("preview-qr-source.png")
        try? FileManager.default.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("../Resources/AppIcon.png"), to: qrSource)
        let wecomScript = """
        #!/bin/sh
        if [ "$1" = "auth" ] && [ "$2" = "show" ]; then
          if [ "$TALKTUCK_PREVIEW_WECOM" = "connected" ]; then echo authorized; else echo unauthorized; fi
          exit 0
        fi
        if [ "$1" = "auth" ] && [ "$2" = "init" ]; then
          prev=""; qr=""
          for arg in "$@"; do
            if [ "$prev" = "--output-qrcode" ]; then qr="$arg"; fi
            prev="$arg"
          done
          if [ -n "$qr" ] && [ -f "\(qrSource.path)" ]; then cp "\(qrSource.path)" "$qr"; fi
          echo "page_url"
          echo "https://work.weixin.qq.com/ai/qc/gen?code=preview"
          sleep 30
          echo '{"error":{"type":"QrTimeout","code":893202,"message":"扫码超时（5 分钟），请重试"}}'
          exit 1
        fi
        echo '{"error":{"type":"UnknownError","code":893999,"message":"隔离预览不会连接或写入外部服务"}}'
        exit 1
        """
        try? Data(wecomScript.utf8).write(to: wecomStub)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wecomStub.path)
        let wecomStubConnection = WeComAccountConnection(defaults: defaults, executable: wecomStub)
        let notionStore = MCPConnectionStore(namespace: namespace + "notion")
        let previewState = AppState(storageURL: root, connectionNamespace: namespace,
            speechModelStore: modelStore,
            dingTalkConnection: DingTalkAccountConnection(defaults: defaults, executable: accountStub),
            feishuConnection: FeishuAccountConnection(executable: feishuStub, pendingAccount: namespace,
                pendingCredentialReader: { MCPCredential(accessToken: "isolated-preview-device-code", expiresAt: Date().addingTimeInterval(600)) }),
            weComConnection: wecomStubConnection,
            notionConnection: NotionAccountConnection(store: notionStore, defaults: defaults, metadataNamespace: namespace))
        if ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_VOICEPRINTS"] == "1" {
            let library = previewState.voiceprints
            let now = Date()
            func vector(_ anchor: Int, _ spread: Float = 0) -> [Float] {
                var values = [Float](repeating: 0, count: 192)
                values[anchor % 192] = 1
                values[(anchor + 7) % 192] = spread
                return VoiceprintVector.unit(values)!
            }
            func samples(_ anchor: Int, _ count: Int) -> [LANSyncVoiceprintSample] {
                (0..<count).map { i in
                    LANSyncVoiceprintSample(id: UUID(), model: VoiceprintEncoder.modelID,
                        vector: vector(anchor, Float(i) * 0.04), quality: 0.86 - Float(i) * 0.03,
                        created: now.addingTimeInterval(Double(-86400 * (i + 2))))
                }
            }
            let me = UUID(), lin = UUID(), chen = UUID()
            let revision = UUID()
            library.applySync(LANSyncVoiceprintBatch(schemaVersion: 1, revision: revision, updatedAt: now,
                reset: true, final: false, myPersonID: me, matchingThreshold: 55, automatic: true,
                person: LANSyncVoiceprintPerson(id: me, name: "我", enabled: true, aliases: ["阿哲"], samples: samples(10, 4))))
            library.applySync(LANSyncVoiceprintBatch(schemaVersion: 1, revision: revision, updatedAt: now,
                reset: false, final: false, myPersonID: me, matchingThreshold: 55, automatic: true,
                person: LANSyncVoiceprintPerson(id: lin, name: "林小雨", enabled: true, aliases: ["小雨"], samples: samples(60, 3))))
            library.applySync(LANSyncVoiceprintBatch(schemaVersion: 1, revision: revision, updatedAt: now,
                reset: false, final: true, myPersonID: me, matchingThreshold: 55, automatic: true,
                person: LANSyncVoiceprintPerson(id: chen, name: "陈老板", enabled: false, aliases: nil, samples: samples(120, 2))))
        }
        let initialPreviewID: UUID = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_AUTORECORD_DEMO"] == "1" ? autoDemoID : (ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_RECORD"] == "audio-removed" ? removedID : demoID)
        previewState.select(initialPreviewID)
        previewState.dismissAgentOnboarding()
        if let rawSection = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_CONNECTOR_SECTION"],
           let section = ConnectorExportSection(rawValue: rawSection) {
            previewState.selectConnectorExportSection(section)
        }
        previewState.playbackVolume = 0
        // Preview never touches the login keychain: the trust store stays in memory and the demo
        // channel is seeded with one paired iPhone so the overview's sync card has real states.
        let previewTrust = LANSyncTrustStore(memoryOnly: true)
        _ = previewTrust.save(id: UUID(), name: "iPhone", secret: Data(repeating: 7, count: 32))
        previewState.lanSyncChannel = LANSyncChannel(role: .receiver, trust: previewTrust)
        mini = MiniRecordingController(state: previewState, defaults: defaults)
        autoPrompt = AutoRecordPromptController(service: previewState.autoRecord)
        switch ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_AUTORECORD_PROMPT"] {
        case "start":
            previewState.autoRecord.previewSetPrompt(.start(DetectedMeeting(app: AutoRecordMeetingApp.catalog[0], source: .app)))
        case "start-web":
            previewState.autoRecord.previewSetPrompt(.start(DetectedMeeting(app: AutoRecordMeetingApp.catalog[0], source: .web(AutoRecordBrowser.catalog[0]))))
        case "stop":
            previewState.autoRecord.previewSetPrompt(.stop(DetectedMeeting(app: AutoRecordMeetingApp.catalog[0], source: .app)))
        default: break
        }
        coldState = AppState(storageURL: root.appendingPathComponent("FirstUse"), connectionNamespace: namespace + "cold",
            speechModelStore: ASRModelStore(root: root.appendingPathComponent("FirstUseModels")),
            dingTalkConnection: DingTalkAccountConnection(defaults: defaults, executable: nil),
            feishuConnection: FeishuAccountConnection(executable: nil, pendingAccount: namespace + "cold"),
            weComConnection: WeComAccountConnection(defaults: defaults, executable: wecomStub),
            notionConnection: NotionAccountConnection(store: MCPConnectionStore(namespace: namespace + "coldNotion"), defaults: defaults, metadataNamespace: namespace + "cold"))
        coldState.lanSyncChannel = LANSyncChannel(role: .receiver, trust: LANSyncTrustStore(memoryOnly: true))
        _state = StateObject(wrappedValue: previewState)
        if ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_FEISHU_GUIDE"] == "ready" {
            Task { await previewState.feishuAccount.checkMinutesSetup() }
        }
        if ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_WECOM"] == "qr" {
            Task { await previewState.weComAccount.connect() }
        }
    }
    var body: some Scene {
        WindowGroup("TalkTuck · Agent 接入验收") {
            MainView(state: mainState, initialFilter: mainFilter, initialUtility: envUtility, initialSettingsSection: envSettingsSection, initialModelTab: envModelTab, initialConnectorTab: envConnectorTab, initialReview: envReview)
                .id(page).background(RecordingWindowObserver(state: mainState).frame(width: 0, height: 0)).frame(minWidth: 1040, minHeight: 760).font(AppTypography.body).controlSize(.extraLarge)
                .preferredColorScheme(envAppearance ?? (page == 40 ? .dark : .light))
                .sheet(isPresented: Binding(get: { presented != 0 }, set: { if !$0 { presented = 0 } })) { previewSheet.id(presented) }
                .onAppear {
                    if let snapshot = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_PROMPT_PNG"] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exportPromptSnapshot(to: snapshot) }
                        return
                    }
                    guard let number = envPage, number != page else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { show(number) }
                }
        }.defaultSize(width: envSize.width, height: envSize.height).windowStyle(.hiddenTitleBar).commands {
            CommandMenu("逐页验收") {
                Button("检查窗口布局…") { inspectLayout() }
                Divider()
                ForEach(Array(Set(pages.map(\.group))).sorted(), id: \.self) { group in
                    Menu(group) { ForEach(pages.filter { $0.group == group }) { item in Button(item.id + " · " + item.title) { show(item.number) } } }
                }
            }
        }
        MenuBarExtra("录音预览", systemImage: "waveform") { RecordingMenuBarView(state: state) }
        Settings { RecordingAppConfigurationView(state: state).preferredColorScheme(page == 40 ? .dark : .light) }
    }

    /// 渲染提醒快照用的无焦点面板：避免离屏窗口拿到键盘焦点后给按钮画出焦点环。
private final class AutoRecordSnapshotPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 仅预览 / 宣传：把自动录制提醒卡片按 3x 渲染为透明 PNG（TALKTUCK_PREVIEW_PROMPT_PNG=/path/out.png）。
    @MainActor private func exportPromptSnapshot(to path: String) {
        let meeting = DetectedMeeting(app: AutoRecordMeetingApp.catalog[0], source: .app)
        let isStop = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_AUTORECORD_PROMPT"] == "stop"
        let prompt: AutoRecordPrompt = isStop ? .stop(meeting) : .start(meeting)
        state.autoRecord.previewSetPrompt(prompt)
        state.autoRecord.previewFreezePromptCountdown(state.autoRecord.promptCountdown)
        let view = AutoRecordPromptView(service: state.autoRecord, prompt: prompt)
            .environment(\.colorScheme, .light)
            .padding(24)
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .aqua)
        hosting.wantsLayer = true
        let width: CGFloat = 384 + 32 + 4 + 48
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 200)
        hosting.layoutSubtreeIfNeeded()
        let height = ceil(hosting.fittingSize.height)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = AutoRecordSnapshotPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        let scale: CGFloat = 3
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
        rep.size = NSSize(width: width, height: height)
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { exit(1) }
        try? data.write(to: URL(fileURLWithPath: path))
        exit(0)
    }

    /// 生成预览用的照片 JPEG（白板 / 便签样式），只用于隔离预览。
    private static func photoJPEG(title: String, subtitle: String, top: NSColor, bottom: NSColor) -> Data? {
        let size = NSSize(width: 640, height: 480)
        let image = NSImage(size: size, flipped: false) { rect in
            NSGradient(starting: top, ending: bottom)?.draw(in: rect, angle: -90)
            let card = NSBezierPath(roundedRect: NSRect(x: 36, y: 36, width: rect.width - 72, height: rect.height - 72), xRadius: 18, yRadius: 18)
            NSColor.white.withAlphaComponent(0.92).setFill(); card.fill()
            let titleStyle: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 36, weight: .bold), .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1)]
            title.draw(at: NSPoint(x: 76, y: 256), withAttributes: titleStyle)
            let subStyle: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22, weight: .medium), .foregroundColor: NSColor(calibratedWhite: 0.42, alpha: 1)]
            subtitle.draw(at: NSPoint(x: 76, y: 200), withAttributes: subStyle)
            NSColor(calibratedWhite: 0.8, alpha: 1).setFill()
            for index in 0..<3 {
                NSBezierPath(roundedRect: NSRect(x: 76, y: 138 - CGFloat(index) * 30, width: 360 - CGFloat(index) * 70, height: 10), xRadius: 5, yRadius: 5).fill()
            }
            return true
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82])
    }

    /// Preview-only geometry evidence; never included in the shipping app.
    private func inspectLayout() {
        guard let window = state.mainWindow else { return }
        var lines = ["page=\(page)", "window=\(window.frame)", "contentLayout=\(window.contentLayoutRect)",
                     "minimum=\(window.minSize) contentMinimum=\(window.contentMinSize)",
                     "screen=\(String(describing: window.screen?.visibleFrame))"]
        func visit(_ view: NSView, depth: Int) {
            lines.append(String(repeating: "  ", count: depth) + "\(type(of: view)) frame=\(view.frame) bounds=\(view.bounds) fitting=\(view.fittingSize)")
            for child in view.subviews { visit(child, depth: depth + 1) }
        }
        if let root = window.contentView { visit(root, depth: 0) }
        let url = previewRoot.appendingPathComponent("window-layout.txt")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        let alert = NSAlert()
        alert.messageText = "窗口布局诊断"
        alert.informativeText = lines.prefix(5).joined(separator: "\n") + "\n\n" + url.path
        alert.addButton(withTitle: "完成")
        alert.runModal()
    }

    @ViewBuilder private var previewSheet: some View {
        switch presented {
        case 15...17:
            VStack(alignment: .leading, spacing: 20) {
                ASRModelDownloadPanel(ready: false, busy: modelPreview == "progress", progress: 0.62,
                    status: "正在下载并校验本地模型文件…", error: modelPreview == "error" ? "网络连接已中断。" : nil,
                    totalBytes: (try? ASRModelManifest.load())?.totalBytes,
                    download: { modelPreview = "progress" }, cancel: { modelPreview = "initial" }, close: { presented = 0 })
            }.padding(28).frame(width: 720).buttonStyle(TalkTuckSecondaryButtonStyle())
        case 20...23: ConnectionsView(state: state)
        case 18...19, 24:
            RecordingAppConfigurationView(state: state,
                initialSection: presented == 18 ? "recording" : presented == 19 ? "models" : presented == 24 ? "data" : "accounts")
        case 25: RecordingDeliveryView(state: state)
        case 26...28: SyncReviewView(state: state) { presented = 0 }
        case 29...30: CaptureRecoveryView(state: state)
        case 32:
            if let paragraph = state.current?.transcriptParagraphs.first {
                TranscriptParagraphEditor(paragraph: paragraph, speakerName: state.current?.paragraphSpeaker(paragraph) ?? "", cancel: { presented = 0 }) { text in
                    let success = state.editTranscriptParagraph(paragraph.id, text: text)
                    if success { presented = 0 }; return success
                }
            }
        case 33:
            if let record = state.current {
                SpeakerEditor(record: record, speakerID: "2", cancel: { presented = 0 }) { name, target in
                    let success = state.renameSpeaker("2", name: name, mergeInto: target)
                    if success { presented = 0 }; return success
                }
            }
        case 34, 37...38:
            VStack(spacing: 20) {
                Text("此功能已从当前产品范围移除。")
                Button("完成") { presented = 0 }
            }.padding(28).frame(width: 520)
        case 36: QuitConfirmationView(activity: .recording, cancel: { presented = 0 }, confirm: { presented = 0 })
        case 46: FeedbackMailView()
        default: EmptyView()
        }
    }
    private func show(_ number: Int) {
        // State fixtures are isolated; no microphone, model inference or external writes run here.
        mini.hide(); state.recording = false; state.paused = false; state.busy = false
        state.syncing = false; state.syncStatus = ""; state.syncReceipt = ""; state.remoteURL = nil; state.recordingIssue = nil; state.error = nil; state.search = ""
        state.deletionRequest = nil; state.showModelDownload = false; state.showSettings = false
        presented = 0; state.showRecordingWindow()
        state.select(previewRecordID); page = number
        state.status = "准备就绪 · 音频仅在这台 Mac 上处理"
        state.transcriptPhase = .idle; state.liveText = ""; state.livePartial = ""
        state.expandedRealtime = false; state.editingTranscript = false
        state.elapsed = 0; state.level = 0; state.liveLevels = []
        state.seek(ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_SEEK"].flatMap(Double.init) ?? ([2, 3, 39, 40].contains(number) ? 496 : 0))
        if let window = state.mainWindow {
            // The reference dimensions include window chrome. setContentSize adds the
            // toolbar height and can put the last navigation row outside the display.
            window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: number == 39 ? 1040 : 1440, height: 900)), display: true)
        }
        if number == 1 {
            try? FileManager.default.removeItem(at: state.speechModels.root.appendingPathComponent(".verified"))
        } else { try? state.speechModels.manifest?.saveReceipt(at: state.speechModels.root) }
        state.speechModels.refresh()
        switch number {
        case 1: state.select(nil)
        case 4: state.search = "未匹配的搜索词"
        case 5: state.select(nil)
        case 6...8, 10, 12...14, 43:
            state.prepareLiveRecording(); state.bindRecordingContext(to: demoID); state.recording = true; state.elapsed = 122
            state.level = 0.28; state.liveLevels = (0..<72).map { Float(abs(sin(Double($0) * 0.4)) * 0.4) }
            state.liveText = "这是隔离演示资料，用于核对实时转写。"
            state.livePartial = "预计本周五完成设计交付。"
            state.paused = [7, 10, 13, 14].contains(number)
            if number == 10 || number == 14 { state.recordingIssue = "麦克风已断开，请重新连接后继续。" }
            if (12...14).contains(number) { state.showMiniRecorder() }
        case 9: state.error = "没有可用的麦克风输入设备"
        case 11: state.busy = true; state.transcriptPhase = .diarizing; state.status = "正在区分发言人…"
        case 15...17: modelPreview = number == 16 ? "progress" : number == 17 ? "error" : "initial"; presented = number
        case 18...24:
            state.syncDestination = number == 21 ? .feishu : number == 22 ? .notion : .dingtalk
            if let rawSection = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_CONNECTOR_SECTION"],
               let section = ConnectorExportSection(rawValue: rawSection) {
                state.selectConnectorExportSection(section)
            }
            if number == 20 { state.dingTalkAccount.disconnect() }
            if number == 23 { Task { await state.dingTalkAccount.connect() } }
            presented = number
        case 25...34:
            if (26...28).contains(number) { Task { await state.dingTalkAccount.connect() } }
            if number == 27 { state.syncing = true; state.syncStatus = "正在保存文档 · 请勿重复提交。" }
            if number == 28 { state.syncStatus = "演示：同步完成"; state.remoteURL = URL(string: "https://example.invalid/talktuck-demo"); state.syncReceipt = "这是隔离预览回执，没有发送外部文档。" }
            if number == 29 { state.select(recoveryID) }
            if number == 31 {
                state.busy = true; state.transcriptPhase = .recognizing
                state.status = "正在生成最终转录"; state.elapsed = 1234
            }
            presented = number
        case 35: state.deleteCurrent()
        case 36:
            state.recording = true; state.elapsed = 122
            Task { @MainActor in _ = state.prepareToQuit() }
        case 37...38: presented = number
        case 46: presented = number
        case 41: state.chooseAudio()
        case 42: state.export(kind: "Markdown")
        case 44:
            state.reportRecoverableError("网络连接暂时不可用。已有资料保留，请返回后重试。") { [weak state] in
                state?.status = "已重试隔离演示任务（未连接外部服务）"
            }
        default: break
        }
    }
}

private struct PreviewPage: Decodable, Identifiable {
    let id: String
    let title: String
    let group: String
    var number: Int { Int(id.prefix(2)) ?? 0 }
    static func load() -> [Self] {
        struct Manifest: Decodable { let pages: [PreviewPage] }
        guard let url = Bundle.main.url(forResource: "UIPages", withExtension: "json"), let data = try? Data(contentsOf: url), let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { return [] }
        return manifest.pages
    }
}
