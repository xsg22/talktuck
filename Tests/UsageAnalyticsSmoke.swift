import Foundation

private final class CaptureUsageProtocol: URLProtocol {
    static var status = 202
    static var requests: [[String: Any]] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        Self.requests.append(json)
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func waitForRequests(_ count: Int, timeout: TimeInterval = 5) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if CaptureUsageProtocol.requests.count >= count { return true }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return false
}

@main struct UsageAnalyticsSmoke {
    static func main() throws {
        // Allowlist: only documented event names, enum values and flags pass.
        precondition(UsageAnalyticsSchema.sanitized(name: "app_open", props: [:]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "page_view", props: ["page": "overview"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "page_view", props: ["page": "daily_review"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "page_view", props: ["page": "home"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "feature_use", props: ["feature": "record_start"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "feature_use", props: ["feature": "agent_install"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "feature_use", props: ["feature": "chat_send"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "feature_use", props: ["feature": "record_start", "text": "secret"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "export", props: ["kind": "markdown"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "export", props: ["kind": "pdf"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "analytics_opt_in", props: ["enabled": true]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "analytics_opt_in", props: ["enabled": "yes"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "unknown_event", props: [:]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "paywall_view", props: ["source": "settings"]) == nil)

        // Endpoint: same service origin, https or loopback only.
        precondition(UsageAnalytics.batchEndpoint(base: URL(string: "https://xueshengguo.com/talktuck"))?.absoluteString == "https://xueshengguo.com/talktuck/v1/usage/batch")
        precondition(UsageAnalytics.batchEndpoint(base: URL(string: "http://127.0.0.1:1234"))?.absoluteString == "http://127.0.0.1:1234/v1/usage/batch")
        precondition(UsageAnalytics.batchEndpoint(base: URL(string: "http://example.com")) == nil)
        precondition(UsageAnalytics.resolvedBaseURL(environment: ["TALKTUCK_USAGE_API_BASE_URL": "http://127.0.0.1:9"])?.absoluteString == "http://127.0.0.1:9")

        let suite = "talktuck-usage-smoke-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent(suite, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let queueFile = root.appendingPathComponent("queue-v1.json")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CaptureUsageProtocol.self]
        let endpoint = URL(string: "https://fixture.invalid/v1/usage/batch")!
        let analytics = UsageAnalytics(defaults: defaults, fileURL: queueFile, endpoint: endpoint,
                                      session: URLSession(configuration: config), appVersion: "2.6.0", appBuild: "2146")

        // Off by default: records nothing and creates no install id or queue file.
        precondition(!analytics.isEnabled)
        analytics.record("app_open")
        analytics.flushIfNeeded()
        Thread.sleep(forTimeInterval: 0.3)
        precondition(CaptureUsageProtocol.requests.isEmpty)
        precondition(defaults.string(forKey: "talktuck.analytics.install-id.v1") == nil)
        precondition(!FileManager.default.fileExists(atPath: queueFile.path))

        // Opt-in creates a random install id and sends only the opt-in event.
        analytics.setEnabled(true)
        precondition(analytics.isEnabled)
        let installID = defaults.string(forKey: "talktuck.analytics.install-id.v1") ?? ""
        precondition(UUID(uuidString: installID) != nil && installID == installID.lowercased())
        precondition(waitForRequests(1))
        let first = CaptureUsageProtocol.requests[0]
        precondition(first["v"] as? Int == 1)
        precondition(first["installId"] as? String == installID)
        precondition(first["platform"] as? String == "macos")
        precondition(first["appVersion"] as? String == "2.6.0")
        precondition(first["build"] as? String == "2146")
        let optIn = first["events"] as? [[String: Any]]
        precondition(optIn?.count == 1 && optIn?.first?["name"] as? String == "analytics_opt_in")
        precondition((optIn?.first?["props"] as? [String: Any])?["enabled"] as? Bool == true)
        Thread.sleep(forTimeInterval: 0.3)

        // Valid events batch together; rejected events never enter the batch.
        analytics.record("page_view", ["page": "recordings"])
        analytics.record("feature_use", ["feature": "record_start"])
        analytics.record("export", ["kind": "markdown"])
        analytics.record("page_view", ["page": "transcript-content"])
        analytics.record("unknown_event")
        Thread.sleep(forTimeInterval: 0.2)
        analytics.flushIfNeeded()
        precondition(waitForRequests(2))
        let second = CaptureUsageProtocol.requests[1]
        let batch = second["events"] as? [[String: Any]] ?? []
        precondition(batch.count == 3)
        precondition(batch.map { $0["name"] as? String ?? "" } == ["page_view", "feature_use", "export"])
        precondition((batch[0]["props"] as? [String: Any])?["page"] as? String == "recordings")
        precondition((batch[1]["props"] as? [String: Any])?["feature"] as? String == "record_start")
        precondition((batch[2]["props"] as? [String: Any])?["kind"] as? String == "markdown")
        precondition(!String(describing: second).contains("transcript-content"))
        Thread.sleep(forTimeInterval: 0.3)

        // A permanently invalid batch (4xx) is dropped instead of retried.
        CaptureUsageProtocol.status = 400
        analytics.record("app_open")
        Thread.sleep(forTimeInterval: 0.2)
        analytics.flushIfNeeded()
        precondition(waitForRequests(3))
        Thread.sleep(forTimeInterval: 0.3)
        CaptureUsageProtocol.status = 202
        analytics.flushIfNeeded()
        Thread.sleep(forTimeInterval: 0.3)
        precondition(CaptureUsageProtocol.requests.count == 3)

        // Queued events persist to disk and survive a new instance (relaunch).
        analytics.record("app_open")
        Thread.sleep(forTimeInterval: 0.2)
        precondition(FileManager.default.fileExists(atPath: queueFile.path))
        let relaunched = UsageAnalytics(defaults: defaults, fileURL: queueFile, endpoint: endpoint,
                                       session: URLSession(configuration: config), appVersion: "2.6.0", appBuild: "2146")
        relaunched.flushIfNeeded()
        precondition(waitForRequests(4))
        let persisted = CaptureUsageProtocol.requests[3]["events"] as? [[String: Any]] ?? []
        precondition(persisted.count == 1 && persisted[0]["name"] as? String == "app_open")
        precondition(CaptureUsageProtocol.requests[3]["installId"] as? String == installID)
        Thread.sleep(forTimeInterval: 0.3)

        // Turning it off clears the queue and install id; a later opt-in uses a fresh identity.
        relaunched.record("page_view", ["page": "settings"])
        Thread.sleep(forTimeInterval: 0.2)
        relaunched.setEnabled(false)
        precondition(!relaunched.isEnabled)
        precondition(defaults.string(forKey: "talktuck.analytics.install-id.v1") == nil)
        Thread.sleep(forTimeInterval: 0.3)
        relaunched.setEnabled(true)
        let secondInstallID = defaults.string(forKey: "talktuck.analytics.install-id.v1") ?? ""
        precondition(UUID(uuidString: secondInstallID) != nil && secondInstallID != installID)
        precondition(waitForRequests(5))
        let afterOptOut = CaptureUsageProtocol.requests[4]["events"] as? [[String: Any]] ?? []
        precondition(CaptureUsageProtocol.requests[4]["installId"] as? String == secondInstallID)
        precondition(afterOptOut.count == 1 && afterOptOut[0]["name"] as? String == "analytics_opt_in")

        print("PASS: opt-in analytics allowlist, anonymous macos batch payload, 4xx drop, queue persistence, opt-out clears install id")
    }
}
