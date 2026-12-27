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
    var bytes: Int64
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
        // 换源重下当前分块时已报字节会回退，这里只向外报告达到过的最高进度，进度条不回跳。
        let smoother = ModelSpeedSmoother()
        let limiter = ModelProgressClamp { update in
            var value = update
            if value.phase == .downloading { value.bytesPerSecond = smoother.update(update.bytesPerSecond) }
            progress(value)
        }
        var completed: Int64 = 0
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let context = (index + 1, files.count)
            let destination = root.appendingPathComponent(file.path)
            if try await Self.verify(destination, file: file) {
                completed += file.bytes
                limiter.send(.init(phase: .verifying, bytes: completed, fileIndex: context.0, fileCount: context.1))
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
                try Self.requireDiskSpace(for: file.bytes - written, at: root)
                var sources: [URL] = []
                var lastSource: URL?
                while written < file.bytes {
                    try Task.checkCancellation()
                    if sources.isEmpty {
                        let candidates = file.urls.filter { !banned.contains($0) }
                        // 只有真的要重新测速时才显示「正在选择更快的下载来源」，多文件下载时后续文件直接沿用测速结果。
                        if rater.needsProbe(candidates) {
                            limiter.send(.init(phase: .connecting, bytes: completed + written, fileIndex: context.0, fileCount: context.1))
                        }
                        sources = await rater.rank(candidates, file: file, offset: written)
                        try Task.checkCancellation()
                        guard !sources.isEmpty else {
                            try? fm.removeItem(at: partial)
                            throw OptionalModelError.message("模型下载来源都不可用，请检查网络后重试。")
                        }
                    }
                    let source = try await Self.fetchChunk(of: file, into: partial, completed: completed,
                                                           sources: sources, client: client, context: context,
                                                           progress: { limiter.send($0) })
                    lastSource = source
                    if let position = sources.firstIndex(of: source), position != sources.startIndex {
                        sources.remove(at: position)
                        sources.insert(source, at: 0)
                    }
                    written = Self.size(of: partial)
                }
                limiter.send(.init(phase: .verifying, bytes: completed + written, fileIndex: context.0, fileCount: context.1))
                if try await Self.verify(partial, file: file) { break fileLoop }
                // 校验失败视为该来源文件不可信，换下一个来源整文件重下，所有来源都失败才报错。
                try? fm.removeItem(at: partial)
                if let lastSource, !banned.contains(lastSource) { banned.append(lastSource) }
                if banned.count >= Set(file.urls).count {
                    throw OptionalModelError.message("\(file.path) 校验失败，所有下载来源都未通过，请稍后重试。")
                }
            }
            try Task.checkCancellation()
            if fm.fileExists(atPath: destination.path) { try? fm.removeItem(at: destination) }
            try fm.moveItem(at: partial, to: destination)
            completed += file.bytes
        }
    }

    /// 写盘前按「还没下完的字节 + 同量余量（最多 256 MB）」检查可用空间，避免下到一半写满磁盘。
    static func requireDiskSpace(for remaining: Int64, at root: URL) throws {
        guard remaining > 0,
              let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let capacity = values.volumeAvailableCapacityForImportantUsage, capacity > 0 else { return }
        let required = remaining + min(remaining, 256 * 1024 * 1024)
        guard capacity < required else { return }
        let need = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
        let free = ByteCountFormatter.string(fromByteCount: capacity, countStyle: .file)
        throw OptionalModelError.message("磁盘空间不足：本次下载还需约 \(need)，当前可用约 \(free)。请清理空间后重试，已下载的部分会保留。")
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
        // 所有来源都失败时，隔 1.5 秒再按同样的顺序重试一轮，避免一次短暂断网就中断整个下载。
        for attempt in 0..<2 {
            for (position, source) in sources.enumerated() {
                try Task.checkCancellation()
                if position > 0 || attempt > 0 {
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
            if attempt == 0 { try await Task.sleep(nanoseconds: 1_500_000_000) }
        }
        throw lastError
    }

    static func size(of url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// 直接在当前异步上下文里分块算 SHA-256（非隔离 async 函数本身不在主线程跑），这样取消能马上中断大文件校验。
    static func verify(_ url: URL, file: ModelDownloadFile) async throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path), size(of: url) == file.bytes else { return false }
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == file.sha256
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
        let startedAt = ProcessInfo.processInfo.systemUptime
        var lastActivityAt = ProcessInfo.processInfo.systemUptime
    }

    private let lock = NSLock()
    private var transfers: [Int: Transfer] = [:]
    private var session: URLSession!

    init(configuration: URLSessionConfiguration) {
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func invalidate() { session.invalidateAndCancel() }

    /// 看门狗检查：0 = 请求已结束；1 = 仍在正常推进；2 = 已判定超时并写入失败原因。
    private func watchdogCheck(_ id: Int, timeout: TimeInterval, totalTimeout: TimeInterval?) -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard var transfer = transfers[id] else { return 0 }
        let now = ProcessInfo.processInfo.systemUptime
        let idle = now - transfer.lastActivityAt
        let total = now - transfer.startedAt
        if idle > timeout || (totalTimeout.map { total > $0 } ?? false) {
            transfer.failure = OptionalModelError.message("模型下载超时。较长时间没有收到新数据，请检查网络后重试。")
            transfers[id] = transfer
            return 2
        }
        return 1
    }

    /// `timeout` 是「多久没收到新数据」的空闲超时：收到响应或数据就重新计时，慢速但一直在走的连接不会被误杀。
    /// `totalTimeout` 是可选的整段上限（只给测速用）。
    func fetch(_ range: ModelByteRange, from url: URL, timeout: TimeInterval, totalTimeout: TimeInterval? = nil,
               report: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("bytes=\(range.bounds)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: request)
        // URLSession 的 timeoutIntervalForResource 对"TCP 连不上也不回 RST"的源（比如国内直连 huggingface.co）
        // 不会按时触发，曾经让整轮下载卡在第一个文件。看门狗只按「无进展」计时，到点先写明失败原因再取消请求，
        // 这样上层能把这次取消识别为超时换源，而不是当成用户点了取消。
        let watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { return }
                guard let self else { return }
                switch self.watchdogCheck(task.taskIdentifier, timeout: timeout, totalTimeout: totalTimeout) {
                case 0: return
                case 2: task.cancel(); return
                default: continue
                }
            }
        }
        defer { watchdog.cancel() }
        do {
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
        } catch let error as URLError where error.code == .timedOut {
            // URLSession 自己的请求超时与看门狗统一成同一条可读提示，上层才能和"用户取消"区分开。
            throw OptionalModelError.message("模型下载超时。较长时间没有收到新数据，请检查网络后重试。")
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        let id = dataTask.taskIdentifier
        let disposition: URLSession.ResponseDisposition
        if let range = transfers[id]?.range, let http = response as? HTTPURLResponse, range.accepts(http) {
            transfers[id]?.lastActivityAt = ProcessInfo.processInfo.systemUptime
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
        var overflow = false
        var reporter: (@Sendable (Int64, Int64) -> Void)?
        var reportValue: (Int64, Int64)?
        // 原地更新 transfer（不要在锁外移除再放回），否则看门狗/取消恰好在这个窗口会漏判成"任务已结束"。
        if var transfer = transfers[id] {
            let count = Int64(transfer.data.count) + Int64(data.count)
            if transfer.failure != nil || count > transfer.range.length {
                transfer.failure = OptionalModelError.message("模型下载数据超出预期，已停止。")
                overflow = true
            } else {
                transfer.data.append(data)
                let now = ProcessInfo.processInfo.systemUptime
                transfer.lastActivityAt = now
                let elapsed = now - transfer.lastReportAt
                if elapsed >= 0.25 || count == transfer.range.length {
                    reportValue = (count, Int64(Double(count - transfer.lastReportedBytes) / max(elapsed, 0.001)))
                    reporter = transfer.report
                    transfer.lastReportAt = now
                    transfer.lastReportedBytes = count
                }
            }
            transfers[id] = transfer
        }
        lock.unlock()
        if overflow { dataTask.cancel() }
        if let reporter, let reportValue { reporter(reportValue.0, reportValue.1) }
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

    /// 是否还有没测过速的来源需要探测（决定要不要进入「选择下载来源」阶段）。
    func needsProbe(_ candidates: [URL]) -> Bool {
        var seen = Set<String>()
        let hosts = candidates.map(Self.key).filter { seen.insert($0).inserted }
        guard hosts.count > 1 else { return false }
        lock.lock(); defer { lock.unlock() }
        return hosts.contains { scores[$0] == nil }
    }

    func rank(_ candidates: [URL], file: ModelDownloadFile, offset: Int64) async -> [URL] {
        let unique = candidates.reduce(into: [URL]()) { result, url in
            if !result.contains(url) { result.append(url) }
        }
        guard unique.count > 1 else { return unique }
        var known = cachedScores(for: unique)
        let unknown = unique.filter { url in !known.contains { $0.0 == url } }
        if !unknown.isEmpty {
            let measured = await Self.probe(unknown, file: file, offset: offset)
            store(measured)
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

    private func cachedScores(for unique: [URL]) -> [(URL, TimeInterval)] {
        lock.lock(); defer { lock.unlock() }
        return unique.compactMap { url in scores[Self.key(url)].map { (url, $0) } }
    }

    private func store(_ measured: [(URL, TimeInterval)]) {
        lock.lock(); defer { lock.unlock() }
        for (url, score) in measured { scores[Self.key(url)] = score }
    }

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
                        // 探测最多给 8 秒整段上限（4 秒没新数据就放弃）：256 KB 都要 8 秒以上的源只配排在最后兜底。
                        _ = try await client.fetch(range, from: url, timeout: 4, totalTimeout: 8)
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

/// 让界面上的下载速度平稳一些：瞬时采样在每个分块开始、小文件收尾时会突然掉到几百 KB/s，
/// 用指数滑动平均压掉这种抖动，只在明显持续变化时才跟着变。
private final class ModelSpeedSmoother: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Double = 0

    func update(_ sample: Int64) -> Int64 {
        guard sample > 0 else { return 0 }
        lock.lock(); defer { lock.unlock() }
        value = value == 0 ? Double(sample) : value * 0.75 + Double(sample) * 0.25
        return Int64(value)
    }
}

/// 只让进度往前走：换源、重试当前分块时，已报告的字节数不小于此前报告过的最大值。
private final class ModelProgressClamp: @unchecked Sendable {
    private let lock = NSLock()
    private var highWater: Int64 = 0
    private let sink: @Sendable (ModelDownloadProgress) -> Void

    init(_ sink: @escaping @Sendable (ModelDownloadProgress) -> Void) { self.sink = sink }

    func send(_ update: ModelDownloadProgress) {
        lock.lock()
        var value = update
        if value.bytes < highWater { value.bytes = highWater } else { highWater = value.bytes }
        lock.unlock()
        sink(value)
    }
}

extension ModelDownloadPlan {
    /// 兼容入口：单次排序，不复用测速结果。
    static func rankedSources(_ candidates: [URL], file: ModelDownloadFile, offset: Int64) async -> [URL] {
        await ModelSourceRater().rank(candidates, file: file, offset: offset)
    }
}
