import Foundation

@main struct UpdateCheckerSmoke {
    @MainActor static func main() throws {
        let page = URL(string: "https://github.com/xsg22/talktuck/releases/tag/v0.18.0-preview.2133")!
        let newest = UpdateChecker.candidate(tag: "v0.18.0-preview.2133", pageURL: page, downloadURL: nil)!
        precondition(newest.release.version == "0.18.0")
        precondition(newest.release.build == 2133)
        precondition(newest.release.pageURL == page)
        precondition(newest.release.downloadURL == page)

        let olderPage = URL(string: "https://github.com/xsg22/talktuck/releases/tag/v0.18.0-preview.2132")!
        let older = UpdateChecker.candidate(tag: "v0.18.0-preview.2132", pageURL: olderPage, downloadURL: nil)!
        precondition(UpdateChecker.isOrderedBefore(older.rank, newest.rank))
        precondition(!UpdateChecker.isOrderedBefore(newest.rank, older.rank))
        precondition(!UpdateChecker.isOrderedBefore(newest.rank, newest.rank))
        precondition(UpdateChecker.isOrderedBefore(([0, 18, 0], 2133), ([0, 18, 0], 2134)))
        precondition(UpdateChecker.isOrderedBefore(([0, 18, 1], 0), ([0, 18, 2], 0)))
        precondition(UpdateChecker.isOrderedBefore(([0, 18], 0), ([0, 18, 1], 0)))
        precondition(UpdateChecker.candidate(tag: "plain-title", pageURL: page, downloadURL: nil) == nil)

        let atom = """
        <feed xmlns="http://www.w3.org/2005/Atom">
          <entry><title>TalkTuck 0.18.0（2133）Mac 功能验证版</title><link rel="alternate" href="https://github.com/xsg22/talktuck/releases/tag/v0.18.0-preview.2133"/></entry>
          <entry><title>TalkTuck 0.18.0（2132）Mac 功能验证版</title><link rel="alternate" href="https://github.com/xsg22/talktuck/releases/tag/v0.18.0-preview.2132"/></entry>
        </feed>
        """
        let parser = UpdateChecker.AtomParser()
        let xml = XMLParser(data: Data(atom.utf8))
        xml.delegate = parser
        precondition(xml.parse())
        precondition(parser.entries.count == 2)
        precondition(parser.entries.first?.tag == "v0.18.0-preview.2133")
        precondition(parser.entries.first?.page == page)

        let suite = "talktuck-update-smoke-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let checker = UpdateChecker(defaults: defaults)
        precondition(checker.status == .idle)
        precondition(checker.available == nil)
        precondition(UpdateChecker.automaticCheckInterval == 12 * 60 * 60)
        defaults.set(Date(timeIntervalSinceNow: -11 * 60 * 60), forKey: "TalkTuck.lastUpdateCheckAt")
        let remaining = checker.secondsUntilNextScheduledCheck()
        precondition(remaining > 0 && remaining <= 60 * 60 + 5)
        defaults.set(Date(timeIntervalSinceNow: -13 * 60 * 60), forKey: "TalkTuck.lastUpdateCheckAt")
        precondition(checker.secondsUntilNextScheduledCheck() == 0)
        print("PASS: version feed/tag parsing, build comparison, Atom fallback parsing and 12-hour check cadence")
    }
}
