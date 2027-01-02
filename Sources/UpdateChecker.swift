import Foundation
import Combine

/// Checks for a newer Mac build without sending any recording or account data.
/// Primary source is the small version feed on the product site; the public
/// GitHub release feed is only a fallback so checks still work if that fails.
@MainActor
final class UpdateChecker: ObservableObject {
    struct AvailableRelease: Equatable {
        /// 可下载并校验的更新载荷（增量包或完整 DMG），地址来自 GitHub Release 直链。
        struct Package: Equatable {
            let url: URL
            let size: Int64
            let sha256: String
        }

        /// 相对指定基准构建号的增量更新包。
        struct Delta: Equatable {
            let fromBuild: Int
            let package: Package
        }

        let version: String
        let build: Int
        let tag: String
        let pageURL: URL
        let downloadURL: URL
        let delta: Delta?
        let full: Package?

        init(version: String, build: Int, tag: String, pageURL: URL, downloadURL: URL, delta: Delta? = nil, full: Package? = nil) {
            self.version = version
            self.build = build
            self.tag = tag
            self.pageURL = pageURL
            self.downloadURL = downloadURL
            self.delta = delta
            self.full = full
        }

        var displayVersion: String { build > 0 ? "\(version)（\(build)）" : version }
    }

    enum Status: Equatable {
        case idle
        case checking
        case upToDate
        case available(AvailableRelease)
        case failed
    }

    static let shared = UpdateChecker()

    @Published private(set) var status: Status = .idle

    private let defaults: UserDefaults
    private let lastCheckKey = "TalkTuck.lastUpdateCheckAt"
    /// 启动时检查一次；应用持续打开时按此间隔自动复查。
    static let automaticCheckInterval: TimeInterval = 12 * 60 * 60
    static let feedURL = URL(string: "https://xueshengguo.com/apps/talktuck/version.json")!
    static let atomURL = URL(string: "https://github.com/xsg22/talktuck/releases.atom")!

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var available: AvailableRelease? {
        if case let .available(release) = status { return release }
        return nil
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    static var currentBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    /// Automatic check, at most once every 12 hours. Failures stay silent in the UI.
    func checkIfDue() async {
        guard status != .checking else { return }
        if let last = defaults.object(forKey: lastCheckKey) as? Date,
           Date().timeIntervalSince(last) < Self.automaticCheckInterval { return }
        await check()
    }

    /// 距离下一次按计划自动检查还有多少秒；供持续运行时的定时循环对齐上次检查时间。
    func secondsUntilNextScheduledCheck(now: Date = Date()) -> TimeInterval {
        guard let last = defaults.object(forKey: lastCheckKey) as? Date else { return 0 }
        return max(0, Self.automaticCheckInterval - now.timeIntervalSince(last))
    }

    func check(force: Bool = true) async {
        guard status != .checking else { return }
        status = .checking
        defer { defaults.set(Date(), forKey: lastCheckKey) }

        let current = (Self.versionComponents(Self.currentVersion), Self.currentBuild)
        if let release = await Self.fetchFeed(), Self.isOrderedBefore(current, release.rank) {
            status = .available(release.release)
            return
        }
        if let release = await Self.fetchLatestFromAtom(), Self.isOrderedBefore(current, release.rank) {
            status = .available(release.release)
            return
        }
        // Distinguish "checked and current" from "could not reach any source".
        status = await Self.feedReachable() ? .upToDate : .failed
    }

    // MARK: - Version feed

    private struct Feed: Decodable {
        struct Delta: Decodable {
            let fromBuild: Int
            let url: URL
            let size: Int64
            let sha256: String
        }

        struct Full: Decodable {
            let url: URL
            let size: Int64
            let sha256: String
        }

        let version: String
        let build: Int
        let tag: String
        let page: URL
        let download: URL?
        let delta: Delta?
        let full: Full?
    }

    private struct CandidatePackage {
        let fromBuild: Int?
        let url: URL
        let size: Int64
        let sha256: String

        func valid() -> CandidatePackage? {
            guard url.scheme == "https", size > 0 else { return nil }
            let hash = sha256.lowercased()
            guard hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) else { return nil }
            return CandidatePackage(fromBuild: fromBuild, url: url, size: size, sha256: hash)
        }
    }

    private static func fetchFeed() async -> Candidate? {
        guard let data = try? await request(feedURL), let feed = try? JSONDecoder().decode(Feed.self, from: data) else { return nil }
        let delta = feed.delta.flatMap { raw -> AvailableRelease.Delta? in
            guard let item = CandidatePackage(fromBuild: raw.fromBuild, url: raw.url, size: raw.size, sha256: raw.sha256).valid(),
                  let fromBuild = item.fromBuild, fromBuild > 0 else { return nil }
            return AvailableRelease.Delta(fromBuild: fromBuild, package: AvailableRelease.Package(url: item.url, size: item.size, sha256: item.sha256))
        }
        let full = feed.full.flatMap { raw -> AvailableRelease.Package? in
            guard let item = CandidatePackage(fromBuild: nil, url: raw.url, size: raw.size, sha256: raw.sha256).valid() else { return nil }
            return AvailableRelease.Package(url: item.url, size: item.size, sha256: item.sha256)
        }
        return candidate(version: feed.version, build: feed.build, tag: feed.tag, pageURL: feed.page, downloadURL: feed.download, delta: delta, full: full)
    }

    private static func feedReachable() async -> Bool {
        do { _ = try await request(feedURL); return true } catch {}
        do { _ = try await request(atomURL); return true } catch {}
        return false
    }

    private static func request(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("TalkTuck-Mac-\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    // MARK: - GitHub releases Atom fallback

    private static func fetchLatestFromAtom() async -> Candidate? {
        guard let data = try? await request(atomURL) else { return nil }
        let parser = AtomParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse() else { return nil }
        return parser.entries.compactMap { entry in
            guard let tag = entry.tag, let page = entry.page else { return nil }
            return candidate(tag: tag, pageURL: page, downloadURL: nil)
        }.max { isOrderedBefore($0.rank, $1.rank) }
    }

    final class AtomParser: NSObject, XMLParserDelegate {
        struct Entry { var title: String?; var page: URL?; var tag: String? }
        private(set) var entries: [Entry] = []
        private var current: Entry?
        private var buffer = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            buffer = ""
            switch elementName {
            case "entry": current = Entry()
            case "link":
                if current != nil, let href = attributes["href"], let url = URL(string: href), href.contains("/releases/tag/") {
                    current?.page = url
                    current?.tag = url.lastPathComponent
                }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            buffer += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            if elementName == "title", current != nil { current?.title = buffer.trimmingCharacters(in: .whitespacesAndNewlines) }
            if elementName == "entry", let entry = current {
                entries.append(entry)
                current = nil
            }
        }
    }

    // MARK: - Ranking

    struct Candidate {
        let release: AvailableRelease
        let rank: Rank
    }

    typealias Rank = (version: [Int], build: Int)

    static func candidate(version: String, build: Int, tag: String, pageURL: URL, downloadURL: URL?,
                          delta: AvailableRelease.Delta? = nil, full: AvailableRelease.Package? = nil) -> Candidate? {
        let components = versionComponents(version)
        guard components.contains(where: { $0 > 0 }) else { return nil }
        let release = AvailableRelease(
            version: version,
            build: build,
            tag: tag,
            pageURL: pageURL,
            downloadURL: downloadURL ?? pageURL,
            delta: delta,
            full: full
        )
        return Candidate(release: release, rank: (components, build))
    }

    static func candidate(tag: String, pageURL: URL, downloadURL: URL?) -> Candidate? {
        guard tag.hasPrefix("v") else { return nil }
        let core = String(tag.dropFirst().split(separator: "-").first ?? "")
        let build = tag.split(separator: ".").last.flatMap { Int($0) } ?? 0
        return candidate(version: core, build: build, tag: tag, pageURL: pageURL, downloadURL: downloadURL)
    }

    static func versionComponents(_ value: String) -> [Int] {
        value.split(separator: ".").map { Int($0) ?? 0 }
    }

    static func isOrderedBefore(_ lhs: Rank, _ rhs: Rank) -> Bool {
        for index in 0..<max(lhs.version.count, rhs.version.count) {
            let left = index < lhs.version.count ? lhs.version[index] : 0
            let right = index < rhs.version.count ? rhs.version[index] : 0
            if left != right { return left < right }
        }
        return lhs.build < rhs.build
    }
}
