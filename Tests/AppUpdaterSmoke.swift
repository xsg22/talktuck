import Foundation

@main struct AppUpdaterSmoke {
    private static func sha(_ text: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("updater-smoke-\(UUID().uuidString)")
        try Data(text.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try UpdateFileOperations.sha256Hex(of: url)
    }

    @MainActor static func main() throws {
        // SHA-256 向量与安全路径。
        let abcHash = try sha("abc")
        precondition(abcHash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let safeComponents = try UpdateFileOperations.safeRelativeComponents("Contents/MacOS/TalkTuckApp")
        precondition(safeComponents.count == 3)
        for bad in ["", "/etc/passwd", "../escape", "Contents/../../escape", "Contents\\x", "Contents/_CodeSignature/CodeResources", "_CodeSignature/x", "Contents//x", "./Contents"] {
            do {
                _ = try UpdateFileOperations.safeRelativeComponents(bad)
                preconditionFailure("accepted unsafe path: \(bad)")
            } catch {}
        }

        // 更新模式选择：同一基准的增量优先；基准不符或增量不比全量小就退回全量；信息不全则走旧入口。
        let page = URL(string: "https://github.com/xsg22/talktuck/releases/tag/v2.6.1-preview.2147")!
        let download = URL(string: "https://github.com/xsg22/talktuck/releases/download/v2.6.1-preview.2147/TalkTuck-2.6.1-arm64.pkg")!
        let deltaURL = URL(string: "https://github.com/xsg22/talktuck/releases/download/v2.6.1-preview.2147/TalkTuck-2.6.1-delta-2146.zip")!
        let fullURL = URL(string: "https://github.com/xsg22/talktuck/releases/download/v2.6.1-preview.2147/TalkTuck-2.6.1-arm64.dmg")!
        let hash = String(repeating: "a", count: 64)
        let delta = UpdateChecker.AvailableRelease.Delta(fromBuild: 2146, package: .init(url: deltaURL, size: 8_000_000, sha256: hash))
        let full = UpdateChecker.AvailableRelease.Package(url: fullURL, size: 190_000_000, sha256: hash)
        // 同一份更新载荷可以同时带国内 CDN 与海外 GitHub 候选，url 是排序后的第一个地址。
        let cnURL = URL(string: "https://dl.talktuck.tech/releases/v2.6.1-preview.2147/TalkTuck-2.6.1-delta-2146.zip")!
        let multi = UpdateChecker.AvailableRelease.Package(urls: [cnURL, deltaURL], size: 8_000_000, sha256: hash)
        precondition(multi.url == cnURL && multi.urls == [cnURL, deltaURL])
        precondition(multi.size == delta.package.size && multi.sha256 == delta.package.sha256)
        let withBoth = UpdateChecker.AvailableRelease(version: "2.6.1", build: 2147, tag: "v2.6.1-preview.2147", pageURL: page, downloadURL: download, delta: delta, full: full)
        precondition(AppUpdater.preferredMode(for: withBoth, currentBuild: 2146) == .delta)
        precondition(AppUpdater.preferredMode(for: withBoth, currentBuild: 2145) == .full)
        let oversized = UpdateChecker.AvailableRelease(version: "2.6.1", build: 2147, tag: "v2.6.1-preview.2147", pageURL: page, downloadURL: download,
                                                       delta: .init(fromBuild: 2146, package: .init(url: deltaURL, size: 200_000_000, sha256: hash)), full: full)
        precondition(AppUpdater.preferredMode(for: oversized, currentBuild: 2146) == .full)
        let deltaOnly = UpdateChecker.AvailableRelease(version: "2.6.1", build: 2147, tag: "v2.6.1-preview.2147", pageURL: page, downloadURL: download, delta: delta, full: nil)
        precondition(AppUpdater.preferredMode(for: deltaOnly, currentBuild: 2146) == .delta)
        let legacy = UpdateChecker.AvailableRelease(version: "2.6.1", build: 2147, tag: "v2.6.1-preview.2147", pageURL: page, downloadURL: download)
        precondition(AppUpdater.preferredMode(for: legacy, currentBuild: 2146) == nil)
        precondition(legacy.delta == nil && legacy.full == nil)

        // 增量清单应用：覆盖文件、修改权限、符号链接与删除，保留未变化文件。
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("updater-smoke-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("TalkTuck.app", isDirectory: true)
        let extracted = root.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: app.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        try Data("old-main".utf8).write(to: app.appendingPathComponent("Contents/MacOS/TalkTuckApp"))
        try Data("keep".utf8).write(to: app.appendingPathComponent("Contents/Resources/keep.txt"))
        try Data("remove".utf8).write(to: app.appendingPathComponent("Contents/Resources/old.txt"))
        let newMain = "new-main-binary"
        let newMainHash = try sha(newMain)
        let newMainPath = extracted.appendingPathComponent("files/Contents/MacOS/TalkTuckApp")
        try fm.createDirectory(at: newMainPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(newMain.utf8).write(to: newMainPath)
        let manifestJSON = """
        {"schema":1,"fromVersion":"2.6.0","fromBuild":2146,"toVersion":"2.6.1","toBuild":2147,
         "files":[
           {"type":"file","path":"Contents/MacOS/TalkTuckApp","size":\(newMain.utf8.count),"sha256":"\(newMainHash)","mode":493},
           {"type":"symlink","path":"Contents/Resources/liblinks.dylib","target":"libnew.dylib"}
         ],
         "removed":["Contents/Resources/old.txt"]}
        """
        let manifest = try JSONDecoder().decode(UpdateDeltaManifest.self, from: Data(manifestJSON.utf8))
        try UpdateFileOperations.applyDelta(manifest, extracted: extracted, to: app, expectedBuild: 2147, currentBuild: 2146)
        let mainAttributes = try fm.attributesOfItem(atPath: app.appendingPathComponent("Contents/MacOS/TalkTuckApp").path)
        precondition((mainAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o755)
        let appliedMain = try String(contentsOf: app.appendingPathComponent("Contents/MacOS/TalkTuckApp"), encoding: .utf8)
        precondition(appliedMain == newMain)
        let linkTarget = try fm.destinationOfSymbolicLink(atPath: app.appendingPathComponent("Contents/Resources/liblinks.dylib").path)
        precondition(linkTarget == "libnew.dylib")
        precondition(!fm.fileExists(atPath: app.appendingPathComponent("Contents/Resources/old.txt").path))
        let kept = try String(contentsOf: app.appendingPathComponent("Contents/Resources/keep.txt"), encoding: .utf8)
        precondition(kept == "keep")

        // 基准构建号不一致必须拒绝。
        do {
            try UpdateFileOperations.applyDelta(manifest, extracted: extracted, to: app, expectedBuild: 2147, currentBuild: 2145)
            preconditionFailure("accepted mismatched base build")
        } catch {}

        // 文件哈希不一致必须拒绝，且不得覆盖原文件。
        try Data(newMain.utf8).write(to: newMainPath)
        let tampered = """
        {"schema":1,"fromBuild":2146,"toBuild":2147,
         "files":[{"type":"file","path":"Contents/MacOS/TalkTuckApp","size":\(newMain.utf8.count),"sha256":"\(String(repeating: "0", count: 64))","mode":493}],
         "removed":[]}
        """
        let tamperedManifest = try JSONDecoder().decode(UpdateDeltaManifest.self, from: Data(tampered.utf8))
        do {
            try UpdateFileOperations.applyDelta(tamperedManifest, extracted: extracted, to: app, expectedBuild: 2147, currentBuild: 2146)
            preconditionFailure("accepted tampered file")
        } catch {}
        let afterTamper = try String(contentsOf: app.appendingPathComponent("Contents/MacOS/TalkTuckApp"), encoding: .utf8)
        precondition(afterTamper == newMain)

        // 路径越界与代码签名目录必须拒绝。
        let xHash = try sha("x")
        let escaped = """
        {"schema":1,"fromBuild":2146,"toBuild":2147,
         "files":[{"type":"file","path":"../escaped.txt","size":1,"sha256":"\(xHash)","mode":420}],
         "removed":[]}
        """
        let escapeManifest = try JSONDecoder().decode(UpdateDeltaManifest.self, from: Data(escaped.utf8))
        do {
            try UpdateFileOperations.applyDelta(escapeManifest, extracted: extracted, to: app, expectedBuild: 2147, currentBuild: 2146)
            preconditionFailure("accepted traversal path")
        } catch {}
        precondition(!fm.fileExists(atPath: root.appendingPathComponent("escaped.txt").path))

        print("PASS: update mode selection, delta manifest apply, hash and path safety")
    }
}
