import Foundation

/// 验证 Mac 同步积压提醒：数量/时长/最短等待/冷却策略、积压统计的筛选条件、
/// 通知投递与冷却持久化、积压清空后重置。不依赖真实通知中心或用户资料库。
@main struct SyncBacklogSmoke {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let policy = SyncBacklogPolicy()
        let base = Date(timeIntervalSince1970: 1_800_000_000)

        // 1) 策略：数量、时长、最短等待、冷却。
        check(!policy.shouldNotify(count: 0, oldestAge: 3600, lastNotifiedAt: nil, now: base), "无积压不提醒")
        check(!policy.shouldNotify(count: 5, oldestAge: 5 * 60, lastNotifiedAt: nil, now: base), "未满最短等待不提醒")
        check(policy.shouldNotify(count: 3, oldestAge: 11 * 60, lastNotifiedAt: nil, now: base), "达到条数阈值且已等待应提醒")
        check(!policy.shouldNotify(count: 2, oldestAge: 11 * 60, lastNotifiedAt: nil, now: base), "条数不够且时长未到不提醒")
        check(policy.shouldNotify(count: 1, oldestAge: 2 * 3600 + 1, lastNotifiedAt: nil, now: base), "单条等到时长阈值应提醒")
        check(policy.shouldNotify(count: 4, oldestAge: 3600, lastNotifiedAt: base.addingTimeInterval(-6 * 3600 - 1), now: base), "冷却结束后可再次提醒")
        check(!policy.shouldNotify(count: 4, oldestAge: 3600, lastNotifiedAt: base.addingTimeInterval(-3600), now: base), "冷却期内不重复提醒")

        // 2) 积压统计：只算 Mac 本机定稿、晚于 iPhone 上次联系时间、且符合同步投影条件的录音。
        let lastContact = base.addingTimeInterval(-24 * 3600)
        func record(_ title: String, updated: Date, created: Date? = nil, source: RecordingOrigin = .macos,
                    status: MeetingStatus = .completed, audioFiles: [String] = ["audio.m4a"],
                    pending: [String] = [], audioRemoved: Bool = false) -> MeetingRecord {
            var item = MeetingRecord(title: title, created: created ?? updated, text: "文字", audioFiles: audioFiles,
                                     status: status, updated: updated)
            item.source = source
            item.pendingAudioFiles = pending
            item.audioRemoved = audioRemoved
            return item
        }
        let session = UUID()
        let candidates = [
            record("本机定稿", updated: base.addingTimeInterval(-3 * 3600)),                       // 算：最久 3h
            record("刚定稿", updated: base.addingTimeInterval(-20 * 60)),                          // 算：20min
            record("纯文字", updated: base.addingTimeInterval(-3600), audioFiles: [], audioRemoved: true), // 算
            record("稳定归档", updated: base.addingTimeInterval(-2 * 3600), audioFiles: ["capture_" + session.uuidString + ".aacarchive"]), // 算
        ]
        let ignored = [
            record("上次同步前", updated: lastContact.addingTimeInterval(-1)),
            record("同步时刻", updated: lastContact),
            record("iPhone 来源", updated: base, source: .iphone),
            record("手表来源", updated: base, source: .watch),
            record("录音中", updated: base, status: .recording),
            record("转写中", updated: base, status: .transcribing),
            record("待定稿", updated: base, pending: ["part.m4a"]),
            record("多段音频", updated: base, audioFiles: ["a.m4a", "b.m4a"]),
            record("无音频无文字", updated: base, audioFiles: []),
            record("空标题", updated: base, audioFiles: ["audio.m4a"]),
        ].map { item -> MeetingRecord in
            var copy = item
            if copy.title == "空标题" { copy.title = "   " }
            return copy
        }
        let backlog = SyncBacklogCalculator.backlog(records: candidates + ignored, lastContact: lastContact, now: base)
        check(backlog.count == 4, "只统计本机可同步的新录音，实际为 \(backlog.count)")
        check(abs(backlog.oldestAge - 3 * 3600) < 0.01, "最久等待时长应为 3 小时，实际为 \(backlog.oldestAge)")
        let filtered = SyncBacklogCalculator.backlog(records: ignored, lastContact: lastContact, now: base)
        check(filtered.count == 0, "被忽略的记录不应计入积压，实际为 \(filtered.count)")

        // 3) 通知状态机：门控、阈值、冷却、清空重置。
        let suite = "SyncBacklogSmoke-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        var delivered: [(String, String)] = []
        let notifier = SyncBacklogNotifier(defaults: defaults, policy: policy, deliver: { delivered.append(($0, $1)) })

        // 门控：未配对 / 关闭接收 / 从未联系都不提醒。
        var gate = [record("新录音", updated: base.addingTimeInterval(-3 * 3600))]
        let nilContact = notifier.evaluate(records: gate, lastContact: nil, receiveEnabled: true, paired: true, now: base)
        check(nilContact == nil && delivered.isEmpty, "没有联系记录时不提醒")
        notifier.evaluate(records: gate, lastContact: lastContact, receiveEnabled: false, paired: true, now: base)
        notifier.evaluate(records: gate, lastContact: lastContact, receiveEnabled: true, paired: false, now: base)
        check(delivered.isEmpty, "关闭接收或未配对时不提醒")

        // 单条且等待 20 分钟：不满足任何阈值，不提醒。
        gate = [record("新录音", updated: base.addingTimeInterval(-20 * 60))]
        notifier.evaluate(records: gate, lastContact: lastContact, receiveEnabled: true, paired: true, now: base)
        check(delivered.isEmpty, "单条未到时长阈值不提醒")
        check(defaults.object(forKey: SyncBacklogNotifier.lastNotifiedKey) == nil, "未提醒时不应记录冷却时间")

        // 同一条等待满 2 小时后应提醒；文案带条数。
        notifier.evaluate(records: gate, lastContact: lastContact, receiveEnabled: true, paired: true, now: base.addingTimeInterval(2 * 3600))
        check(delivered.count == 1, "单条满时长阈值应提醒一次")
        check(delivered.first?.0 == L10n.format("有 {0} 条录音还没同步到 iPhone", "1"), "通知标题应带条数，实际为 \(delivered.first?.0 ?? "nil")")
        check(delivered.first?.1 == L10n.text("在 iPhone 上打开 TalkTuck，即可把新录音同步过去。"), "通知正文应引导在 iPhone 打开 TalkTuck")

        // 4) 达到条数阈值（3 条且已等待 10 分钟以上）立即提醒，不受单条时长限制。
        let suite2 = "SyncBacklogSmoke-" + UUID().uuidString
        let defaults2 = UserDefaults(suiteName: suite2)!
        defaults2.removePersistentDomain(forName: suite2)
        var delivered2: [(String, String)] = []
        let notifier2 = SyncBacklogNotifier(defaults: defaults2, policy: policy, deliver: { delivered2.append(($0, $1)) })
        let three = (0..<3).map { record("录音\($0)", updated: base.addingTimeInterval(-15 * 60)) }
        notifier2.evaluate(records: three, lastContact: lastContact, receiveEnabled: true, paired: true, now: base)
        check(delivered2.count == 1, "3 条且等待 15 分钟应提醒")
        check(delivered2.first?.0 == L10n.format("有 {0} 条录音还没同步到 iPhone", "3"), "通知标题应为 3 条")

        // 冷却期内不重复提醒；冷却结束后再提醒一次。
        notifier2.evaluate(records: three, lastContact: lastContact, receiveEnabled: true, paired: true, now: base.addingTimeInterval(3600))
        check(delivered2.count == 1, "冷却期内不应重复提醒")
        notifier2.evaluate(records: three, lastContact: lastContact, receiveEnabled: true, paired: true, now: base.addingTimeInterval(6 * 3600 + 1))
        check(delivered2.count == 2, "冷却结束后应再次提醒")

        // 清空后重置：iPhone 同步回来不再提醒，并清除冷却；下一批积压可重新提醒。
        notifier2.evaluate(records: three, lastContact: base.addingTimeInterval(6 * 3600 + 100), receiveEnabled: true, paired: true, now: base.addingTimeInterval(6 * 3600 + 120))
        check(defaults2.object(forKey: SyncBacklogNotifier.lastNotifiedKey) == nil, "积压清空后应清除冷却记录")
        check(delivered2.count == 2, "积压清空时不提醒")
        let fresh = (0..<3).map { record("新录音\($0)", updated: base.addingTimeInterval(6 * 3600 + 100)) }
        notifier2.evaluate(records: fresh, lastContact: lastContact, receiveEnabled: true, paired: true, now: base.addingTimeInterval(6 * 3600 + 120 + 11 * 60))
        check(delivered2.count == 3, "积压清空后新一批达到阈值应重新提醒")

        // 5) 4 条但最早一条还不到最短等待时间（5 分钟）：暂不提醒。
        let suite3 = "SyncBacklogSmoke-" + UUID().uuidString
        let defaults3 = UserDefaults(suiteName: suite3)!
        defaults3.removePersistentDomain(forName: suite3)
        var delivered3: [(String, String)] = []
        let notifier3 = SyncBacklogNotifier(defaults: defaults3, policy: policy, deliver: { delivered3.append(($0, $1)) })
        let tooFresh = (0..<4).map { record("新鲜\($0)", updated: base.addingTimeInterval(-5 * 60)) }
        notifier3.evaluate(records: tooFresh, lastContact: lastContact, receiveEnabled: true, paired: true, now: base)
        check(delivered3.isEmpty, "未满最短等待时间不提醒")

        for suite in [suite, suite2, suite3] { UserDefaults().removePersistentDomain(forName: suite) }
        print("SyncBacklogSmoke: PASS")
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
        if !condition() { fatalError("SyncBacklogSmoke 失败（第 \(line) 行）：\(message)") }
    }
}
