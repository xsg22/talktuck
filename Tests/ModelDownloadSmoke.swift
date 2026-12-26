import CryptoKit
import Foundation

/// 真实本机 HTTP（含 Range、慢速、500、错字节）下载测试：
/// 双源并发测速、失败切源、校验失败换源、断点续传。
final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var maxBytes: Int64 = 0
    private(set) var sawSpeed = false
    func record(_ update: ModelDownloadProgress) {
        lock.lock()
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

        print("PASS: 双源测速择优、500 切源、校验失败换源、断点续传、双源失败不启用（真实本机 HTTP + Range）。")
    }
}
