import CryptoKit
import Foundation

/// 真实本机 HTTP（含 Range、慢速、500、错字节）下载测试：
/// 双源并发测速、失败切源、校验失败换源、断点续传。
final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var maxBytes: Int64 = 0
    private(set) var sawSpeed = false
    private(set) var regressed = false
    func record(_ update: ModelDownloadProgress) {
        lock.lock()
        if update.bytes < maxBytes { regressed = true }
        maxBytes = max(maxBytes, update.bytes)
        if update.bytesPerSecond > 0 { sawSpeed = true }
        lock.unlock()
    }
}

@main struct ModelDownloadSmoke {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func stats(_ base: URL) async throws -> [String: [String: Int]] {
        let (data, _) = try await URLSession.shared.data(from: base.appendingPathComponent("stats"))
        return try JSONDecoder().decode([String: [String: Int]].self, from: data)
    }

    static func run(_ name: String, urls: [URL], payload: Data, prefill: Int = 0) async throws -> Int64 {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("talktuck-download-\(name)-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = ModelDownloadFile(path: "Qwen3ASR/model.bin", bytes: Int64(payload.count),
                                     sha256: sha256(payload), urls: urls)
        if prefill > 0 {
            let partial = root.appendingPathComponent(file.path).appendingPathExtension("partial")
            try FileManager.default.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
            try payload.prefix(prefill).write(to: partial)
        }
        let box = Box()
        let plan = ModelDownloadPlan(files: [file])
        do {
            try await plan.install(at: root) { update in box.record(update) }
        } catch {
            precondition(box.maxBytes < file.bytes, "失败时不能报告已完成")
            throw error
        }
        let maxBytes = box.maxBytes
        precondition(!box.regressed, "\(name): 换源/重试时进度不能往回跳")
        let installed = root.appendingPathComponent(file.path)
        let received = try Data(contentsOf: installed)
        precondition(received == payload, "\(name): 下载内容必须与来源一致")
        precondition(maxBytes == file.bytes, "\(name): 进度必须走到文件总字节")
        precondition(!FileManager.default.fileExists(atPath: installed.path + "partial"), "\(name): 校验后不能留下 .partial")
        precondition(box.sawSpeed || urls.count > 1, "\(name): 下载中应报告速度")
        return maxBytes
    }

    static func main() async throws {
        guard CommandLine.arguments.count > 1, let base = URL(string: CommandLine.arguments[1]) else {
            fatalError("用法: ModelDownloadSmoke <fixture base URL>")
        }
        let (payload, _) = try await URLSession.shared.data(from: base.appendingPathComponent("fast/model.bin"))
        precondition(payload.count > 20 * 1024 * 1024, "夹具文件需要大于 16 MB 的分块大小")

        // 1. 慢速与快速源同时探测：慢源只应承担探测流量，主体走快源。
        let before = try await stats(base)
        _ = try await run("speed", urls: [base.appendingPathComponent("slow/model.bin"),
                                          base.appendingPathComponent("fast/model.bin")], payload: payload)
        let afterSpeed = try await stats(base)
        let slow = (afterSpeed["slow"]?["bytes"] ?? 0) - (before["slow"]?["bytes"] ?? 0)
        let fast = (afterSpeed["fast"]?["bytes"] ?? 0) - (before["fast"]?["bytes"] ?? 0)
        precondition(fast > slow * 4, "应优先用测速更快的来源：fast=\(fast) slow=\(slow)")

        // 2. 主源 HTTP 500：自动切到另一个来源。
        _ = try await run("bad", urls: [base.appendingPathComponent("bad/model.bin"),
                                        base.appendingPathComponent("fast/model.bin")], payload: payload)

        // 3. 主源返回错误字节：校验失败后换源整文件重下。
        let beforeCorrupt = try await stats(base)
        _ = try await run("corrupt", urls: [base.appendingPathComponent("corrupt/model.bin"),
                                            base.appendingPathComponent("fast/model.bin")], payload: payload)
        let afterCorrupt = try await stats(base)
        precondition((afterCorrupt["corrupt"]?["bytes"] ?? 0) - (beforeCorrupt["corrupt"]?["bytes"] ?? 0) > 0,
                     "错误字节来源必须被实际下载过才能证明换源生效")

        // 4. 断点续传：已有 8 MB 的 .partial，只下载剩余部分。
        let beforeResume = try await stats(base)
        _ = try await run("resume", urls: [base.appendingPathComponent("fast/model.bin")], payload: payload, prefill: 8 * 1024 * 1024)
        let afterResume = try await stats(base)
        let served = (afterResume["fast"]?["bytes"] ?? 0) - (beforeResume["fast"]?["bytes"] ?? 0)
        precondition(served < payload.count - 8 * 1024 * 1024 + 1024 * 1024, "续传必须跳过已有字节，实际传输 \(served)")

        // 5. 两个来源都不可用：报错且不落成品文件。
        var failed = false
        do {
            _ = try await run("both-fail", urls: [base.appendingPathComponent("bad/model.bin"),
                                                  base.appendingPathComponent("bad/model.bin?mirror=1")], payload: payload)
        } catch {
            failed = true
        }
        precondition(failed, "两源都失败必须报错")

        // 6. 看门狗按「多久没收到新数据」计时：慢但一直在收数据的连接能下完；完全静默的连接尽快超时。
        let client = ModelRangeClient(configuration: .ephemeral)
        defer { client.invalidate() }
        let trickleRange = ModelByteRange(offset: 0, length: 1_048_576, total: Int64(payload.count))
        let trickleStarted = Date()
        let trickle = try await client.fetch(trickleRange, from: base.appendingPathComponent("trickle/model.bin"), timeout: 1.0)
        precondition(trickle.count == 1_048_576, "慢速但持续在走的连接必须能下完")
        precondition(Date().timeIntervalSince(trickleStarted) > 2.5, "夹具应慢于旧的总时长看门狗上限（timeout+1 秒）")
        let stallStarted = Date()
        do {
            _ = try await client.fetch(ModelByteRange(offset: 0, length: 1_048_576, total: Int64(payload.count)),
                                        from: base.appendingPathComponent("stall/model.bin"), timeout: 1.0)
            preconditionFailure("不回数据的来源必须超时")
        } catch {
            precondition(Date().timeIntervalSince(stallStarted) < 5, "静默来源必须按无进展超时尽快放弃")
            precondition(error.localizedDescription.contains("超时"), "超时要报成超时而不是被当成用户取消：\(error.localizedDescription)")
        }

        // 7. 写盘前的磁盘空间预检：明显放不下时直接给出中文提示，不去下到一半。
        do {
            try ModelDownloadPlan.requireDiskSpace(for: 64 * 1024 * 1024 * 1024 * 1024, at: URL(fileURLWithPath: NSTemporaryDirectory()))
            preconditionFailure("空间不够时必须提前报错")
        } catch let error as OptionalModelError {
            precondition(error.localizedDescription.contains("磁盘空间不足"), "磁盘空间不足提示：\(error.localizedDescription)")
        }

        print("PASS: 双源测速择优、500 切源、校验失败换源、断点续传、进度单调、空闲看门狗、磁盘空间预检、双源失败不启用（真实本机 HTTP + Range）。")
    }
}
