import AVFoundation
import Combine
import Foundation

enum VoiceprintEnrollmentError: Error, LocalizedError, Equatable {
    case modelUnavailable, busy, capacity, storage, tooShort, tooLong, unclear, quiet, clipped, sparse, overlapping, inconsistent, failed
    var errorDescription: String? {
        switch self {
        case .modelUnavailable: return L10n.text("声纹模型尚未下载，请先下载声纹模型。")
        case .busy: return L10n.text("正在处理上一段声纹录音，请稍候。")
        case .capacity: return L10n.text("人物数量已达上限")
        case .storage: return L10n.text("无法保存声纹录音，请重试。")
        case .tooShort: return L10n.text("检测到的说话片段太短，请用平常语速重录。")
        case .tooLong, .unclear: return L10n.text("没录到足够清楚的人声，请靠近麦克风，在安静处重录。")
        case .quiet: return L10n.text("录音音量太低，电脑可能离得较远或麦克风被遮挡。请靠近麦克风后重录。")
        case .clipped: return L10n.text("录音音量过大，出现了削波。请稍微远离麦克风后重录。")
        case .sparse: return L10n.text("有效人声占比不足，请把提示句连续读完，中间少停顿后重录。")
        case .overlapping: return L10n.text("检测到人声重叠，请只让一人说话后重录。")
        case .inconsistent: return L10n.text("前后声音差异较大，请让同一人用平常音量重录。")
        case .failed: return L10n.text("声纹提取失败，可以重试。")
        }
    }
}

/// 本机声纹库：保存人物、别名、可用声纹样本与阈值设置；支持本机录制样本，
/// 接收 iPhone 通过局域网同步来的完整声纹库，并在本地转写分人后按声纹匹配姓名。
@MainActor final class VoiceprintLibrary: ObservableObject {
    private struct State: Codable {
        var version = 1
        var revision = UUID()
        var people: [VoiceprintPerson] = []
        var myPersonID: UUID?
        var automatic = true
        var matchingThreshold: Int?
        /// 本机新录样本，iPhone 下次同步覆盖同步内容时保留。
        var localSampleIDs: Set<UUID> = []
        var localPersonIDs: Set<UUID> = []
        /// 上一次从 iPhone 同步来的人物 ID，用于替换同步内容时清理旧条目。
        var syncedPersonIDs: Set<UUID> = []
        var syncedRevision: UUID?
        var syncedAt: Date?
        var lastMatchedAt: Date?
    }

    static let shared = VoiceprintLibrary()
    private let root: URL
    let modelDirectory: URL
    private let encoder: VoiceprintEncoder
    private var state = State()
    @Published private(set) var revision = 0
    @Published private(set) var status: String?
    @Published private(set) var enrolling = false
    @Published private(set) var matching = false
    @Published var playingSample: UUID?
    private var player: AVAudioPlayer?
    private var cancellables = Set<AnyCancellable>()
    /// 正在接收的 iPhone 声纹录音分块，以及与样本元数据核对过的片段总字节数。
    private var syncAudioBuffers: [UUID: Data] = [:]
    private var syncAudioTotals: [UUID: Int] = [:]

    var people: [VoiceprintPerson] { state.people }
    var myProfile: VoiceprintPerson? { people.first { $0.id == state.myPersonID } }
    var myPersonID: UUID? { state.myPersonID }
    var automatic: Bool { state.automatic }
    var matchingThreshold: Int {
        if let saved = state.matchingThreshold, VoiceprintMatcher.configurableThresholds.contains(saved) { return saved }
        return VoiceprintMatcher.defaultThreshold
    }
    var syncedAt: Date? { state.syncedAt }
    var lastMatchedAt: Date? { state.lastMatchedAt }
    var usableCount: Int { people.filter(hasUsableVoiceprint).count }
    var totalSampleCount: Int { people.reduce(0) { $0 + $1.samples.count } }
    func isLocalSample(_ id: UUID) -> Bool { state.localSampleIDs.contains(id) }
    var modelReady: Bool { VoiceprintModelStore.shared.installed && VoiceprintEncoder.ready(at: modelDirectory) }
    var hasUsableVoiceprints: Bool { people.contains(where: hasUsableVoiceprint) }

    init(root: URL? = nil, modelDirectory: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TalkTuck/Voiceprints", isDirectory: true)
        self.modelDirectory = modelDirectory ?? VoiceprintModelStore.shared.root
        self.encoder = VoiceprintEncoder(directory: self.modelDirectory)
        load()
        VoiceprintModelStore.shared.$installed
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    func cleanName(_ raw: String) -> String {
        String(raw.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    }

    private var libraryURL: URL { root.appendingPathComponent("library.json") }
    private var clipDirectory: URL { root.appendingPathComponent("clips", isDirectory: true) }
    func clipURL(_ id: UUID) -> URL { clipDirectory.appendingPathComponent(id.uuidString + ".wav") }

    /// 清理不再被任何样本引用的声纹片段文件，避免删除仍被共享的片段。
    private func removeUnusedClips(_ ids: [UUID], keeping people: [VoiceprintPerson]) {
        for id in Set(ids) where !people.contains(where: { $0.samples.contains(where: { $0.audioClipID == id }) }) {
            try? FileManager.default.removeItem(at: clipURL(id))
        }
    }

    private func load() {
        do {
            let data = try Data(contentsOf: libraryURL)
            var saved = try JSONDecoder().decode(State.self, from: data)
            guard saved.version == 1 else { throw VoiceprintError.storage }
            saved.people = saved.people.map { person in
                var copy = person; copy.samples = person.samples.filter { $0.isMatchable }; return copy
            }
            state = saved
        } catch {
            state = State()
            if FileManager.default.fileExists(atPath: libraryURL.path) {
                status = L10n.text("声纹库读取失败，已重新开始。")
            }
        }
    }

    @discardableResult private func save(_ next: State) -> Bool {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(next)
            try data.write(to: libraryURL, options: [.atomic, .completeFileProtectionUnlessOpen])
            state = next
            revision += 1
            if let mine = next.myPersonID, !next.people.contains(where: { $0.id == mine }) { state.myPersonID = nil }
            return true
        } catch {
            status = L10n.text("声纹库保存失败，请检查存储空间。")
            return false
        }
    }

    // MARK: 人物与样本

    func hasUsableVoiceprint(_ person: VoiceprintPerson) -> Bool {
        person.enabled && person.samples.contains { $0.isMatchable && $0.needsReview != true }
    }

    func usablePeople() -> [VoiceprintPerson] {
        people.filter(\.enabled).compactMap { person in
            var usable = person
            usable.samples = person.matchableSamples
            return usable.samples.isEmpty ? nil : usable
        }
    }

    @discardableResult
    func addPerson(name: String, isSelf: Bool = false) -> UUID? {
        let cleaned = cleanName(name)
        guard !cleaned.isEmpty else { return nil }
        guard state.people.count < 100 else { status = L10n.text("人物数量已达上限"); return nil }
        var next = state
        let profile = VoiceprintPerson(name: cleaned)
        next.people.append(profile)
        next.localPersonIDs.insert(profile.id)
        if isSelf { next.myPersonID = profile.id }
        next.revision = UUID()
        guard save(next) else { return nil }
        return profile.id
    }

    func renamePerson(_ id: UUID, to name: String) {
        let cleaned = cleanName(name)
        guard !cleaned.isEmpty, let index = state.people.firstIndex(where: { $0.id == id }), state.people[index].name != cleaned else { return }
        var next = state
        next.people[index].name = cleaned
        next.revision = UUID()
        save(next)
    }

    func setAliases(_ aliases: [String], for id: UUID) {
        guard let index = state.people.firstIndex(where: { $0.id == id }) else { return }
        let cleaned = Array(Set(aliases.map(cleanName).filter { !$0.isEmpty })).sorted().prefix(8).map { $0 }
        var next = state
        next.people[index].aliases = cleaned.isEmpty ? nil : Array(cleaned)
        next.revision = UUID()
        save(next)
    }

    func setEnabled(_ enabled: Bool, for id: UUID) {
        guard let index = state.people.firstIndex(where: { $0.id == id }), state.people[index].enabled != enabled else { return }
        var next = state
        next.people[index].enabled = enabled
        next.revision = UUID()
        save(next)
    }

    func removePerson(_ id: UUID) {
        guard let index = state.people.firstIndex(where: { $0.id == id }) else { return }
        var next = state
        let removed = next.people.remove(at: index)
        let clipIDs = removed.samples.compactMap(\.audioClipID)
        for sample in removed.samples {
            syncAudioBuffers.removeValue(forKey: sample.id)
            syncAudioTotals.removeValue(forKey: sample.id)
        }
        next.localSampleIDs.subtract(removed.samples.map(\.id))
        next.localPersonIDs.remove(id)
        next.syncedPersonIDs.remove(id)
        if next.myPersonID == id { next.myPersonID = nil }
        next.revision = UUID()
        save(next)
        removeUnusedClips(clipIDs, keeping: next.people)
        if let playing = playingSample, removed.samples.contains(where: { $0.id == playing }) { stopSample() }
    }

    func removeSample(_ sampleID: UUID, from personID: UUID) {
        guard let index = state.people.firstIndex(where: { $0.id == personID }),
              let sampleIndex = state.people[index].samples.firstIndex(where: { $0.id == sampleID }) else { return }
        var next = state
        let removed = next.people[index].samples.remove(at: sampleIndex)
        next.localSampleIDs.remove(sampleID)
        next.revision = UUID()
        save(next)
        if let clipID = removed.audioClipID { removeUnusedClips([clipID], keeping: next.people) }
        syncAudioBuffers.removeValue(forKey: sampleID)
        syncAudioTotals.removeValue(forKey: sampleID)
        if playingSample == sampleID { stopSample() }
    }

    func setAutomatic(_ value: Bool) {
        guard state.automatic != value else { return }
        var next = state
        next.automatic = value
        next.revision = UUID()
        save(next)
    }

    func setMatchingThreshold(_ value: Int) {
        guard VoiceprintMatcher.configurableThresholds.contains(value), value != matchingThreshold else { return }
        var next = state
        next.matchingThreshold = value
        next.revision = UUID()
        save(next)
    }

    /// 保存录制声纹：分析朗读录音、提取 192 维向量并写入声纹库；失败时返回可直接展示的中文原因。
    func addRecordedSample(person personID: UUID?, newPersonName: String?, audioURL: URL) async -> Result<UUID, VoiceprintEnrollmentError> {
        guard modelReady else { return .failure(.modelUnavailable) }
        guard !enrolling else { return .failure(.busy) }
        enrolling = true; status = nil
        defer { enrolling = false }
        let guided: VoiceprintAnalysis.GuidedSample
        do {
            guided = try await VoiceprintAnalysis.analyzeGuided(encoder, url: audioURL, stillAllowed: { true })
        } catch let issue as VoiceprintAnalysis.SampleIssue {
            return .failure(Self.map(issue))
        } catch is CancellationError {
            return .failure(.failed)
        } catch {
            return .failure(error as? VoiceprintEnrollmentError ?? .failed)
        }
        guard let best = guided.vectors.max(by: { $0.1 < $1.1 }) else { return .failure(.failed) }
        let accepted = VoiceprintMatcher.sample(guided.vectors, origin: nil, guidedEnrollment: true)
        var sample = accepted ?? VoiceprintSample(vector: best.0, quality: max(best.1, 0.1))
        sample.needsReview = accepted == nil ? true : nil
        sample.reviewReason = accepted == nil ? "admission" : nil
        let clipID = UUID()
        sample.audioClipID = clipID

        var next = state
        let index: Int
        let targetIsNewSelf = personID == nil && newPersonName == nil
        if let target = personID ?? (newPersonName == nil ? state.myPersonID : nil) {
            guard let found = next.people.firstIndex(where: { $0.id == target }) else { return .failure(.failed) }
            index = found
            if next.people[index].samples.contains(where: { VoiceprintMatcher.admissionConcerns(sample, using: [$0]) }) {
                sample.needsReview = true; sample.reviewReason = sample.reviewReason ?? "admission"
            }
        } else {
            let name = newPersonName.map(cleanName) ?? L10n.text("我")
            guard !name.isEmpty else { return .failure(.failed) }
            guard next.people.count < 100 else { return .failure(.capacity) }
            let profile = VoiceprintPerson(name: name)
            next.people.append(profile)
            if targetIsNewSelf { next.myPersonID = profile.id }
            next.localPersonIDs.insert(profile.id)
            index = next.people.count - 1
        }
        if usablePeople().filter({ $0.id != next.people[index].id }).contains(where: { competitor in
            guided.vectors.contains { VoiceprintMatcher.identify($0.0, in: [competitor], threshold: VoiceprintMatcher.enrollmentConflictThreshold) != nil }
        }) {
            sample.needsReview = true; sample.reviewReason = sample.reviewReason ?? "conflict"
        }
        next.people[index].samples.append(sample)
        next.localSampleIDs.insert(sample.id)
        next.revision = UUID()

        // 先保存音色片段，再落库；写入失败时不留下无法播放的样本记录。
        do {
            try FileManager.default.createDirectory(at: clipDirectory, withIntermediateDirectories: true)
            try VoiceprintAudio.wavData(from: guided.speech).write(to: clipURL(clipID), options: [.atomic, .completeFileProtectionUnlessOpen])
        } catch {
            return .failure(.storage)
        }
        guard save(next) else {
            try? FileManager.default.removeItem(at: clipURL(clipID))
            return .failure(.storage)
        }
        status = L10n.text("声纹样本已保存")
        return .success(next.people[index].id)
    }

    private static func map(_ issue: VoiceprintAnalysis.SampleIssue) -> VoiceprintEnrollmentError {
        switch issue {
        case .tooShort: return .tooShort
        case .tooLong: return .tooLong
        case .unclear: return .unclear
        case .quiet: return .quiet
        case .clipped: return .clipped
        case .sparse: return .sparse
        case .overlapping: return .overlapping
        case .inconsistent: return .inconsistent
        }
    }

    // MARK: 样本试听

    func playSample(_ sample: VoiceprintSample) {
        guard let clipID = sample.audioClipID, FileManager.default.fileExists(atPath: clipURL(clipID).path) else { return }
        if playingSample == sample.id { stopSample(); return }
        do {
            player?.stop()
            let audio = try AVAudioPlayer(contentsOf: clipURL(clipID))
            player = audio; playingSample = sample.id
            audio.play()
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(Int((audio.duration + 0.2) * 1000)))
                guard let self, self.playingSample == sample.id, let current = self.player, current === audio, audio.isPlaying == false else { return }
                self.playingSample = nil
            }
        } catch {
            playingSample = nil
        }
    }

    func stopSample() {
        player?.stop(); player = nil; playingSample = nil
    }

    func sampleHasAudio(_ sample: VoiceprintSample) -> Bool {
        guard let clipID = sample.audioClipID else { return false }
        return FileManager.default.fileExists(atPath: clipURL(clipID).path)
    }

    // MARK: iPhone 声纹库同步

    /// 合并一批来自 iPhone 的声纹数据。第一批（reset）清掉上一轮的同步内容但保留本机新录样本；
    /// 候选样本带 `audioByteCount` 时，后续分块到达后写入 `clipURL(sample.id)` 即可试听。
    /// 最后一批（final）记录同步完成时间。返回是否还有未完成的批次。
    @discardableResult
    func applySync(_ batch: LANSyncVoiceprintBatch) -> Bool {
        var next = state
        var clipsToDiscard: [UUID] = []
        if batch.reset {
            // 同步内容整体替换：移除上一轮同步来且本机没有新增样本的人物，保留本机声纹和本机新增样本。
            syncAudioBuffers.removeAll()
            syncAudioTotals.removeAll()
            let keepLocal = next.localPersonIDs
            var kept: [VoiceprintPerson] = []
            for var person in next.people {
                let hadSynced = next.syncedPersonIDs.contains(person.id)
                if hadSynced {
                    let removed = person.samples.filter { !next.localSampleIDs.contains($0.id) }
                    clipsToDiscard.append(contentsOf: removed.compactMap(\.audioClipID))
                    person.samples = person.samples.filter { next.localSampleIDs.contains($0.id) }
                }
                if hadSynced, !keepLocal.contains(person.id), person.samples.isEmpty { continue }
                kept.append(person)
            }
            next.people = kept
            next.syncedPersonIDs.removeAll()
            if let threshold = batch.matchingThreshold, VoiceprintMatcher.configurableThresholds.contains(threshold) {
                next.matchingThreshold = threshold
            } else if batch.matchingThreshold == nil { next.matchingThreshold = nil }
            if let automatic = batch.automatic { next.automatic = automatic }
            next.myPersonID = batch.myPersonID.flatMap { id in next.people.contains { $0.id == id } ? id : nil }
        }
        if let incoming = batch.person {
            next.syncedPersonIDs.insert(incoming.id)
            let samples = incoming.samples.map { item in
                VoiceprintSample(id: item.id, model: item.model, vector: item.vector, quality: item.quality, created: item.created,
                                 audioClipID: item.audioByteCount == nil ? nil : item.id)
            }
            for item in incoming.samples {
                if let total = item.audioByteCount { syncAudioTotals[item.id] = total } else { syncAudioTotals.removeValue(forKey: item.id) }
            }
            if let index = next.people.firstIndex(where: { $0.id == incoming.id }) {
                // 同一人物再次同步时旧样本会被替换，清理上一轮同步片段的文件。
                let replaced = next.people[index].samples.filter { !next.localSampleIDs.contains($0.id) }
                clipsToDiscard.append(contentsOf: replaced.compactMap(\.audioClipID))
                next.people[index].name = incoming.name
                next.people[index].enabled = incoming.enabled
                next.people[index].aliases = incoming.aliases?.isEmpty == false ? incoming.aliases : nil
                let local = next.people[index].samples.filter { next.localSampleIDs.contains($0.id) }
                var seen = Set(samples.map(\.id))
                var merged = samples
                for item in local where !seen.contains(item.id) { merged.append(item); seen.insert(item.id) }
                next.people[index].samples = merged
            } else {
                next.people.append(VoiceprintPerson(id: incoming.id, name: incoming.name, enabled: incoming.enabled, aliases: incoming.aliases?.isEmpty == false ? incoming.aliases : nil, samples: samples))
            }
        }
        if let mine = batch.myPersonID, next.people.contains(where: { $0.id == mine }) { next.myPersonID = mine }
        if batch.final {
            next.syncedRevision = batch.revision
            next.syncedAt = Date()
            syncAudioBuffers.removeAll()
            syncAudioTotals.removeAll()
        }
        next.revision = UUID()
        save(next)
        removeUnusedClips(clipsToDiscard, keeping: next.people)
        return !batch.final
    }

    /// 接收一段来自 iPhone 的声纹样本录音分块：按偏移顺序拼接，最后一块校验 WAV 后原子落盘。
    /// 样本元数据已经预留 `audioClipID == sample.id`，落盘后试听按钮立即生效。
    func applySyncAudio(_ chunk: LANSyncVoiceprintAudioChunk) throws {
        try chunk.validate()
        let hasSyncedSample = state.people.contains { person in
            state.syncedPersonIDs.contains(person.id) &&
                person.samples.contains { $0.id == chunk.sampleID && $0.audioClipID == chunk.sampleID }
        }
        guard !state.localSampleIDs.contains(chunk.sampleID),
              syncAudioTotals[chunk.sampleID] == chunk.totalBytes,
              hasSyncedSample else {
            syncAudioBuffers.removeValue(forKey: chunk.sampleID)
            throw LANSyncFailure.invalidManifest
        }
        var buffer = syncAudioBuffers[chunk.sampleID] ?? Data()
        guard chunk.offset == buffer.count, chunk.offset + chunk.bytes.count <= chunk.totalBytes else {
            syncAudioBuffers.removeValue(forKey: chunk.sampleID)
            throw LANSyncFailure.invalidManifest
        }
        buffer.append(chunk.bytes)
        guard chunk.final else {
            guard buffer.count < chunk.totalBytes else {
                syncAudioBuffers.removeValue(forKey: chunk.sampleID)
                throw LANSyncFailure.invalidManifest
            }
            syncAudioBuffers[chunk.sampleID] = buffer
            return
        }
        syncAudioBuffers.removeValue(forKey: chunk.sampleID)
        guard buffer.count == chunk.totalBytes, VoiceprintAudio.isValidClip(buffer) else { throw LANSyncFailure.invalidManifest }
        do {
            try FileManager.default.createDirectory(at: clipDirectory, withIntermediateDirectories: true)
            try buffer.write(to: clipURL(chunk.sampleID), options: [.atomic, .completeFileProtectionUnlessOpen])
        } catch {
            throw LANSyncFailure.invalidFile
        }
        syncAudioTotals.removeValue(forKey: chunk.sampleID)
        revision += 1
    }

    /// 关闭同步内容中的「声纹」时，移除所有由 iPhone 同步来的内容及片段，保留本机录制的人物与样本。
    func dropSyncedVoiceprints() {
        guard !state.syncedPersonIDs.isEmpty || state.syncedAt != nil else { return }
        var next = state
        var kept: [VoiceprintPerson] = []
        var clipIDs: [UUID] = []
        for var person in next.people {
            let local = person.samples.filter { next.localSampleIDs.contains($0.id) }
            clipIDs.append(contentsOf: person.samples.filter { !next.localSampleIDs.contains($0.id) }.compactMap(\.audioClipID))
            if next.localPersonIDs.contains(person.id) || !local.isEmpty {
                person.samples = local
                kept.append(person)
            }
        }
        next.people = kept
        next.syncedPersonIDs.removeAll()
        next.syncedAt = nil
        next.syncedRevision = nil
        if let mine = next.myPersonID, !kept.contains(where: { $0.id == mine }) { next.myPersonID = nil }
        next.revision = UUID()
        save(next)
        removeUnusedClips(clipIDs, keeping: next.people)
        syncAudioBuffers.removeAll()
        syncAudioTotals.removeAll()
        stopSample()
    }

    // MARK: 本地转写声纹匹配

    /// 对已分人的本地转写按发言人分别取 3 段清晰语音计算声纹，与声纹库比对后返回 speakerID → 人物姓名。
    /// 同一个人不会在一条录音里命名两个发言人；已有自定义姓名的发言人不覆盖。
    func matchSpeakers(in record: MeetingRecord, audioURLs: [URL]) async -> [String: String] {
        guard automatic, modelReady, !usablePeople().isEmpty else { return [:] }
        let people = usablePeople()
        let offsets: [Double] = record.audioFiles.indices.map { index in
            record.audioFiles.prefix(index).reduce(0) { $0 + (record.audioDurations[$1] ?? 0) }
        }
        struct Group { let speakerID: String; let fileIndex: Int; var ranges: [(start: Int, end: Int)] }
        var groups: [String: Group] = [:]
        for paragraph in record.transcriptParagraphs {
            guard paragraph.speakerIDs.count == 1, let raw = paragraph.speakerIDs.first,
                  let start = paragraph.start, let end = paragraph.end, end > start,
                  let file = paragraph.audioFile, let fileIndex = record.audioFiles.firstIndex(of: file),
                  fileIndex < audioURLs.count else { continue }
            let canonical = record.canonicalSpeaker(raw)
            guard !record.customSpeakerNameIDs.contains(canonical) else { continue }
            let existing = record.speakerNames[canonical] ?? ""
            guard existing.isEmpty || existing.range(of: #"^发言人 [0-9]+$"#, options: .regularExpression) != nil else { continue }
            let offset = offsets[fileIndex]
            let localStart = Int(((start - offset) * 1000).rounded())
            let localEnd = Int(((end - offset) * 1000).rounded())
            guard localStart >= 0, localEnd > localStart else { continue }
            groups[raw, default: Group(speakerID: raw, fileIndex: fileIndex, ranges: [])].ranges.append((localStart, localEnd))
        }
        guard !groups.isEmpty else { return [:] }
        let engine = VoiceprintEncoder(directory: modelDirectory)
        var claims: [VoiceprintCluster.Claim] = []
        var mapping: [Int: String] = [:]
        for (index, key) in groups.keys.sorted().enumerated() {
            guard let group = groups[key] else { continue }
            let candidates = VoiceprintCluster.candidates(group.ranges).prefix(3).map { group.ranges[$0] }
            guard !candidates.isEmpty else { continue }
            var probes: [(vector: [Float], weight: Float)] = []
            let url = audioURLs[group.fileIndex]
            do {
                for range in candidates {
                    try Task.checkCancellation()
                    let windows = try await VoiceprintAnalysis.analyzeForMatching(engine, url: url, start: range.start, end: range.end)
                    probes.append(contentsOf: windows.map { ($0.vector, $0.quality) })
                }
            } catch is CancellationError { return [:] }
            catch { continue }
            guard let center = VoiceprintVector.center(probes),
                  let match = VoiceprintMatcher.match(center, in: people, threshold: matchingThreshold) else { continue }
            claims.append(.init(group: index, person: match.person, score: match.score))
            mapping[index] = group.speakerID
        }
        guard !claims.isEmpty else { return [:] }
        let named = Dictionary(uniqueKeysWithValues: people.map { ($0.id, $0.name) })
        var result: [String: String] = [:]
        for claim in VoiceprintCluster.winners(claims) {
            if let speaker = mapping[claim.group], let name = named[claim.person], !name.isEmpty { result[speaker] = name }
        }
        var done = state
        done.lastMatchedAt = Date()
        _ = save(done)
        return result
    }
}