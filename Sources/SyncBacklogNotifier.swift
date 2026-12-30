import Foundation
import UserNotifications

/// 同步积压提醒策略：数量或等待时长任一满足才提醒，并带冷却，避免频繁打扰。
struct SyncBacklogPolicy: Equatable {
    /// 积压达到该条数即提醒（仍需满足最短等待时间）。
    var countThreshold = 3
    /// 最早一条等待多久之后才开始提醒，给 iPhone 前台/iCloud 同步留出时间。
    var minimumAge: TimeInterval = 10 * 60
    /// 只有 1–2 条时，最长等到这么久也提醒一次。
    var ageThreshold: TimeInterval = 2 * 60 * 60
    /// 两次提醒之间的最短间隔。
    var cooldown: TimeInterval = 6 * 60 * 60

    func shouldNotify(count: Int, oldestAge: TimeInterval, lastNotifiedAt: Date?, now: Date) -> Bool {
        guard count >= 1, oldestAge >= minimumAge else { return false }
        if let lastNotifiedAt, now.timeIntervalSince(lastNotifiedAt) < cooldown { return false }
        return count >= countThreshold || oldestAge >= ageThreshold
    }
}

struct SyncBacklog: Equatable {
    var count = 0
    var oldestAge: TimeInterval = 0
    var isEmpty: Bool { count == 0 }
}

/// 统计“Mac 本机已定稿、且晚于 iPhone 上次联系时间（`lanLastReceivedAt`）才有更新”的录音。
/// 只按本机资料库判断，不依赖服务器，也不把 iPhone 同步来的录音算成待回传。
@MainActor enum SyncBacklogCalculator {
    static func isSyncCandidate(_ record: MeetingRecord) -> Bool {
        guard record.status != .recording, record.status != .transcribing,
              record.pendingAudioFiles.isEmpty else { return false }
        guard record.source != .iphone, record.source != .watch else { return false }
        let title = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        if record.audioRemoved && record.audioFiles.isEmpty { return true }
        if CaptureAudioCanonicalizer.isStableCapture(record) { return true }
        guard record.audioFiles.count == 1, record.syncedAudio == nil, record.continuousSegmentFiles.isEmpty,
              record.importedCaptureSessions.isEmpty else { return false }
        let name = record.audioFiles[0]
        return !name.hasPrefix("capture_") && !name.contains("/") && !name.contains("\\")
    }

    static func backlog(records: [MeetingRecord], lastContact: Date, now: Date) -> SyncBacklog {
        var count = 0
        var oldest: Date?
        for record in records where isSyncCandidate(record) {
            let stamp = max(record.created, record.updated)
            guard stamp > lastContact else { continue }
            count += 1
            if let oldest, oldest <= stamp { continue }
            oldest = stamp
        }
        let age = oldest.map { max(0, now.timeIntervalSince($0)) } ?? 0
        return SyncBacklog(count: count, oldestAge: age)
    }
}

/// App 在前台时也允许积压提醒横幅显示；只影响本提醒标识，不拦截其它通知。
final class SyncBacklogNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.identifier == SyncBacklogNotifier.notificationIdentifier ? [.banner, .sound] : []
    }
}

/// Mac 本机的同步积压提醒：由 App 自己按资料库与 iPhone 上次联系时间计算并投递本地通知，
/// 不是服务器推送；用户没有配对 iPhone、关闭了局域网接收或没有 iPhone 联系记录时不提醒。
@MainActor final class SyncBacklogNotifier {
    static let shared = SyncBacklogNotifier()
    nonisolated static let notificationIdentifier = "talktuck.sync-backlog"
    static let lastNotifiedKey = "syncBacklog.lastNotifiedAt.v1"

    private let defaults: UserDefaults
    let policy: SyncBacklogPolicy
    private let customDeliver: ((String, String) -> Void)?
    private let delegate = SyncBacklogNotificationDelegate()
    private var authorizationRequested = false

    init(defaults: UserDefaults = .standard, policy: SyncBacklogPolicy = SyncBacklogPolicy(),
         deliver: ((String, String) -> Void)? = nil) {
        self.defaults = defaults
        self.policy = policy
        customDeliver = deliver
    }

    /// 首次启动时请求通知权限（只弹一次系统询问）；结果只用于诊断记录。
    func requestAuthorizationIfNeeded() {
        guard customDeliver == nil, !authorizationRequested else { return }
        authorizationRequested = true
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            Task { @MainActor in
                FeedbackDiagnostics.shared.record("sync-backlog", "notification-authorization",
                    fields: ["granted": granted, "error": error?.localizedDescription ?? ""])
            }
        }
    }

    @discardableResult
    func evaluate(records: [MeetingRecord], lastContact: Date?, receiveEnabled: Bool, paired: Bool,
                  now: Date = Date()) -> SyncBacklog? {
        guard receiveEnabled, paired, let lastContact else { return nil }
        let backlog = SyncBacklogCalculator.backlog(records: records, lastContact: lastContact, now: now)
        guard !backlog.isEmpty else {
            // 积压已清空（iPhone 同步回来），下次重新累计，不沿用旧冷却。
            if defaults.object(forKey: Self.lastNotifiedKey) != nil {
                defaults.removeObject(forKey: Self.lastNotifiedKey)
                // 提醒发过之后积压被清空，顺手把通知中心里残留的旧横幅撤掉。
                if customDeliver == nil {
                    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notificationIdentifier])
                }
            }
            return backlog
        }
        let lastNotifiedAt = defaults.object(forKey: Self.lastNotifiedKey) as? Date
        guard policy.shouldNotify(count: backlog.count, oldestAge: backlog.oldestAge,
                                  lastNotifiedAt: lastNotifiedAt, now: now) else { return backlog }
        defaults.set(now, forKey: Self.lastNotifiedKey)
        deliver(title: L10n.format("有 {0} 条录音还没同步到 iPhone", String(backlog.count)),
                body: L10n.text("在 iPhone 上打开 TalkTuck，即可把新录音同步过去。"))
        FeedbackDiagnostics.shared.record("sync-backlog", "notification-posted",
            fields: ["count": backlog.count, "oldestMinutes": Int(backlog.oldestAge / 60)])
        return backlog
    }

    private func deliver(title: String, body: String) {
        if let customDeliver {
            customDeliver(title, body)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: Self.notificationIdentifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            guard let error else { return }
            Task { @MainActor in
                FeedbackDiagnostics.shared.record("sync-backlog", "notification-failed",
                    fields: ["code": (error as NSError).code, "message": error.localizedDescription])
            }
        }
    }
}
