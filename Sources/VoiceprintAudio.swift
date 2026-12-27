import AVFoundation

/// 与录音播放共用同一时间轴，按毫秒窗口读取 16 kHz 单声道 PCM。
final class VoiceprintAudio {
    private let segmented: CanonicalAudioReader?
    private let file: AVAudioFile?
    let durationMs: Int

    init(url: URL, stream: String? = nil) throws {
        if url.pathExtension.lowercased() == "json" {
            let manifest = try CanonicalAudioReader(manifestURL: url, streamIDs: stream.map { Set([$0]) })
            guard stream != nil || manifest.manifest?.streams.count == 1 else { throw VoiceprintError.audio }
            segmented = manifest; file = nil
            durationMs = Int(manifest.durationFrames / 16)
        } else {
            let file = try AVAudioFile(forReading: url)
            guard file.processingFormat.channelCount == 1, file.processingFormat.sampleRate > 0 else { throw VoiceprintError.audio }
            self.file = file; segmented = nil
            durationMs = Int(Double(file.length) * 1000 / file.processingFormat.sampleRate)
        }
    }
    func read(start: Int, end: Int) throws -> [Float] {
        guard start >= 0, end > start, end - start <= 8_000, end <= durationMs + 80,
              min(end, durationMs) > start else { throw VoiceprintError.audio }
        let end = min(end, durationMs)
        if let segmented {
            var values: [Float] = []
            var offset = Int64(start) * 16
            let limit = Int64(end) * 16
            while offset < limit {
                let chunk = try segmented.read(startFrame: offset, count: min(CanonicalAudioReader.maximumReadFrames, Int(limit - offset)))
                guard let p = chunk.floatChannelData?[0], chunk.frameLength > 0 else { throw VoiceprintError.audio }
                values.append(contentsOf: UnsafeBufferPointer(start: p, count: Int(chunk.frameLength)))
                offset += Int64(chunk.frameLength)
            }
            return values
        }
        guard let file else { throw VoiceprintError.audio }
        let rate = file.processingFormat.sampleRate
        let startFrame = AVAudioFramePosition(Double(start) * rate / 1000)
        let endFrame = min(file.length, AVAudioFramePosition(ceil(Double(end) * rate / 1000)))
        guard endFrame > startFrame,
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(endFrame-startFrame)) else { throw VoiceprintError.audio }
        file.framePosition = startFrame
        try file.read(into: input, frameCount: input.frameCapacity)
        if rate == 16_000, let p = input.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: p, count: Int(input.frameLength)))
        }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: format),
              let dest = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount((end-start)*16 + 256)) else { throw VoiceprintError.audio }
        var sent = false
        var error: NSError?
        converter.convert(to: dest, error: &error) { _, status in
            if sent { status.pointee = .endOfStream; return nil }
            sent = true; status.pointee = .haveData; return input
        }
        guard error == nil, let p = dest.floatChannelData?[0] else { throw VoiceprintError.audio }
        return Array(UnsafeBufferPointer(start: p, count: Int(dest.frameLength)))
    }

    private static let frameSize = 320

    static func voicedBounds(_ audio: [Float]) -> (first: Int, end: Int)? {
        var first: Int?
        var end = 0
        for start in stride(from: 0, to: audio.count - frameSize + 1, by: frameSize) {
            let frame = audio[start..<(start + frameSize)]
            if isVoiced(energy: frame.reduce(0) { $0 + $1 * $1 }) {
                if first == nil { first = start }
                end = start + frameSize
            }
        }
        return first.map { ($0, end) }
    }

    /// Use contiguous PCM from this sentence only. Short energy spikes and
    /// silence do not become independent evidence for a speaker.
    static func matchingWindows(_ audio: [Float]) -> [Range<Int>] {
        let maximumGap = 12_800  // 0.8 seconds at 16 kHz
        let padding = 1_600
        let maximumWindow = 128_000
        var regions: [Range<Int>] = []
        var first: Int?
        var last = 0

        func closeRegion() {
            guard let first else { return }
            let start = max(0, first - padding)
            let end = min(audio.count, last + padding)
            guard end - start >= 32_000 else { return }
            let count = (end - start + maximumWindow - 1) / maximumWindow
            for i in 0..<count {
                let low = start + (end - start) * i / count
                let high = start + (end - start) * (i + 1) / count
                if let selected = suitableWindow(audio, in: low..<high) { regions.append(selected) }
            }
        }

        for start in stride(from: 0, to: audio.count - frameSize + 1, by: frameSize) {
            let energy = audio[start..<(start + frameSize)].reduce(Float.zero) { $0 + $1 * $1 }
            guard isVoiced(energy: energy) else { continue }
            if start - last >= maximumGap {
                closeRegion()
                first = nil
            }
            if first == nil { first = start }
            last = start + frameSize
        }
        closeRegion()
        return regions
    }

    private static func suitableWindow(_ audio: [Float], in range: Range<Int>) -> Range<Int>? {
        if quality(Array(audio[range])) != nil {
            if range.count < 64_000 { return range }
            let mid = range.lowerBound + range.count / 2
            if quality(Array(audio[range.lowerBound..<mid])) != nil,
               quality(Array(audio[mid..<range.upperBound])) != nil { return range }
        }

        // Prefer the densest bounded excerpt when one half is largely quiet.
        // Choose by signal quality before producing any speaker embedding.
        let length = min(48_000, range.count)
        let last = range.upperBound - length
        var best: (range: Range<Int>, quality: Float)?
        for start in stride(from: range.lowerBound, through: last, by: 3_200) {
            let candidate = start..<(start + length)
            if let score = quality(Array(audio[candidate])), score > (best?.quality ?? 0) {
                best = (candidate, score)
            }
        }
        let tail = last..<range.upperBound
        if let score = quality(Array(audio[tail])), score > (best?.quality ?? 0) { return tail }
        return best?.range
    }

    private static func isVoiced(energy: Float) -> Bool {
        energy / Float(frameSize) >= 0.000016
    }

    enum QualityFailure: String, Error {
        case tooShort, quiet, clipped, sparse, invalid
    }

    static func quality(_ audio: [Float], minimumVoicedFraction: Float = 0.5) -> Float? {
        try? evaluate(audio, minimumVoicedFraction: minimumVoicedFraction).get()
    }

    static func evaluate(_ audio: [Float], minimumVoicedFraction: Float = 0.5) -> Result<Float, QualityFailure> {
        guard audio.count >= 32_000, audio.allSatisfy(\.isFinite) else { return .failure(.tooShort) }
        var voiced = 0, peak = Float.zero, clipped = 0
        for start in stride(from: 0, to: audio.count - frameSize + 1, by: frameSize) {
            var energy: Float = 0
            for x in audio[start..<(start + frameSize)] {
                let a = abs(x); peak = max(peak, a)
                if a >= 0.99 { clipped += 1 }
                energy += x*x
            }
            if isVoiced(energy: energy) { voiced += frameSize }
        }
        let voicedFraction = Float(voiced) / Float(audio.count)
        if peak < 0.022 { return .failure(.quiet) }
        if clipped >= audio.count / 100 { return .failure(.clipped) }
        guard voiced >= 24_000, voicedFraction >= minimumVoicedFraction else { return .failure(.sparse) }
        return .success(voicedFraction)
    }

    /// 16 kHz mono Int16 RIFF/WAVE. Guided enrollment saves the same bounded
    /// speech that produced the embedding, so playback does not include the
    /// long silence before or after the prompt.
    static func wavData(from samples: [Float], sampleRate: Int = 16_000) -> Data {
        let pcm = samples.map { sample -> Int16 in
            let clamped = max(-1, min(1, sample))
            return Int16((clamped * 32_767).rounded())
        }
        let byteCount = pcm.count * MemoryLayout<Int16>.size
        var data = Data(capacity: 44 + byteCount)
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + byteCount), to: &data)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16), to: &data)
        append(UInt16(1), to: &data)              // PCM
        append(UInt16(1), to: &data)              // mono
        append(UInt32(sampleRate), to: &data)
        append(UInt32(sampleRate * 2), to: &data) // byte rate
        append(UInt16(2), to: &data)              // block align
        append(UInt16(16), to: &data)             // bits per sample
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(byteCount), to: &data)
        for sample in pcm { append(sample, to: &data) }
        return data
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }

    /// 校验同步来的声纹片段是 16 kHz 单声道 16-bit PCM WAV，避免落盘后无法试听。
    static func isValidClip(_ data: Data) -> Bool {
        guard data.count >= 44, data.count <= 2 * 1024 * 1024 else { return false }
        let base = data.startIndex
        func byte(_ offset: Int) -> UInt8 { data[base + offset] }
        func u16(_ offset: Int) -> UInt16 { UInt16(byte(offset)) | UInt16(byte(offset + 1)) << 8 }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(byte(offset)) | UInt32(byte(offset + 1)) << 8 | UInt32(byte(offset + 2)) << 16 | UInt32(byte(offset + 3)) << 24
        }
        func text(_ offset: Int) -> String {
            String(decoding: (0..<4).map { byte(offset + $0) }, as: UTF8.self)
        }
        return text(0) == "RIFF" && u32(4) == UInt32(data.count - 8) && text(8) == "WAVE" &&
            text(12) == "fmt " && u32(16) == 16 && u16(20) == 1 && u16(22) == 1 &&
            u32(24) == 16_000 && u16(34) == 16 && text(36) == "data" && u32(40) == UInt32(data.count - 44)
    }
}

enum VoiceprintAnalysis {
    static let guidedLimitSeconds = 30
    private static let maximumSentenceMs = 120_000
    // Guided reading uses one utterance with natural pauses. Use the same minimum
    // when analyzing audio and admitting its single complete-utterance embedding.
    static let guidedMinimumVoicedFraction: Float = 0.45
    enum SampleIssue: String, Error {
        case tooShort, tooLong, unclear, quiet, clipped, sparse, overlapping, inconsistent
    }

    struct GuidedSample {
        let vectors: [([Float], Float)]
        let speech: [Float]
    }

    static func isUnsuitableSample(_ error: Error) -> Bool {
        error is SampleIssue || (error as? VoiceprintError) == .quality
    }

    static func analyzeGuided(_ encoder: VoiceprintEncoder, url: URL,
                              stillAllowed: @MainActor @Sendable () -> Bool) async throws -> GuidedSample {
        if !(await stillAllowed()) { throw CancellationError() }
        let duration = min(try await encoder.open(url, version: ""), guidedLimitSeconds * 1000)
        guard duration >= 2_000 else { throw SampleIssue.tooShort }
        var audio: [Float] = []
        audio.reserveCapacity(duration * 16)
        for start in stride(from: 0, to: duration, by: 8_000) {
            try Task.checkCancellation()
            if !(await stillAllowed()) { throw CancellationError() }
            try VoiceprintRuntimeBudget.checkMemory()
            audio.append(contentsOf: try await encoder.read(url, version: "", start: start, end: min(start + 8_000, duration)))
        }
        guard let bounds = VoiceprintAudio.voicedBounds(audio) else {
            let peak = audio.reduce(Float.zero) { max($0, abs($1)) }
            throw peak < 0.022 ? SampleIssue.quiet : SampleIssue.unclear
        }
        guard bounds.end - bounds.first >= 32_000 else { throw SampleIssue.tooShort }
        let speech = Array(audio[max(0, bounds.first - 1_600)..<min(audio.count, bounds.end + 1_600)])
        let quality: Float
        switch VoiceprintAudio.evaluate(speech, minimumVoicedFraction: guidedMinimumVoicedFraction) {
        case .success(let value): quality = value
        case .failure(.quiet): throw SampleIssue.quiet
        case .failure(.clipped): throw SampleIssue.clipped
        case .failure(.sparse): throw SampleIssue.sparse
        case .failure(.tooShort): throw SampleIssue.tooShort
        case .failure(.invalid): throw SampleIssue.unclear
        }
        // The overlap model accepts up to eight seconds of real input. Overlap the
        // checks so a pair of voices at a boundary is still evaluated together.
        for start in stride(from: 0, to: speech.count, by: 112_000) {
            try Task.checkCancellation()
            if !(await stillAllowed()) { throw CancellationError() }
            let end = min(start + 128_000, speech.count)
            if try await encoder.hasOverlap(Array(speech[start..<end])) { throw SampleIssue.overlapping }
            if end == speech.count { break }
        }
        if !(await stillAllowed()) { throw CancellationError() }
        let vector = try await encoder.encode(speech, guidedEnrollment: true)
        return GuidedSample(vectors: [(vector, quality)], speech: speech)
    }

    struct ManualSample {
        let vectors: [([Float], Float)]
        let speech: [Float]?
        let needsReview: Bool
        let reviewReason: String?
    }

    /// Keep diagnostics from strict analysis, but do not discard an explicitly
    /// assigned sample solely because a heuristic rejected it.
    static func analyzeManual(_ encoder: VoiceprintEncoder, url: URL, start: Int, end: Int?,
                              audioVersion: String = "", stillAllowed: @escaping @MainActor @Sendable () -> Bool = { true }) async throws -> ManualSample {
        do {
            if let end {
                let vectors = try await analyze(encoder, url: url, start: start, end: end,
                                                audioVersion: audioVersion, stillAllowed: stillAllowed)
                return ManualSample(vectors: vectors, speech: nil, needsReview: false, reviewReason: nil)
            }
            let guided = try await analyzeGuided(encoder, url: url, stillAllowed: stillAllowed)
            return ManualSample(vectors: guided.vectors, speech: guided.speech, needsReview: false, reviewReason: nil)
        } catch let issue as SampleIssue {
            try Task.checkCancellation()
            guard await stillAllowed() else { throw CancellationError() }
            let duration = try await encoder.open(url, version: audioVersion)
            let limit = end.map { min($0, start + 8_000) } ?? min(duration, guidedLimitSeconds * 1000)
            guard start >= 0, limit <= duration + 80, min(limit, duration) - start >= 2_000 else { throw SampleIssue.tooShort }
            var audio: [Float] = []
            for cursor in stride(from: start, to: min(limit, duration), by: 8_000) {
                try Task.checkCancellation()
                guard await stillAllowed() else { throw CancellationError() }
                audio += try await encoder.read(url, version: audioVersion, start: cursor, end: min(cursor + 8_000, limit, duration))
            }
            let vector = try await encoder.encode(audio, guidedEnrollment: end == nil)
            let quality = max(0.1, VoiceprintAudio.quality(audio) ?? 0.1)
            return ManualSample(vectors: [(vector, quality)], speech: end == nil ? audio : nil, needsReview: true, reviewReason: issue.rawValue)
        }
    }

    static func analyzeForMatching(_ encoder: VoiceprintEncoder, url: URL, start: Int, end: Int,
                                   audioVersion: String = "") async throws -> [VoiceprintWindow] {
        try Task.checkCancellation()
        // Untimed cloud text can cover an entire request with several speakers.
        // Settle an oversized row as unknown without repeatedly opening audio.
        if start >= 0, end >= start, end - start > maximumSentenceMs { throw SampleIssue.tooLong }
        let range = try await validatedRange(encoder, url: url, start: start, end: end, audioVersion: audioVersion)
        var audio: [Float] = []
        audio.reserveCapacity(range.count * 16)
        for cursor in stride(from: range.lowerBound, to: range.upperBound, by: 8_000) {
            try Task.checkCancellation()
            try VoiceprintRuntimeBudget.checkMemory()
            audio += try await encoder.read(url, version: audioVersion, start: cursor, end: min(cursor + 8_000, range.upperBound))
        }
        var vectors: [VoiceprintWindow] = []
        for window in VoiceprintAudio.matchingWindows(audio) {
            try Task.checkCancellation()
            let (vector, quality) = try await analyzeWindow(encoder, audio: Array(audio[window]), checkOverlap: true)
            let span = (start + window.lowerBound / 16)..<(start + window.upperBound / 16)
            vectors.append(.init(vector: vector, quality: quality, range: span))
        }
        guard !vectors.isEmpty else { throw SampleIssue.unclear }
        return vectors
    }

    /// The cross-sentence check uses one continuous excerpt per utterance.
    /// Quality and overlap still apply, while agreement is checked across utterances.
    static func analyzeSelfProbe(_ encoder: VoiceprintEncoder, url: URL,
                                 sentence: VoiceprintSentence) async throws -> VoiceprintWindow {
        try Task.checkCancellation()
        try VoiceprintRuntimeBudget.checkMemory()
        let range = try await validatedRange(encoder, url: url, start: sentence.start, end: sentence.end,
                                             audioVersion: sentence.audioVersion)
        let start = max(range.lowerBound, VoiceprintSelfCheck.midpoint(sentence) - 3_000)
        let audio = try await encoder.read(url, version: sentence.audioVersion, start: start, end: min(start + 6_000, range.upperBound))
        guard let window = VoiceprintAudio.matchingWindows(audio).max(by: { $0.count < $1.count }) else {
            throw SampleIssue.unclear
        }
        let clip = Array(audio[window])
        guard let quality = VoiceprintAudio.quality(clip, minimumVoicedFraction: 0.60) else { throw SampleIssue.unclear }
        if try await encoder.hasOverlap(clip) { throw SampleIssue.overlapping }
        let span = (start + window.lowerBound / 16)..<(start + window.upperBound / 16)
        return VoiceprintWindow(vector: try await encoder.encode(clip), quality: quality, range: span)
    }

    private static func validatedRange(_ encoder: VoiceprintEncoder, url: URL, start: Int, end: Int,
                                       audioVersion: String) async throws -> Range<Int> {
        guard start >= 0, end >= start, end - start <= maximumSentenceMs else { throw VoiceprintError.audio }
        guard end - start >= 2_000 else { throw SampleIssue.tooShort }
        let duration = try await encoder.open(url, version: audioVersion)
        guard end <= duration + 80 else { throw VoiceprintError.audio }
        let last = min(end, duration)
        guard last - start >= 2_000 else { throw SampleIssue.tooShort }
        return start..<last
    }

    static func analyze(_ encoder: VoiceprintEncoder, url: URL, start: Int, end: Int, audioVersion: String = "", checkOverlap: Bool = true,
                        stillAllowed: (@MainActor @Sendable () -> Bool)? = nil) async throws -> [([Float], Float)] {
        try Task.checkCancellation()
        if let stillAllowed, !(await stillAllowed()) { throw CancellationError() }
        let last = try await validatedRange(encoder, url: url, start: start, end: end, audioVersion: audioVersion).upperBound
        var ranges: [(Int, Int)] = []
        if last-start <= 8_000 { ranges = [(start,last)] }
        else {
            let windows = (last-start+5_999)/6_000
            for i in 0..<windows {
                let s = start + (last-start)*i/windows
                ranges.append((s, start + (last-start)*(i+1)/windows))
            }
        }
        var values: [([Float], Float)] = []
        for (start,end) in ranges {
            try Task.checkCancellation()
            if let stillAllowed, !(await stillAllowed()) { throw CancellationError() }
            try VoiceprintRuntimeBudget.checkMemory()
            let audio = try await encoder.read(url, version: audioVersion, start: start, end: end)
            values.append(try await analyzeWindow(encoder, audio: audio, checkOverlap: checkOverlap))
        }
        guard !values.isEmpty else { throw VoiceprintError.quality }
        return values
    }

    private static func analyzeWindow(_ encoder: VoiceprintEncoder, audio: [Float],
                                      checkOverlap: Bool) async throws -> ([Float], Float) {
        guard let quality = VoiceprintAudio.quality(audio) else { throw SampleIssue.unclear }
        if checkOverlap, try await encoder.hasOverlap(audio) { throw SampleIssue.overlapping }
        // Check both halves independently. An energy gate alone cannot detect a speaker change.
        if audio.count >= 64_000 {
            let middle = audio.count / 2
            let left = Array(audio[..<middle]), right = Array(audio[middle...])
            guard VoiceprintAudio.quality(left) != nil, VoiceprintAudio.quality(right) != nil else {
                throw SampleIssue.unclear
            }
            guard try await VoiceprintVector.cosine(encoder.encode(left), encoder.encode(right)) >= 0.73 else {
                throw SampleIssue.inconsistent
            }
        }
        return (try await encoder.encode(audio), quality)
    }
}
