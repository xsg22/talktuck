import Foundation

struct CloudSyncMergeResult: Equatable {
    /// 合并后的实体；`deleted == true` 时没有 payload。
    var envelope: CloudSyncEnvelope
    var payload: CloudSyncPayload?
    /// 双方都改过且取值不同的字段键，用于报告与诊断。
    var conflictFields: [String]
}

/// 双向同步的三方合并：`base` 是上次成功同步的一致状态摘要（nil 表示从未同步过）。
/// 结果只取决于两端的输入，不取决于哪一端先算，也不依赖系统时钟的一致性以外的东西：
/// - 两边只改了一侧：直接取改动的一侧；
/// - 两边都改了同一字段：比较字段级时间（没有则用整条 `updatedAt`），同一毫秒按摘要字典序，保证两端收敛；
/// - 删除与编辑并发：一边删除、另一边自基线以来改过 → 编辑胜出（复活，绝不丢用户改动，
///   与 Syncthing 等“修改总是胜过删除”的行业做法一致）；另一边未改 → 删除胜出；
///   没有基线（首次接触）时，只有编辑晚于删除才复活。
enum CloudSyncMerge {
    static func merge(local: CloudSyncEnvelope, localPayload: CloudSyncPayload?,
                      remote: CloudSyncEnvelope, remotePayload: CloudSyncPayload?,
                      base: CloudSyncBase?) throws -> CloudSyncMergeResult {
        guard local.kind == remote.kind, local.entityID == remote.entityID else {
            throw CloudSyncError.invalidEnvelope("实体不一致")
        }

        let localDeletedAt = local.deleted ? (local.deletedAt ?? local.updatedAt) : nil
        let remoteDeletedAt = remote.deleted ? (remote.deletedAt ?? remote.updatedAt) : nil

        if local.deleted || remote.deleted {
            if let l = localDeletedAt, let r = remoteDeletedAt {
                // 两边都删：保留更晚的删除时间。
                return CloudSyncMergeResult(envelope: CloudSyncEnvelope.tombstone(kind: local.kind, entityID: local.entityID, deletedAt: max(l, r)),
                                            payload: nil, conflictFields: [])
            }
            if let l = localDeletedAt {
                // 本地删除、远端还在：远端自基线以来改过 → 保留编辑（复活）；未改 → 删除胜出；
                // 没有基线（首次接触）时，只有远端编辑晚于删除才复活。
                let remoteUnchanged = base.map { (try? CloudSyncBase(envelope: remote, payload: remotePayload)) == $0 }
                let survives = remoteUnchanged.map { !$0 } ?? (remote.updatedAt > l)
                if survives, let remotePayload {
                    return CloudSyncMergeResult(envelope: remote, payload: remotePayload, conflictFields: [])
                }
                return CloudSyncMergeResult(envelope: CloudSyncEnvelope.tombstone(kind: local.kind, entityID: local.entityID, deletedAt: l),
                                            payload: nil, conflictFields: [])
            }
            if let r = remoteDeletedAt {
                // 远端删除、本地还在：本地自基线以来改过 → 保留编辑（复活）；未改 → 删除胜出。
                let localUnchanged = base.map { (try? CloudSyncBase(envelope: local, payload: localPayload)) == $0 }
                let survives = localUnchanged.map { !$0 } ?? (local.updatedAt > r)
                if survives, let localPayload {
                    return CloudSyncMergeResult(envelope: local, payload: localPayload, conflictFields: [])
                }
                return CloudSyncMergeResult(envelope: CloudSyncEnvelope.tombstone(kind: local.kind, entityID: local.entityID, deletedAt: r),
                                            payload: nil, conflictFields: [])
            }
        }

        guard let localPayload, let remotePayload else {
            throw CloudSyncError.invalidEnvelope("未删除的记录缺少 payload")
        }
        let mergedUpdatedAt = max(local.updatedAt, remote.updatedAt)

        switch (localPayload, remotePayload) {
        case (.recording(let localRecording), .recording(let remoteRecording)):
            let merged = try mergeRecording(local: localRecording, remote: remoteRecording, base: base,
                                            localFallback: local.updatedAt, remoteFallback: remote.updatedAt)
            let payload = merged.fields.applying(to: localRecording.record, stamp: merged.stamp)
            try payload.record.validate()
            let envelope = try CloudSyncEnvelope.active(kind: local.kind, entityID: local.entityID,
                                                        updatedAt: mergedUpdatedAt, payload: .recording(payload))
            return CloudSyncMergeResult(envelope: envelope, payload: .recording(payload), conflictFields: merged.conflicts)

        case (.group(let localGroup), .group(let remoteGroup)):
            let merged = try mergeGroup(local: localGroup, remote: remoteGroup, base: base,
                                        localFallback: local.updatedAt, remoteFallback: remote.updatedAt)
            let envelope = try CloudSyncEnvelope.active(kind: local.kind, entityID: local.entityID,
                                                        updatedAt: mergedUpdatedAt, payload: .group(merged.payload))
            return CloudSyncMergeResult(envelope: envelope, payload: .group(merged.payload), conflictFields: merged.conflicts)

        default:
            throw CloudSyncError.invalidEnvelope("payload 类型不一致")
        }
    }

    // MARK: - 字段选择

    private enum Source { case local, remote, both }

    private struct FieldSelector {
        let localDigests: [String: String]
        let remoteDigests: [String: String]
        let localStamp: CloudSyncStamp?
        let remoteStamp: CloudSyncStamp?
        let localFallback: Date
        let remoteFallback: Date
        let base: CloudSyncBase?
        var conflicts: [String] = []
        var mergedTimes: [String: Date] = [:]

        func localTime(_ field: String) -> Date {
            if let stamp = localStamp { return stamp.time(for: field) }
            return localFallback
        }
        func remoteTime(_ field: String) -> Date {
            if let stamp = remoteStamp { return stamp.time(for: field) }
            return remoteFallback
        }

        mutating func pick<Value: Equatable>(_ field: String, local: Value, remote: Value) -> Value {
            let localDigest = localDigests[field] ?? ""
            let remoteDigest = remoteDigests[field] ?? ""
            let value: Value
            let source: Source
            if localDigest == remoteDigest {
                value = local
                source = .both
            } else {
                let baseDigest = base?.fieldDigests[field] ?? ""
                let localChanged = localDigest != baseDigest
                let remoteChanged = remoteDigest != baseDigest
                if localChanged && !remoteChanged {
                    value = local
                    source = .local
                } else if remoteChanged && !localChanged {
                    value = remote
                    source = .remote
                } else {
                    // 两边都改了（或没有基线可分）：比较时间；同一毫秒按摘要字典序，两端结果一致。
                    conflicts.append(field)
                    let localTime = localTime(field), remoteTime = remoteTime(field)
                    if localTime > remoteTime {
                        value = local; source = .local
                    } else if remoteTime > localTime {
                        value = remote; source = .remote
                    } else if localDigest > remoteDigest {
                        value = local; source = .local
                    } else {
                        value = remote; source = .remote
                    }
                }
            }
            switch source {
            case .local: mergedTimes[field] = localTime(field)
            case .remote: mergedTimes[field] = remoteTime(field)
            // 两边取值相同：字段时间取更保守（更早）的一个，避免把未改动的字段抬高成“刚改过”。
            case .both: mergedTimes[field] = min(localTime(field), remoteTime(field))
            }
            return value
        }

        /// 只有任一端带字段级时间时才产出合并后的时间戳；两端都没有时不凭空发明时间。
        func makeStamp() -> CloudSyncStamp? {
            guard localStamp != nil || remoteStamp != nil else { return nil }
            let latest = max(localStamp?.updatedAt ?? .distantPast, remoteStamp?.updatedAt ?? .distantPast)
            return CloudSyncStamp(updatedAt: latest == .distantPast ? Date(timeIntervalSince1970: 0) : latest, fields: mergedTimes)
        }
    }

    // MARK: - 按类型合并

    private static func mergeRecording(local: CloudRecordingPayload, remote: CloudRecordingPayload, base: CloudSyncBase?,
                                       localFallback: Date, remoteFallback: Date)
        throws -> (fields: CloudSyncRecordingFields, stamp: CloudSyncStamp?, conflicts: [String]) {
        let lf = local.fields, rf = remote.fields
        var selector = FieldSelector(
            localDigests: try CloudSyncCodec.fieldDigests(.recording(local)),
            remoteDigests: try CloudSyncCodec.fieldDigests(.recording(remote)),
            localStamp: local.stamp, remoteStamp: remote.stamp,
            localFallback: localFallback, remoteFallback: remoteFallback, base: base)
        let fields = CloudSyncRecordingFields(
            title: selector.pick(CloudSyncField.title, local: lf.title, remote: rf.title),
            transcript: selector.pick(CloudSyncField.transcript, local: lf.transcript, remote: rf.transcript),
            summary: selector.pick(CloudSyncField.summary, local: lf.summary, remote: rf.summary),
            visual: selector.pick(CloudSyncField.visual, local: lf.visual, remote: rf.visual),
            events: selector.pick(CloudSyncField.events, local: lf.events, remote: rf.events),
            audio: selector.pick(CloudSyncField.audio, local: lf.audio, remote: rf.audio),
            starred: selector.pick(CloudSyncField.starred, local: lf.starred, remote: rf.starred),
            groupId: selector.pick(CloudSyncField.group, local: lf.groupId, remote: rf.groupId),
            metadata: selector.pick(CloudSyncField.metadata, local: lf.metadata, remote: rf.metadata))
        return (fields, selector.makeStamp(), selector.conflicts)
    }

    private static func mergeGroup(local: CloudGroupPayload, remote: CloudGroupPayload, base: CloudSyncBase?,
                                   localFallback: Date, remoteFallback: Date)
        throws -> (payload: CloudGroupPayload, conflicts: [String]) {
        var selector = FieldSelector(
            localDigests: try CloudSyncCodec.fieldDigests(.group(local)),
            remoteDigests: try CloudSyncCodec.fieldDigests(.group(remote)),
            localStamp: local.stamp, remoteStamp: remote.stamp,
            localFallback: localFallback, remoteFallback: remoteFallback, base: base)
        let name = selector.pick(CloudSyncField.name, local: local.name, remote: remote.name)
        return (CloudGroupPayload(name: name, stamp: selector.makeStamp()), selector.conflicts)
    }
}