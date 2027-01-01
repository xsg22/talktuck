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
        precondition(UsageAnalyticsSchema.sanitized(name: "key_view", props: ["kind": "speech"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "key_view", props: ["kind": "custom"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "key_config", props: ["kind": "text", "action": "save", "result": "failed", "reason": "invalid_format"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "key_config", props: ["kind": "text", "action": "save", "result": "failed", "reason": "secret-key"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "key_state", props: ["text_configured": true, "speech_configured": false]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "key_state", props: ["text_configured": "yes"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "feature_error", props: ["feature": "ai_summary", "reason": "missing_key", "automatic": true]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "feature_error", props: ["feature": "export", "reason": "storage_failed"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "feature_error", props: ["feature": "ai_summary", "reason": "raw error"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "transcription_end", props: ["outcome": "failed", "engine": "cloud", "reason": "timeout"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "key_view", props: ["kind": "text", "provider": "qwenCoding", "key_mode": "subscription"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "key_view", props: ["kind": "text", "provider": "custom:secret", "key_mode": "custom"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "key_config", props: ["kind": "text", "provider": "custom", "key_mode": "custom", "action": "save", "result": "failed", "reason": "storage_failed"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "key_state", props: ["text_configured": true, "text_api_configured": true, "text_subscription_configured": false, "text_custom_configured": false, "speech_configured": true, "speech_api_configured": false, "speech_subscription_configured": true, "search_configured": false]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "feature_use", props: ["feature": "ai_summary", "automatic": true, "provider": "qwenCoding", "key_mode": "subscription"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "feature_error", props: ["feature": "ai_summary", "reason": "auth", "automatic": false, "provider": "bailianToken", "key_mode": "subscription"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "feature_error", props: ["feature": "ai_summary", "reason": "auth", "provider": "unknown_vendor", "key_mode": "api"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "transcription_end", props: ["outcome": "success", "engine": "cloud", "provider": "bailianToken", "key_mode": "subscription"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "transcription_end", props: ["outcome": "success", "engine": "local", "provider": "on_device", "key_mode": "local"]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "analytics_opt_in", props: ["enabled": true]) != nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "analytics_opt_in", props: ["enabled": "yes"]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "unknown_event", props: [:]) == nil)
        precondition(UsageAnalyticsSchema.sanitized(name: "paywall_view", props: ["source": "settings"]) == nil)

        precondition(UsageAnalyticsSchema.durationBucket(seconds: 0) == "lt1m")
        precondition(UsageAnalyticsSchema.durationBucket(seconds: 59.9) == "lt1m")
        precondition(UsageAnalyticsSchema.durationBucket(seconds: 60) == "1to10m")
        precondition(UsageAnalyticsSchema.durationBucket(seconds: 600) == "10to60m")
        precondition(UsageAnalyticsSchema.durationBucket(seconds: 3600) == "gt60m")

        // Endpoint: direct PostHog US Cloud /batch/, loopback fixture override allowed.
        precondition(UsageAnalytics.defaultEndpoint.absoluteString == "https://us.i.posthog.com/batch/")
        precondition(UsageAnalytics.resolvedProjectToken(infoValue: "phc_fixture", environment: [:]) == "phc_fixture")
        precondition(UsageAnalytics.resolvedProjectToken(infoValue: "", environment: ["TALKTUCK_POSTHOG_TOKEN": "phc_env"]) == "phc_env")
        precondition(UsageAnalytics.resolvedProjectToken(infoValue: nil, environment: [:]).isEmpty)
        precondition(UsageAnalytics.resolvedEndpoint(environment: ["TALKTUCK_POSTHOG_HOST": "http://127.0.0.1:9"])?.absoluteString == "http://127.0.0.1:9/batch/")
        precondition(UsageAnalytics.resolvedEndpoint(environment: ["TALKTUCK_POSTHOG_HOST": "http://example.com"]) == nil)
        precondition(UsageAnalytics.resolvedEndpoint(environment: [:])?.absoluteString == "https://us.i.posthog.com/batch/")

        let suite = "talktuck-usage-smoke-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent(suite, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let queueFile = root.appendingPathComponent("queue-v1.json")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CaptureUsageProtocol.self]
        let endpoint = URL(string: "https://fixture.invalid/batch/")!
        let analytics = UsageAnalytics(defaults: defaults, fileURL: queueFile, endpoint: endpoint,
                                      session: URLSession(configuration: config), appVersion: "2.6.0", appBuild: "2146",
                                      projectToken: "phc_fixture")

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
        precondition(first["api_key"] as? String == "phc_fixture")
        let opened = first["batch"] as? [[String: Any]]
        precondition(opened?.count == 1 && opened?.first?["event"] as? String == "app_open")
        precondition(opened?.first?["distinct_id"] as? String == installID)
        precondition((opened?.first?["timestamp"] as? String)?.hasSuffix("Z") == true)
        let openedProps = opened?.first?["properties"] as? [String: Any]
        precondition(openedProps?["platform"] as? String == "macos")
        precondition(openedProps?["app_version"] as? String == "2.6.0")
        precondition(openedProps?["app_build"] as? String == "2146")
        precondition(openedProps?["$process_person_profile"] as? Bool == false)
        precondition(openedProps?["$geoip_disable"] as? Bool == true)
        precondition(openedProps?["$lib"] as? String == "talktuck-usage")
        Thread.sleep(forTimeInterval: 0.3)

        // Valid events batch together; rejected events never enter the batch.
        analytics.record("page_view", ["page": "recordings"])
        analytics.record("recording_end", ["outcome": "saved", "duration": "10to60m", "auto": false])
        analytics.record("transcription_end", ["outcome": "failed", "engine": "cloud", "provider": "bailianToken", "key_mode": "subscription"])
        analytics.record("export", ["kind": "markdown"])
        analytics.record("page_view", ["page": "transcript-content"])
        analytics.record("unknown_event")
        Thread.sleep(forTimeInterval: 0.2)
        analytics.flushIfNeeded()
        precondition(waitForRequests(2))
        let second = CaptureUsageProtocol.requests[1]
        let batch = second["batch"] as? [[String: Any]] ?? []
        precondition(batch.count == 4)
        precondition(batch.map { $0["event"] as? String ?? "" } == ["page_view", "recording_end", "transcription_end", "export"])
        precondition((batch[1]["properties"] as? [String: Any])?["duration"] as? String == "10to60m")
        precondition((batch[2]["properties"] as? [String: Any])?["engine"] as? String == "cloud")
        precondition((batch[2]["properties"] as? [String: Any])?["provider"] as? String == "bailianToken")
        precondition((batch[2]["properties"] as? [String: Any])?["key_mode"] as? String == "subscription")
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
                                       session: URLSession(configuration: config), appVersion: "2.6.0", appBuild: "2146",
                                       projectToken: "phc_fixture")
        relaunched.flushIfNeeded()
        precondition(waitForRequests(4))
        let persisted = CaptureUsageProtocol.requests[3]["batch"] as? [[String: Any]] ?? []
        precondition(persisted.count == 1 && persisted[0]["event"] as? String == "app_open")
        precondition(persisted[0]["distinct_id"] as? String == installID)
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
        let afterOptIn = CaptureUsageProtocol.requests[4]["batch"] as? [[String: Any]] ?? []
        precondition(afterOptIn.count == 1 && afterOptIn[0]["event"] as? String == "analytics_opt_in")
        precondition(afterOptIn[0]["distinct_id"] as? String == secondInstallID)
        precondition((afterOptIn[0]["properties"] as? [String: Any])?["enabled"] as? Bool == true)

        // Threshold is 5: the fifth queued event triggers a flush without a foreground transition.
        CaptureUsageProtocol.requests = []
        CaptureUsageProtocol.status = 202
        let thresholdSuite = "talktuck-usage-threshold-" + UUID().uuidString
        let thresholdDefaults = UserDefaults(suiteName: thresholdSuite)!
        defer { thresholdDefaults.removePersistentDomain(forName: thresholdSuite) }
        let thresholdRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent(thresholdSuite, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: thresholdRoot) }
        let threshold = UsageAnalytics(defaults: thresholdDefaults,
                                      fileURL: thresholdRoot.appendingPathComponent("queue-v1.json"),
                                      endpoint: endpoint, session: URLSession(configuration: config),
                                      appVersion: "2.6.0", appBuild: "2146", projectToken: "phc_fixture")
        for _ in 0..<4 { threshold.record("app_open") }
        Thread.sleep(forTimeInterval: 0.3)
        precondition(CaptureUsageProtocol.requests.isEmpty)
        threshold.record("app_open")
        precondition(waitForRequests(1))
        precondition((CaptureUsageProtocol.requests[0]["batch"] as? [[String: Any]])?.count == 5)
        threshold.setEnabled(false)
        Thread.sleep(forTimeInterval: 0.2)

        // 429 is transient: keep the queue, respect backoff on normal activation,
        // and let a forced retry send the same batch successfully.
        CaptureUsageProtocol.requests = []
        CaptureUsageProtocol.status = 429
        let retrySuite = "talktuck-usage-retry-" + UUID().uuidString
        let retryDefaults = UserDefaults(suiteName: retrySuite)!
        defer { retryDefaults.removePersistentDomain(forName: retrySuite) }
        let retryRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent(retrySuite, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: retryRoot) }
        let retry = UsageAnalytics(defaults: retryDefaults,
                                  fileURL: retryRoot.appendingPathComponent("queue-v1.json"),
                                  endpoint: endpoint, session: URLSession(configuration: config),
                                  appVersion: "2.6.0", appBuild: "2146", projectToken: "phc_fixture")
        for _ in 0..<5 { retry.record("app_open") }
        precondition(waitForRequests(1))
        Thread.sleep(forTimeInterval: 0.3)
        retry.flushIfNeeded()
        Thread.sleep(forTimeInterval: 0.3)
        precondition(CaptureUsageProtocol.requests.count == 1)
        CaptureUsageProtocol.status = 202
        retry.flushIfNeeded(force: true)
        precondition(waitForRequests(2))
        precondition((CaptureUsageProtocol.requests[1]["batch"] as? [[String: Any]])?.count == 5)
        retry.setEnabled(false)
        Thread.sleep(forTimeInterval: 0.2)

        // Backlog: a 5xx rejects keep events in the bounded queue; overflow drops
        // the oldest events, and a successful flush sends only maxBatchEvents (20).
        CaptureUsageProtocol.requests = []
        CaptureUsageProtocol.status = 503
        let backlogSuite = "talktuck-usage-backlog-" + UUID().uuidString
        let backlogDefaults = UserDefaults(suiteName: backlogSuite)!
        defer { backlogDefaults.removePersistentDomain(forName: backlogSuite) }
        let backlogRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent(backlogSuite, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backlogRoot) }
        let backlogFile = backlogRoot.appendingPathComponent("queue-v1.json")
        let backlog = UsageAnalytics(defaults: backlogDefaults, fileURL: backlogFile,
                                    endpoint: endpoint, session: URLSession(configuration: config),
                                    appVersion: "2.6.0", appBuild: "2146", projectToken: "phc_fixture")
        for _ in 0..<5 { backlog.record("app_open") }
        precondition(waitForRequests(1))
        Thread.sleep(forTimeInterval: 0.3)
        for _ in 0..<260 { backlog.record("page_view", ["page": "overview"]) }
        // The queue file is persisted asynchronously; wait for the bounded
        // overflow to settle instead of assuming a fixed sleep is enough.
        var stored: [[String: Any]] = []
        let storageDeadline = Date().addingTimeInterval(3)
        repeat {
            stored = (try? JSONSerialization.jsonObject(with: Data(contentsOf: backlogFile))) as? [[String: Any]] ?? []
            if stored.count == 200, stored.allSatisfy({ $0["name"] as? String == "page_view" }) { break }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < storageDeadline
        precondition(stored.count == 200)
        precondition(stored.allSatisfy { $0["name"] as? String == "page_view" })
        CaptureUsageProtocol.status = 202
        backlog.flushIfNeeded(force: true)
        precondition(waitForRequests(2))
        precondition((CaptureUsageProtocol.requests[1]["batch"] as? [[String: Any]])?.count == 20)
        backlog.setEnabled(false)
        Thread.sleep(forTimeInterval: 0.2)

        print("PASS: default-on analytics allowlist, direct PostHog batch payload, 4xx drop, queue persistence, opt-out clears install id, threshold 5, 429 retry, bounded backlog drop and batch cap")
    }
}
