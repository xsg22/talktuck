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
        precondition(UsageAnalyticsSchema.sanitized(name: "feature_use", props: ["feature": "icloud_sync"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "feature_use", props: ["feature": "chat_send"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "feature_use", props: ["feature": "record_start", "text": "secret"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "export", props: ["kind": "markdown"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "export", props: ["kind": "pdf"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "recording_end", props: ["outcome": "saved", "duration": "1to10m", "auto": true]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "recording_end", props: ["outcome": "saved"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "recording_end", props: ["outcome": "cancelled"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "recording_end", props: ["outcome": "saved", "duration": "forever"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "transcription_end", props: ["outcome": "success", "engine": "cloud"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "transcription_end", props: ["outcome": "success", "engine": "byok"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "analytics_opt_in", props: ["enabled": true]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "analytics_opt_in", props: ["enabled": "yes"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "unknown_event", props: [:]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "paywall_view", props: ["source": "settings"]) == nil)

        precondition(UsageAnalyticsSchema.durationBucket(seconds: 0) == "lt1m")
        precondition(UsageAnalyticsSchema.durationBucket(seconds: 59.9) == "lt1m")
        precondition(UsageAnalyticsSchema.durationBucket(seconds: 60) == "1to10m")
        precondition(UsageAnalyticsSchema.durationBucket(seconds: 600) == "10to60m")
        precondition(UsageAnalyticsSchema.durationBucket(seconds: 3600) == "gt60m")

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

        // On by default: app_open is queued without touching the toggle and flushed on activation.
        precondition(analytics.isEnabled)
        precondition(defaults.object(forKey: "talktuck.analytics.enabled.v1") == nil)
        analytics.record("app_open")
        Thread.sleep(forTimeInterval: 0.2)
        precondition(FileManager.default.fileExists(atPath: queueFile.path))
        analytics.flushIfNeeded()
        precondition(waitForRequests(1))
        let first = CaptureUsageProtocol.requests[0]
        let installID = defaults.string(forKey: "talktuck.analytics.install-id.v1") ?? ""
        precondition(UUID(uuidString: installID) != nil && installID == installID.lowercased())
        precondition(first["v"] as? Int == 1)
        precondition(first["installId"] as? String == installID)
        precondition(first["platform"] as? String == "macos")
        precondition(first["appVersion"] as? String == "2.6.0")
        precondition(first["build"] as? String == "2146")
        let opened = first["events"] as? [[String: Any]]
        precondition(opened?.count == 1 && opened?.first?["name"] as? String == "app_open")
        Thread.sleep(forTimeInterval: 0.3)

        // Valid events batch together; rejected events never enter the batch.
        analytics.record("page_view", ["page": "recordings"])
        analytics.record("recording_end", ["outcome": "saved", "duration": "10to60m", "auto": false])
        analytics.record("transcription_end", ["outcome": "failed", "engine": "cloud"])
        analytics.record("export", ["kind": "markdown"])
        analytics.record("page_view", ["page": "transcript-content"])
        analytics.record("unknown_event")
        Thread.sleep(forTimeInterval: 0.2)
        analytics.flushIfNeeded()
        precondition(waitForRequests(2))
        let second = CaptureUsageProtocol.requests[1]
        let batch = second["events"] as? [[String: Any]] ?? []
        precondition(batch.count == 4)
        precondition(batch.map { $0["name"] as? String ?? "" } == ["page_view", "recording_end", "transcription_end", "export"])
        precondition((batch[1]["props"] as? [String: Any])?["duration"] as? String == "10to60m")
        precondition((batch[2]["props"] as? [String: Any])?["engine"] as? String == "cloud")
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

        // Opt-out: stops recording, clears the queue and deletes the install id.
        relaunched.setEnabled(false)
        precondition(!relaunched.isEnabled)
        precondition(defaults.object(forKey: "talktuck.analytics.enabled.v1") as? Bool == false)
        precondition(defaults.string(forKey: "talktuck.analytics.install-id.v1") == nil)
        relaunched.record("page_view", ["page": "settings"])
        Thread.sleep(forTimeInterval: 0.2)
        relaunched.flushIfNeeded()
        Thread.sleep(forTimeInterval: 0.3)
        precondition(CaptureUsageProtocol.requests.count == 4)

        // Opting back in records analytics_opt_in with a fresh identity.
        relaunched.setEnabled(true)
        let secondInstallID = defaults.string(forKey: "talktuck.analytics.install-id.v1") ?? ""
        precondition(UUID(uuidString: secondInstallID) != nil && secondInstallID != installID)
        precondition(waitForRequests(5))
        let afterOptIn = CaptureUsageProtocol.requests[4]["events"] as? [[String: Any]] ?? []
        precondition(CaptureUsageProtocol.requests[4]["installId"] as? String == secondInstallID)
        precondition(afterOptIn.count == 1 && afterOptIn[0]["name"] as? String == "analytics_opt_in")
        precondition((afterOptIn[0]["props"] as? [String: Any])?["enabled"] as? Bool == true)

        print("PASS: default-on analytics allowlist, macos batch payload, 4xx drop, queue persistence, opt-out clears install id")
    }
}
