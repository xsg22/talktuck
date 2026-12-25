import AVFoundation
import CoreML

/// 加载本机声纹模型（CAM++ 向量编码与 Pyannote 重叠检测）并处理本地音频。
enum VoiceprintError: Error { case model, audio, quality, storage, capacity, stale, lowMemory }
enum VoiceprintRuntimeBudget {
    static let minimumFreeBytes = 128 * 1_024 * 1_024
    static let resumeFreeBytes = 192 * 1_024 * 1_024
    static let memoryCooldown: Duration = .seconds(30)
    static let checkpointSize = 16

    static func enoughMemory(_ available: Int, resuming: Bool = false) -> Bool {
        available >= (resuming ? resumeFreeBytes : minimumFreeBytes)
    }

    static func hasHeadroom(resuming: Bool = false) -> Bool {
        #if os(iOS) && !targetEnvironment(simulator)
        enoughMemory(os_proc_available_memory(), resuming: resuming)
        #else
        // Host memory and simulator process limits are verified by the test harness.
        true
        #endif
    }

    static func checkMemory() throws {
        guard hasHeadroom() else { throw VoiceprintError.lowMemory }
    }
}

enum VoiceprintVector {
    static func unit(_ v: [Float]) -> [Float]? {
        guard v.count == 192, v.allSatisfy(\.isFinite) else { return nil }
        let n = sqrt(v.reduce(Float.zero) { $0 + $1 * $1 })
        guard n.isFinite, n > 0.000001 else { return nil }
        return v.map { $0 / n }
    }
    static func cosine(_ a: [Float], _ b: [Float]) -> Float { zip(a,b).reduce(0) { $0 + $1.0 * $1.1 } }
    static func center(_ samples: [(vector: [Float], weight: Float)]) -> [Float]? {
        var result = [Float](repeating: 0, count: 192)
        for sample in samples {
            guard let v = unit(sample.vector), sample.weight.isFinite, sample.weight > 0 else { continue }
            for i in result.indices { result[i] += v[i] * sample.weight }
        }
        return unit(result)
    }
}

actor VoiceprintEncoder {
    static let modelID = "campplus-v2-f316edbc"
    private static let overlapID = "pyannote-segmentation-3.0-7eab74f3"
    private let directory: URL
    private var models: (MLModel, MLModel)?
    private var overlapModel: MLModel?
    private var reader: VoiceprintAudio?
    private var readerKey: String?

    func open(_ url: URL, version: String) throws -> Int {
        let key = url.path + "\u{0}" + version
        if readerKey != key || reader == nil {
            reader = try VoiceprintAudio(url: url)
            readerKey = key
        }
        guard let reader else { throw VoiceprintError.audio }
        return reader.durationMs
    }

    func read(_ url: URL, version: String, start: Int, end: Int) throws -> [Float] {
        _ = try open(url, version: version)
        guard let reader else { throw VoiceprintError.audio }
        return try autoreleasepool { try reader.read(start: start, end: end) }
    }

    func releaseAudio() { reader = nil; readerKey = nil }

    func releaseInferenceResources() {
        releaseAudio()
        models = nil
        overlapModel = nil
    }
    init(directory: URL) { self.directory = directory }
    private var installed: URL { directory.appendingPathComponent(Self.modelID, isDirectory: true) }
    nonisolated static func ready(at directory: URL) -> Bool {
        ["\(modelID)/CamPlusPreprocessor_v2.mlmodelc", "\(modelID)/CamPlusPlus_v2.mlmodelc",
         "\(overlapID)/pyannote_segmentation.mlmodelc"].allSatisfy {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
    }

    private static func inferenceConfiguration() -> MLModelConfiguration {
        let config = MLModelConfiguration()
        // Mixed-length CAM++ predictions can grow the process footprint when Core ML
        // may use the GPU. Keep the full voiceprint pipeline on CPU for bounded runs.
        config.computeUnits = .cpuOnly
        return config
    }

    func hasOverlap(_ audio: [Float]) throws -> Bool {
        try Task.checkCancellation()
        try VoiceprintRuntimeBudget.checkMemory()
        guard audio.count <= 128_000 else { throw VoiceprintError.audio }
        return try autoreleasepool {
            if overlapModel == nil {
                guard Self.ready(at: directory) else { throw VoiceprintError.model }
                let path = directory.appendingPathComponent(Self.overlapID + "/pyannote_segmentation.mlmodelc")
                overlapModel = try MLModel(contentsOf: path, configuration: Self.inferenceConfiguration())
            }
            guard let overlapModel else { throw VoiceprintError.model }
            try VoiceprintRuntimeBudget.checkMemory()
            let input = try MLMultiArray(shape: [1, 1, 160_000], dataType: .float32)
            let values = input.dataPointer.assumingMemoryBound(to: Float.self)
            values.update(repeating: 0, count: input.count)
            let padding = (input.count - audio.count) / 2
            audio.withUnsafeBufferPointer { buffer in
                if let base = buffer.baseAddress { values.advanced(by: padding).update(from: base, count: audio.count) }
            }
            let prediction = try overlapModel.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": MLFeatureValue(multiArray: input)]))
            guard let output = prediction.featureValue(for: "segments")?.multiArrayValue,
                  output.shape.map(\.intValue) == [1, 589, 7] else { throw VoiceprintError.model }
            // Channels 4, 5 and 6 are the three two-speaker powerset classes.
            let first = padding * 589 / input.count
            let end = (padding + audio.count) * 589 / input.count
            var consecutive = 0
            for frame in first..<end {
                let total = (4...6).reduce(Float.zero) { score, channel in
                    score + exp(output[[0, NSNumber(value: frame), NSNumber(value: channel)]].floatValue)
                }
                guard total.isFinite else { throw VoiceprintError.model }
                consecutive = total >= 0.55 ? consecutive + 1 : 0
                if consecutive >= 12 { return true }
            }
            return false
        }
    }

    func encode(_ audio: [Float], guidedEnrollment: Bool = false) throws -> [Float] {
        try Task.checkCancellation()
        try VoiceprintRuntimeBudget.checkMemory()
        return try autoreleasepool {
            let maximumSamples = guidedEnrollment ? VoiceprintAnalysis.guidedLimitSeconds * 16_000 : 128_000
            guard (32_000...maximumSamples).contains(audio.count) else { throw VoiceprintError.quality }
            if models == nil {
                guard Self.ready(at: directory) else { throw VoiceprintError.model }
                let config = Self.inferenceConfiguration()
                models = (try MLModel(contentsOf: installed.appendingPathComponent("CamPlusPreprocessor_v2.mlmodelc"), configuration: config),
                          try MLModel(contentsOf: installed.appendingPathComponent("CamPlusPlus_v2.mlmodelc"), configuration: config))
            }
            guard let (pre, model) = models else { throw VoiceprintError.model }
            try VoiceprintRuntimeBudget.checkMemory()
            let wav = try MLMultiArray(shape: [1, NSNumber(value: audio.count)], dataType: .float32)
            let p = wav.dataPointer.assumingMemoryBound(to: Float32.self)
            for i in audio.indices { p[i] = audio[i] * 32_768 }
            let features = try pre.prediction(from: MLDictionaryFeatureProvider(dictionary: ["waveform": MLFeatureValue(multiArray: wav)]))
            guard let f = features.featureValue(for: "features")?.multiArrayValue,
                  f.dataType == .float32, f.shape.count == 3 else { throw VoiceprintError.model }
            let frames = f.shape[1].intValue, bands = f.shape[2].intValue
            guard frames > 0, bands == 80 else { throw VoiceprintError.model }
            f.withUnsafeMutableBytes { raw, strides in
                guard let ptr = raw.bindMemory(to: Float32.self).baseAddress else { return }
                for b in 0..<bands {
                    let col = ptr + b * strides[2]
                    let mean = Float((0..<frames).reduce(Double.zero) { $0 + Double(col[$1 * strides[1]]) } / Double(frames))
                    for t in 0..<frames { col[t * strides[1]] -= mean }
                }
            }
            let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["feats": MLFeatureValue(multiArray: f)]))
            guard let vector = output.featureValue(for: "embedding")?.multiArrayValue, vector.count == 192,
                  let unit = VoiceprintVector.unit((0..<vector.count).map { vector[$0].floatValue }) else { throw VoiceprintError.model }
            return unit
        }
    }
}

struct VoiceprintPerson: Codable, Identifiable {
    var id = UUID()
    var name: String
    var enabled = true
    /// Other names the same person is called in recordings. Optional so
    /// libraries written before this field keep decoding without migration.
    var aliases: [String]?
    var samples: [VoiceprintSample] = []
}

/// One matched person and the names a transcript may use for them.
struct VoiceprintIdentity: Equatable, Sendable {
    let person: UUID
    let name: String
    let aliases: [String]
    let isSelf: Bool
}
struct VoiceprintSample: Codable, Identifiable {
    var id = UUID()
    var model = VoiceprintEncoder.modelID
    var vector: [Float]
    var quality: Float
    var origin: VoiceprintSentence?
    var created = Date()
    var recoveredFrom: UUID?
    var audioClipID: UUID?
    // Optional preserves decoding of existing voiceprint libraries.
    var needsReview: Bool?
    var reviewReason: String?
    // Keep the source sentence for edit/undo, but play only the window the user heard.
    var excerpt: Range<Int>?
}
extension VoiceprintSample {
    /// Matching only needs the embedding. The audio clip backs playback and
    /// re-enrollment, so losing it must not silently drop a working voice.
    var isMatchable: Bool { model == VoiceprintEncoder.modelID && !vector.isEmpty }
}

extension VoiceprintPerson {
    static let coreSampleCount = 8
    static let activeSampleLimit = 10

    // Keep saved samples and their audio intact. Reserve places for registration
    // and select diverse, clear examples for the remaining matching slots.
    var matchableSamples: [VoiceprintSample] {
        var pool = samples.filter { $0.isMatchable && $0.needsReview != true }
        guard pool.count > Self.activeSampleLimit else { return pool }
        var chosen: [VoiceprintSample] = []
        for sample in pool.filter({ $0.origin == nil }).prefix(2) {
            chosen.append(sample)
        }
        pool.removeAll { item in chosen.contains { $0.id == item.id } }
        var closest = pool.map { item in chosen.map { VoiceprintVector.cosine(item.vector, $0.vector) }.max() ?? 0 }
        while chosen.count < Self.activeSampleLimit, !pool.isEmpty {
            let scores = pool.indices.map { pool[$0].quality - 0.5 * closest[$0] }
            guard let best = scores.indices.max(by: { scores[$0] < scores[$1] }) else { break }
            let sample = pool.remove(at: best)
            chosen.append(sample)
            closest.remove(at: best)
            for i in pool.indices { closest[i] = max(closest[i], VoiceprintVector.cosine(sample.vector, pool[i].vector)) }
        }
        return chosen
    }
}

struct VoiceprintSentence: Codable, Hashable, Identifiable {
    let recording: UUID
    let id: UUID
    let source: String
    let start: Int
    let end: Int
    let audioVersion: String
    /// Transcription version this sentence belongs to. Old libraries omit it
    /// and keep resolving against the legacy five-part assignment key.
    var snapshotID: UUID? = nil
    var legacyTranscriptKey: String { [recording.uuidString, source, id.uuidString, String(start), String(end)].joined(separator: "/") }
    var transcriptKey: String {
        guard let snapshotID else { return legacyTranscriptKey }
        return legacyTranscriptKey + "/snapshot/" + snapshotID.uuidString.lowercased()
    }
    var key: String { transcriptKey + "/" + audioVersion }
}

struct VoiceprintWindow: Sendable {
    let vector: [Float]
    let quality: Float
    let range: Range<Int>
    var probe: VoiceprintSelfCheck.Probe { (vector, quality) }
}

enum VoiceprintMatcher {
    static let defaultThreshold = 55
    static let enrollmentConflictThreshold = 78
    static let configurableThresholds = 1...95

    static func consensus(_ windows: [([Float], Float)], in people: [VoiceprintPerson],
                          threshold: Int = defaultThreshold) -> UUID? {
        guard let first = windows.first, let person = identify(first.0, in: people, threshold: threshold),
              windows.dropFirst().allSatisfy({ identify($0.0, in: people, threshold: threshold) == person }) else { return nil }
        return person
    }

    static func sample(_ windows: [([Float], Float)], origin: VoiceprintSentence?, guidedEnrollment: Bool = false) -> VoiceprintSample? {
        let minimumQuality: Float = guidedEnrollment ? VoiceprintAnalysis.guidedMinimumVoicedFraction : 0.65
        guard let best = windows.max(by: { $0.1 < $1.1 }), best.1 >= minimumQuality,
              windows.allSatisfy({ VoiceprintVector.cosine($0.0, best.0) >= 0.78 }) else { return nil }
        return VoiceprintSample(vector: best.0, quality: best.1, origin: origin)
    }

    static func admit(_ sample: VoiceprintSample, to person: inout VoiceprintPerson, using prior: [VoiceprintSample]) -> Bool {
        guard prior.count < VoiceprintPerson.activeSampleLimit, !admissionConcerns(sample, using: prior) else { return false }
        person.samples.append(sample)
        return true
    }

    static func admissionConcerns(_ sample: VoiceprintSample, using prior: [VoiceprintSample]) -> Bool {
        let similarities = prior.map { VoiceprintVector.cosine($0.vector, sample.vector) }
        let overlaps = prior.contains { reference in
            guard let a = reference.origin, let b = sample.origin else { return false }
            return a.recording == b.recording && a.audioVersion == b.audioVersion && a.start < b.end && b.start < a.end
        }
        return overlaps || similarities.contains(where: { $0 > 0.995 }) || (!similarities.isEmpty && (similarities.max() ?? 0) < 0.60)
    }

    static func ranked(_ vector: [Float], in people: [VoiceprintPerson]) -> [(person: UUID, score: Float)] {
        people.filter(\.enabled).compactMap { p -> (UUID, Float)? in
            let refs = p.samples.filter { $0.model == VoiceprintEncoder.modelID }
            guard let center = VoiceprintVector.center(refs.map { ($0.vector, $0.quality) }) else { return nil }
            let score = VoiceprintVector.cosine(vector, center)
            let nearest = refs.map { VoiceprintVector.cosine(vector,$0.vector) }.max() ?? score
            return (p.id, 0.8 * score + 0.2 * nearest)
        }.sorted { $0.1 > $1.1 }
    }

    /// Same gates as `identify`, but keeps the score so a caller can rank rival
    /// evidence for the same person instead of discarding the runner-up.
    static func match(_ vector: [Float], in people: [VoiceprintPerson], threshold: Int) -> (person: UUID, score: Float)? {
        let ranked = ranked(vector, in: people)
        // Conservative prototype gates; these are not production calibration.
        guard let best = ranked.first, best.1 >= Float(threshold) / 100,
              ranked.count < 2 || best.1 - ranked[1].1 >= 0.10 else { return nil }
        return best
    }

    static func identify(_ vector: [Float], in people: [VoiceprintPerson], threshold: Int) -> UUID? {
        match(vector, in: people, threshold: threshold)?.person
    }
}

/// Commercial ASR returns per-file speaker clusters. A cluster is one identity
/// candidate, so a few clean probe sentences speak for the whole cluster instead
/// of asking every sentence to agree on its own.
enum VoiceprintCluster {
    static let maximumProbes = 3
    static let maximumCandidates = 6
    static let minimumSpacingMs = 5_000

    /// Rank usable sentences by speech length, then keep the picks apart in time.
    /// Time is reported in the same millisecond timeline as the transcript.
    static func candidates(_ ranges: [(start: Int, end: Int)], limit: Int = maximumCandidates) -> [Int] {
        let ranked = ranges.indices.filter {
            let duration = ranges[$0].end - ranges[$0].start
            return duration >= 2_000 && duration <= 120_000
        }.sorted {
            let a = min(ranges[$0].end - ranges[$0].start, 8_000)
            let b = min(ranges[$1].end - ranges[$1].start, 8_000)
            return a == b ? ranges[$0].start < ranges[$1].start : a > b
        }
        var picked: [Int] = []
        for index in ranked where picked.count < limit {
            guard picked.allSatisfy({ abs(ranges[$0].start - ranges[index].start) >= minimumSpacingMs }) else { continue }
            picked.append(index)
        }
        return picked
    }

    struct Claim {
        let group: Int
        let person: UUID
        let score: Float
    }

    /// Two clusters can both look like the same person. Keep only the stronger
    /// claim so a recording never names two speakers after one profile; the
    /// weaker cluster keeps its provider speaker number.
    static func winners(_ claims: [Claim]) -> [Claim] {
        var chosen: [UUID: Claim] = [:]
        for claim in claims {
            guard let current = chosen[claim.person] else { chosen[claim.person] = claim; continue }
            if claim.score > current.score { chosen[claim.person] = claim }
        }
        return claims.filter { claim in
            guard let winner = chosen[claim.person] else { return false }
            return winner.group == claim.group && winner.score == claim.score
        }
    }
}

/// A second chance for a diarized group whose strict probes all failed quality
/// checks. Neither the sampling order nor the outlier filter uses the owner's voice.
enum VoiceprintSelfCheck {
    typealias Probe = (vector: [Float], weight: Float)
    private static let batchSize = 6
    private static let targetMs = 6_000

    static func midpoint(_ sentence: VoiceprintSentence) -> Int {
        sentence.start + (sentence.end - sentence.start) / 2
    }

    static func candidates(_ sentences: [VoiceprintSentence], excluding tried: [VoiceprintSentence] = []) -> [VoiceprintSentence] {
        let rows = sentences.filter { row in
            guard row.start >= 0, row.end >= row.start, (2_000...120_000).contains(row.end - row.start) else { return false }
            return tried.allSatisfy { other in
                (other.end <= row.start || row.end <= other.start) && abs(midpoint(row) - midpoint(other)) >= targetMs
            }
        }.sorted { $0.start < $1.start }
        let count = min(batchSize, rows.count)
        guard count >= 3 else { return [] }
        // Divide by utterance rank so that long gaps do not consume bins.
        let bins = (0..<count).map { index in
            let low = index * rows.count / count
            let high = (index + 1) * rows.count / count
            return rows[low..<high].sorted { a, b in
                let x = abs(a.end - a.start - targetMs)
                let y = abs(b.end - b.start - targetMs)
                return x == y ? a.start < b.start : x < y
            }
        }
        var selected: [VoiceprintSentence] = []
        for rank in 0..<(bins.map(\.count).max() ?? 0) {
            for bin in [0, 3, 1, 4, 2, 5] where bin < count && rank < bins[bin].count {
                let row = bins[bin][rank]
                guard selected.allSatisfy({ abs(midpoint($0) - midpoint(row)) >= VoiceprintCluster.minimumSpacingMs }) else { continue }
                selected.append(row)
                if selected.count == 2 * batchSize { return selected }
            }
        }
        return selected
    }

    static func score(_ samples: [Probe], owner: UUID, people: [VoiceprintPerson], threshold: Int) -> Float? {
        guard samples.count >= 3 else { return nil }
        // The medoid is an actual utterance. A split group must have a strict majority.
        let totals = samples.map { probe in
            samples.reduce(Float.zero) { $0 + VoiceprintVector.cosine(probe.vector, $1.vector) }
        }
        guard let best = totals.indices.max(by: { totals[$0] < totals[$1] }) else { return nil }
        let inliers = samples.filter { VoiceprintVector.cosine(samples[best].vector, $0.vector) >= 0.40 }
        guard inliers.count >= 3, inliers.count * 2 > samples.count,
              let center = VoiceprintVector.center(inliers),
              let match = VoiceprintMatcher.match(center, in: people, threshold: threshold),
              match.person == owner else { return nil }
        let votes = inliers.filter { VoiceprintMatcher.ranked($0.vector, in: people).first?.person == owner }
        return votes.count * 3 >= inliers.count * 2 ? match.score : nil
    }

    @MainActor static func verify(_ groups: [(group: Int, sentences: [VoiceprintSentence])],
                                  owner: UUID, people: [VoiceprintPerson], threshold: Int,
                                  analyze: (VoiceprintSentence) async throws -> Probe) async throws -> VoiceprintCluster.Claim? {
        func batch(_ rows: [VoiceprintSentence]) async throws -> (score: Float?, tried: [VoiceprintSentence]) {
            var samples: [Probe] = []
            var tried: [VoiceprintSentence] = []
            for row in rows {
                try Task.checkCancellation()
                tried.append(row)
                do {
                    samples.append(try await analyze(row))
                    if samples.count == batchSize { break }
                } catch is VoiceprintAnalysis.SampleIssue { continue }
            }
            try Task.checkCancellation()
            return (score(samples, owner: owner, people: people, threshold: threshold), tried)
        }

        var confirmed: VoiceprintCluster.Claim?
        for group in groups {
            try Task.checkCancellation()
            let first = candidates(group.sentences)
            guard first.count >= batchSize else { continue }
            let initial = try await batch(first)
            guard let a = initial.score else { continue }
            // Exclude even the rejected attempts, including partially overlapping rows.
            let second = candidates(group.sentences, excluding: initial.tried)
            guard second.count >= 3, let b = try await batch(second).score else { continue }
            guard confirmed == nil else { return nil }
            confirmed = .init(group: group.group, person: owner, score: min(a, b))
        }
        return confirmed
    }
}
