import Foundation
import Combine

/// 这台 Mac 从已配对 iPhone 接收时保存哪些内容。
/// 关闭的项目会在写入本机前丢弃；iPhone 每次同步都会发送完整快照，
/// 重新开启后再同步即可补回。选项只保存在本机偏好里。
@MainActor final class LANSyncPreferences: ObservableObject {
    static let shared = LANSyncPreferences()
    private enum Keys {
        static let enabled = "lanSync.receiveEnabled.v1"
        static let recordings = "lanSync.receiveRecordings.v1"
        static let summaries = "lanSync.receiveSummaries.v1"
        static let highlights = "lanSync.receiveHighlightsAndPhotos.v1"
        static let dailyReviews = "lanSync.receiveDailyReviews.v1"
        static let voiceprints = "lanSync.receiveVoiceprints.v1"
    }

    /// 本机是否开启接收：关闭后不查找、不广播，已配对设备也连不上。
    @Published var receiveEnabled: Bool { didSet { defaults.set(receiveEnabled, forKey: Keys.enabled) } }
    /// 录音原音与转写文字。
    @Published var receiveRecordings: Bool { didSet { defaults.set(receiveRecordings, forKey: Keys.recordings) } }
    /// AI 总结文字、信息图与脑图。
    @Published var receiveSummaries: Bool { didSet { defaults.set(receiveSummaries, forKey: Keys.summaries) } }
    /// 录音时的重点标记与照片。
    @Published var receiveHighlightsAndPhotos: Bool { didSet { defaults.set(receiveHighlightsAndPhotos, forKey: Keys.highlights) } }
    /// iPhone 生成的每日回顾。
    @Published var receiveDailyReviews: Bool { didSet { defaults.set(receiveDailyReviews, forKey: Keys.dailyReviews) } }
    /// iPhone 的完整个人声纹库（人物、别名与声纹样本），用于 Mac 本机声纹匹配。
    @Published var receiveVoiceprints: Bool { didSet { defaults.set(receiveVoiceprints, forKey: Keys.voiceprints) } }
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        receiveEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        receiveRecordings = defaults.object(forKey: Keys.recordings) as? Bool ?? true
        receiveSummaries = defaults.object(forKey: Keys.summaries) as? Bool ?? true
        receiveHighlightsAndPhotos = defaults.object(forKey: Keys.highlights) as? Bool ?? true
        receiveDailyReviews = defaults.object(forKey: Keys.dailyReviews) as? Bool ?? true
        receiveVoiceprints = defaults.object(forKey: Keys.voiceprints) as? Bool ?? true
    }

    /// 按当前选项裁剪传入的记录：关闭的内容不写入本机。录音与转写由接收端在提交前整体跳过。
    func filtered(_ incoming: LANSyncRecord) -> LANSyncRecord {
        var record = incoming
        if !receiveSummaries {
            record.summary = nil
            record.summaryInfo = nil
            record.visualSummary = nil
            record.mindMap = nil
        }
        if !receiveHighlightsAndPhotos { record.events = nil }
        return record
    }

    /// `files` 与 `incoming.transferFiles` 同序：先音频，后照片；关闭重点与照片时一并丢弃照片文件。
    func filtered(_ incoming: LANSyncRecord, files: [URL]) -> (record: LANSyncRecord, files: [URL]) {
        let record = filtered(incoming)
        var kept = files
        if !receiveHighlightsAndPhotos {
            let photos = incoming.photoEvents.count
            if photos > 0, kept.count >= photos { kept = Array(kept.prefix(kept.count - photos)) }
        }
        return (record, kept)
    }
}