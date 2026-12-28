import Foundation

private struct LANSyncEnvelope: Codable {
    let id: UUID
    var request: LANSyncRequest?
    var accepted: Bool?
    var reuseAudio: Bool? = nil
    /// 可选响应字节：目前只给 CloudSync 局域网 Vault 命令按块回传数据（≤64KB 分片）。
    var response: Data? = nil

    init(id: UUID, request: LANSyncRequest? = nil, accepted: Bool? = nil, reuseAudio: Bool? = nil, response: Data? = nil) {
        self.id = id; self.request = request; self.accepted = accepted; self.reuseAudio = reuseAudio; self.response = response
    }
}

/// Stop-and-wait transport bounds network buffering and means a successful
/// acknowledgement is evidence of receiver acceptance, not mere submission.
@MainActor final class LANSyncRPC {
    enum Failure: Error { case unavailable, rejected, timeout, malformed }
    private let channel: LANSyncChannel
    private let stagingRoot: URL?
    private let publish: ((LANSyncRecord, [URL]) async throws -> Void)?
    private let canReuse: ((LANSyncRecord) async throws -> Bool)?
    private let publishDailyReviews: (([LANSyncDailyReview]) async throws -> Void)?
    private let vaultHandler: ((Data) async throws -> Data)?
    private let publishVoiceprints: ((LANSyncVoiceprintBatch) async throws -> Void)?
    /// 新 Mac 的接收端已改为双向 Vault；旧版 iPhone 发来录音暂存协议时回调给界面提示升级。
    private let onLegacyRecordRequest: (() -> Void)?
    private let onActivity: (() -> Void)?
    private var receiver: LANSyncReceiver?
    private var receiving = false
    private struct Reply { var reuseAudio: Bool; var response: Data? }
    private var pending: (UUID, CheckedContinuation<Reply, Error>)?
    private var timer: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?

    init(channel: LANSyncChannel, stagingRoot: URL? = nil, canReuse: ((LANSyncRecord) async throws -> Bool)? = nil, publish: ((LANSyncRecord, [URL]) async throws -> Void)? = nil,
         publishDailyReviews: (([LANSyncDailyReview]) async throws -> Void)? = nil,
         publishVoiceprints: ((LANSyncVoiceprintBatch) async throws -> Void)? = nil,
         onLegacyRecordRequest: (() -> Void)? = nil,
         onActivity: (() -> Void)? = nil,
         vaultHandler: ((Data) async throws -> Data)? = nil) {
        self.channel = channel; self.stagingRoot = stagingRoot; self.publish = publish; self.canReuse = canReuse
        self.publishDailyReviews = publishDailyReviews; self.publishVoiceprints = publishVoiceprints
        self.onLegacyRecordRequest = onLegacyRecordRequest
        self.onActivity = onActivity; self.vaultHandler = vaultHandler
        channel.receive = { [weak self] data in self?.handle(data) }
    }

    func request(_ command: LANSyncRequest) async throws {
        _ = try await requestResult(command)
    }
    func requestResult(_ command: LANSyncRequest) async throws -> Bool {
        let reply = try await sendRequest(command, timeoutSeconds: (command.kind == .metadata && command.final && command.allowReuse == true) || command.kind == .commit ? 600 : 30)
        return reply.reuseAudio
    }

    /// 发送一次 CloudSync 局域网 Vault 命令并返回服务器回传的原始字节（≤64KB 分片）。
    func requestVault(_ payload: Data) async throws -> Data {
        guard payload.count <= 120 * 1024 else { throw Failure.malformed }
        let reply = try await sendRequest(LANSyncRequest(kind: .vault, bytes: payload), timeoutSeconds: 600)
        return reply.response ?? Data()
    }

    private func sendRequest(_ command: LANSyncRequest, timeoutSeconds: Int) async throws -> Reply {
        guard channel.ready, pending == nil, stagingRoot == nil else { throw Failure.unavailable }
        let id = UUID()
        let data = try JSONEncoder().encode(LANSyncEnvelope(id: id, request: command, accepted: nil))
        guard data.count <= 128 * 1024 else { throw Failure.malformed }
        return try await withCheckedThrowingContinuation { continuation in
            pending = (id, continuation)
            do { try channel.send(data) }
            catch { pending = nil; continuation.resume(throwing: error); return }
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard !Task.isCancelled, let self, let item = self.pending, item.0 == id else { return }
                self.pending = nil; item.1.resume(throwing: Failure.timeout)
            }
        }
    }

    func cancel() {
        timer?.cancel(); timer = nil
        if let pending { self.pending = nil; pending.1.resume(throwing: CancellationError()) }
        receiveTask?.cancel(); receiveTask = nil
        let oldReceiver = receiver; receiver = nil
        if let oldReceiver { Task { await oldReceiver.cancel() } }
    }

    private func handle(_ bytes: Data) {
        guard let envelope = try? JSONDecoder().decode(LANSyncEnvelope.self, from: bytes) else { channel.stop(); cancel(); return }
        onActivity?()
        if let accepted = envelope.accepted, envelope.request == nil {
            guard let pending, pending.0 == envelope.id else { channel.stop(); cancel(); return }
            self.pending = nil; timer?.cancel(); timer = nil
            if accepted { pending.1.resume(returning: Reply(reuseAudio: envelope.reuseAudio == true, response: envelope.response)) } else { pending.1.resume(throwing: Failure.rejected) }
            return
        }
        guard let command = envelope.request, envelope.accepted == nil, !receiving else {
            channel.stop(); cancel(); return
        }
        if command.kind == .vault {
            guard let vaultHandler, command.bytes.count <= 120 * 1024 else { channel.stop(); cancel(); return }
            receiving = true
            receiveTask = Task { [weak self] in
                let response: Data?
                let accepted: Bool
                do { response = try await vaultHandler(command.bytes); accepted = true }
                catch { response = nil; accepted = false }
                guard let self else { return }
                guard !Task.isCancelled else { self.receiving = false; return }
                self.receiveTask = nil
                self.receiving = false
                do {
                    let reply = try JSONEncoder().encode(LANSyncEnvelope(id: envelope.id, request: nil, accepted: accepted, reuseAudio: nil, response: response))
                    try self.channel.send(reply)
                } catch { self.channel.stop(); self.cancel() }
            }
            return
        }
        if command.kind == .dailyReview {
            // Daily reviews do not pass through the recording staging area; one
            // validated batch is published atomically by the caller.
            guard let publishDailyReviews else { channel.stop(); cancel(); return }
            receiving = true
            receiveTask = Task { [weak self] in
                var accepted = false
                do {
                    guard command.index == 0, command.offset == 0, command.final,
                          !command.bytes.isEmpty, command.bytes.count <= 128 * 1024 else { throw LANSyncFailure.invalidManifest }
                    let batch = try JSONDecoder().decode(LANSyncDailyReviewBatch.self, from: command.bytes)
                    try batch.validate()
                    try Task.checkCancellation()
                    try await publishDailyReviews(batch.reviews)
                    accepted = true
                } catch { accepted = false }
                guard let self else { return }
                guard !Task.isCancelled else { self.receiving = false; return }
                self.receiveTask = nil
                self.receiving = false
                do {
                    let reply = try JSONEncoder().encode(LANSyncEnvelope(id: envelope.id, request: nil, accepted: accepted, reuseAudio: nil))
                    try self.channel.send(reply)
                } catch { self.channel.stop(); self.cancel() }
            }
            return
        }
        if command.kind == .voiceprints {
            // 声纹库按人物分批发来，不进入录音暂存目录；校验后一批一批合并进本机声纹库。
            guard let publishVoiceprints else { channel.stop(); cancel(); return }
            receiving = true
            receiveTask = Task { [weak self] in
                var accepted = false
                do {
                    guard command.index == 0, command.offset == 0, command.final,
                          !command.bytes.isEmpty, command.bytes.count <= 128 * 1024 else { throw LANSyncFailure.invalidManifest }
                    let batch = try JSONDecoder().decode(LANSyncVoiceprintBatch.self, from: command.bytes)
                    try batch.validate()
                    try Task.checkCancellation()
                    try await publishVoiceprints(batch)
                    accepted = true
                } catch { accepted = false }
                guard let self else { return }
                guard !Task.isCancelled else { self.receiving = false; return }
                self.receiveTask = nil
                self.receiving = false
                do {
                    let reply = try JSONEncoder().encode(LANSyncEnvelope(id: envelope.id, request: nil, accepted: accepted, reuseAudio: nil))
                    try self.channel.send(reply)
                } catch { self.channel.stop(); self.cancel() }
            }
            return
        }
        guard let stagingRoot, let publish else {
            onLegacyRecordRequest?()
            channel.stop(); cancel(); return
        }
        if receiver == nil { receiver = LANSyncReceiver(root: stagingRoot, canReuse: canReuse, publish: publish) }
        guard let receiver else { channel.stop(); cancel(); return }
        receiving = true
        receiveTask = Task { [weak self] in
            let accepted: Bool
            let reuse: Bool
            do { reuse = try await receiver.acceptOptimized(command); accepted = true }
            catch { await receiver.cancel(); accepted = false; reuse = false }
            guard let self else { return }
            guard !Task.isCancelled else { self.receiving = false; return }
            self.receiveTask = nil
            self.receiving = false
            if !accepted || command.kind == .commit || command.kind == .abort { self.receiver = nil }
            do {
                let reply = try JSONEncoder().encode(LANSyncEnvelope(id: envelope.id, request: nil, accepted: accepted, reuseAudio: reuse ? true : nil))
                try self.channel.send(reply)
            } catch { self.channel.stop(); self.cancel() }
        }
    }
}
