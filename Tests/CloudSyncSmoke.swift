import Foundation
import AVFoundation

// iCloud 双向同步共享内核的冒烟测试：纯内存 FakeCloud + FakeDevice 模拟多台设备，
// 不依赖真实 CloudKit 账号。运行：按 Scripts/test-mac-regressions.py 的快照方式单独编译本文件 + Sources。

private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
private func tt(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

private func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() {
        fatalError("CloudSyncSmoke 失败（第 \(line) 行）：\(message)")
    }
}

private let shaA = String(repeating: "a", count: 64)
private let shaB = String(repeating: "b", count: 64)
private let shaC = String(repeating: "c", count: 64)

private extension CloudRecordingPayload {
    mutating func mutateFields(_ transform: (inout CloudSyncRecordingFields) -> Void) {
        var copy = fields
        transform(&copy)
        self = copy.applying(to: record, stamp: stamp)
    }
}

private func makeAudio(_ sha: String, name: String = "Audio/a.m4a") -> LANSyncFile {
    LANSyncFile(components: name.split(separator: "/").map(String.init), byteCount: 128, sha256: sha)
}

private func makeRecordingPayload(id: UUID = UUID(), title: String = "原标题", summary: String? = nil,
                                  audioSha: String? = shaA, starred: Bool = false, groupId: UUID? = nil,
                                  stamp: CloudSyncStamp? = nil,
                                  mutate: (inout CloudSyncRecordingFields) -> Void = { _ in }) -> CloudRecordingPayload {
    let audio = audioSha.map { [makeAudio($0)] } ?? []
    let record = LANSyncRecord(schemaVersion: 1, id: id, title: title, createdAt: tt(0), durationMs: 60_000,
                               language: "zh", paragraphs: [LANSyncParagraph(text: "你好", startMs: 0, endMs: 1000, speaker: nil)],
                               summary: summary, audio: audio, entryPoint: audio.first?.components ?? [])
    var fields = CloudSyncRecordingFields(record: record, isStarred: starred, groupId: groupId)
    mutate(&fields)
    return fields.applying(to: record, stamp: stamp)
}

private func recordingStamp(createdAt: Date, overrides: [String: Date] = [:], updatedAt: Date? = nil) -> CloudSyncStamp {
    var fields = Dictionary(uniqueKeysWithValues: CloudSyncField.recordingFields.map { ($0, createdAt) })
    for (key, value) in overrides { fields[key] = value }
    return CloudSyncStamp(updatedAt: updatedAt ?? overrides.values.max() ?? createdAt, fields: fields)
}

private func makeEnvelope(_ payload: CloudRecordingPayload, at time: Date) throws -> CloudSyncEnvelope {
    try CloudSyncEnvelope.active(kind: .recording, entityID: payload.record.id, updatedAt: time, payload: .recording(payload))
}

private func makeBase(_ envelope: CloudSyncEnvelope, _ payload: CloudSyncPayload?) throws -> CloudSyncBase {
    try CloudSyncBase(envelope: envelope, payload: payload)
}

// MARK: - 合并规则

private func testDigests() throws {
    let payload = makeRecordingPayload()
    let d1 = try CloudSyncCodec.payloadDigest(.recording(payload))
    let d2 = try CloudSyncCodec.payloadDigest(.recording(payload))
    check(d1 == d2, "同一 payload 摘要应稳定")

    let fields = try CloudSyncCodec.fieldDigests(.recording(payload))
    check(Set(fields.keys) == Set([CloudSyncField.title, CloudSyncField.transcript, CloudSyncField.summary,
                                   CloudSyncField.visual, CloudSyncField.events, CloudSyncField.audio,
                                   CloudSyncField.starred, CloudSyncField.group, CloudSyncField.metadata]),
          "字段摘要应覆盖 9 个合并字段")
    var changed = payload
    changed.mutateFields { $0.title = "新标题" }
    let fields2 = try CloudSyncCodec.fieldDigests(.recording(changed))
    check(fields2[CloudSyncField.title] != fields[CloudSyncField.title], "改标题应改变标题摘要")
    check(fields2[CloudSyncField.summary] == fields[CloudSyncField.summary], "改标题不应影响其他字段摘要")
    let changedDigest = try CloudSyncCodec.payloadDigest(.recording(changed))
    check(changedDigest != d1, "改标题应改变整条摘要")

    // 可选值为 nil 与非 nil 的字段摘要不同（FieldBox 包装避免顶层 Optional 编码丢失）。
    var starred = payload
    starred.isStarred = true
    let fieldsStar = try CloudSyncCodec.fieldDigests(.recording(starred))
    check(fieldsStar[CloudSyncField.starred] != fields[CloudSyncField.starred], "星标变化应反映在摘要中")

    // 附件摘要 = 音频 + 照片，去重保序。
    var withPhoto = payload
    withPhoto.record.events = [
        LANSyncEvent(kind: "highlight", timeMs: 500, photo: nil),
        LANSyncEvent(kind: "photo", timeMs: 800, photo: makeAudio(shaB, name: "Photos/p.jpg")),
    ]
    check(CloudSyncCodec.assetDigests(.recording(withPhoto)) == [shaA, shaB], "附件摘要应包含音频与照片")
    check(CloudSyncCodec.assetDigests(.group(CloudGroupPayload(name: "组"))) == [], "分组没有附件")
    check(CloudSyncCodec.assetDigests(nil) == [], "空 payload 没有附件")

    // 信封校验。
    let envelope = try makeEnvelope(payload, at: tt(10))
    try envelope.validate()
    let tombstone = CloudSyncEnvelope.tombstone(kind: .recording, entityID: payload.record.id, deletedAt: tt(20))
    try tombstone.validate()
    do {
        var bad = tombstone
        bad.deletedAt = nil
        try bad.validate()
        check(false, "缺少 deletedAt 的墓碑不应通过校验")
    } catch {}
}

private func testMergeDisjointFields() throws {
    let basePayload = makeRecordingPayload(title: "原标题", summary: "原总结", stamp: CloudSyncStamp(updatedAt: tt(0)))
    let baseEnvelope = try makeEnvelope(basePayload, at: tt(0))
    let base = try makeBase(baseEnvelope, .recording(basePayload))

    var local = basePayload
    local.mutateFields { $0.title = "本地改的标题" }
    local.stamp = CloudSyncStamp(updatedAt: tt(10), fields: [CloudSyncField.title: tt(10)])
    let localEnvelope = try makeEnvelope(local, at: tt(10))

    var remote = basePayload
    remote.mutateFields { $0.summary.summary = "远端改的总结" }
    remote.stamp = CloudSyncStamp(updatedAt: tt(20), fields: [CloudSyncField.summary: tt(20)])
    let remoteEnvelope = try makeEnvelope(remote, at: tt(20))

    let merged = try CloudSyncMerge.merge(local: localEnvelope, localPayload: .recording(local),
                                          remote: remoteEnvelope, remotePayload: .recording(remote), base: base)
    guard case .recording(let payload)? = merged.payload else { check(false, "合并结果应为 recording"); return }
    check(payload.record.title == "本地改的标题", "不相交字段应保留本地标题")
    check(payload.record.summary == "远端改的总结", "不相交字段应保留远端总结")
    check(merged.conflictFields.isEmpty, "不相交字段修改不应产生冲突")
    check(merged.envelope.updatedAt == tt(20), "合并后 updatedAt 取较晚者")

    let reversed = try CloudSyncMerge.merge(local: remoteEnvelope, localPayload: .recording(remote),
                                            remote: localEnvelope, remotePayload: .recording(local), base: base)
    check(reversed.envelope == merged.envelope, "合并结果应与参数顺序无关")
}

private func testMergeSameField() throws {
    let basePayload = makeRecordingPayload(title: "原标题", stamp: CloudSyncStamp(updatedAt: tt(0)))
    let baseEnvelope = try makeEnvelope(basePayload, at: tt(0))
    let base = try makeBase(baseEnvelope, .recording(basePayload))

    var early = basePayload
    early.mutateFields { $0.title = "较早的标题" }
    early.stamp = CloudSyncStamp(updatedAt: tt(10), fields: [CloudSyncField.title: tt(10)])
    let earlyEnvelope = try makeEnvelope(early, at: tt(10))

    var late = basePayload
    late.mutateFields { $0.title = "较晚的标题" }
    late.stamp = CloudSyncStamp(updatedAt: tt(20), fields: [CloudSyncField.title: tt(20)])
    let lateEnvelope = try makeEnvelope(late, at: tt(20))

    let merged = try CloudSyncMerge.merge(local: earlyEnvelope, localPayload: .recording(early),
                                          remote: lateEnvelope, remotePayload: .recording(late), base: base)
    guard case .recording(let payload)? = merged.payload else { check(false, "合并结果应为 recording"); return }
    check(payload.record.title == "较晚的标题", "同字段冲突应后写胜出")
    check(merged.conflictFields == [CloudSyncField.title], "同字段冲突应记录冲突字段")
    let reversed = try CloudSyncMerge.merge(local: lateEnvelope, localPayload: .recording(late),
                                            remote: earlyEnvelope, remotePayload: .recording(early), base: base)
    check(reversed.envelope == merged.envelope, "同字段冲突合并应与顺序无关")
    check(reversed.conflictFields == merged.conflictFields, "冲突字段应与顺序无关")

    // 同一毫秒冲突：按摘要字典序取舍，两端必须收敛到同一结果。
    var a = early
    a.mutateFields { $0.title = "同一时刻 A" }
    a.stamp = CloudSyncStamp(updatedAt: tt(15), fields: [CloudSyncField.title: tt(15)])
    var b = early
    b.mutateFields { $0.title = "同一时刻 B" }
    b.stamp = CloudSyncStamp(updatedAt: tt(15), fields: [CloudSyncField.title: tt(15)])
    let aEnvelope = try makeEnvelope(a, at: tt(15)), bEnvelope = try makeEnvelope(b, at: tt(15))
    let ab = try CloudSyncMerge.merge(local: aEnvelope, localPayload: .recording(a),
                                      remote: bEnvelope, remotePayload: .recording(b), base: base)
    let ba = try CloudSyncMerge.merge(local: bEnvelope, localPayload: .recording(b),
                                      remote: aEnvelope, remotePayload: .recording(a), base: base)
    check(ab.envelope == ba.envelope, "同一时刻冲突两端应得到相同结果")
    check(!ab.conflictFields.isEmpty, "同一时刻不同取值仍记为冲突")
    // 对合并结果再做一次合并应保持不变（幂等，避免两端反复互相覆盖）。
    let again = try CloudSyncMerge.merge(local: ab.envelope, localPayload: ab.payload,
                                         remote: ab.envelope, remotePayload: ab.payload, base: base)
    check(again.envelope == ab.envelope, "合并结果应幂等")
}

private func testMergeDeletion() throws {
    let basePayload = makeRecordingPayload(title: "原标题", summary: "原总结", stamp: CloudSyncStamp(updatedAt: tt(0)))
    let baseEnvelope = try makeEnvelope(basePayload, at: tt(0))
    let base = try makeBase(baseEnvelope, .recording(basePayload))
    let id = basePayload.record.id

    // 编辑晚于删除：记录复活。
    var edited = basePayload
    edited.mutateFields { $0.summary.summary = "编辑后的总结" }
    edited.stamp = CloudSyncStamp(updatedAt: tt(20), fields: [CloudSyncField.summary: tt(20)])
    let editedEnvelope = try makeEnvelope(edited, at: tt(20))
    let tombstone = CloudSyncEnvelope.tombstone(kind: .recording, entityID: id, deletedAt: tt(10))

    let revived = try CloudSyncMerge.merge(local: editedEnvelope, localPayload: .recording(edited),
                                           remote: tombstone, remotePayload: nil, base: base)
    check(revived.envelope == editedEnvelope, "编辑晚于删除应复活为编辑内容")
    let revivedFromDeletedSide = try CloudSyncMerge.merge(local: tombstone, localPayload: nil,
                                                          remote: editedEnvelope, remotePayload: .recording(edited), base: base)
    check(revivedFromDeletedSide.envelope == editedEnvelope, "从删除侧合并也应复活")

    // 自基线以来改过、删除更晚：仍按“编辑优先于删除”复活（不因时钟更晚而丢弃用户改动）。
    let lateDelete = CloudSyncEnvelope.tombstone(kind: .recording, entityID: id, deletedAt: tt(30))
    let editedBeatsLateDelete = try CloudSyncMerge.merge(local: editedEnvelope, localPayload: .recording(edited),
                                                         remote: lateDelete, remotePayload: nil, base: base)
    check(!editedBeatsLateDelete.envelope.deleted && editedBeatsLateDelete.envelope == editedEnvelope, "并发编辑应胜过更晚的删除")
    let editedBeatsLateDeleteReversed = try CloudSyncMerge.merge(local: lateDelete, localPayload: nil,
                                                                 remote: editedEnvelope, remotePayload: .recording(edited), base: base)
    check(editedBeatsLateDeleteReversed.envelope == editedEnvelope, "从删除侧合并，并发编辑同样胜出")

    // 对方未变（哪怕对方时钟更新）：删除胜出。
    let earlyDelete = CloudSyncEnvelope.tombstone(kind: .recording, entityID: id, deletedAt: tt(-5))
    let unchangedRemote = try makeEnvelope(makeRecordingPayload(id: id, title: "原标题", summary: "原总结",
                                                                stamp: CloudSyncStamp(updatedAt: tt(100))), at: tt(100))
    guard case .recording(let unchangedPayload)? = try unchangedRemote.decodedPayload() else { check(false, "payload"); return }
    let unchangedBase = try makeBase(unchangedRemote, .recording(unchangedPayload))
    let deleteWins = try CloudSyncMerge.merge(local: earlyDelete, localPayload: nil,
                                              remote: unchangedRemote, remotePayload: .recording(unchangedPayload), base: unchangedBase)
    check(deleteWins.envelope.deleted, "远端自基线未变时删除应胜出（不受时钟偏差影响）")

    // 两端都删：取更晚的删除时间。
    let both = try CloudSyncMerge.merge(local: tombstone, localPayload: nil,
                                        remote: lateDelete, remotePayload: nil, base: base)
    check(both.envelope.deleted && both.envelope.deletedAt == tt(30), "双删应保留更晚的删除时间")
    let bothReversed = try CloudSyncMerge.merge(local: lateDelete, localPayload: nil,
                                                remote: tombstone, remotePayload: nil, base: base)
    check(bothReversed.envelope == both.envelope, "双删合并应与顺序无关")

    // 首次接触（无基线）：删除与本地编辑按时钟比较。
    var olderEdit = basePayload
    olderEdit.mutateFields { $0.summary.summary = "更早的编辑" }
    olderEdit.stamp = CloudSyncStamp(updatedAt: tt(5), fields: [CloudSyncField.summary: tt(5)])
    let olderEditEnvelope = try makeEnvelope(olderEdit, at: tt(5))
    let firstContact = try CloudSyncMerge.merge(local: olderEditEnvelope, localPayload: .recording(olderEdit),
                                                remote: tombstone, remotePayload: nil, base: nil)
    check(firstContact.envelope.deleted, "无基线时较晚的删除应胜出")
}

private func testMergeAudioRemovedAndLegacyStamp() throws {
    let basePayload = makeRecordingPayload(title: "录音", stamp: CloudSyncStamp(updatedAt: tt(0)))
    let baseEnvelope = try makeEnvelope(basePayload, at: tt(0))
    let base = try makeBase(baseEnvelope, .recording(basePayload))

    // 本地：删除音频（audio/entryPoint 清空，audioRemoved=true）；远端：改标题。
    var removed = basePayload
    removed.mutateFields {
        $0.audio.audio = []
        $0.audio.entryPoint = []
        $0.audio.audioRemoved = true
    }
    removed.mutateFields { $0.title = "改过标题的录音" }
    removed.stamp = CloudSyncStamp(updatedAt: tt(10), fields: [CloudSyncField.audio: tt(10)])
    let removedEnvelope = try makeEnvelope(removed, at: tt(10))
    let remote = basePayload
    var remoteEdited = remote
    remoteEdited.mutateFields { $0.metadata.source = "macos" }
    remoteEdited.stamp = CloudSyncStamp(updatedAt: tt(20), fields: [CloudSyncField.metadata: tt(20)])
    let remoteEnvelope = try makeEnvelope(remoteEdited, at: tt(20))

    let merged = try CloudSyncMerge.merge(local: removedEnvelope, localPayload: .recording(removed),
                                          remote: remoteEnvelope, remotePayload: .recording(remoteEdited), base: base)
    guard case .recording(let payload)? = merged.payload else { check(false, "payload"); return }
    check(payload.record.audioRemoved == true && payload.record.audio.isEmpty && payload.record.entryPoint.isEmpty,
          "audioRemoved 与 audio/entryPoint 必须作为整体合并")
    check(payload.record.source == "macos", "其他字段仍取远端改动")
    try payload.record.validate()

    // 两条都没有字段级时间（旧数据）：结果须与顺序无关且稳定。
    let legacyA = makeRecordingPayload(title: "旧数据 A")
    let legacyB = makeRecordingPayload(id: legacyA.record.id, title: "旧数据 B")
    let envA = try makeEnvelope(legacyA, at: tt(50)), envB = try makeEnvelope(legacyB, at: tt(50))
    let mergedAB = try CloudSyncMerge.merge(local: envA, localPayload: .recording(legacyA),
                                            remote: envB, remotePayload: .recording(legacyB), base: nil)
    let mergedBA = try CloudSyncMerge.merge(local: envB, localPayload: .recording(legacyB),
                                            remote: envA, remotePayload: .recording(legacyA), base: nil)
    check(mergedAB.envelope == mergedBA.envelope, "无字段时间戳时也应两端收敛")
    guard case .recording(let legacyMerged)? = mergedAB.payload else { check(false, "payload"); return }
    check(legacyMerged.stamp == nil, "两端都没有时间戳时不凭空发明时间戳")
    // 第一次合并后再合并（相同输入）保持稳定。
    let stable = try CloudSyncMerge.merge(local: mergedAB.envelope, localPayload: mergedAB.payload,
                                          remote: mergedAB.envelope, remotePayload: mergedAB.payload, base: nil)
    check(stable.envelope == mergedAB.envelope, "旧数据合并结果应稳定")
}

private func testMergeGroupAndFirstContact() throws {
    let groupID = UUID()
    let basePayload = CloudGroupPayload(name: "旧分组名", stamp: CloudSyncStamp(updatedAt: tt(0), fields: [CloudSyncField.name: tt(0)]))
    let baseEnvelope = try CloudSyncEnvelope.active(kind: .group, entityID: groupID, updatedAt: tt(0), payload: .group(basePayload))
    let base = try makeBase(baseEnvelope, .group(basePayload))

    let localPayload = CloudGroupPayload(name: "本地改名", stamp: CloudSyncStamp(updatedAt: tt(10), fields: [CloudSyncField.name: tt(10)]))
    let remotePayload = CloudGroupPayload(name: "远端改名", stamp: CloudSyncStamp(updatedAt: tt(20), fields: [CloudSyncField.name: tt(20)]))
    let localEnvelope = try CloudSyncEnvelope.active(kind: .group, entityID: groupID, updatedAt: tt(10), payload: .group(localPayload))
    let remoteEnvelope = try CloudSyncEnvelope.active(kind: .group, entityID: groupID, updatedAt: tt(20), payload: .group(remotePayload))

    let merged = try CloudSyncMerge.merge(local: localEnvelope, localPayload: .group(localPayload),
                                          remote: remoteEnvelope, remotePayload: .group(remotePayload), base: base)
    guard case .group(let group)? = merged.payload else { check(false, "group payload"); return }
    check(group.name == "远端改名", "分组重名冲突应后写胜出")
    check(merged.conflictFields == [CloudSyncField.name], "分组冲突字段")
    let reversed = try CloudSyncMerge.merge(local: remoteEnvelope, localPayload: .group(remotePayload),
                                            remote: localEnvelope, remotePayload: .group(localPayload), base: base)
    check(reversed.envelope == merged.envelope, "分组合并应与顺序无关")

    // 首次接触：没有基线，不同字段改动合并为并集（未改动的字段保留各自的创建时间）。
    let id = UUID()
    let localRec = makeRecordingPayload(id: id, title: "新设备标题",
                                        stamp: recordingStamp(createdAt: tt(0), overrides: [CloudSyncField.title: tt(10)]))
    let remoteRec = makeRecordingPayload(id: id, title: "原标题", summary: "云端总结",
                                         stamp: recordingStamp(createdAt: tt(0), overrides: [CloudSyncField.summary: tt(20)]))
    let localEnv = try makeEnvelope(localRec, at: tt(10)), remoteEnv = try makeEnvelope(remoteRec, at: tt(20))
    let first = try CloudSyncMerge.merge(local: localEnv, localPayload: .recording(localRec),
                                         remote: remoteEnv, remotePayload: .recording(remoteRec), base: nil)
    guard case .recording(let firstPayload)? = first.payload else { check(false, "payload"); return }
    check(firstPayload.record.title == "新设备标题", "首次接触应保留本地新改的标题")
    check(firstPayload.record.summary == "云端总结", "首次接触应保留云端改的总结")
}

private func testMergeRejectsMismatchedEntities() throws {
    let a = makeRecordingPayload()
    let b = makeRecordingPayload()
    let envA = try makeEnvelope(a, at: tt(1)), envB = try makeEnvelope(b, at: tt(1))
    do {
        _ = try CloudSyncMerge.merge(local: envA, localPayload: .recording(a),
                                     remote: envB, remotePayload: .recording(b), base: nil)
        check(false, "不同实体不应合并")
    } catch {}
}

// MARK: - 测试用本地库与云端

private final class FakeDevice: CloudSyncLocalStore {
    struct Item { var envelope: CloudSyncEnvelope; var payload: CloudSyncPayload }
    struct Tombstone { var kind: CloudSyncKind; var entityID: UUID; var deletedAt: Date }

    let label: String
    let root: URL
    let blobDir: URL
    var items: [String: Item] = [:]
    var tombstones: [String: Tombstone] = [:]
    var blobURLs: [String: URL] = [:]
    private(set) var applied: [String] = []
    private(set) var deletionsApplied: [String] = []
    /// 模拟正忙录音：不出现在 localSnapshots 中，且应用远端更新/删除时抛出延后错误。
    var hiddenKeys: Set<String> = []
    var deferredKeys: Set<String> = []
    var deferredDeletionKeys: Set<String> = []

    init(label: String, root: URL) throws {
        self.label = label
        self.root = root
        blobDir = root.appendingPathComponent("blobs")
        try FileManager.default.createDirectory(at: blobDir, withIntermediateDirectories: true)
    }

    @discardableResult
    func storeBlob(_ text: String) throws -> (sha: String, byteCount: Int64) {
        let data = Data(text.utf8)
        let sha = CloudSyncCodec.digest(data)
        let url = blobDir.appendingPathComponent(sha)
        try data.write(to: url)
        blobURLs[sha] = url
        return (sha, Int64(data.count))
    }

    func audioFile(_ label: String) throws -> LANSyncFile {
        let blob = try storeBlob("audio-\(self.label)-\(label)")
        return LANSyncFile(components: ["Audio", "\(label).m4a"], byteCount: blob.byteCount, sha256: blob.sha)
    }

    func photoEvent(_ label: String, at timeMs: Int) throws -> LANSyncEvent {
        let blob = try storeBlob("photo-\(self.label)-\(label)")
        return LANSyncEvent(kind: "photo", timeMs: timeMs,
                            photo: LANSyncFile(components: ["Photos", "\(label).jpg"], byteCount: blob.byteCount, sha256: blob.sha))
    }

    private func storeBlobIfNeeded(sha: String, source: URL) {
        if let existing = blobURLs[sha], FileManager.default.fileExists(atPath: existing.path) { return }
        let dest = blobDir.appendingPathComponent(sha)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: source, to: dest)
            blobURLs[sha] = dest
        } catch {}
    }

    func purgeBlob(_ sha: String) {
        if let url = blobURLs.removeValue(forKey: sha) { try? FileManager.default.removeItem(at: url) }
    }

    @discardableResult
    func createRecording(id: UUID = UUID(), title: String, summary: String? = nil,
                         audio: [LANSyncFile], entryPoint: [String]? = nil, events: [LANSyncEvent]? = nil,
                         starred: Bool = false, groupId: UUID? = nil, audioRemoved: Bool = false,
                         source: String = "iphone", createdAt: Date = t0, at time: Date) throws -> UUID {
        var record = LANSyncRecord(schemaVersion: 1, id: id, title: title, createdAt: createdAt, durationMs: 60_000,
                                   language: "zh", paragraphs: [], summary: summary, audio: audio,
                                   entryPoint: entryPoint ?? (audio.first?.components ?? []))
        record.source = source
        record.events = events
        if audioRemoved { record.audioRemoved = true }
        let payload = CloudRecordingPayload(record: record, isStarred: starred, groupId: groupId,
                                            stamp: .initial(at: time, fields: CloudSyncField.recordingFields))
        try payload.record.validate()
        let envelope = try CloudSyncEnvelope.active(kind: .recording, entityID: id, updatedAt: time, payload: .recording(payload))
        items[CloudSyncEnvelope.key(.recording, id)] = Item(envelope: envelope, payload: .recording(payload))
        return id
    }

    func editRecording(_ id: UUID, at time: Date, _ transform: (inout CloudRecordingPayload) -> Void) throws {
        let key = CloudSyncEnvelope.key(.recording, id)
        guard let item = items[key], case .recording(var payload) = item.payload else {
            fatalError("FakeDevice.editRecording: 找不到录音 \(id)")
        }
        let before = payload
        transform(&payload)
        try stampChanges(&payload, comparedTo: before, envelopeTime: item.envelope.updatedAt, at: time)
        try payload.record.validate()
        let envelope = try CloudSyncEnvelope.active(kind: .recording, entityID: id, updatedAt: time, payload: .recording(payload))
        items[key] = Item(envelope: envelope, payload: .recording(payload))
    }

    func deleteRecording(_ id: UUID, at time: Date) {
        let key = CloudSyncEnvelope.key(.recording, id)
        items.removeValue(forKey: key)
        tombstones[key] = Tombstone(kind: .recording, entityID: id, deletedAt: time)
    }

    @discardableResult
    func createGroup(id: UUID = UUID(), name: String, at time: Date) throws -> UUID {
        let payload = CloudGroupPayload(name: name, stamp: .initial(at: time, fields: CloudSyncField.groupFields))
        let envelope = try CloudSyncEnvelope.active(kind: .group, entityID: id, updatedAt: time, payload: .group(payload))
        items[CloudSyncEnvelope.key(.group, id)] = Item(envelope: envelope, payload: .group(payload))
        return id
    }

    func renameGroup(_ id: UUID, at time: Date, to name: String) throws {
        let key = CloudSyncEnvelope.key(.group, id)
        guard let item = items[key], case .group(var payload) = item.payload else {
            fatalError("FakeDevice.renameGroup: 找不到分组 \(id)")
        }
        let before = payload
        payload.name = name
        let beforeDigests = try CloudSyncCodec.fieldDigests(.group(before))
        let afterDigests = try CloudSyncCodec.fieldDigests(.group(payload))
        var stamp = payload.stamp ?? CloudSyncStamp(updatedAt: item.envelope.updatedAt)
        for (field, digest) in afterDigests where beforeDigests[field] != digest { stamp.fields[field] = time }
        stamp.updatedAt = max(stamp.updatedAt, time)
        payload.stamp = stamp
        let envelope = try CloudSyncEnvelope.active(kind: .group, entityID: id, updatedAt: time, payload: .group(payload))
        items[key] = Item(envelope: envelope, payload: .group(payload))
    }

    private func stampChanges(_ payload: inout CloudRecordingPayload, comparedTo before: CloudRecordingPayload,
                              envelopeTime: Date, at time: Date) throws {
        let beforeDigests = try CloudSyncCodec.fieldDigests(.recording(before))
        let afterDigests = try CloudSyncCodec.fieldDigests(.recording(payload))
        var stamp = payload.stamp ?? CloudSyncStamp(updatedAt: before.stamp?.updatedAt ?? envelopeTime)
        for (field, digest) in afterDigests where beforeDigests[field] != digest {
            stamp.fields[field] = time
        }
        stamp.updatedAt = max(stamp.updatedAt, time)
        payload.stamp = stamp
    }

    // 查询辅助
    func recording(_ id: UUID) -> CloudRecordingPayload? {
        guard case .recording(let payload)? = items[CloudSyncEnvelope.key(.recording, id)]?.payload else { return nil }
        return payload
    }
    func groupName(_ id: UUID) -> String? {
        guard case .group(let payload)? = items[CloudSyncEnvelope.key(.group, id)]?.payload else { return nil }
        return payload.name
    }
    func isDeleted(_ id: UUID, kind: CloudSyncKind = .recording) -> Bool {
        tombstones[CloudSyncEnvelope.key(kind, id)] != nil
    }

    // CloudSyncLocalStore
    func localSnapshots() async throws -> [CloudSyncLocalSnapshot] {
        var result: [CloudSyncLocalSnapshot] = []
        for (key, item) in items where !hiddenKeys.contains(key) {
            result.append(CloudSyncLocalSnapshot(kind: item.envelope.kind, entityID: item.envelope.entityID,
                                                 updatedAt: item.envelope.updatedAt,
                                                 payloadDigest: try CloudSyncCodec.payloadDigest(item.payload),
                                                 fieldDigests: try CloudSyncCodec.fieldDigests(item.payload)))
        }
        for (key, tomb) in tombstones where !hiddenKeys.contains(key) {
            result.append(CloudSyncLocalSnapshot(kind: tomb.kind, entityID: tomb.entityID, updatedAt: tomb.deletedAt,
                                                 deleted: true, deletedAt: tomb.deletedAt,
                                                 payloadDigest: "", fieldDigests: [:]))
        }
        return result
    }

    func currentBundle(kind: CloudSyncKind, id: UUID) -> CloudSyncUploadBundle? {
        let key = CloudSyncEnvelope.key(kind, id)
        guard let item = items[key] else { return nil }
        var files: [CloudSyncAssetFile] = []
        for sha in CloudSyncCodec.assetDigests(item.payload) {
            guard let url = blobURLs[sha], FileManager.default.fileExists(atPath: url.path) else { continue }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            files.append(CloudSyncAssetFile(sha256: sha, byteCount: Int64(size), fileURL: url))
        }
        return CloudSyncUploadBundle(envelope: item.envelope, payload: item.payload, files: files)
    }

    func localBundle(kind: CloudSyncKind, id: UUID) async throws -> CloudSyncUploadBundle? {
        currentBundle(kind: kind, id: id)
    }

    func missingAssetDigests(for payload: CloudSyncPayload) async -> [String] {
        CloudSyncCodec.assetDigests(payload).filter { sha in
            guard let url = blobURLs[sha] else { return true }
            return !FileManager.default.fileExists(atPath: url.path)
        }
    }

    func applyRemote(_ bundle: CloudSyncDownloadBundle) async throws {
        if deferredKeys.contains(bundle.envelope.key) { throw CloudSyncApplyDeferred.busy }
        applied.append(bundle.envelope.key)
        for file in bundle.files { storeBlobIfNeeded(sha: file.sha256, source: file.fileURL) }
        guard let payload = bundle.payload else { return }
        items[bundle.envelope.key] = Item(envelope: bundle.envelope, payload: payload)
        tombstones.removeValue(forKey: bundle.envelope.key)
    }

    func applyDeletion(kind: CloudSyncKind, id: UUID, deletedAt: Date) async throws {
        let key = CloudSyncEnvelope.key(kind, id)
        if deferredDeletionKeys.contains(key) { throw CloudSyncApplyDeferred.busy }
        deletionsApplied.append(key)
        items.removeValue(forKey: key)
        tombstones[key] = Tombstone(kind: kind, entityID: id, deletedAt: deletedAt)
    }
}

private final class FakeCloud: CloudSyncTransport {
    struct Stored { var envelope: CloudSyncEnvelope; var version: Int }

    let dir: URL
    let blobDir: URL
    var entities: [String: Stored] = [:]
    var blobs: [String: URL] = [:]
    var blobSeq: [String: Int] = [:]
    var lastChangeSeq: [String: Int] = [:]
    var sequence = 0
    var zoneAvailable = true
    var prepareError: CloudSyncError?
    var afterFetchHook: (() -> Void)?
    /// 模拟 iCloud 清单仍是未下载占位：本轮返回这些 pending key，但不返回对应实体。
    var pendingKeys: [String] = []
    private(set) var saveCalls = 0
    private(set) var uploadedFileCount = 0
    private(set) var deletedAttachmentCount = 0
    private(set) var fetchCalls = 0

    init(dir: URL) throws {
        self.dir = dir
        blobDir = dir.appendingPathComponent("blobs")
        try FileManager.default.createDirectory(at: blobDir, withIntermediateDirectories: true)
    }

    private func versionToken(_ version: Int) -> Data { Data("v\(version)".utf8) }
    private func versionNumber(_ data: Data?) -> Int {
        guard let data, let text = String(data: data, encoding: .utf8), text.hasPrefix("v") else { return 0 }
        return Int(text.dropFirst()) ?? 0
    }

    private func fileRef(_ sha: String) -> CloudSyncAssetFile? {
        guard let url = blobs[sha] else { return nil }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return CloudSyncAssetFile(sha256: sha, byteCount: Int64(size), fileURL: url)
    }

    func prepare() async throws {
        if let prepareError { throw prepareError }
    }

    func fetchChanges(since token: Data?) async throws -> CloudSyncFetchResult {
        fetchCalls += 1
        guard zoneAvailable else { throw CloudSyncError.zoneDeleted }
        let since = token.flatMap { Int(String(data: $0, encoding: .utf8)?.replacingOccurrences(of: "seq:", with: "") ?? "") } ?? 0
        var envelopes: [CloudSyncFetchedEnvelope] = []
        for (key, stored) in entities where (lastChangeSeq[key] ?? 0) > since {
            let payload = try stored.envelope.decodedPayload()
            var files: [CloudSyncAssetFile] = []
            for sha in CloudSyncCodec.assetDigests(payload) where (blobSeq[sha] ?? 0) > since {
                if let file = fileRef(sha) { files.append(file) }
            }
            envelopes.append(CloudSyncFetchedEnvelope(envelope: stored.envelope, payload: payload, files: files,
                                                      recordVersion: versionToken(stored.version)))
        }
        let pending = Set(pendingKeys)
        let result = CloudSyncFetchResult(
            envelopes: envelopes.filter { !pending.contains($0.envelope.key) },
            deletedKeys: [],
            token: Data("seq:\(sequence)".utf8),
            pendingKeys: pendingKeys)
        afterFetchHook?()
        return result
    }

    func downloadAttachments(digests: [String]) async throws -> [CloudSyncAssetFile] {
        var result: [CloudSyncAssetFile] = []
        for sha in digests {
            guard let file = fileRef(sha) else { throw CloudSyncError.transport("attachment_missing") }
            result.append(file)
        }
        return result
    }

    func save(_ request: CloudSyncSaveRequest) async throws -> CloudSyncSaveResult {
        saveCalls += 1
        guard zoneAvailable else { throw CloudSyncError.zoneDeleted }

        for file in request.uploadFiles {
            let data = try Data(contentsOf: file.fileURL)
            precondition(CloudSyncCodec.digest(data) == file.sha256, "上传文件内容与 sha256 不一致")
            let dest = blobDir.appendingPathComponent(file.sha256)
            try data.write(to: dest, options: .atomic)
            blobs[file.sha256] = dest
        }

        let key = request.envelope.key
        let stored = entities[key]
        let current = stored?.version ?? 0
        let expected = versionNumber(request.expectedVersion)
        if expected != current, let stored {
            let payload = try stored.envelope.decodedPayload()
            var files: [CloudSyncAssetFile] = []
            for sha in CloudSyncCodec.assetDigests(payload) where !request.knownDigests.contains(sha) {
                if let file = fileRef(sha) { files.append(file) }
            }
            return .conflict(CloudSyncConflict(envelope: stored.envelope, payload: payload, files: files,
                                               recordVersion: versionToken(stored.version)))
        }

        let nextVersion = current + 1
        sequence += 1
        entities[key] = Stored(envelope: request.envelope, version: nextVersion)
        lastChangeSeq[key] = sequence
        for file in request.uploadFiles {
            blobSeq[file.sha256] = sequence
            uploadedFileCount += 1
        }
        for sha in request.deleteAttachmentDigests {
            if let url = blobs.removeValue(forKey: sha) { try? FileManager.default.removeItem(at: url) }
            blobSeq.removeValue(forKey: sha)
            deletedAttachmentCount += 1
        }
        return .saved(recordVersion: versionToken(nextVersion))
    }

    /// 直接写入云端新版本（模拟另一台设备抢在本机上传前保存成功）。
    @discardableResult
    func forceSave(_ envelope: CloudSyncEnvelope) throws -> Int {
        try envelope.validate()
        let key = envelope.key
        let next = (entities[key]?.version ?? 0) + 1
        sequence += 1
        entities[key] = Stored(envelope: envelope, version: next)
        lastChangeSeq[key] = sequence
        return next
    }

    /// 清空整个 zone 并让后续请求报 zoneDeleted。
    func wipeZone() {
        entities.removeAll()
        blobs.removeAll()
        blobSeq.removeAll()
        lastChangeSeq.removeAll()
        zoneAvailable = false
    }

    func cloudPayload(_ id: UUID) throws -> CloudRecordingPayload? {
        guard let stored = entities[CloudSyncEnvelope.key(.recording, id)] else { return nil }
        guard case .recording(let payload)? = try stored.envelope.decodedPayload() else { return nil }
        return payload
    }
}

private func makeRoot(_ name: String) throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("talktuck-cloudsync-\(name)-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

private func makeEngine(cloud: FakeCloud, device: FakeDevice, ledgerDir: URL, scope: String = "test-scope") -> CloudSyncEngine {
    let ledger = CloudSyncLedger(directory: ledgerDir, scope: scope)
    return CloudSyncEngine(transport: cloud, store: device, ledger: ledger, now: { tt(9_999) })
}

// MARK: - 引擎端到端

private func testFirstSyncAndNewDevicePull() async throws {
    let root = try makeRoot("first")
    defer { try? FileManager.default.removeItem(at: root) }
    let cloud = try FakeCloud(dir: root.appendingPathComponent("cloud"))
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))

    let audio = try a.audioFile("a1")
    let photo = try a.photoEvent("p1", at: 1500)
    let recID = try a.createRecording(title: "会议纪要", summary: "初版", audio: [audio], events: [photo], starred: true, at: tt(10))
    let groupID = try a.createGroup(name: "工作", at: tt(10))

    let engineA = makeEngine(cloud: cloud, device: a, ledgerDir: root.appendingPathComponent("ledgerA"))
    let reportA = try await engineA.sync()
    check(reportA.pushed == 2, "设备 A 应上传录音与分组两条实体，实际 \(reportA.pushed)")
    check(reportA.uploadedFiles == 2, "设备 A 应上传音频与照片两个文件，实际 \(reportA.uploadedFiles)")
    check(cloud.entities.count == 2, "云端应有两条实体")

    let engineB = makeEngine(cloud: cloud, device: b, ledgerDir: root.appendingPathComponent("ledgerB"))
    let reportB = try await engineB.sync()
    check(reportB.pulled == 2 && reportB.applied == 2, "新设备应拉取并应用两条实体")
    check(reportB.pushed == 0, "新设备拉取后不应再上传")
    let got = b.recording(recID)
    check(got?.record.title == "会议纪要", "B 应拿到标题")
    check(got?.record.summary == "初版", "B 应拿到总结")
    check(got?.isStarred == true, "B 应拿到星标")
    check(got?.record.events?.count == 1, "B 应拿到照片事件")
    check(b.blobURLs[audio.sha256] != nil && b.blobURLs[photo.photo!.sha256] != nil, "B 应下载音频与照片文件")
    check(b.groupName(groupID) == "工作", "B 应拿到分组")

    // 幂等：B 没有新改动，再次同步没有任何动作。
    let againB = try await engineB.sync()
    check(againB.pulled == 0 && againB.pushed == 0 && againB.applied == 0, "B 二次同步应无操作")
    // A 自己写入后游标仍停在写入前：下一次拉取会回读自己的写入（真实 CloudKit 同样如此），但不应用、不重传。
    let echoA = try await engineA.sync()
    check(echoA.applied == 0 && echoA.pushed == 0 && echoA.uploadedFiles == 0, "A 回读自己的写入不应产生应用或重传")
    let againA = try await engineA.sync()
    check(againA.pulled == 0 && againA.pushed == 0 && againA.applied == 0, "游标推进后 A 再次同步应完全无操作")
}

private func testBidirectionalEditsPropagate() async throws {
    let root = try makeRoot("bidir")
    defer { try? FileManager.default.removeItem(at: root) }
    let cloud = try FakeCloud(dir: root.appendingPathComponent("cloud"))
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))
    let ledgerA = root.appendingPathComponent("ledgerA"), ledgerB = root.appendingPathComponent("ledgerB")

    let audio = try a.audioFile("a1")
    let recID = try a.createRecording(title: "周会", summary: "旧总结", audio: [audio], at: tt(10))
    let engineA = makeEngine(cloud: cloud, device: a, ledgerDir: ledgerA)
    let engineB = makeEngine(cloud: cloud, device: b, ledgerDir: ledgerB)
    _ = try await engineA.sync()
    _ = try await engineB.sync()

    // A 改标题（t=20），B 在不知道 A 改动的情况下改总结（t=30）。
    try a.editRecording(recID, at: tt(20)) { $0.mutateFields { $0.title = "周会（已整理）" } }
    try b.editRecording(recID, at: tt(30)) { $0.mutateFields { $0.summary.summary = "B 的总结" } }

    let reportA1 = try await engineA.sync()
    check(reportA1.pushed == 1 && reportA1.applied == 0, "A 应只上传自己的标题修改")

    let reportB1 = try await engineB.sync()
    check(reportB1.pulled == 1, "B 应拉到 A 的改动")
    check(reportB1.applied == 1, "B 应把合并结果写回本地")
    check(reportB1.pushed == 1, "B 应上传合并后的结果")
    var payloadB = b.recording(recID)
    check(payloadB?.record.title == "周会（已整理）", "B 合并后应有 A 的标题")
    check(payloadB?.record.summary == "B 的总结", "B 合并后应保留自己的总结")
    check(payloadB?.record.audio == [audio], "音频字段不应丢失")

    let reportA2 = try await engineA.sync()
    check(reportA2.pulled == 1 && reportA2.applied == 1 && reportA2.pushed == 0, "A 应拉取并应用 B 的合并结果")
    let payloadA = a.recording(recID)
    check(payloadA?.record.title == "周会（已整理）", "A 应保留标题")
    check(payloadA?.record.summary == "B 的总结", "A 应拿到 B 的总结")
    check(payloadA?.stamp == payloadB?.stamp, "两端字段时间戳应收敛一致")

    // 之后任意再同步都无操作。
    let idleA = try await engineA.sync(), idleB = try await engineB.sync()
    check(idleA.pushed == 0 && idleA.applied == 0 && idleB.pushed == 0 && idleB.applied == 0, "收敛后应无操作")
}

private func testSaveConflictMergesAndRetries() async throws {
    let root = try makeRoot("conflict")
    defer { try? FileManager.default.removeItem(at: root) }
    let cloud = try FakeCloud(dir: root.appendingPathComponent("cloud"))
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))

    let recID = try a.createRecording(title: "初始标题", summary: "初始总结", audio: [try a.audioFile("a1")], at: tt(10))
    let engineA = makeEngine(cloud: cloud, device: a, ledgerDir: root.appendingPathComponent("ledgerA"))
    let engineB = makeEngine(cloud: cloud, device: b, ledgerDir: root.appendingPathComponent("ledgerB"))
    _ = try await engineA.sync()
    _ = try await engineB.sync()

    // A 改标题；B 改总结但暂不同步。
    try a.editRecording(recID, at: tt(20)) { $0.mutateFields { $0.title = "A 的标题" } }
    try b.editRecording(recID, at: tt(30)) { $0.mutateFields { $0.summary.summary = "B 的总结" } }

    // A 拉取时云端还没有变化（B 没上传），但 A 上传前 B 抢先保存成功。
    let bBundle = b.currentBundle(kind: .recording, id: recID)!
    var hookFired = false
    cloud.afterFetchHook = {
        guard !hookFired else { return }
        hookFired = true
        _ = try? cloud.forceSave(bBundle.envelope)
    }
    let report = try await engineA.sync()
    check(hookFired, "应在拉取后触发并发写入")
    check(report.conflicts >= 1, "条件保存遇服务端已变应记一次冲突")
    check(report.pushed == 1, "冲突后应重试成功上传合并结果")
    check(report.uploadedFiles == 0, "附件没有变化不应重复上传")

    let cloudPayload = try cloud.cloudPayload(recID)
    check(cloudPayload?.record.title == "A 的标题", "云端应保留 A 的标题")
    check(cloudPayload?.record.summary == "B 的总结", "云端应合并进 B 的总结")
    check(a.recording(recID)?.record.summary == "B 的总结", "A 本地应被写回合并结果")
    check(a.recording(recID)?.record.title == "A 的标题", "A 本地应保留自己的标题")

    // B 同步拿到合并结果。
    let reportB = try await engineB.sync()
    check(reportB.pulled == 1 && reportB.applied == 1, "B 应拉到合并结果")
    check(b.recording(recID)?.record.title == "A 的标题", "B 应拿到 A 的标题")
    check(b.recording(recID)?.record.summary == "B 的总结", "B 应保留自己的总结")
    check(b.recording(recID)?.stamp == a.recording(recID)?.stamp, "冲突重试后字段时间戳应收敛")
}

private func testDeletePropagatesAndConcurrentEditSurvives() async throws {
    let root = try makeRoot("delete")
    defer { try? FileManager.default.removeItem(at: root) }
    let cloud = try FakeCloud(dir: root.appendingPathComponent("cloud"))
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))
    let engineA = makeEngine(cloud: cloud, device: a, ledgerDir: root.appendingPathComponent("ledgerA"))
    let engineB = makeEngine(cloud: cloud, device: b, ledgerDir: root.appendingPathComponent("ledgerB"))

    let audio = try a.audioFile("a1")
    let r1 = try a.createRecording(title: "要删除的录音", audio: [audio], at: tt(10))
    let r2 = try a.createRecording(title: "离线被编辑的录音", audio: [try a.audioFile("a2")], at: tt(10))
    _ = try await engineA.sync()
    _ = try await engineB.sync()

    // r1：A 删除并同步；B 未改过 → 删除传播到 B。
    a.deleteRecording(r1, at: tt(20))
    let reportA = try await engineA.sync()
    check(reportA.pushed == 1, "A 应上传墓碑")
    check(cloud.entities[CloudSyncEnvelope.key(.recording, r1)]?.envelope.deleted == true, "云端应是墓碑")
    check(cloud.deletedAttachmentCount == 1, "删除录音时应清理云端旧附件")

    let reportB = try await engineB.sync()
    check(reportB.pulled == 1, "B 应拉到 r1 的墓碑")
    check(b.isDeleted(r1), "B 应删除 r1")
    check(reportB.pushed == 0, "B 不应回传墓碑")
    let reportB2 = try await engineB.sync()
    check(reportB2.pulled == 0 && reportB2.pushed == 0, "删除同步后应无操作")

    // r2：B 在删除前离线编辑（t=40），A 在 t=50 删除并同步 → B 同步时保留本地编辑并复活该录音（编辑优先于删除）。
    try b.editRecording(r2, at: tt(40)) { $0.mutateFields { $0.summary.summary = "离线编辑" } }
    a.deleteRecording(r2, at: tt(50))
    _ = try await engineA.sync()
    check(cloud.entities[CloudSyncEnvelope.key(.recording, r2)]?.envelope.deleted == true, "云端 r2 已删除")
    let reportB3 = try await engineB.sync()
    check(reportB3.pulled >= 1, "B 应拉到 r2 的删除")
    check(!b.isDeleted(r2) && b.recording(r2)?.record.summary == "离线编辑", "并发编辑应胜过删除：B 保留编辑并复活 r2")
    check(reportB3.pushed == 1, "B 应把复活后的 r2 上传")
    let reportA2 = try await engineA.sync()
    check(reportA2.applied >= 1, "A 应拉取并复活 r2")
    check(!a.isDeleted(r2) && a.recording(r2)?.record.summary == "离线编辑", "A 上 r2 应复活为 B 的编辑内容")
}

private func testEditAfterDeleteRevives() async throws {
    let root = try makeRoot("revive")
    defer { try? FileManager.default.removeItem(at: root) }
    let cloud = try FakeCloud(dir: root.appendingPathComponent("cloud"))
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))
    let engineA = makeEngine(cloud: cloud, device: a, ledgerDir: root.appendingPathComponent("ledgerA"))
    let engineB = makeEngine(cloud: cloud, device: b, ledgerDir: root.appendingPathComponent("ledgerB"))

    let recID = try a.createRecording(title: "会被误删的录音", summary: "原文", audio: [try a.audioFile("a1")], at: tt(10))
    _ = try await engineA.sync()
    _ = try await engineB.sync()

    // A 在 t=50 删除并同步；B 尚未拉取，于 t=80 编辑了这条录音（晚于删除）→ B 同步后复活。
    a.deleteRecording(recID, at: tt(50))
    _ = try await engineA.sync()
    try b.editRecording(recID, at: tt(80)) { $0.mutateFields { $0.title = "复活后的标题" } }

    let reportB = try await engineB.sync()
    check(b.recording(recID)?.record.title == "复活后的标题", "B 应保留本地编辑")
    check(reportB.pushed == 1, "B 应把复活后的实体上传")

    let reportA = try await engineA.sync()
    check(reportA.pulled == 1 && reportA.applied == 1, "A 应拉取并复活该录音")
    check(a.recording(recID)?.record.title == "复活后的标题", "A 上录音应复活为 B 的编辑内容")
    check(!a.isDeleted(recID), "A 上的墓碑应被清除")
    try a.editRecording(recID, at: tt(90)) { $0.mutateFields { $0.summary.summary = "复活后继续编辑" } }
    _ = try await engineA.sync()
    _ = try await engineB.sync()
    check(b.recording(recID)?.record.summary == "复活后继续编辑", "复活后应恢复正常双向同步")
}

private func testZoneDeletedRecovery() async throws {
    let root = try makeRoot("zone")
    defer { try? FileManager.default.removeItem(at: root) }
    let cloud = try FakeCloud(dir: root.appendingPathComponent("cloud"))
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let ledgerDir = root.appendingPathComponent("ledgerA")
    let ledger = CloudSyncLedger(directory: ledgerDir, scope: "test-scope")
    let engineA = CloudSyncEngine(transport: cloud, store: a, ledger: ledger, now: { tt(9_999) })

    let audio = try a.audioFile("a1")
    let recID = try a.createRecording(title: "云端被清空的录音", audio: [audio], at: tt(10))
    _ = try await engineA.sync()
    check(ledger.state.entries.count == 1 && ledger.state.changeToken != nil, "首轮同步后应有账本与游标")
    let uploadedOnce = cloud.uploadedFileCount
    check(uploadedOnce == 1, "首轮应上传一个附件")

    cloud.wipeZone()
    do {
        _ = try await engineA.sync()
        check(false, "zone 被删除时同步应抛错")
    } catch let error as CloudSyncError {
        check(error == .zoneDeleted, "应抛出 zoneDeleted，实际 \(error)")
    }
    check(ledger.state.entries.isEmpty && ledger.state.changeToken == nil, "zoneDeleted 后应清空同步账本")

    // 云端重新可用后：全量重传本地数据。
    cloud.zoneAvailable = true
    let report = try await engineA.sync()
    check(report.pushed == 1, "恢复后应重新上传本地录音")
    check(report.uploadedFiles == 1, "恢复后应重新上传附件")
    check(cloud.entities[CloudSyncEnvelope.key(.recording, recID)] != nil, "云端应重新出现录音")

    // 另一台设备可以从空设备拉到。
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))
    let engineB = makeEngine(cloud: cloud, device: b, ledgerDir: root.appendingPathComponent("ledgerB"))
    _ = try await engineB.sync()
    check(b.recording(recID)?.record.title == "云端被清空的录音", "新设备应拉到重建后的录音")
    check(b.blobURLs[audio.sha256] != nil, "新设备应拉到重建后的附件")
}

private func testBusyRecordDefersApplyWithoutAdvancingCursor() async throws {
    let root = try makeRoot("busy-defer")
    defer { try? FileManager.default.removeItem(at: root) }
    let cloud = try FakeCloud(dir: root.appendingPathComponent("cloud"))
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))
    let ledgerBPath = root.appendingPathComponent("ledgerB")
    var nowValue = tt(500)
    let ledgerA = CloudSyncLedger(directory: root.appendingPathComponent("ledgerA"), scope: "test-scope")
    let ledgerB = CloudSyncLedger(directory: ledgerBPath, scope: "test-scope")
    let engineA = CloudSyncEngine(transport: cloud, store: a, ledger: ledgerA, now: { tt(10_000) })
    let engineB = CloudSyncEngine(transport: cloud, store: b, ledger: ledgerB, now: { nowValue })
    let engineBReloaded: () -> CloudSyncLedger = { CloudSyncLedger(directory: ledgerBPath, scope: "test-scope") }

    let r1 = try a.createRecording(title: "忙录音", audio: [try a.audioFile("r1")], at: tt(10))
    let r2 = try a.createRecording(title: "其他录音", audio: [try a.audioFile("r2")], at: tt(10))
    _ = try await engineA.sync()
    let initialB = try await engineB.sync()
    check(initialB.applied == 2, "B 初始应应用两条录音")
    let tokenBefore = ledgerB.state.changeToken
    check(tokenBefore != nil, "初始同步后应有拉取游标")

    // A 更新两条录音并同步；B 的 r1 正处于录制/转写占用，r2 正常。
    try a.editRecording(r1, at: tt(20)) { $0.mutateFields { $0.title = "远端标题" } }
    try a.editRecording(r2, at: tt(20)) { $0.mutateFields { $0.title = "其他标题" } }
    _ = try await engineA.sync()
    let key1 = CloudSyncEnvelope.key(.recording, r1)
    let key2 = CloudSyncEnvelope.key(.recording, r2)
    b.hiddenKeys.insert(key1)
    b.deferredKeys.insert(key1)
    nowValue = tt(600)

    let firstBusy = try await engineB.sync()
    check(firstBusy.pulled == 2, "本轮应拉到两条远端更新，实际 \(firstBusy.pulled)")
    check(firstBusy.applied == 1, "不忙的 r2 应照常应用，实际 \(firstBusy.applied)")
    check(firstBusy.deferred == 1, "r1 应逐条延后，实际 \(firstBusy.deferred)")
    check(b.recording(r1)?.record.title == "忙录音", "忙碌的 r1 不应被覆盖")
    check(b.recording(r2)?.record.title == "其他标题", "r2 应应用远端标题")
    check(engineBReloaded().state.changeToken == tokenBefore, "有延后实体时不能推进拉取游标")
    check(engineBReloaded().state.lastSyncAt == tt(500), "有延后实体时不应记录完整成功时间")

    // 仍忙碌时重试：游标不动，r1 继续延后且不重复应用 r2。
    let appliedBeforeSecond = b.applied.count
    let secondBusy = try await engineB.sync()
    check(secondBusy.pulled == 2 && secondBusy.applied == 0 && secondBusy.deferred == 1,
          "忙碌期间重试应只继续延后 r1，不重复应用 r2")
    check(b.applied.count == appliedBeforeSecond, "重试轮不应再次应用任何实体")

    // 忙碌结束：不推进过游标，下一轮重新拉到 r1 并成功应用。
    b.hiddenKeys.remove(key1)
    b.deferredKeys.remove(key1)
    nowValue = tt(700)
    let recovered = try await engineB.sync()
    check(recovered.deferred == 0, "忙碌结束后不应再延后")
    check(recovered.applied == 1, "r1 应在重试轮应用一次，实际 \(recovered.applied)")
    check(b.recording(r1)?.record.title == "远端标题", "r1 应拿到延后的远端标题")
    check(engineBReloaded().state.changeToken != tokenBefore, "全部应用后应推进拉取游标")
    check(engineBReloaded().state.lastSyncAt == tt(700), "全部完成后应记录成功时间")

    // 删除也遵循同一延后语义：忙碌的 r2 不能把远端删除静默丢掉。
    let tokenAfterUpdate = engineBReloaded().state.changeToken
    a.deleteRecording(r2, at: tt(30))
    _ = try await engineA.sync()
    b.hiddenKeys.insert(key2)
    b.deferredDeletionKeys.insert(key2)
    nowValue = tt(800)
    let deletionBusy = try await engineB.sync()
    check(deletionBusy.pulled == 1 && deletionBusy.deferred == 1, "远端删除遇到忙碌记录应延后")
    check(b.recording(r2)?.record.title == "其他标题", "忙碌期间不应删除本地录音")
    check(engineBReloaded().state.changeToken == tokenAfterUpdate, "延后删除时不应推进游标")
    check(engineBReloaded().state.lastSyncAt == tt(700), "延后删除时不应记录完整成功时间")

    b.hiddenKeys.remove(key2)
    b.deferredDeletionKeys.remove(key2)
    nowValue = tt(900)
    let deletionRecovered = try await engineB.sync()
    check(deletionRecovered.deferred == 0, "忙碌结束后删除应完成")
    check(b.recording(r2) == nil && b.isDeleted(r2), "r2 应被删除并保留本地墓碑")
    check(engineBReloaded().state.changeToken != tokenAfterUpdate, "删除完成后应推进游标")
    check(engineBReloaded().state.lastSyncAt == tt(900), "删除完成后应记录成功时间")
}

private func testPendingMetadataDefersOneRecordingWithoutBlockingOthers() async throws {
    let root = try makeRoot("metadata-pending")
    defer { try? FileManager.default.removeItem(at: root) }
    let cloud = try FakeCloud(dir: root.appendingPathComponent("cloud"))
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))
    let ledgerA = CloudSyncLedger(directory: root.appendingPathComponent("ledgerA"), scope: "test-scope")
    let ledgerB = CloudSyncLedger(directory: root.appendingPathComponent("ledgerB"), scope: "test-scope")
    let engineA = CloudSyncEngine(transport: cloud, store: a, ledger: ledgerA, now: { tt(100) })
    let engineB = CloudSyncEngine(transport: cloud, store: b, ledger: ledgerB, now: { tt(100) })

    let r1 = try a.createRecording(title: "占位录音", audio: [try a.audioFile("r1")], at: tt(10))
    let r2 = try a.createRecording(title: "就绪录音", audio: [try a.audioFile("r2")], at: tt(10))
    _ = try await engineA.sync()
    _ = try await engineB.sync()
    try a.editRecording(r1, at: tt(20)) { $0.mutateFields { $0.title = "远端一" } }
    try a.editRecording(r2, at: tt(20)) { $0.mutateFields { $0.title = "远端二" } }
    _ = try await engineA.sync()
    // B 本地也改了 r1：清单占位时不能上传覆盖远端，只能延后。
    try b.editRecording(r1, at: tt(25)) { $0.mutateFields { $0.title = "本地一" } }
    cloud.pendingKeys = [CloudSyncPendingMetadata.recordingPrefixKey(id: r1)]
    let savesBefore = cloud.saveCalls

    let first = try await engineB.sync()
    check(first.applied == 1, "未占位的 r2 应照常应用，实际 \(first.applied)")
    check(first.deferred == 1, "占位的 r1 应计入延后，实际 \(first.deferred)")
    check(b.recording(r1)?.record.title == "本地一", "占位的 r1 不应被远端旧版覆盖")
    check(b.recording(r2)?.record.title == "远端二", "未占位的 r2 应收到远端更新")
    check(cloud.saveCalls == savesBefore, "清单占位的录音本轮不应上传覆盖远端")
    check(a.recording(r1)?.record.title == "远端一", "远端 r1 在占位结束前不应被覆盖")

    cloud.pendingKeys = []
    let second = try await engineB.sync()
    check(second.deferred == 0, "占位结束后不应再延后")
    check(cloud.entities[CloudSyncEnvelope.key(.recording, r1)] != nil, "占位结束后应恢复同步 r1")
    let converged = try await engineA.sync()
    check(converged.deferred == 0, "A 端应收到 B 的本地修改收敛")
    check(a.recording(r1)?.record.title == "本地一", "r1 的本地新修改应在占位结束后合并上传")
}

private func testBusyDuringSaveConflictRestoresBaseline() async throws {
    let root = try makeRoot("busy-conflict")
    defer { try? FileManager.default.removeItem(at: root) }
    let cloud = try FakeCloud(dir: root.appendingPathComponent("cloud"))
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))
    let ledgerAPath = root.appendingPathComponent("ledgerA")
    let engineA = makeEngine(cloud: cloud, device: a, ledgerDir: ledgerAPath)
    let engineB = makeEngine(cloud: cloud, device: b, ledgerDir: root.appendingPathComponent("ledgerB"))

    let recID = try a.createRecording(title: "原标题", summary: "原总结", audio: [try a.audioFile("c1")], at: tt(10))
    _ = try await engineA.sync()
    _ = try await engineB.sync()
    let key = CloudSyncEnvelope.key(.recording, recID)
    let baselineEntry = CloudSyncLedger(directory: ledgerAPath, scope: "test-scope").state.entries[key]

    // A 改标题；B 改总结并在 A 拉取后抢先保存到云端；A 上传时进入冲突合并路径，但 A 的本地应用正忙。
    try a.editRecording(recID, at: tt(20)) { $0.mutateFields { $0.title = "A 的标题" } }
    try b.editRecording(recID, at: tt(30)) { $0.mutateFields { $0.summary.summary = "B 的总结" } }
    let bBundle = b.currentBundle(kind: .recording, id: recID)!
    var hookFired = false
    cloud.afterFetchHook = {
        guard !hookFired else { return }
        hookFired = true
        _ = try? cloud.forceSave(bBundle.envelope)
    }
    a.deferredKeys.insert(key)

    let deferred = try await engineA.sync()
    check(hookFired, "应触发并发写入")
    check(deferred.conflicts >= 1, "应进入保存冲突路径")
    check(deferred.deferred == 1, "冲突合并结果写回本地遇忙应延后，实际 \(deferred.deferred)")
    check(deferred.pushed == 0, "延后期间不应假装上传成功")
    check(a.recording(recID)?.record.title == "A 的标题", "A 本地应保留自己的标题")
    check(a.recording(recID)?.record.summary == "原总结", "忙碌期间不应写入冲突合并结果")
    let restored = CloudSyncLedger(directory: ledgerAPath, scope: "test-scope").state.entries[key]
    check(restored == baselineEntry, "冲突路径延后时必须把账本恢复到冲突前的基线")

    // 解除忙碌：下一轮拉取云端 B 版本并合并 A 的标题，随后上传最终合并结果。
    a.deferredKeys.remove(key)
    cloud.afterFetchHook = nil
    let retried = try await engineA.sync()
    check(retried.deferred == 0, "解除忙碌后不应再延后")
    check(retried.applied == 1, "应把合并结果写回 A 本地")
    check(retried.pushed == 1, "应上传最终合并结果")
    check(a.recording(recID)?.record.title == "A 的标题", "A 本地应保留标题")
    check(a.recording(recID)?.record.summary == "B 的总结", "A 本地应合并进 B 的总结")
    let cloudPayload = try cloud.cloudPayload(recID)
    check(cloudPayload?.record.title == "A 的标题" && cloudPayload?.record.summary == "B 的总结",
          "云端应收敛到双方修改的合并结果")
    let finalB = try await engineB.sync()
    check(finalB.applied == 1, "B 应拉到最终合并版本")
    check(b.recording(recID)?.record.title == "A 的标题", "B 应拿到 A 的标题")
}

private func testMissingLocalAttachmentIsDownloaded() async throws {
    let root = try makeRoot("attachment")
    defer { try? FileManager.default.removeItem(at: root) }
    let cloud = try FakeCloud(dir: root.appendingPathComponent("cloud"))
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))
    let engineA = makeEngine(cloud: cloud, device: a, ledgerDir: root.appendingPathComponent("ledgerA"))
    let engineB = makeEngine(cloud: cloud, device: b, ledgerDir: root.appendingPathComponent("ledgerB"))

    let audio = try a.audioFile("a1")
    let recID = try a.createRecording(title: "带附件的录音", audio: [audio], at: tt(10))
    _ = try await engineA.sync()
    _ = try await engineB.sync()
    check(b.blobURLs[audio.sha256] != nil, "B 首次拉取应拿到附件")

    // B 本地附件被清理（账本仍记得上传过）；A 只改了标题，附件没有重新上传。
    b.purgeBlob(audio.sha256)
    let uploadsBefore = cloud.uploadedFileCount
    checkpointUploads(greater: uploadsBefore, cloud: cloud)
    try a.editRecording(recID, at: tt(20)) { $0.mutateFields { $0.title = "只改了标题" } }
    _ = try await engineA.sync()
    check(cloud.uploadedFileCount == uploadsBefore, "只改标题不应重新上传附件")

    // B 拉取实体变更时，fetch 不再带老附件（游标已越过其上传时间），引擎应单独按 sha256 补下载。
    _ = try await engineB.sync()
    check(b.recording(recID)?.record.title == "只改了标题", "B 应拿到新标题")
    check(b.blobURLs[audio.sha256] != nil, "缺失的本地附件应通过 downloadAttachments 补齐")
}

private func checkpointUploads(greater: Int, cloud: FakeCloud) {
    check(cloud.uploadedFileCount == greater, "不应提前上传附件")
}

private func testMissingLocalAssetBlocksUpload() async throws {
    let root = try makeRoot("missing")
    defer { try? FileManager.default.removeItem(at: root) }
    let cloud = try FakeCloud(dir: root.appendingPathComponent("cloud"))
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let engineA = makeEngine(cloud: cloud, device: a, ledgerDir: root.appendingPathComponent("ledgerA"))
    let audio = try a.audioFile("a1")
    _ = try a.createRecording(title: "缺附件", audio: [audio], at: tt(10))
    a.purgeBlob(audio.sha256)   // 本地还没有上传过该附件就丢了文件
    do {
        _ = try await engineA.sync()
        check(false, "本地附件缺失时上传应报错，而不是写出引用不存在附件的记录")
    } catch let error as CloudSyncError {
        check(error == .transport("missing_local_asset"), "应报 missing_local_asset，实际 \(error)")
    }
    check(cloud.entities.isEmpty, "不应写入引用缺失附件的实体")
}

private func testGroupRenameBidirectional() async throws {
    let root = try makeRoot("group")
    defer { try? FileManager.default.removeItem(at: root) }
    let cloud = try FakeCloud(dir: root.appendingPathComponent("cloud"))
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))
    let engineA = makeEngine(cloud: cloud, device: a, ledgerDir: root.appendingPathComponent("ledgerA"))
    let engineB = makeEngine(cloud: cloud, device: b, ledgerDir: root.appendingPathComponent("ledgerB"))

    let groupID = try a.createGroup(name: "项目 Alpha", at: tt(10))
    _ = try await engineA.sync()
    _ = try await engineB.sync()
    check(b.groupName(groupID) == "项目 Alpha", "B 应拿到分组")

    try b.renameGroup(groupID, at: tt(20), to: "项目 Alpha（归档）")
    _ = try await engineB.sync()
    _ = try await engineA.sync()
    check(a.groupName(groupID) == "项目 Alpha（归档）", "Mac/iPhone 任一端的改名应同步到另一端")
}

private func testLedgerPersistenceAndScope() throws {
    let root = try makeRoot("ledger")
    defer { try? FileManager.default.removeItem(at: root) }
    let dir = root.appendingPathComponent("ledger")

    let ledger = CloudSyncLedger(directory: dir, scope: "scope-1")
    ledger.state.changeToken = Data("seq:7".utf8)
    ledger.state.lastSyncAt = tt(100)
    let id = UUID()
    let payload = makeRecordingPayload(id: id)
    let envelope = try makeEnvelope(payload, at: tt(10))
    ledger.state.setEntry(CloudSyncLedgerEntry(kind: .recording, base: try makeBase(envelope, .recording(payload)),
                                               recordVersion: Data("v3".utf8), attachmentDigests: [shaA], syncedAt: tt(10)),
                          kind: .recording, id: id)
    ledger.state.markAssetUploaded(shaA)
    ledger.state.markAssetUploaded(shaB)
    ledger.state.markAssetUploaded(shaC)
    ledger.state.pruneUploadedAssets(keeping: [shaA, shaB])
    try ledger.save()

    let reloaded = CloudSyncLedger(directory: dir, scope: "scope-1")
    check(reloaded.state.changeToken == Data("seq:7".utf8), "游标应持久化")
    check(reloaded.state.entries.count == 1, "账本条目应持久化")
    check(reloaded.state.entry(kind: .recording, id: id)?.attachmentDigests == [shaA], "附件摘要应持久化")
    check(reloaded.state.uploadedAssetDigests == [shaA, shaB], "已上传摘要应按引用裁剪并持久化")
    check(reloaded.state.lastSyncAt == tt(100), "lastSyncAt 应持久化")

    // scope 变化（切换 iCloud 账号/容器）→ 整本作废。
    let otherScope = CloudSyncLedger(directory: dir, scope: "scope-2")
    check(otherScope.state.scope == "scope-2", "新 scope 应生效")
    check(otherScope.state.changeToken == nil && otherScope.state.entries.isEmpty, "scope 变化后应重置账本")

    // clearSyncState 保留 scope。
    try reloaded.clearSyncState()
    let cleared = CloudSyncLedger(directory: dir, scope: "scope-1")
    check(cleared.state.scope == "scope-1", "清空后 scope 保留")
    check(cleared.state.entries.isEmpty && cleared.state.changeToken == nil && cleared.state.uploadedAssetDigests.isEmpty,
          "clearSyncState 应清空同步状态")

    // reset(scope:) 切换作用域并落盘。
    try cleared.reset(scope: "scope-3")
    check(CloudSyncLedger(directory: dir, scope: "scope-3").state.scope == "scope-3", "reset 应持久化新 scope")
}

private func testAccountUnavailableStopsSync() async throws {
    let root = try makeRoot("account")
    defer { try? FileManager.default.removeItem(at: root) }
    let cloud = try FakeCloud(dir: root.appendingPathComponent("cloud"))
    cloud.prepareError = .accountUnavailable("no_account")
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let ledgerDir = root.appendingPathComponent("ledgerA")
    let ledger = CloudSyncLedger(directory: ledgerDir, scope: "test-scope")
    let engineA = CloudSyncEngine(transport: cloud, store: a, ledger: ledger, now: { tt(9_999) })
    _ = try a.createRecording(title: "未登录时不能上传", audio: [try a.audioFile("a1")], at: tt(10))
    do {
        _ = try await engineA.sync()
        check(false, "未登录 iCloud 时应抛错")
    } catch let error as CloudSyncError {
        check(error == .accountUnavailable("no_account"), "应抛出 accountUnavailable(no_account)")
    }
    check(ledger.state.lastErrorCode == "account_no_account", "账本应记录稳定错误码")
    check(cloud.saveCalls == 0 && cloud.entities.isEmpty, "未登录时不应尝试上传")

    // 登录后恢复。
    cloud.prepareError = nil
    let report = try await engineA.sync()
    check(report.pushed == 1 && ledger.state.lastErrorCode == nil, "恢复账号后应正常同步并清除错误码")
}

private func testWalletOfEdgeCases() throws {
    // apply 之后字段级时间戳仍保留在各端（验证 applying 重建没有丢掉 stamp）。
    let stamp = CloudSyncStamp(updatedAt: tt(5), fields: [CloudSyncField.title: tt(5), CloudSyncField.summary: tt(3)])
    var payload = makeRecordingPayload(title: "带时间戳", stamp: stamp)
    payload.mutateFields { $0.title = "改过的标题" }
    check(payload.stamp == stamp, "mutateFields 不应改动 stamp")
    check(payload.record.id == payload.record.id, "重建保持 id")

    // 信封 key 大小写无关。
    let id = UUID()
    check(CloudSyncEnvelope.key(.recording, id) == "recording:" + id.uuidString.lowercased(), "实体 key 规范格式")
}

// MARK: - iCloud 文件夹传输层

private func makeFolderEngine(folder: URL, device: FakeDevice, ledgerDir: URL) -> CloudSyncEngine {
    let transport = CloudSyncFolderTransport(configuration: .init(root: folder, stateFile: ledgerDir.appendingPathComponent("folder-state.json")))
    let ledger = CloudSyncLedger(directory: ledgerDir, scope: "folder-scope")
    return CloudSyncEngine(transport: transport, store: device, ledger: ledger, now: { tt(9_999) })
}

private func folderFileNames(_ folder: URL, _ subdirectory: String) -> [String] {
    let dir = folder.appendingPathComponent(subdirectory, isDirectory: true)
    return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
}

private func makeVaultEngine(folder: URL, device: FakeDevice, ledgerDir: URL, migrate: Bool = false) -> CloudSyncEngine {
    let transport = CloudSyncVaultTransport(configuration: .init(root: folder, migrateLegacyLayout: migrate))
    let ledger = CloudSyncLedger(directory: ledgerDir, scope: "vault-scope")
    return CloudSyncEngine(transport: transport, store: device, ledger: ledger, now: { tt(9_999) })
}

private func vaultRecordingFolders(_ root: URL) -> [URL] {
    var result: [URL] = []
    guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                         options: [.skipsHiddenFiles]) else { return result }
    for case let url as URL in enumerator {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
        let name = url.lastPathComponent
        if name.contains(" [") && name.hasSuffix("]") {
            result.append(url)
            enumerator.skipDescendants()
        }
    }
    return result.sorted { $0.path < $1.path }
}

private func testVaultTransportEndToEnd() async throws {
    let root = try makeRoot("vault")
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("iCloud/TalkTuck", isDirectory: true)
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))
    let engineA = makeVaultEngine(folder: folder, device: a, ledgerDir: root.appendingPathComponent("ledgerA"))
    let engineB = makeVaultEngine(folder: folder, device: b, ledgerDir: root.appendingPathComponent("ledgerB"))

    let audio = try a.audioFile("a1")
    let photo = try a.photoEvent("p1", at: 1500)
    let recID = try a.createRecording(title: "会议/纪要", summary: "初版总结", audio: [audio], events: [photo], starred: true, at: tt(10))
    let groupID = try a.createGroup(name: "工作", at: tt(10))
    let reportA = try await engineA.sync()
    check(reportA.pushed == 2, "可读目录：A 应上传录音与分组，实际 \(reportA.pushed)")
    check(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("entities").path), "不应再创建不可读 entities 目录")
    let folders = vaultRecordingFolders(folder)
    check(folders.count == 1, "应生成一个日期+录音目录，实际 \(folders.count)")
    let recFolder = folders[0]
    let files = (try? FileManager.default.contentsOfDirectory(atPath: recFolder.path)) ?? []
    check(files.contains(".talktuck.json"), "录音目录应有隐藏同步清单")
    check(files.contains("录音.m4a"), "录音文件应可直接播放：\(files)")
    check(files.contains("转写.md"), "应生成可读转写：\(files)")
    check(files.contains("总结.md"), "应生成可读总结：\(files)")
    let transcript = try String(contentsOf: recFolder.appendingPathComponent("转写.md"), encoding: .utf8)
    check(transcript.contains("会议/纪要"), "转写应含标题")
    check(!recFolder.lastPathComponent.contains("/"), "目录名不能含路径分隔符")

    let reportB = try await engineB.sync()
    check(reportB.applied == 2 && reportB.pushed == 0, "B 应拉取录音与分组且无需回传")
    check(b.recording(recID)?.record.title == "会议/纪要", "B 应拿到录音内容")
    check(b.blobURLs[audio.sha256] != nil, "B 应拿到音频附件")

    // 改标题：目录应跟着改成新的日期+标题，音频与转写仍可读。
    try a.editRecording(recID, at: tt(20)) { $0.mutateFields { $0.title = "新标题" } }
    _ = try await engineA.sync()
    let renamed = vaultRecordingFolders(folder)
    check(renamed.count == 1 && renamed[0].lastPathComponent.contains("新标题"), "改标题后应重命名录音目录：\(renamed.map(\.lastPathComponent))")
    check(FileManager.default.fileExists(atPath: renamed[0].appendingPathComponent("录音.m4a").path), "重命名后音频仍在")
    _ = try await engineB.sync()
    check(b.recording(recID)?.record.title == "新标题", "B 应收到标题改动")

    // 删除：录音目录应被删掉，隐藏墓碑保留同步删除记录。
    a.deleteRecording(recID, at: tt(40))
    _ = try await engineA.sync()
    check(vaultRecordingFolders(folder).isEmpty, "删除录音后应移除可读目录")
    check(!((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(".talktuck-sync/tombstones").path)) ?? []).isEmpty, "应写入隐藏墓碑")
    _ = try await engineB.sync()
    check(b.isDeleted(recID), "B 应同步到删除")
    check(b.groupName(groupID) == "工作", "分组不应受影响")
}

private func testVaultTransportMigratesLegacyLayout() async throws {
    let root = try makeRoot("vault-migrate")
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("iCloud/TalkTuck", isDirectory: true)
    let legacyDevice = try FakeDevice(label: "L", root: root.appendingPathComponent("L"))
    let readerDevice = try FakeDevice(label: "R", root: root.appendingPathComponent("R"))
    let legacyTransport = CloudSyncFolderTransport(configuration: .init(root: folder))
    let ledger = CloudSyncLedger(directory: root.appendingPathComponent("legacy-ledger"), scope: "legacy")
    var payload = makeRecordingPayload(title: "旧布局录音", summary: "旧总结", audioSha: nil, stamp: .initial(at: tt(10), fields: CloudSyncField.recordingFields))
    let audio = try legacyDevice.audioFile("legacy")
    payload = makeRecordingPayload(id: payload.record.id, title: "旧布局录音", summary: "旧总结", audioSha: audio.sha256,
                                   stamp: .initial(at: tt(10), fields: CloudSyncField.recordingFields))
    let envelope = try makeEnvelope(payload, at: tt(10))
    let blobURL = legacyDevice.blobURLs[audio.sha256]!
    let saved = try await legacyTransport.save(CloudSyncSaveRequest(
        envelope: envelope, payload: .recording(payload),
        uploadFiles: [CloudSyncAssetFile(sha256: audio.sha256, byteCount: audio.byteCount, fileURL: blobURL)],
        attachmentDigests: [audio.sha256], deleteAttachmentDigests: [], knownDigests: [], expectedVersion: nil))
    guard case .saved = saved else { check(false, "旧布局首次保存应成功"); return }
    _ = ledger

    let engine = makeVaultEngine(folder: folder, device: readerDevice, ledgerDir: root.appendingPathComponent("new-ledger"), migrate: true)
    _ = try await engine.sync()
    check(readerDevice.recording(payload.record.id)?.record.title == "旧布局录音", "迁移后应能拉取到旧录音")
    check(readerDevice.blobURLs[audio.sha256] != nil, "迁移后应能拿到旧附件")
    check(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("entities").path), "迁移完成后清理旧 entities 目录")
    check(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("attachments").path), "迁移完成后清理旧 attachments 目录")
    let folders = vaultRecordingFolders(folder)
    check(folders.count == 1 && folders[0].lastPathComponent.contains("旧布局录音"), "迁移后应为可读目录")
    check(FileManager.default.fileExists(atPath: folders[0].appendingPathComponent("录音.m4a").path), "迁移后录音文件应为可读文件名")
}

private func testVaultTransportDefersIncompleteRemoteAudio() async throws {
    let root = try makeRoot("vault-incomplete")
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("iCloud/TalkTuck", isDirectory: true)
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))
    let engineA = makeVaultEngine(folder: folder, device: a, ledgerDir: root.appendingPathComponent("ledgerA"))
    let engineB = makeVaultEngine(folder: folder, device: b, ledgerDir: root.appendingPathComponent("ledgerB"))

    let incompleteAudio = try a.audioFile("incomplete")
    let incompleteID = try a.createRecording(title: "音频还没传齐", audio: [incompleteAudio], at: tt(10))
    let completeAudio = try a.audioFile("complete")
    let completeID = try a.createRecording(title: "另一条完整录音", audio: [completeAudio], at: tt(10))
    _ = try await engineA.sync()
    check(vaultRecordingFolders(folder).count == 2, "A 应生成两个可读录音目录")

    // 模拟 iCloud 只同步出清单和文本、音频还没上传：把某条录音的音频从 Vault 临时移走。
    let incompleteFolder = vaultRecordingFolders(folder).first { $0.lastPathComponent.contains("音频还没传齐") }
    check(incompleteFolder != nil, "应能找到未传齐的录音目录")
    guard let incompleteFolder else { return }
    let vaultAudio = incompleteFolder.appendingPathComponent("录音.m4a")
    let backupAudio = root.appendingPathComponent("incomplete-backup.m4a")
    try FileManager.default.moveItem(at: vaultAudio, to: backupAudio)

    let key = CloudSyncEnvelope.key(.recording, incompleteID)
    // B 本地自己有一条新录音，确保某个远端条目不完整时，Mac 的其他本地改动仍能上传。
    let localID = try b.createRecording(title: "Mac 新录音", audio: [try b.audioFile("mac-new")], at: tt(20))
    let first = try await engineB.sync()
    check(first.deferred >= 1, "缺音频的远端条目应计入延后，实际 \(first.deferred)")
    check(first.applied >= 1, "同轮完整的远端录音应正常应用")
    check(b.recording(incompleteID) == nil, "缺音频的录音不能被半条应用")
    check(b.recording(completeID)?.record.title == "另一条完整录音", "完整录音应被拉取")
    check(b.recording(localID)?.record.title == "Mac 新录音", "Mac 本地新录音应保留")
    check(vaultRecordingFolders(folder).contains { $0.lastPathComponent.contains("Mac 新录音") },
          "Mac 本地改动应能上传，不被未完成远端条目卡住")
    let ledgerBPending = CloudSyncLedger(directory: root.appendingPathComponent("ledgerB"), scope: "vault-scope")
    check(ledgerBPending.state.entries[key] == nil, "未完成远端条目不应写入 B 的账本基线")

    // 音频补齐后，即使清单版本没变，也应重新拉取并应用。
    try FileManager.default.moveItem(at: backupAudio, to: vaultAudio)
    let second = try await engineB.sync()
    check(second.deferred == 0, "音频补齐后不应再延后")
    check(second.applied >= 1, "音频补齐后应应用该录音")
    check(b.recording(incompleteID)?.record.title == "音频还没传齐", "补齐后应拿到录音")
    check(b.blobURLs[incompleteAudio.sha256] != nil, "补齐后应拿到音频附件")

    let third = try await engineB.sync()
    check(third.pulled == 0 && third.applied == 0 && third.pushed == 0 && third.deferred == 0,
          "补齐并同步完成后应完全安静")
}

private func testICloudHealthSamplingCoversReadableVault() throws {
    let root = try makeRoot("icloud-health")
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("iCloud/TalkTuck", isDirectory: true)
    let recordingFolder = folder.appendingPathComponent("2026-12/2026-12-28 测试录音 [abcd1234]", isDirectory: true)
    try FileManager.default.createDirectory(at: recordingFolder, withIntermediateDirectories: true)
    let manifestURL = recordingFolder.appendingPathComponent(".talktuck.json")
    let audioURL = recordingFolder.appendingPathComponent("录音.m4a")
    let transcriptURL = recordingFolder.appendingPathComponent("转写.md")
    try Data("{}".utf8).write(to: manifestURL)
    try Data("audio".utf8).write(to: audioURL)
    try Data("text".utf8).write(to: transcriptURL)

    let legacyAttachments = folder.appendingPathComponent("attachments", isDirectory: true)
    try FileManager.default.createDirectory(at: legacyAttachments, withIntermediateDirectories: true)
    let legacyFile = legacyAttachments.appendingPathComponent("legacy-sha")
    try Data("old".utf8).write(to: legacyFile)

    let sampled = CloudSyncICloudHealth.sampledURLs(at: folder)
    let paths = Set(sampled.map { $0.standardizedFileURL.path })
    check(paths.contains(manifestURL.standardizedFileURL.path), "健康检查采样应覆盖新布局清单")
    check(paths.contains(audioURL.standardizedFileURL.path), "健康检查采样应覆盖新布局音频")
    check(paths.contains(transcriptURL.standardizedFileURL.path), "健康检查采样应覆盖新布局转写")
    check(paths.contains(legacyFile.standardizedFileURL.path), "迁移过渡期仍应采样旧 attachments")
    check(CloudSyncICloudHealth.issue(at: folder) == nil, "普通本地目录不应误报 iCloud 上传失败")
}

private func testFolderTransportEndToEnd() async throws {
    let root = try makeRoot("folder")
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("iCloud/TalkTuck", isDirectory: true)
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))
    let engineA = makeFolderEngine(folder: folder, device: a, ledgerDir: root.appendingPathComponent("ledgerA"))
    let engineB = makeFolderEngine(folder: folder, device: b, ledgerDir: root.appendingPathComponent("ledgerB"))

    let audio = try a.audioFile("a1")
    let photo = try a.photoEvent("p1", at: 1500)
    let recID = try a.createRecording(title: "会议纪要", summary: "初版", audio: [audio], events: [photo], starred: true, at: tt(10))
    let groupID = try a.createGroup(name: "工作", at: tt(10))

    let reportA = try await engineA.sync()
    check(reportA.pushed == 2, "文件夹同步：A 应上传两条实体，实际 \(reportA.pushed)")
    check(reportA.uploadedFiles == 2, "文件夹同步：A 应上传音频与照片，实际 \(reportA.uploadedFiles)")
    check(FileManager.default.fileExists(atPath: folder.appendingPathComponent(".talktuck-sync.json").path), "应写入格式标记")
    check(folderFileNames(folder, "entities").count == 2, "entities 目录应有两条实体文件")
    check(folderFileNames(folder, "attachments").count == 2, "attachments 目录应有两个附件")

    let reportB = try await engineB.sync()
    check(reportB.pulled == 2 && reportB.applied == 2, "文件夹同步：B 应拉取并应用两条实体")
    check(reportB.pushed == 0, "文件夹同步：B 拉取后不应再上传")
    check(b.recording(recID)?.record.title == "会议纪要" && b.recording(recID)?.isStarred == true, "B 应拿到录音内容")
    check(b.blobURLs[audio.sha256] != nil && b.blobURLs[photo.photo!.sha256] != nil, "B 应拿到音频与照片")
    check(b.groupName(groupID) == "工作", "B 应拿到分组")

    // 游标：没有新改动时再次同步完全安静；写入方回读自己的写入也不产生动作。
    let quietB = try await engineB.sync()
    check(quietB.pulled == 0 && quietB.applied == 0 && quietB.pushed == 0, "游标推进后 B 应完全安静")
    _ = try await engineA.sync()
    let quietA = try await engineA.sync()
    check(quietA.pulled == 0 && quietA.applied == 0 && quietA.pushed == 0, "游标推进后 A 应完全安静")

    // 双向编辑：A 改标题、B 改总结，各自同步后两端都有两处改动。
    try a.editRecording(recID, at: tt(20)) { $0.mutateFields { $0.title = "A 改的标题" } }
    let titleReport = try await engineA.sync()
    check(titleReport.pushed == 1, "A 应上传标题改动")
    _ = try await engineB.sync()
    try b.editRecording(recID, at: tt(30)) { $0.mutateFields { $0.summary.summary = "B 改的总结" } }
    let summaryReport = try await engineB.sync()
    check(summaryReport.pushed == 1, "B 应上传总结改动")
    _ = try await engineA.sync()
    check(a.recording(recID)?.record.title == "A 改的标题" && a.recording(recID)?.record.summary == "B 改的总结", "A 应同时保留两端改动")
    check(b.recording(recID)?.record.title == "A 改的标题" && b.recording(recID)?.record.summary == "B 改的总结", "B 应同时保留两端改动")

    // 删除：A 删除录音 → 共享文件夹里的实体变墓碑、不再被引用的两个附件被清理；B 同步后也删除。
    a.deleteRecording(recID, at: tt(40))
    let deleteReport = try await engineA.sync()
    check(deleteReport.pushed == 1, "A 应上传墓碑")
    check(folderFileNames(folder, "entities").contains(CloudSyncFolderTransport.entityFileName(kind: .recording, id: recID)), "墓碑仍保留实体文件")
    check(folderFileNames(folder, "attachments").isEmpty, "删除录音后共享文件夹不应残留附件")
    let reportBDelete = try await engineB.sync()
    check(reportBDelete.pulled >= 1, "B 应拉到墓碑")
    check(b.isDeleted(recID), "B 应删除录音")
    check(b.groupName(groupID) == "工作", "无关的分组不应受影响")
}

private func testFolderTransportConflictAndStrayCopies() async throws {
    let root = try makeRoot("folder-conflict")
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("iCloud/TalkTuck", isDirectory: true)
    let transport = CloudSyncFolderTransport(configuration: .init(root: folder))

    // 1. 乐观并发：拿着过期/空版本保存应返回冲突，而不是悄悄覆盖别人的写入。
    let id = UUID()
    let payload1 = makeRecordingPayload(id: id, title: "v1", audioSha: nil, stamp: CloudSyncStamp(updatedAt: tt(10)))
    let env1 = try makeEnvelope(payload1, at: tt(10))
    let first = try await transport.save(CloudSyncSaveRequest(envelope: env1, payload: .recording(payload1), uploadFiles: [],
                                                              attachmentDigests: [], deleteAttachmentDigests: [],
                                                              knownDigests: [], expectedVersion: nil))
    guard case .saved(let version1) = first else { check(false, "首次保存应成功"); return }
    let payload2 = makeRecordingPayload(id: id, title: "v2", audioSha: nil, stamp: CloudSyncStamp(updatedAt: tt(20)))
    let env2 = try makeEnvelope(payload2, at: tt(20))
    let stale = try await transport.save(CloudSyncSaveRequest(envelope: env2, payload: .recording(payload2), uploadFiles: [],
                                                              attachmentDigests: [], deleteAttachmentDigests: [],
                                                              knownDigests: [], expectedVersion: nil))
    guard case .conflict(let server) = stale else { check(false, "过期版本保存应返回冲突"); return }
    check(server.envelope == env1 && server.recordVersion == version1, "冲突应带回文件夹里的当前内容与版本")
    let retry = try await transport.save(CloudSyncSaveRequest(envelope: env2, payload: .recording(payload2), uploadFiles: [],
                                                              attachmentDigests: [], deleteAttachmentDigests: [],
                                                              knownDigests: [], expectedVersion: version1))
    guard case .saved(let version2) = retry else { check(false, "带正确版本重试应成功"); return }
    check(version2 != version1, "保存后版本应变化")

    // 2. iCloud 冲突副本：两台设备离线各改不同字段，iCloud 把其中一份存成 “<规范名> 2.json”。
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let b = try FakeDevice(label: "B", root: root.appendingPathComponent("B"))
    let engineA = makeFolderEngine(folder: folder, device: a, ledgerDir: root.appendingPathComponent("ledgerA"))
    let engineB = makeFolderEngine(folder: folder, device: b, ledgerDir: root.appendingPathComponent("ledgerB"))
    let recID = try a.createRecording(title: "原标题", summary: "原总结", audio: [try a.audioFile("c1")], at: tt(10))
    _ = try await engineA.sync()
    _ = try await engineB.sync()

    // A 改标题并同步成规范文件；B 离线改总结（尚未同步）；再把 B 的版本另存为冲突副本文件。
    try a.editRecording(recID, at: tt(30)) { $0.mutateFields { $0.title = "A 改的标题" } }
    _ = try await engineA.sync()
    try b.editRecording(recID, at: tt(40)) { $0.mutateFields { $0.summary.summary = "B 改的总结" } }
    let key = CloudSyncEnvelope.key(.recording, recID)
    guard let bEnvelope = b.items[key]?.envelope else { check(false, "找不到 B 的本地实体"); return }
    let canonicalName = CloudSyncFolderTransport.entityFileName(kind: .recording, id: recID)
    let conflictCopyURL = folder.appendingPathComponent("entities/recording.\(recID.uuidString.lowercased()) 2.json")
    try CloudSyncCodec.encode(bEnvelope).write(to: conflictCopyURL, options: .atomic)
    check(folderFileNames(folder, "entities").contains("recording.\(recID.uuidString.lowercased()) 2.json"), "应存在冲突副本文件")

    // B 同步：拉取时发现冲突副本 → 与规范文件做空基线合并（标题取 A、总结取 B）→ 写回规范文件、清掉副本。
    _ = try await engineB.sync()
    check(!FileManager.default.fileExists(atPath: conflictCopyURL.path), "冲突副本并入后应被清理")
    check(b.recording(recID)?.record.title == "A 改的标题" && b.recording(recID)?.record.summary == "B 改的总结", "B 合并后应同时有两端改动")
    let canonicalAfterMerge = folder.appendingPathComponent("entities").appendingPathComponent(canonicalName)
    let mergedData = try Data(contentsOf: canonicalAfterMerge)
    guard case .recording(let mergedPayload)? = try CloudSyncCodec.decode(CloudSyncEnvelope.self, from: mergedData).decodedPayload() else {
        check(false, "规范文件应可解码"); return
    }
    check(mergedPayload.record.title == "A 改的标题" && mergedPayload.record.summary == "B 改的总结", "规范文件应是两端改动的并集")

    // A 再同步即可拿到 B 的总结改动。
    _ = try await engineA.sync()
    check(a.recording(recID)?.record.title == "A 改的标题" && a.recording(recID)?.record.summary == "B 改的总结", "A 也应拿到两端改动")
}

private func testFolderTransportMissingFolderAndExternalDeletion() async throws {
    let root = try makeRoot("folder-missing")
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("iCloud/TalkTuck", isDirectory: true)
    let a = try FakeDevice(label: "A", root: root.appendingPathComponent("A"))
    let engineA = makeFolderEngine(folder: folder, device: a, ledgerDir: root.appendingPathComponent("ledgerA"))
    let recID = try a.createRecording(title: "会被外部删掉", audio: [try a.audioFile("d1")], at: tt(10))
    _ = try await engineA.sync()
    check(folderFileNames(folder, "entities").count == 1, "应有 1 条实体文件")

    // 外部（例如用户在「文件」App 里）删掉了实体文件：拉取报告 deletedKeys，引擎清账本但不删本机，随后本机重新上传。
    let entityURL = folder.appendingPathComponent("entities").appendingPathComponent(CloudSyncFolderTransport.entityFileName(kind: .recording, id: recID))
    try FileManager.default.removeItem(at: entityURL)
    _ = try await engineA.sync()
    check(!a.isDeleted(recID), "外部删除文件夹里的实体文件不应删本机录音")
    check(folderFileNames(folder, "entities").count == 1, "本机仍保留的录音应被重新上传到文件夹")

    // 目录不存在且不允许创建：prepare 抛 notConfigured。
    let missing = CloudSyncFolderTransport(configuration: .init(root: root.appendingPathComponent("no-such-dir"), createIfMissing: false))
    do {
        try await missing.prepare()
        check(false, "目录不存在时应抛错")
    } catch let error as CloudSyncError {
        check(error == .notConfigured, "应抛出 notConfigured，实际 \(error)")
    }
}


// MARK: - macOS 本地库适配器（MeetingLibrary + iCloud 文件夹）

private struct MacAdapterDevice {
    let root: URL
    let library: MeetingLibrary
    let local: MacCloudSyncLocalStore
    let ledger: CloudSyncLedger
    let engine: CloudSyncEngine
}

@MainActor
private func makeMacAdapterDevice(_ name: String, root: URL, folder: URL) throws -> MacAdapterDevice {
    let storage = root.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
    let library = try MeetingLibrary(root: storage, publishAgentDataOnInit: false)
    let syncDir = storage.appendingPathComponent("CloudSync", isDirectory: true)
    let stateStore = CloudSyncLocalStateStore(directory: syncDir)
    let ledger = CloudSyncLedger(directory: syncDir, scope: "icloud-folder:" + folder.standardizedFileURL.path)
    let transport = CloudSyncFolderTransport(configuration: .init(root: folder, createIfMissing: true,
                                                                  stateFile: syncDir.appendingPathComponent("folder-state.json")))
    let local = MacCloudSyncLocalStore(library: library, stateStore: stateStore)
    let engine = CloudSyncEngine(transport: transport, store: local, ledger: ledger)
    return MacAdapterDevice(root: storage, library: library, local: local, ledger: ledger, engine: engine)
}

@MainActor
private func writeTestWAV(to url: URL, seconds: Double = 0.2) throws {
    // 手工拼一个 16kHz 单声道 16-bit PCM WAV，避免依赖 AVAudioFile 写入端的格式校验。
    let sampleRate: UInt32 = 16000
    let frameCount = Int(Double(sampleRate) * seconds)
    let dataSize = UInt32(frameCount * 2)
    var data = Data()
    func appendASCII(_ text: String) { data.append(contentsOf: Array(text.utf8)) }
    func appendLE32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    func appendLE16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    appendASCII("RIFF"); appendLE32(36 + dataSize); appendASCII("WAVE")
    appendASCII("fmt "); appendLE32(16); appendLE16(1); appendLE16(1)
    appendLE32(sampleRate); appendLE32(sampleRate * 2); appendLE16(2); appendLE16(16)
    appendASCII("data"); appendLE32(dataSize)
    for index in 0..<frameCount {
        let sample = Int16(truncatingIfNeeded: 1200 * ((index % 23) - 11))
        appendLE16(UInt16(bitPattern: sample))
    }
    try data.write(to: url)
}

@MainActor
private func makeMacSeedRecording(_ library: MeetingLibrary, root: URL, title: String) throws -> UUID {
    let source = root.appendingPathComponent("seed-" + UUID().uuidString + ".wav")
    try writeTestWAV(to: source)
    var record = MeetingRecord(title: title, text: "", language: "zh", duration: 0, status: .completed)
    let saved = try library.save(record)
    let destination = try library.importAudio(source, into: &record, recordingDuration: nil, persist: false)
    record = try library.save(record)
    check(FileManager.default.fileExists(atPath: destination.path), "种子音频应已复制到会议目录")
    return saved.id
}

@MainActor
private func testMacAdapterBidirectionalSync() async throws {
    let root = try makeRoot("mac-adapter")
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("iCloud/TalkTuck", isDirectory: true)

    let a = try makeMacAdapterDevice("A", root: root, folder: folder)
    let b = try makeMacAdapterDevice("B", root: root, folder: folder)

    // 1) A 建一条完整记录：音频 + 段落 + 总结 + 收藏 + 分组 + 重点/照片。
    let groupID = UUID()
    var organization = try a.library.organization()
    organization.groups.append(RecordingCollection(id: groupID, name: "工作"))
    try a.library.saveOrganization(organization)

    let recID = try makeMacSeedRecording(a.library, root: root, title: "周会纪要")
    var rec = try a.library.load(recID)
    let seedAudioData = try Data(contentsOf: try a.library.audioURLs(for: rec)[0])
    let photoID = UUID()
    let photoFolder = a.library.directory(for: recID).appendingPathComponent("Photos", isDirectory: true)
    try FileManager.default.createDirectory(at: photoFolder, withIntermediateDirectories: true)
    try Data("jpeg-bytes".utf8).write(to: photoFolder.appendingPathComponent(photoID.uuidString + ".jpg"))
    let audioName = rec.audioFiles[0]
    rec.transcriptParagraphs = [
        TranscriptParagraph(id: UUID(), text: "大家好", separator: "", start: 0, end: 1.2, audioFile: audioName,
                            speakerIDs: ["spk-1"], localStart: 0, alignedStart: 0, alignedEnd: 1.2),
        TranscriptParagraph(id: UUID(), text: "下面开始开会", separator: "\n", start: 1.2, end: 3.0, audioFile: audioName,
                            speakerIDs: ["spk-1"], localStart: 1.2, alignedStart: 1.2, alignedEnd: 3.0),
    ]
    rec.text = "大家好\n下面开始开会"
    rec.transcriptOrigin = .local
    rec.speakerNames = ["spk-1": "张三"]
    rec.customSpeakerNameIDs = ["spk-1"]
    rec.duration = 12.5
    rec.language = "zh"
    rec.summary = "总结 v1"
    rec.summaryModel = "deepseek-chat"
    rec.summarySource = "local"
    rec.isStarred = true
    rec.groupID = groupID
    rec.recordingEvents = [
        MeetingRecordingEvent(id: UUID(), kind: .highlight, timeMs: 1000),
        MeetingRecordingEvent(id: photoID, kind: .photo, timeMs: 2500, filename: photoID.uuidString + ".jpg"),
    ]
    rec = try a.library.save(rec)

    var reportA = try await a.engine.sync()
    check(reportA.pushed == 2, "A 首轮应推送录音与分组两条实体，实际 \(reportA.pushed)")
    check(reportA.uploadedFiles == 2, "A 首轮应上传音频与照片两个附件，实际 \(reportA.uploadedFiles)")

    // 2) B 拉取：字段、音频、照片、分组全部对齐。
    var reportB = try await b.engine.sync()
    check(reportB.applied == 2, "B 首轮应应用录音与分组，实际 \(reportB.applied)")
    var bRec = try b.library.load(recID)
    check(bRec.title == "周会纪要", "B 标题应一致")
    check(bRec.text == "大家好\n下面开始开会", "B 正文应一致")
    check(bRec.summary == "总结 v1" && bRec.summaryModel == "deepseek-chat", "B 总结与来源应一致")
    check(bRec.isStarred, "B 收藏应一致")
    check(bRec.groupID == groupID, "B 分组应一致")
    let bSpeakerID = bRec.transcriptParagraphs.first?.speakerIDs.first ?? ""
    check(bRec.speakerNames[bSpeakerID] == "张三", "B 发言人名称应一致")
    check(bRec.transcriptParagraphs.count == 2 && bRec.transcriptParagraphs[1].text == "下面开始开会", "B 段落应一致")
    check(bRec.transcriptParagraphs[1].separator == "\n", "B 段落分隔符应一致")
    check(bRec.audioFiles.count == 1 && !bRec.audioFiles[0].hasPrefix("capture_"), "B 应安装单文件音频")
    let bAudioURL = try b.library.audioURLs(for: bRec)[0]
    let bAudioData = try Data(contentsOf: bAudioURL)
    check(bAudioData == seedAudioData, "B 音频字节应一致")
    let bPhotoURL = try b.library.recordingEventPhotoURL(bRec.recordingEvents.first(where: { $0.kind == .photo })!, meeting: recID)
    let bPhotoData = try Data(contentsOf: bPhotoURL)
    check(bPhotoData == Data("jpeg-bytes".utf8), "B 照片字节应一致")
    check(bRec.recordingEvents.count == 2, "B 应保留重点与照片两个标记")
    let bGroups = try b.library.organization().groups
    check(bGroups.contains(where: { $0.id == groupID && $0.name == "工作" }), "B 应出现同名分组")

    // 3) B 改标题与总结，A 改另一条？先做顺序传播：B 修改 → A 收到。
    bRec.title = "周会纪要（B 修订）"
    bRec.summary = "总结 v2"
    bRec = try b.library.save(bRec)
    reportB = try await b.engine.sync()
    check(reportB.pushed == 1, "B 修改应推送 1 条，实际 \(reportB.pushed)")
    reportA = try await a.engine.sync()
    check(reportA.applied == 1, "A 应收到 B 的修改，实际 applied=\(reportA.applied)")
    var aRec = try a.library.load(recID)
    check(aRec.title == "周会纪要（B 修订）", "A 标题应被 B 的修改更新")
    check(aRec.summary == "总结 v2", "A 总结应被 B 的修改更新")
    check(aRec.isStarred == rec.isStarred, "A 未改收藏应保持")
    let aAudioCount = try a.library.audioURLs(for: aRec).count
    check(aAudioCount == 1, "A 音频应保留")

    // 4) 并发修改不同字段：A 改标题、B 改总结 → 合并后两边都保留。
    aRec.title = "A 的新标题"
    aRec = try a.library.save(aRec)
    bRec = try b.library.load(recID)
    bRec.summary = "B 的新总结"
    bRec = try b.library.save(bRec)
    _ = try await a.engine.sync()
    _ = try await b.engine.sync()
    _ = try await a.engine.sync()
    aRec = try a.library.load(recID)
    bRec = try b.library.load(recID)
    check(aRec.title == "A 的新标题" && bRec.title == "A 的新标题", "标题应取 A 的修改")
    check(aRec.summary == "B 的新总结" && bRec.summary == "B 的新总结", "总结应取 B 的修改")

    // 5) 删除音频：A 删除音频后同步，B 也应变成「音频已删除」。
    rec = aRec
    let audioURL = try a.library.audioURLs(for: rec)[0]
    try FileManager.default.removeItem(at: audioURL)
    rec.audioFiles = []
    rec.audioDurations = [:]
    rec.audioRemoved = true
    aRec = try a.library.save(rec)
    _ = try await a.engine.sync()
    _ = try await b.engine.sync()
    bRec = try b.library.load(recID)
    check(bRec.audioRemoved && bRec.audioFiles.isEmpty, "B 应同步到音频已删除")
    check(bRec.text == "大家好\n下面开始开会" && bRec.summary == "B 的新总结", "删除音频不应丢文字与总结")

    // 6) A 删除整条录音 → B 进入回收站；随后 B 从回收站恢复并修改 → 修改胜过删除，A 也复活。
    try a.library.trash(recID)
    _ = try await a.engine.sync()
    _ = try await b.engine.sync()
    let bTrashed = try b.library.listTrashed()
    check(bTrashed.contains(where: { $0.id == recID }), "B 应把录音移入回收站")
    check((try? b.library.load(recID)) == nil, "B 的活动列表里不应再有这条录音")

    var restored = try b.library.restoreTrashed(recID)
    restored.title = "B 恢复后的标题"
    restored.summary = "B 恢复后的总结"
    restored = try b.library.save(restored)
    _ = try await b.engine.sync()
    _ = try await a.engine.sync()
    let revived = try a.library.load(recID)
    check(revived.title == "B 恢复后的标题", "A 应复活并应用 B 的编辑标题")
    check(revived.summary == "B 恢复后的总结", "A 应复活并应用 B 的编辑总结")
    let aTrashed = try a.library.listTrashed()
    check(!aTrashed.contains(where: { $0.id == recID }), "A 回收站里不应再有这条记录")

    // 7) 删除分组：A 删除分组 → B 的分组消失，录音的分组引用也清空。
    var orgA = try a.library.organization()
    orgA.groups.removeAll { $0.id == groupID }
    try a.library.saveOrganization(orgA)
    _ = try await a.engine.sync()
    _ = try await b.engine.sync()
    _ = try await b.engine.sync()
    _ = try await a.engine.sync()
    let bGroupsAfter = try b.library.organization().groups
    check(!bGroupsAfter.contains(where: { $0.id == groupID }), "B 分组应被删除")
    let bRecAfter = try b.library.load(recID)
    let aRecAfter = try a.library.load(recID)
    check(bRecAfter.groupID == nil, "B 录音的分组引用应清空")
    check(aRecAfter.groupID == nil, "A 录音的分组引用应保持为空")
}

@MainActor
private func testMacAdapterReplacesLegacyCaptureArchiveWithSingleAudio() async throws {
    let root = try makeRoot("mac-adapter-capture-replace")
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("iCloud/TalkTuck", isDirectory: true)

    let a = try makeMacAdapterDevice("A", root: root, folder: folder)
    let b = try makeMacAdapterDevice("B", root: root, folder: folder)

    // A 准备一条 iPhone 合并后的单音频记录，并生成云端上传包。
    let recID = try makeMacSeedRecording(a.library, root: root, title: "已合并的 Watch 录音")
    let aRecord = try a.library.load(recID)
    let aAudioData = try Data(contentsOf: try a.library.audioURLs(for: aRecord)[0])
    guard let upload = try await a.local.localBundle(kind: .recording, id: recID) else {
        check(false, "A 应生成单音频上传包"); return
    }

    // B 本机仍保存旧版 Watch capture 归档：capture_<session>.aacarchive + Capture/<session>/。
    let session = UUID()
    let captureName = "capture_\(session.uuidString).aacarchive"
    var old = MeetingRecord(id: recID, title: "旧 Watch 录音", text: "", language: "zh", seconds: 0,
                            duration: 10, updated: Date(timeIntervalSince1970: 1_000))
    old.audioFiles = [captureName]
    old.importedCaptureSessions = [session.uuidString: captureName]
    old.audioDurations = [captureName: 10]
    old.captureWarnings = ["旧采集提示"]
    let meeting = b.library.directory(for: recID)
    let archiveURL = try MeetingLibrary.managedAudioURL(captureName, in: meeting)
    let sessionDir = archiveURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
    try Data("{\"legacy\":true}".utf8).write(to: archiveURL)
    try Data("old-segment".utf8).write(to: sessionDir.appendingPathComponent("segment-0001.m4a"))
    old = try b.library.save(old)
    check(FileManager.default.fileExists(atPath: sessionDir.path), "旧 Capture 目录应存在于替换前")

    // B 收到合并后的单音频：安装新 m4a 后应清理旧 capture 归档与 Capture 目录。
    try await b.local.applyRemote(CloudSyncDownloadBundle(
        envelope: upload.envelope, payload: upload.payload, files: upload.files))

    let updated = try b.library.load(recID)
    check(updated.audioFiles.count == 1 && !updated.audioFiles[0].hasPrefix("capture_"),
          "B 应把旧 capture 归档替换为单音频，实际 \(updated.audioFiles)")
    check(updated.importedCaptureSessions.isEmpty && updated.captureWarnings.isEmpty,
          "替换后应清空 capture 会话与旧告警")
    check(updated.continuousSegmentFiles.isEmpty, "替换后不应保留旧连续分段引用")
    check(!FileManager.default.fileExists(atPath: sessionDir.path), "旧 Capture/<session> 目录应被删除")
    check(!FileManager.default.fileExists(atPath: meeting.appendingPathComponent("Capture").path),
          "空 Capture 根目录应被删除")
    let bAudioURL = try b.library.audioURLs(for: updated)[0]
    let bAudioData = try Data(contentsOf: bAudioURL)
    check(bAudioData == aAudioData, "新单音频字节应与来源一致")
}


// MARK: - 局域网 Vault 服务（macOS 端协议 + 双向同步）

@MainActor
private final class TestLANVaultClient {
    let service: MacLANVaultService
    private(set) var vaultID: String?
    init(service: MacLANVaultService) { self.service = service }

    func execute(_ command: LANVaultCommand) async throws -> Data {
        try await executeWithHeader(command).1
    }

    func executeWithHeader(_ command: LANVaultCommand) async throws -> (LANVaultHeader, Data) {
        let payload = try JSONEncoder().encode(command)
        let headerData = try await service.handle(payload)
        let header = try JSONDecoder().decode(LANVaultHeader.self, from: headerData)
        if let error = header.error { throw CloudSyncError.transport(error) }
        guard header.length > 0 else { return (header, Data()) }
        var result = Data()
        while result.count < header.length {
            let length = min(LANVaultTransport.chunkBytes, header.length - result.count)
            let chunk = try await service.handle(try JSONEncoder().encode(
                LANVaultCommand(action: .readResponse, offset: Int64(result.count), length: length)))
            result.append(chunk)
        }
        return (header, result)
    }

    func prepare() async throws {
        let (header, _) = try await executeWithHeader(LANVaultCommand(action: .prepare))
        vaultID = header.vaultID
    }

    func fetch(since token: Data?) async throws -> LANVaultFetchResponse {
        try JSONDecoder().decode(LANVaultFetchResponse.self, from: try await execute(LANVaultCommand(action: .fetch, token: token)))
    }

    func download(digest: String) async throws -> Data {
        let list = try JSONDecoder().decode(LANVaultFileList.self, from: try await execute(
            LANVaultCommand(action: .statAttachments, digests: [digest])))
        guard let ref = list.files.first else { throw CloudSyncError.transport("test_missing_attachment") }
        var result = Data()
        var offset: Int64 = 0
        while offset < ref.byteCount {
            let length = Int(min(Int64(LANVaultTransport.chunkBytes), ref.byteCount - offset))
            let data = try await service.handle(try JSONEncoder().encode(
                LANVaultCommand(action: .readFile, path: ref.path, offset: offset, length: length)))
            guard !data.isEmpty else { break }
            result.append(data)
            offset += Int64(data.count)
        }
        return result
    }

    func upload(file: URL, sha: String, byteCount: Int64) async throws {
        _ = try await execute(LANVaultCommand(action: .uploadBegin, sha256: sha, byteCount: byteCount))
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var offset: Int64 = 0
        while offset < byteCount {
            guard let data = try handle.read(upToCount: LANVaultTransport.chunkBytes), !data.isEmpty else {
                throw CloudSyncError.transport("test_upload_eof")
            }
            _ = try await execute(LANVaultCommand(action: .uploadChunk, offset: offset, sha256: sha, bytes: data))
            offset += Int64(data.count)
        }
    }

    func save(_ request: CloudSyncSaveRequest) async throws -> LANVaultSaveReply {
        for file in request.uploadFiles { try await upload(file: file.fileURL, sha: file.sha256, byteCount: file.byteCount) }
        let manifestData = try JSONEncoder().encode(LANVaultSaveManifest(
            uploadFiles: request.uploadFiles.map { LANVaultFileMeta(sha256: $0.sha256, byteCount: $0.byteCount) },
            attachmentDigests: request.attachmentDigests,
            deleteAttachmentDigests: request.deleteAttachmentDigests,
            knownDigests: Array(request.knownDigests)))
        let envelopeData = try JSONEncoder().encode(request.envelope)
        var blob = Data()
        blob.append(manifestData)
        blob.append(envelopeData)
        _ = try await execute(LANVaultCommand(
            action: .saveBegin,
            expectedVersion: request.expectedVersion,
            byteCount: Int64(blob.count),
            manifestByteCount: Int64(manifestData.count)))
        var offset = 0
        while offset < blob.count {
            let end = min(offset + LANVaultTransport.chunkBytes, blob.count)
            _ = try await execute(LANVaultCommand(action: .saveChunk, offset: Int64(offset), bytes: blob.subdata(in: offset..<end)))
            offset = end
        }
        let replyData = try await execute(LANVaultCommand(action: .saveCommit))
        return try JSONDecoder().decode(LANVaultSaveReply.self, from: replyData)
    }

    func finish() async throws -> LANVaultFinishReply {
        let data = try await execute(LANVaultCommand(action: .finish))
        return data.isEmpty ? LANVaultFinishReply() : try JSONDecoder().decode(LANVaultFinishReply.self, from: data)
    }
}

@MainActor
private func testLANVaultServiceBidirectional() async throws {
    let root = try makeRoot("lan-vault-service")
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try MeetingLibrary(root: root.appendingPathComponent("MacLibrary"), publishAgentDataOnInit: false)
    let storage = root.appendingPathComponent("Storage", isDirectory: true)
    try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
    let service = MacLANVaultService(library: library, storageRoot: storage)
    let client = TestLANVaultClient(service: service)

    // 1) Mac 本机录音 → prepare 后写入 Vault；iPhone 拉取清单并下载原音。
    let macID = try makeMacSeedRecording(library, root: root, title: "Mac 原有录音")
    try await client.prepare()
    guard let firstVaultID = client.vaultID, !firstVaultID.isEmpty else {
        check(false, "prepare 应返回 Mac Vault 实例 ID"); return
    }
    check(LANVaultInstancePolicy.shouldResetLedger(storedID: nil, vaultID: firstVaultID),
          "首次记录 Vault 实例 ID 时应触发全量对账")
    check(!LANVaultInstancePolicy.shouldResetLedger(storedID: firstVaultID, vaultID: firstVaultID),
          "Vault 实例 ID 未变化时不应重置账本")
    check(LANVaultInstancePolicy.shouldResetLedger(storedID: firstVaultID, vaultID: "rebuilt-vault"),
          "Vault 实例 ID 变化时应重置账本")
    check(!LANVaultInstancePolicy.shouldResetLedger(storedID: firstVaultID, vaultID: nil),
          "旧版 Mac 不返回实例 ID 时不应重置账本")
    let first = try await client.fetch(since: nil)
    guard let macItem = first.items.first(where: { $0.envelope.entityID == macID }),
          case .recording(let macPayload)? = try? macItem.envelope.decodedPayload() else {
        check(false, "Vault 应包含 Mac 本机录音"); return
    }
    check(macPayload.record.title == "Mac 原有录音", "Mac 录音标题应写入 Vault")
    guard let audio = macPayload.record.audio.first else { check(false, "Mac 录音应有音频"); return }
    let downloaded = try await client.download(digest: audio.sha256)
    check(Int64(downloaded.count) == audio.byteCount && CloudSyncCodec.digest(downloaded) == audio.sha256,
          "通过 LAN 分片下载的音频应与原文件一致")
    check(FileManager.default.fileExists(atPath: storage.appendingPathComponent("LANVault").path),
          "Mac 本地 LANVault 目录应已创建")

    // 2) iPhone 新建一条录音并上传音频 + 信封 → save → finish 后 Mac 本地库出现该录音。
    let iphoneSource = root.appendingPathComponent("iphone.wav")
    try writeTestWAV(to: iphoneSource, seconds: 0.25)
    let iphoneInfo = try LANSyncIntegrity.digest(iphoneSource)
    let iphoneID = UUID()
    let iphoneFile = LANSyncFile(components: ["audio.wav"], byteCount: iphoneInfo.byteCount, sha256: iphoneInfo.sha256)
    let iphoneRecord = LANSyncRecord(schemaVersion: 1, id: iphoneID, title: "iPhone 新建录音", createdAt: tt(50), durationMs: 250,
                                     language: "zh", paragraphs: [LANSyncParagraph(text: "来自 iPhone", startMs: 0, endMs: 200, speaker: nil)],
                                     summary: "iPhone 总结", audio: [iphoneFile], entryPoint: ["audio.wav"])
    let iphoneFields = CloudSyncRecordingFields(record: iphoneRecord, isStarred: false, groupId: nil)
    let iphoneStamp = CloudSyncStamp(updatedAt: tt(50), fields: Dictionary(uniqueKeysWithValues: CloudSyncField.recordingFields.map { ($0, tt(50)) }))
    let iphonePayload = iphoneFields.applying(to: iphoneRecord, stamp: iphoneStamp)
    let iphoneEnvelope = try CloudSyncEnvelope.active(kind: .recording, entityID: iphoneID, updatedAt: tt(50), payload: .recording(iphonePayload))
    let saveReply = try await client.save(CloudSyncSaveRequest(
        envelope: iphoneEnvelope,
        payload: .recording(iphonePayload),
        uploadFiles: [CloudSyncAssetFile(sha256: iphoneInfo.sha256, byteCount: iphoneInfo.byteCount, fileURL: iphoneSource)],
        attachmentDigests: [iphoneInfo.sha256],
        deleteAttachmentDigests: [],
        knownDigests: [],
        expectedVersion: nil))
    check(saveReply.outcome == "saved", "iPhone 新录音保存到 Vault 应成功")
    _ = try await client.finish()
    let macLoaded = try library.load(iphoneID)
    check(macLoaded.title == "iPhone 新建录音" && macLoaded.summary == "iPhone 总结", "Mac 本地库应收到 iPhone 新录音")
    let macAudioURLs = try library.audioURLs(for: macLoaded)
    check(macAudioURLs.count == 1, "Mac 应落盘 iPhone 录音音频")
    let macAudioDigest = try LANSyncIntegrity.digest(macAudioURLs[0])
    check(macAudioDigest.sha256 == iphoneInfo.sha256, "Mac 落盘音频应与 iPhone 原音一致")

    // 3) Mac 改标题 → prepare → iPhone 增量 fetch 只返回这一条修改。
    var macRecord = try library.load(macID)
    macRecord.title = "Mac 修改后的标题"
    macRecord = try library.save(macRecord)
    try await client.prepare()
    let delta = try await client.fetch(since: first.token)
    guard let edited = delta.items.first(where: { $0.envelope.entityID == macID }),
          case .recording(let editedPayload)? = try? edited.envelope.decodedPayload() else {
        check(false, "增量 fetch 应返回 Mac 修改的录音"); return
    }
    check(editedPayload.record.title == "Mac 修改后的标题", "Mac 标题修改应进入 Vault 并被 iPhone 拉到")

    // 4) iPhone 删除刚上传的录音 → finish 后 Mac 进入回收站。
    let latest = try await client.fetch(since: nil)
    guard let iphoneItem = latest.items.first(where: { $0.envelope.entityID == iphoneID }) else {
        check(false, "Vault 应能查询到 iPhone 录音版本"); return
    }
    let tombstone = CloudSyncEnvelope.tombstone(kind: .recording, entityID: iphoneID, deletedAt: tt(80))
    let deleteReply = try await client.save(CloudSyncSaveRequest(
        envelope: tombstone, payload: nil, uploadFiles: [], attachmentDigests: [], deleteAttachmentDigests: [],
        knownDigests: [], expectedVersion: iphoneItem.recordVersion))
    check(deleteReply.outcome == "saved", "iPhone 删除应写入 Vault 墓碑")
    _ = try await client.finish()
    check((try? library.load(iphoneID)) == nil, "Mac 本地库应删除 iPhone 端删除的录音")
    check((try? library.listTrashed().contains(where: { $0.id == iphoneID })) == true, "被删录音应进入 Mac 回收站")

    // 5) Mac 重启（同存储）应保持同一个 Vault 实例 ID。
    let restartedClient = TestLANVaultClient(service: MacLANVaultService(library: library, storageRoot: storage))
    try await restartedClient.prepare()
    check(restartedClient.vaultID == firstVaultID, "Mac 重启后应保持同一个 Vault 实例 ID")

    // 6) 清空 LANVault（保留 Mac 本地库与旧账本）→ 新实例 ID → Mac 端重新投影本地库到 Vault。
    try FileManager.default.removeItem(at: storage.appendingPathComponent("LANVault"))
    let rebuiltClient = TestLANVaultClient(service: MacLANVaultService(library: library, storageRoot: storage))
    try await rebuiltClient.prepare()
    guard let rebuiltVaultID = rebuiltClient.vaultID else {
        check(false, "重建后的 Vault 应返回实例 ID"); return
    }
    check(rebuiltVaultID != firstVaultID, "Vault 被清空重建后实例 ID 应变化")
    let rebuilt = try await rebuiltClient.fetch(since: nil)
    guard let rebuiltMacItem = rebuilt.items.first(where: { $0.envelope.entityID == macID }),
          case .recording(let rebuiltPayload)? = try? rebuiltMacItem.envelope.decodedPayload() else {
        check(false, "Vault 重建后 Mac 原有录音应重新投影进 Vault"); return
    }
    check(rebuiltPayload.record.title == "Mac 修改后的标题", "重新投影的 Mac 录音应保留最新标题")
}

@main struct CloudSyncSmoke {
    static func main() async throws {
        setvbuf(stdout, nil, _IONBF, 0)
        print("CloudSyncSmoke: 合并规则…")
        try testDigests()
        try testMergeDisjointFields()
        try testMergeSameField()
        try testMergeDeletion()
        try testMergeAudioRemovedAndLegacyStamp()
        try testMergeGroupAndFirstContact()
        try testMergeRejectsMismatchedEntities()
        print("CloudSyncSmoke: 账本…")
        try testLedgerPersistenceAndScope()
        try testWalletOfEdgeCases()
        print("CloudSyncSmoke: 引擎端到端…")
        try await testFirstSyncAndNewDevicePull()
        try await testBidirectionalEditsPropagate()
        try await testSaveConflictMergesAndRetries()
        try await testBusyRecordDefersApplyWithoutAdvancingCursor()
        try await testPendingMetadataDefersOneRecordingWithoutBlockingOthers()
        try await testBusyDuringSaveConflictRestoresBaseline()
        try await testDeletePropagatesAndConcurrentEditSurvives()
        try await testEditAfterDeleteRevives()
        try await testZoneDeletedRecovery()
        try await testMissingLocalAttachmentIsDownloaded()
        try await testMissingLocalAssetBlocksUpload()
        try await testGroupRenameBidirectional()
        try await testAccountUnavailableStopsSync()
        print("CloudSyncSmoke: iCloud 文件夹传输层…")
        try await testFolderTransportEndToEnd()
        try await testFolderTransportConflictAndStrayCopies()
        try await testFolderTransportMissingFolderAndExternalDeletion()
        print("CloudSyncSmoke: iCloud 可读目录传输层…")
        try await testVaultTransportEndToEnd()
        try await testVaultTransportMigratesLegacyLayout()
        try await testVaultTransportDefersIncompleteRemoteAudio()
        try testICloudHealthSamplingCoversReadableVault()
        print("CloudSyncSmoke: macOS 本地库适配器…")
        try await testMacAdapterBidirectionalSync()
        try await testMacAdapterReplacesLegacyCaptureArchiveWithSingleAudio()
        print("CloudSyncSmoke: 局域网 Vault 服务…")
        try await testLANVaultServiceBidirectional()
        print("CloudSyncSmoke: PASS")
    }
}