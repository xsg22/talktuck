import Foundation
import Combine

/// 已配对 iPhone 通过「同步到 Mac」传来的每日回顾，按日期保存在本机。
/// iPhone 未配对时调用方（`AppState.syncediPhoneReview(for:)`）不会读取这里，
/// 回顾页回落到用本机录音推导的 `DailyReviewDigest`。
@MainActor final class SyncedDailyReviews: ObservableObject {
    private struct Payload: Codable {
        let schemaVersion: Int
        let reviews: [LANSyncDailyReview]
    }

    @Published private(set) var byDay: [String: LANSyncDailyReview] = [:]
    private let directory: URL
    private let file: URL
    private let limit = 730

    init(root: URL) {
        directory = root.appendingPathComponent("DailyReviews", isDirectory: true)
        file = directory.appendingPathComponent("iphone.json")
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: file),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return }
        byDay = Dictionary(payload.reviews.map { ($0.day, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    func review(for dayKey: String) -> LANSyncDailyReview? { byDay[dayKey] }

    /// 同一天以 generatedAt 较新的报告为准；内容没变时不写盘也不触发重绘。
    func merge(_ reviews: [LANSyncDailyReview]) throws {
        var next = byDay
        var changed = false
        for review in reviews {
            try review.validate()
            if let existing = next[review.day], review.generatedAt < existing.generatedAt { continue }
            if next[review.day] == review { continue }
            next[review.day] = review
            changed = true
        }
        guard changed else { return }
        if next.count > limit {
            for day in next.keys.sorted().prefix(next.count - limit) { next.removeValue(forKey: day) }
        }
        let payload = Payload(schemaVersion: 1, reviews: next.values.sorted { $0.day < $1.day })
        let data = try JSONEncoder().encode(payload)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
        byDay = next
    }

    /// 关闭「每日回顾」同步内容时清掉从 iPhone 收到的报告，回顾页回到按本机录音整理。
    func removeAll() {
        guard !byDay.isEmpty else { return }
        byDay = [:]
        try? FileManager.default.removeItem(at: file)
    }
}