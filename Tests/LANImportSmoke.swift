import Foundation
import AVFoundation

@main struct LANImportSmoke {
    @MainActor static func main() async throws {
        guard let path = ProcessInfo.processInfo.environment["LAN_SYNC_TEST_ROOT"] else { fatalError("explicit test root required") }
        let root = URL(fileURLWithPath: path).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let audio = root.appendingPathComponent("synthetic.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
        samples.frameLength = 16_000
        for i in 0..<16_000 { samples.floatChannelData![0][i] = Float(sin(Double(i) * 2 * .pi * 440 / 16_000)) * 0.1 }
        do { let writer = try AVAudioFile(forWriting: audio, settings: format.settings); try writer.write(from: samples) }
        let hash = try LANSyncIntegrity.digest(audio)
        let part = LANSyncFile(components: ["audio.wav"], byteCount: hash.byteCount, sha256: hash.sha256)
        let id = UUID(), paragraphID = UUID(), date = Date()
        func value(title: String, text: String) -> LANSyncRecord {
            LANSyncRecord(schemaVersion: 1, id: id, title: title, createdAt: date, durationMs: 100,
                language: "zh", paragraphs: [LANSyncParagraph(id: paragraphID, text: text, startMs: 0, endMs: 100, speaker: nil)],
                summary: "summary", audio: [part], entryPoint: ["audio.wav"])
        }
        let library = try MeetingLibrary(root: root.appendingPathComponent("library"), publishAgentDataOnInit: false)
        let importer = MacLANSyncImporter(library: library)
        let first = value(title: "phone title", text: "first")
        let beforeImport = try await importer.canReuseAudio(first)
        precondition(!beforeImport)
        try await importer.install(first, files: [audio])
        let afterImport = try await importer.canReuseAudio(first)
        precondition(afterImport)
        var local = try library.load(id)
        precondition(local.text == "first" && local.title == "phone title")
        local.title = "Mac edited title"; _ = try library.save(local)
        try await importer.install(value(title: "new phone title", text: "updated"), files: [])
        local = try library.load(id)
        precondition(local.title == "Mac edited title" && local.text == "updated")
        try await importer.install(value(title: "new phone title", text: "updated"), files: [audio])
        let listed = try library.list()
        precondition(listed.count == 1)
        local.text = "Mac edited text"; _ = try library.save(local)
        try await importer.install(value(title: "third phone title", text: "third phone text"), files: [])
        local = try library.load(id)
        precondition(local.title == "Mac edited title" && local.text == "Mac edited text")
        let storedAudio = try library.audioURLs(for: local)[0]
        try Data("corrupt".utf8).write(to: storedAudio)
        let canReuseCorrupt = try await importer.canReuseAudio(first)
        precondition(!canReuseCorrupt)
        do { try await importer.install(first, files: []); fatalError("corrupt original was reused") } catch { }
        try FileManager.default.removeItem(at: storedAudio)
        try FileManager.default.copyItem(at: audio, to: storedAudio)
        let statusID = UUID()
        var waiting = LANSyncRecord(schemaVersion: 1, id: statusID, title: "waiting", createdAt: date, durationMs: 100,
            language: "zh", paragraphs: [], summary: nil, audio: [part], entryPoint: ["audio.wav"])
        waiting.transcriptOrigin = "notGenerated"; waiting.transcriptionState = "queued"
        try await importer.install(waiting, files: [audio])
        let waitingLocal = try library.load(statusID)
        precondition(waitingLocal.status == .recorded && waitingLocal.lanTranscriptionLabel == "手机等待转录")
        var ready = LANSyncRecord(schemaVersion: 1, id: statusID, title: "waiting", createdAt: date, durationMs: 100,
            language: "zh", paragraphs: [LANSyncParagraph(text: "ready", startMs: 0, endMs: 100, speaker: nil)], summary: nil, audio: [part], entryPoint: ["audio.wav"])
        ready.transcriptionState = "ready"
        try await importer.install(ready, files: [])
        let readyLocal = try library.load(statusID)
        precondition(readyLocal.status == .completed && readyLocal.text == "ready" && readyLocal.lanTranscriptionLabel == "手机转录已完成")
        let bad = root.appendingPathComponent("bad.wav")
        try Data("not audio".utf8).write(to: bad)
        let badHash = try LANSyncIntegrity.digest(bad)
        let badPart = LANSyncFile(components: ["audio.wav"], byteCount: badHash.byteCount, sha256: badHash.sha256)
        let badRecord = LANSyncRecord(schemaVersion: 1, id: UUID(), title: "bad", createdAt: date, durationMs: 100,
            language: "zh", paragraphs: [], summary: nil, audio: [badPart], entryPoint: ["audio.wav"])
        do { try await importer.install(badRecord, files: [bad]); fatalError("unplayable audio accepted") } catch { }
        let remaining = try FileManager.default.contentsOfDirectory(atPath: library.directory(for: id).deletingLastPathComponent().path)
        precondition(!remaining.contains { $0.hasPrefix(".lan-") })
        let multiID = UUID()
        let partA = LANSyncFile(components: ["part-00000.wav"], byteCount: hash.byteCount, sha256: hash.sha256, timelineStartMs: 0, durationMs: 1000)
        let partB = LANSyncFile(components: ["part-00001.wav"], byteCount: hash.byteCount, sha256: hash.sha256, timelineStartMs: 1500, durationMs: 1000)
        let one = LANSyncSpeaker(id: UUID(), name: "A"), two = LANSyncSpeaker(id: UUID(), name: "B")
        let multi = LANSyncRecord(schemaVersion: 1, id: multiID, title: "Multipart", createdAt: date, durationMs: 2500,
            language: "zh", paragraphs: [LANSyncParagraph(text: "second", startMs: 1600, endMs: 1800, speaker: nil, separator: " ", speakers: [one, two])],
            summary: nil, audio: [partA, partB], entryPoint: partA.components)
        try await importer.install(multi, files: [audio, audio])
        let multiRecord = try library.load(multiID)
        precondition(multiRecord.audioFiles.count == 2 && multiRecord.transcriptParagraphs.first?.audioFile == multiRecord.audioFiles[1])
        precondition(abs((multiRecord.transcriptParagraphs.first?.localStart ?? -1) - 0.1) < 0.0001)
        precondition(multiRecord.text == " second" && multiRecord.transcriptParagraphs.first?.speakerIDs == [one.id.uuidString, two.id.uuidString])
        try Data("tampered".utf8).write(to: audio)
        do { try await importer.install(first, files: [audio]); fatalError("tampered audio accepted") } catch { }
        let final = try library.load(id)
        precondition(final.title == "Mac edited title")

        let segmentedID = UUID(), segmentURL = root.appendingPathComponent("segment.m4a")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000]
        do { let writer = try AVAudioFile(forWriting: segmentURL, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false); try writer.write(from: samples) }
        let decodedAudio = try AVAudioFile(forReading: segmentURL)
        let segmentHash = try LANSyncIntegrity.digest(segmentURL)
        let segment = BalancedAudioSegment(recordingID: segmentedID, streamID: "watch", index: 0, startFrame: 0,
            validFrames: decodedAudio.length, byteCount: segmentHash.byteCount, sha256: segmentHash.sha256)
        let manifest = BalancedRecordingManifest(recordingID: segmentedID, streams: [BalancedAudioStream(streamID: "watch", startFrame: 0, segments: [segment])])
        let manifestURL = root.appendingPathComponent("final.manifest.json")
        try manifest.canonicalData().write(to: manifestURL)
        let manifestHash = try LANSyncIntegrity.digest(manifestURL)
        let manifestPart = LANSyncFile(components: ["final.manifest.json"], byteCount: manifestHash.byteCount, sha256: manifestHash.sha256)
        let segmentPart = LANSyncFile(components: ["watch", "00000000.m4a"], byteCount: segmentHash.byteCount, sha256: segmentHash.sha256)
        var segmented = LANSyncRecord(schemaVersion: 1, id: segmentedID, title: "Watch fixture", createdAt: date,
            durationMs: 1000, language: "zh", paragraphs: [], summary: nil,
            audio: [manifestPart, segmentPart], entryPoint: ["final.manifest.json"])
        segmented.source = "watch"; segmented.transcriptOrigin = "notGenerated"
        try await importer.install(segmented, files: [manifestURL, segmentURL])
        let segmentedRecord = try library.load(segmentedID)
        precondition(segmentedRecord.source == .watch && segmentedRecord.transcriptOrigin == .notGenerated)
        let canReuseWatch = try await importer.canReuseAudio(segmented)
        precondition(canReuseWatch)
        segmented.transcriptionState = "queued"
        try await importer.install(segmented, files: [])
        let updatedWatch = try library.load(segmentedID)
        precondition(updatedWatch.lanTranscriptionState == "queued")
        let manifestOnMac = try library.audioURLs(for: segmentedRecord)[0]
        let reader = try CanonicalAudioReader(manifestURL: manifestOnMac)
        let window = try reader.read(startFrame: 0, count: 100)
        precondition(window.frameLength == 100)

        // AI 总结（摘要文本 + 模型来源 + 信息图 + 脑图）随 LAN 同步一起送达，并在手机重新总结后更新；Mac 端只读采用。
        // 上面的 audio 已被故意篡改，这里另写一份完好音频给总结同步用。
        let summaryAudio = root.appendingPathComponent("summary.wav")
        do { let writer = try AVAudioFile(forWriting: summaryAudio, settings: format.settings); try writer.write(from: samples) }
        let summaryHash = try LANSyncIntegrity.digest(summaryAudio)
        let summaryPart = LANSyncFile(components: ["audio.wav"], byteCount: summaryHash.byteCount, sha256: summaryHash.sha256)
        let summaryID = UUID()
        func summaryRecord(title: String, revised: Bool) -> LANSyncRecord {
            var record = LANSyncRecord(schemaVersion: 1, id: summaryID, title: title, createdAt: date, durationMs: 100,
                language: "zh", paragraphs: [LANSyncParagraph(id: paragraphID, text: "first", startMs: 0, endMs: 100, speaker: nil)],
                summary: "plain summary", audio: [summaryPart], entryPoint: ["audio.wav"])
            record.summaryInfo = LANSyncSummaryInfo(model: "deepseek-flash", source: "direct", format: "html")
            record.visualSummary = VisualSummary(template: .brief, title: revised ? "Revised title" : "Summary title",
                meta: "meta", coverLead: "lead", lead: "lead",
                stats: [VisualStat(id: 0, value: "80%", label: "完成度", note: "下周测试")],
                coverLines: ["line"],
                sections: [VisualSection(id: 0, kind: .checks, title: "行动项",
                    items: [VisualItem(id: 0, title: "行动", text: "执行", meta: nil, detail: nil)])],
                mind: ImageMind(root: "主题", branches: [("分支", ["要点"])]),
                source: "direct", transcriptHash: "hash", model: "deepseek-flash", createdAt: date)
            record.mindMap = RecordingMindMap(source: "generated", snapshotID: UUID(), transcriptHash: "hash",
                branches: [.init(topic: "分支", takeaway: "要点", facts: ["事实"])])
            return record
        }
        let firstSummary = summaryRecord(title: "AI 总结同步", revised: false)
        try firstSummary.validate()
        try await importer.install(firstSummary, files: [summaryAudio])
        var summaryLocal = try library.load(summaryID)
        precondition(summaryLocal.visualSummary?.title == "Summary title")
        precondition(summaryLocal.visualSummary?.sections.first?.items.first?.text == "执行")
        precondition(summaryLocal.mindMap?.branches.first?.facts == ["事实"])
        precondition(summaryLocal.summaryModel == "deepseek-flash" && summaryLocal.summarySource == "direct" && summaryLocal.summaryFormat == "html")
        try await importer.install(summaryRecord(title: "AI 总结同步", revised: true), files: [])
        summaryLocal = try library.load(summaryID)
        precondition(summaryLocal.visualSummary?.title == "Revised title")
        // 超过 2MB 的信息图/脑图必须被拒绝，且不覆盖本地记录。
        var oversized = summaryRecord(title: "AI 总结同步", revised: false)
        oversized.visualSummary?.title = String(repeating: "很长的标题", count: 200_000)
        do { try await importer.install(oversized, files: []); fatalError("oversized visual summary accepted") } catch { }
        let afterOversized = try library.load(summaryID)
        precondition(afterOversized.visualSummary?.title == "Revised title")
        // 旧客户端（不带 summaryInfo / visualSummary / mindMap）仍然可以通过校验并导入。
        var legacy = value(title: "legacy summary", text: "plain")
        legacy.summaryInfo = nil; legacy.visualSummary = nil; legacy.mindMap = nil
        try legacy.validate()
        // 重点标记与照片随 LAN 同步送达：照片按校验字节落到 Photos/，事件写入记录并随手机更新合并。
        let mediaID = UUID()
        let photoURL = root.appendingPathComponent("photo1.jpg")
        let photoBytes = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 & 0xff) })
        try photoBytes.write(to: photoURL)
        let photoHash = try LANSyncIntegrity.digest(photoURL)
        let photoPart = LANSyncFile(components: ["photo-" + UUID().uuidString.lowercased() + ".jpg"], byteCount: photoHash.byteCount, sha256: photoHash.sha256)
        let highlightEvent = LANSyncEvent(id: UUID(), kind: "highlight", timeMs: 40)
        let photoEvent = LANSyncEvent(id: UUID(), kind: "photo", timeMs: 80, photo: photoPart)
        func mediaRecord(_ events: [LANSyncEvent]) -> LANSyncRecord {
            var record = LANSyncRecord(schemaVersion: 1, id: mediaID, title: "Media", createdAt: date, durationMs: 100,
                language: "zh", paragraphs: [LANSyncParagraph(text: "media text", startMs: 0, endMs: 100, speaker: nil)],
                summary: "plain summary", audio: [summaryPart], entryPoint: ["audio.wav"])
            record.events = events
            return record
        }
        let withMedia = mediaRecord([highlightEvent, photoEvent])
        try withMedia.validate()
        try await importer.install(withMedia, files: [summaryAudio, photoURL])
        var mediaLocal = try library.load(mediaID)
        precondition(mediaLocal.recordingEvents.count == 2 && mediaLocal.recordingEvents.contains { $0.kind == .highlight && $0.timeMs == 40 })
        guard let storedPhotoEvent = mediaLocal.recordingEvents.first(where: { $0.kind == .photo && $0.timeMs == 80 }),
              let storedPhotoURL = try? library.recordingEventPhotoURL(storedPhotoEvent, meeting: mediaID) else { fatalError("photo event missing") }
        let storedPhotoBytes = try Data(contentsOf: storedPhotoURL)
        precondition(storedPhotoBytes == photoBytes)
        precondition(mediaLocal.audioRemoved == false)
        let mediaReusable = try await importer.canReuseAudio(withMedia)
        precondition(mediaReusable)
        // 手机只新增一个重点标记（无新文件）时，metadata-only 更新即可合并。
        let extraHighlight = LANSyncEvent(id: UUID(), kind: "highlight", timeMs: 60)
        let highlighted = mediaRecord([highlightEvent, photoEvent, extraHighlight])
        let highlightReusable = try await importer.canReuseAudio(highlighted)
        precondition(highlightReusable)
        try await importer.install(highlighted, files: [])
        mediaLocal = try library.load(mediaID)
        precondition(mediaLocal.recordingEvents.filter { $0.kind == .highlight }.map(\.timeMs).sorted() == [40, 60])
        // 手机又拍了一张照片：不能复用音频，必须连同新照片一起重发。
        let photo2URL = root.appendingPathComponent("photo2.jpg")
        let photo2Bytes = Data(photoBytes.reversed())
        try photo2Bytes.write(to: photo2URL)
        let photo2Hash = try LANSyncIntegrity.digest(photo2URL)
        let photo2Part = LANSyncFile(components: ["photo-" + UUID().uuidString.lowercased() + ".jpg"], byteCount: photo2Hash.byteCount, sha256: photo2Hash.sha256)
        let photo2Event = LANSyncEvent(id: UUID(), kind: "photo", timeMs: 90, photo: photo2Part)
        let withSecondPhoto = mediaRecord([highlightEvent, photoEvent, extraHighlight, photo2Event])
        let secondPhotoReusable = try await importer.canReuseAudio(withSecondPhoto)
        precondition(secondPhotoReusable == false)
        try await importer.install(withSecondPhoto, files: [summaryAudio, photoURL, photo2URL])
        mediaLocal = try library.load(mediaID)
        precondition(mediaLocal.recordingEvents.count == 4 && mediaLocal.audioFiles.count == 1)
        guard let secondPhotoEvent = mediaLocal.recordingEvents.first(where: { $0.timeMs == 90 && $0.kind == .photo }),
              let secondPhotoURL = try? library.recordingEventPhotoURL(secondPhotoEvent, meeting: mediaID) else { fatalError("second photo missing") }
        let secondStoredPhotoBytes = try Data(contentsOf: secondPhotoURL)
        precondition(secondStoredPhotoBytes == photo2Bytes)
        let secondPhotoReusableNow = try await importer.canReuseAudio(withSecondPhoto)
        precondition(secondPhotoReusableNow)

        // 手机删掉原音后只剩文字、重点与照片：audioRemoved 记录首次同步不带音频，Mac 仍保留文字与标记。
        let removedID = UUID()
        let removedPhotoURL = root.appendingPathComponent("removed-photo.jpg")
        try Data("removed-photo-bytes".utf8).write(to: removedPhotoURL)
        let removedPhotoHash = try LANSyncIntegrity.digest(removedPhotoURL)
        let removedPhotoPart = LANSyncFile(components: ["photo-removed.jpg"], byteCount: removedPhotoHash.byteCount, sha256: removedPhotoHash.sha256)
        var removedRecord = LANSyncRecord(schemaVersion: 1, id: removedID, title: "音频已删除", createdAt: date, durationMs: 100,
            language: "zh", paragraphs: [LANSyncParagraph(text: "去掉音频保留文字", startMs: 0, endMs: 100, speaker: nil)],
            summary: "summary", audio: [], entryPoint: [])
        removedRecord.audioRemoved = true
        removedRecord.events = [LANSyncEvent(kind: "highlight", timeMs: 30), LANSyncEvent(kind: "photo", timeMs: 70, photo: removedPhotoPart)]
        try removedRecord.validate()
        try await importer.install(removedRecord, files: [removedPhotoURL])
        var removedLocal = try library.load(removedID)
        precondition(removedLocal.audioRemoved && removedLocal.audioFiles.isEmpty)
        precondition(removedLocal.text == "去掉音频保留文字" && removedLocal.status == .completed)
        precondition(removedLocal.recordingEvents.count == 2)
        let removedReusable = try await importer.canReuseAudio(removedRecord)
        precondition(removedReusable)
        removedRecord.events = (removedRecord.events ?? []) + [LANSyncEvent(kind: "highlight", timeMs: 55)]
        try await importer.install(removedRecord, files: [])
        removedLocal = try library.load(removedID)
        precondition(removedLocal.recordingEvents.count == 3)

        // 从「有音频」变成「手机已删除音频」：Mac 保留自己的音频，不报冲突，并合并新重点。
        let lateRemovedID = UUID()
        func lateRecord(audio: [LANSyncFile], entry: [String], removed: Bool?, events: [LANSyncEvent]?) -> LANSyncRecord {
            var record = LANSyncRecord(schemaVersion: 1, id: lateRemovedID, title: "后来删除", createdAt: date, durationMs: 100,
                language: "zh", paragraphs: [LANSyncParagraph(text: "原音后来删除", startMs: 0, endMs: 100, speaker: nil)],
                summary: nil, audio: audio, entryPoint: entry)
            record.audioRemoved = removed
            record.events = events
            return record
        }
        let beforeRemove = lateRecord(audio: [summaryPart], entry: ["audio.wav"], removed: nil, events: nil)
        try await importer.install(beforeRemove, files: [summaryAudio])
        let afterRemoval = lateRecord(audio: [], entry: [], removed: true, events: [LANSyncEvent(kind: "highlight", timeMs: 20)])
        try await importer.install(afterRemoval, files: [])
        let kept = try library.load(lateRemovedID)
        precondition(kept.audioFiles.count == 1 && !kept.audioRemoved)
        precondition(kept.recordingEvents.count == 1 && kept.recordingEvents[0].timeMs == 20)
        let keptReusable = try await importer.canReuseAudio(afterRemoval)
        precondition(keptReusable)

        // 合同校验：空音频但没有 audioRemoved、照片事件缺文件、超 16MB 照片和重复事件 id 都必须拒绝。
        let invalidEmpty = lateRecord(audio: [], entry: [], removed: nil, events: nil)
        do { try invalidEmpty.validate(); fatalError("empty audio without audioRemoved accepted") } catch { }
        var missingPhoto = LANSyncRecord(schemaVersion: 1, id: UUID(), title: "x", createdAt: date, durationMs: 1, language: "zh", paragraphs: [], summary: nil, audio: [part], entryPoint: ["audio.wav"])
        missingPhoto.events = [LANSyncEvent(kind: "photo", timeMs: 0)]
        do { try missingPhoto.validate(); fatalError("photo event without file accepted") } catch { }
        var hugePhoto = missingPhoto
        hugePhoto.events = [LANSyncEvent(kind: "photo", timeMs: 0, photo: LANSyncFile(components: ["photo-huge.jpg"], byteCount: 16 * 1024 * 1024 + 1, sha256: photoHash.sha256))]
        do { try hugePhoto.validate(); fatalError("oversized photo accepted") } catch { }
        let duplicate = LANSyncEvent(kind: "highlight", timeMs: 10)
        let duplicateEvents = lateRecord(audio: [summaryPart], entry: ["audio.wav"], removed: nil, events: [duplicate, duplicate])
        do { try duplicateEvents.validate(); fatalError("duplicate event ids accepted") } catch { }
        try beforeRemove.validate()

        // 「同步内容」选项：关闭 AI 总结与重点/照片时，写入前丢弃对应字段与照片文件，原音与文字保留。
        let suiteName = "lan-sync-preference-test-" + UUID().uuidString
        let suiteDefaults = UserDefaults(suiteName: suiteName)!
        defer { suiteDefaults.removePersistentDomain(forName: suiteName) }
        let preferences = LANSyncPreferences(defaults: suiteDefaults)
        precondition(preferences.receiveEnabled && preferences.receiveRecordings && preferences.receiveSummaries && preferences.receiveHighlightsAndPhotos && preferences.receiveDailyReviews && preferences.receiveVoiceprints)
        preferences.receiveRecordings = false
        preferences.receiveSummaries = false
        preferences.receiveHighlightsAndPhotos = false
        preferences.receiveDailyReviews = false
        let filteredMedia = preferences.filtered(withMedia, files: [summaryAudio, photoURL])
        precondition(filteredMedia.record.summary == nil && filteredMedia.record.summaryInfo == nil && filteredMedia.record.visualSummary == nil && filteredMedia.record.mindMap == nil)
        precondition(filteredMedia.record.events == nil && filteredMedia.files.count == 1 && filteredMedia.files[0] == summaryAudio)
        try filteredMedia.record.validate()
        // 关闭照片后，即使本机没有照片文件，原音仍可复用，不会每次重传音频。
        let contentReusable = try await importer.canReuseAudio(preferences.filtered(withMedia))
        precondition(contentReusable)
        let contentID = UUID()
        var contentOnly = LANSyncRecord(schemaVersion: 1, id: contentID, title: "同步内容筛选", createdAt: date, durationMs: 100,
            language: "zh", paragraphs: [LANSyncParagraph(text: "只保留录音与转写", startMs: 0, endMs: 100, speaker: nil)],
            summary: "plain summary", audio: [summaryPart], entryPoint: ["audio.wav"])
        contentOnly.summaryInfo = LANSyncSummaryInfo(model: "deepseek-flash", source: "direct", format: "html")
        contentOnly.events = [highlightEvent, photoEvent]
        let filteredNew = preferences.filtered(contentOnly, files: [summaryAudio, photoURL])
        precondition(filteredNew.files.count == 1 && filteredNew.record.events == nil)
        try await importer.install(filteredNew.record, files: filteredNew.files)
        let contentLocal = try library.load(contentID)
        precondition(contentLocal.text == "只保留录音与转写" && contentLocal.summary == nil && contentLocal.visualSummary == nil && contentLocal.recordingEvents.isEmpty)
        // 重新开启后再同步即可补回：照片缺失时不能复用原音，iPhone 会连同照片重发。
        preferences.receiveSummaries = true
        preferences.receiveHighlightsAndPhotos = true
        let fullAgain = preferences.filtered(contentOnly, files: [summaryAudio, photoURL])
        precondition(fullAgain.record.summary == "plain summary" && fullAgain.record.events?.count == 2 && fullAgain.files.count == 2)
        let restoredReusable = try await importer.canReuseAudio(fullAgain.record)
        precondition(restoredReusable == false)
        try await importer.install(fullAgain.record, files: fullAgain.files)
        let restoredLocal = try library.load(contentID)
        precondition(restoredLocal.summary == "plain summary" && restoredLocal.recordingEvents.count == 2)
        // 重新打开 App 时读回本机偏好。
        let reloaded = LANSyncPreferences(defaults: suiteDefaults)
        precondition(!reloaded.receiveRecordings && reloaded.receiveSummaries && reloaded.receiveHighlightsAndPhotos && !reloaded.receiveDailyReviews)

        print("LAN import checks passed")
    }
}
