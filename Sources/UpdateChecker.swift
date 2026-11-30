import Foundation
import Combine

/// Checks for a newer Mac build without sending any recording or account data.
/// Primary source is the small version feed on the product site; the public
/// GitHub release feed is only a fallback so checks still work if that fails.
@MainActor
final class UpdateChecker: ObservableObject {
    struct AvailableRelease: Equatable {
        let version: String
        let build: Int
        let tag: String
        let pageURL: URL
        let downloadURL: URL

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
    private let interval: TimeInterval = 24 * 60 * 60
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

    /// Automatic check, at most once per day. Failures stay silent in the UI.
    func checkIfDue() async {
        guard status != .checking else { return }
        if let last = defaults.object(forKey: lastCheckKey) as? Date, Date().timeIntervalSince(last) < interval { return }
        await check()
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
        let version: String
        let build: Int
        let tag: String
        let page: URL
        let download: URL?
    }

    private static func fetchFeed() async -> Candidate? {
        guard let data = try? await request(feedURL), let feed = try? JSONDecoder().decode(Feed.self, from: data) else { return nil }
        return candidate(version: feed.version, build: feed.build, tag: feed.tag, pageURL: feed.page, downloadURL: feed.download)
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

    static func candidate(version: String, build: Int, tag: String, pageURL: URL, downloadURL: URL?) -> Candidate? {
        let components = versionComponents(version)
        guard components.contains(where: { $0 > 0 }) else { return nil }
        let release = AvailableRelease(
            version: version,
            build: build,
            tag: tag,
            pageURL: pageURL,
            downloadURL: downloadURL ?? pageURL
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
