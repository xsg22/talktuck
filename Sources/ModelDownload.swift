import CryptoKit
import Foundation

/// 统一模型下载引擎：与 iPhone 端一致的做法——
/// 每个文件同时准备国内与海外地址，先小范围探测速度，快的源优先；
/// 按 16 MB 一段用 HTTP Range 下载，中断后从已有字节继续；单个源失败自动换下一个源。
enum ModelDownloadPhase: Sendable {
    case connecting, downloading, switchingSource, verifying
}

struct ModelDownloadProgress: Sendable {
    let phase: ModelDownloadPhase
    let bytes: Int64
    var bytesPerSecond: Int64 = 0
    var fileIndex: Int = 0
    var fileCount: Int = 0
}

struct ModelDownloadFile: Sendable {
    let path: String
    let bytes: Int64
    let sha256: String
    /// 同一文件的候选来源，顺序只是初始顺序，实际以测速结果决定。
    let urls: [URL]

    init(path: String, bytes: Int64, sha256: String, urls: [URL]) {
        self.path = path
        self.bytes = bytes
        self.sha256 = sha256
        self.urls = urls
    }
}

struct ModelDownloadPlan: Sendable {
    let files: [ModelDownloadFile]

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    /// 幂等安装：已存在的同名文件校验通过即复用；未下完的 `.partial` 从断点继续。
    func install(at root: URL, progress: @escaping @Sendable (ModelDownloadProgress) -> Void) async throws {
        guard !files.isEmpty else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let client = ModelRangeClient(configuration: .ephemeral)
        defer { client.invalidate() }
        let rater = ModelSourceRater()
        var completed: Int64 = 0
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let context = (index + 1, files.count)
            let destination = root.appendingPathComponent(file.path)
            if try await Self.verify(destination, file: file) {
                completed += file.bytes
                progress(.init(phase: .verifying, bytes: completed, fileIndex: context.0, fileCount: context.1))
                continue
            }
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let partial = destination.appendingPathExtension("partial")
            var banned: [URL] = []
            fileLoop: while true {
                var written = Self.size(of: partial)
                if written > file.bytes {
                    try? fm.removeItem(at: partial)
                    written = 0
                }
                var sources: [URL] = []
                var lastSource: URL?
                while written < file.bytes {
                    try Task.checkCancellation()
                    if sources.isEmpty {
                        progress(.init(phase: .connecting, bytes: completed + written, fileIndex: context.0, fileCount: context.1))
                        sources = await rater.rank(file.urls.filter { !banned.contains($0) }, file: file, offset: written)
                        try Task.checkCancellation()
                        guard !sources.isEmpty else {
                            try? fm.removeItem(at: partial)
                            throw OptionalModelError.message("模型下载来源都不可用，请检查网络后重试。")
                        }
                    }
                    let source = try await Self.fetchChunk(of: file, into: partial, completed: completed,
                                                           sources: sources, client: client, context: context, progress: progress)
                    lastSource = source
                    if let position = sources.firstIndex(of: source), position != sources.startIndex {
                        sources.remove(at: position)
                        sources.insert(source, at: 0)
                    }
                    written = Self.size(of: partial)
                }
                progress(.init(phase: .verifying, bytes: completed + written, fileIndex: context.0, fileCount: context.1))
                if try await Self.verify(partial, file: file) { break fileLoop }
                // 校验失败视为该来源文件不可信，换下一个来源整文件重下，两个来源都失败才报错。
                try? fm.removeItem(at: partial)
                if let lastSource, !banned.contains(lastSource) { banned.append(lastSource) }
                if banned.count >= Set(file.urls).count {
                    throw OptionalModelError.message("\(file.path) 校验失败，两个来源都未通过，请稍后重试。")
                }
            }
            try Task.checkCancellation()
            if fm.fileExists(atPath: destination.path) { try? fm.removeItem(at: destination) }
            try fm.moveItem(at: partial, to: destination)
            completed += file.bytes
        }
    }

    /// 下载下一段（最多 16 MB），失败时自动尝试下一个来源，返回真正成功的来源。
    static func fetchChunk(of file: ModelDownloadFile, into partial: URL, completed: Int64,
                           sources: [URL], client: ModelRangeClient,
                           context: (Int, Int),
                           progress: @escaping @Sendable (ModelDownloadProgress) -> Void) async throws -> URL {
        let offset = size(of: partial)
        let length = min(file.bytes - offset, 16 * 1024 * 1024)
        guard length > 0 else { return sources[0] }
        let range = ModelByteRange(offset: offset, length: length, total: file.bytes)
        var lastError: Error = OptionalModelError.message("模型下载失败。")
        for (position, source) in sources.enumerated() {
            try Task.checkCancellation()
            if position > 0 {
                progress(.init(phase: .switchingSource, bytes: completed + offset, fileIndex: context.0, fileCount: context.1))
            }
            let data: Data
            do {
                data = try await client.fetch(range, from: source, timeout: 20) { chunkBytes, speed in
                    progress(.init(phase: .downloading, bytes: completed + offset + chunkBytes, bytesPerSecond: speed,
                                   fileIndex: context.0, fileCount: context.1))
                }
            } catch {
                try Task.checkCancellation()
                lastError = error
                continue
            }
            try Task.checkCancellation()
            if offset == 0 {
                try data.write(to: partial, options: .atomic)
            } else {
                let handle = try FileHandle(forWritingTo: partial)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(offset))
                try handle.write(contentsOf: data)
            }
            return source
        }
        throw lastError
    }

    static func size(of url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func verify(_ url: URL, file: ModelDownloadFile) async throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path), size(of: url) == file.bytes else { return false }
        return try await Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hash = SHA256()
            while let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty {
                try Task.checkCancellation()
                hash.update(data: bytes)
            }
            return hash.finalize().map { String(format: "%02x", $0) }.joined() == file.sha256
        }.value
    }
}

struct ModelByteRange: Sendable {
    let offset: Int64
    let length: Int64
    let total: Int64

    var bounds: String { "\(offset)-\(offset + length - 1)" }

    func accepts(_ response: HTTPURLResponse) -> Bool {
        let contentRange = response.value(forHTTPHeaderField: "Content-Range")
        switch response.statusCode {
        case 200 where contentRange == nil:
            return offset == 0 && length == total
        case 200, 206:
            // ModelScope 对小型 Git blob 会回 200 + 精确 Content-Range。
            return contentRange == "bytes \(bounds)/\(total)"
        default:
            return false
        }
    }
}

/// 每次任务只接收一个有界片段，并复用同一条连接下载后续片段。
final class ModelRangeClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Transfer {
        let range: ModelByteRange
        let continuation: CheckedContinuation<Data, Error>
        let report: @Sendable (Int64, Int64) -> Void
        var data = Data()
        var failure: Error?
        var lastReportAt = ProcessInfo.processInfo.systemUptime
        var lastReportedBytes: Int64 = 0
    }

    private let lock = NSLock()
    private var transfers: [Int: Transfer] = [:]
    private var session: URLSession!

    init(configuration: URLSessionConfiguration) {
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func invalidate() { session.invalidateAndCancel() }

    func fetch(_ range: ModelByteRange, from url: URL, timeout: TimeInterval,
               report: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("bytes=\(range.bounds)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: request)
        // URLSession 的 timeoutIntervalForResource 对"TCP 连不上也不回 RST"的源（比如国内直连 huggingface.co）
        // 不会按时触发，曾经让整轮下载卡在第一个文件。这里加一个硬性看门狗，到点直接取消这条请求。
        let watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((timeout + 1) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.lock.lock()
            let pending = self.transfers[task.taskIdentifier] != nil
            self.lock.unlock()
            if pending { task.cancel() }
        }
        defer { watchdog.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    task.cancel()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                transfers[task.taskIdentifier] = Transfer(range: range, continuation: continuation, report: report)
                task.resume()
                lock.unlock()
            }
        } onCancel: {
            self.lock.lock()
            let pending = self.transfers[task.taskIdentifier] != nil
            self.lock.unlock()
            if pending { task.cancel() }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        let id = dataTask.taskIdentifier
        let disposition: URLSession.ResponseDisposition
        if let range = transfers[id]?.range, let http = response as? HTTPURLResponse, range.accepts(http) {
            disposition = .allow
        } else {
            transfers[id]?.failure = OptionalModelError.message("模型下载响应无效（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）。")
            disposition = .cancel
        }
        lock.unlock()
        completionHandler(disposition)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let id = dataTask.taskIdentifier
        var transfer = transfers.removeValue(forKey: id)
        if transfer != nil {
            let count = Int64(transfer!.data.count) + Int64(data.count)
            if transfer!.failure != nil || count > transfer!.range.length {
                transfer!.failure = OptionalModelError.message("模型下载数据超出预期，已停止。")
                lock.unlock()
                dataTask.cancel()
                lock.lock()
            } else {
                transfer!.data.append(data)
                let now = ProcessInfo.processInfo.systemUptime
                let elapsed = now - transfer!.lastReportAt
                if elapsed >= 0.25 || count == transfer!.range.length {
                    let speed = Int64(Double(count - transfer!.lastReportedBytes) / max(elapsed, 0.001))
                    transfer!.report(count, speed)
                    transfer!.lastReportAt = now
                    transfer!.lastReportedBytes = count
                }
            }
            if let value = transfer { transfers[id] = value }
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let transfer = transfers.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let transfer else { return }
        if let failure = transfer.failure ?? error {
            transfer.continuation.resume(throwing: failure)
        } else if transfer.data.count == Int(transfer.range.length) {
            transfer.continuation.resume(returning: transfer.data)
        } else {
            transfer.continuation.resume(throwing: OptionalModelError.message("模型下载不完整，已保留进度待续传。"))
        }
    }
}

/// 一轮下载内复用测速结果：同一个源只探测一次。
/// 国内直连 huggingface.co 常见"连不上、也不回错误"，每个文件都重新探测会平白多等十几次超时。
final class ModelSourceRater: @unchecked Sendable {
    private let lock = NSLock()
    private var scores: [String: TimeInterval] = [:]

    func rank(_ candidates: [URL], file: ModelDownloadFile, offset: Int64) async -> [URL] {
        let unique = candidates.reduce(into: [URL]()) { result, url in
            if !result.contains(url) { result.append(url) }
        }
        guard unique.count > 1 else { return unique }
        lock.lock()
        var known: [(URL, TimeInterval)] = unique.compactMap { url in
            scores[Self.key(url)].map { (url, $0) }
        }
        lock.unlock()
        let unknown = unique.filter { url in !known.contains { $0.0 == url } }
        if !unknown.isEmpty {
            let measured = await Self.probe(unknown, file: file, offset: offset)
            lock.lock()
            for (url, score) in measured { scores[Self.key(url)] = score }
            lock.unlock()
            known.append(contentsOf: measured)
        }
        let order = Dictionary(uniqueKeysWithValues: unique.enumerated().map { ($1.absoluteString, $0) })
        return known.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            return (order[lhs.0.absoluteString] ?? 0) < (order[rhs.0.absoluteString] ?? 0)
        }.map { $0.0 }
    }

    /// 测速结论按主机名复用：同一台 CDN 换了文件也不会变快。
    private static func key(_ url: URL) -> String { url.host ?? url.absoluteString }

    private static func probe(_ urls: [URL], file: ModelDownloadFile, offset: Int64) async -> [(URL, TimeInterval)] {
        let probeLength = min(262_144, max(1, file.bytes - min(offset, max(0, file.bytes - 1))))
        let range = ModelByteRange(offset: min(offset, max(0, file.bytes - probeLength)), length: probeLength, total: file.bytes)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 8
        let client = ModelRangeClient(configuration: config)
        defer { client.invalidate() }
        return await withTaskGroup(of: (URL, TimeInterval).self) { group in
            for url in urls {
                group.addTask {
                    let start = ProcessInfo.processInfo.systemUptime
                    do {
                        _ = try await client.fetch(range, from: url, timeout: 8)
                        return (url, ProcessInfo.processInfo.systemUptime - start)
                    } catch {
                        return (url, .infinity)
                    }
                }
            }
            var scores: [(URL, TimeInterval)] = []
            for await score in group { scores.append(score) }
            return scores
        }
    }
}

extension ModelDownloadPlan {
    /// 兼容入口：单次排序，不复用测速结果。
    static func rankedSources(_ candidates: [URL], file: ModelDownloadFile, offset: Int64) async -> [URL] {
        await ModelSourceRater().rank(candidates, file: file, offset: offset)
    }
}
