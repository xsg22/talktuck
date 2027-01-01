import Foundation
import OSLog

/// Anonymous product analytics events for the Mac app, on by default and
/// opt-out from Settings → 数据与隐私. Only allowlisted event names and
/// low-cardinality properties leave the device; no transcripts, recordings,
/// titles, account identities, device identifiers or advertising IDs are used.
/// Events carry a random, locally generated install id and are sent directly to
/// PostHog US Cloud (write-only project token) with person profiles and GeoIP
/// disabled. Mirrors the iOS client; keep both schemas aligned.
enum UsageAnalyticsValue: Codable, Equatable {
    case string(String)
    case bool(Bool)
    case int(Int)

    var jsonObject: Any {
        switch self {
        case .string(let value): return value
        case .bool(let value): return value
        case .int(let value): return value
        }
    }
}

struct UsageAnalyticsEvent: Codable, Equatable {
    var name: String
    var ts: Int64
    var props: [String: UsageAnalyticsValue]
}

enum UsageAnalyticsSchema {
    enum Rule {
        case oneOf(Set<String>)
        case flag
    }

    static let pages: Set<String> = [
        "overview", "recordings", "starred", "trash", "daily_review",
        "text_models", "speech_models", "voiceprints", "connectors",
        "auto_record", "sync", "feedback", "settings"
    ]

    static let features: Set<String> = [
        "record_start", "import_audio", "ai_summary", "auto_record",
        "voiceprint_enroll", "connector_sync", "iphone_sync", "agent_install", "icloud_sync"
    ]

    static let exportKinds: Set<String> = [
        "text", "markdown", "subtitles", "json", "candidates", "audio"
    ]

    static let keyKinds: Set<String> = ["text", "speech", "search"]

    static let keyModes: Set<String> = ["api", "subscription", "custom", "local"]

    static let providers: Set<String> = ["deepseek", "qwen", "qwenCoding", "qwenToken", "zhipu", "zhipuPlan", "minimax", "minimaxPlan", "kimi", "kimiPlan", "doubao", "doubaoPlan", "mimo", "mimoPlan", "openai", "anthropic", "meta", "gemini", "opencodeGo", "chatgpt", "bailian", "tencent", "bailianToken", "deepgram", "tavily", "brave", "exa", "custom", "on_device", "apple_intelligence"]

    static let keyConfigReasons: Set<String> = [
        "empty", "invalid_format", "storage_failed", "auth", "network",
        "quota", "rate_limit", "service", "unknown"
    ]

    static let featureErrorReasons: Set<String> = [
        "missing_key", "permission", "auth", "quota", "rate_limit", "network",
        "timeout", "cancelled", "too_long", "changed", "storage_failed",
        "content_blocked", "unavailable", "service", "invalid_format", "unknown"
    ]

    static let events: [String: [String: Rule]] = [
        "app_open": [:],
        "page_view": ["page": .oneOf(pages)],
        "key_view": [
            "kind": .oneOf(keyKinds),
            "provider": .oneOf(providers),
            "key_mode": .oneOf(keyModes)
        ],
        "key_config": [
            "kind": .oneOf(keyKinds),
            "provider": .oneOf(providers),
            "key_mode": .oneOf(keyModes),
            "action": .oneOf(["save", "test", "delete"]),
            "result": .oneOf(["success", "failed"]),
            "reason": .oneOf(keyConfigReasons)
        ],
        "key_state": [
            "text_configured": .flag,
            "text_api_configured": .flag,
            "text_subscription_configured": .flag,
            "text_custom_configured": .flag,
            "speech_configured": .flag,
            "speech_api_configured": .flag,
            "speech_subscription_configured": .flag,
            "search_configured": .flag
        ],
        "feature_use": [
            "feature": .oneOf(features),
            "automatic": .flag,
            "provider": .oneOf(providers),
            "key_mode": .oneOf(keyModes)
        ],
        "feature_error": [
            "feature": .oneOf(features.union(["export"])),
            "reason": .oneOf(featureErrorReasons),
            "automatic": .flag,
            "provider": .oneOf(providers),
            "key_mode": .oneOf(keyModes)
        ],
        "export": ["kind": .oneOf(exportKinds)],
        "recording_end": [
            "outcome": .oneOf(["saved", "failed"]),
            "duration": .oneOf(["lt1m", "1to10m", "10to60m", "gt60m"]),
            "auto": .flag
        ],
        "transcription_end": [
            "outcome": .oneOf(["success", "failed", "cancelled"]),
            "engine": .oneOf(["local", "cloud"]),
            "reason": .oneOf(featureErrorReasons),
            "provider": .oneOf(providers),
            "key_mode": .oneOf(keyModes)
        ],
        "analytics_opt_in": ["enabled": .flag]
    ]

    static func durationBucket(seconds: TimeInterval) -> String {
        if seconds < 60 { return "lt1m" }
        if seconds < 600 { return "1to10m" }
        if seconds < 3600 { return "10to60m" }
        return "gt60m"
    }

    static func sanitized(name: String, props: [String: Any]) -> [String: UsageAnalyticsValue]? {
        guard let rules = events[name] else { return nil }
        guard props.count <= rules.count else { return nil }
        var result: [String: UsageAnalyticsValue] = [:]
        for (key, raw) in props {
            guard let rule = rules[key] else { return nil }
            switch rule {
            case .oneOf(let allowed):
                guard let string = raw as? String, allowed.contains(string) else { return nil }
                result[key] = .string(string)
            case .flag:
                guard let bool = raw as? Bool else { return nil }
                result[key] = .bool(bool)
            }
        }
        return result
    }
}

final class UsageAnalytics: @unchecked Sendable {
    static let shared = UsageAnalytics()
    static let enabledDefaultsKey = "talktuck.analytics.enabled.v1"
    private static let installDefaultsKey = "talktuck.analytics.install-id.v1"
    private static let maxQueuedEvents = 200
    private static let maxBatchEvents = 20
    private static let maxEventAge: TimeInterval = 14 * 24 * 3600
    private static let triggerThreshold = 5
    private static let baseRetryDelay: TimeInterval = 60
    private static let maxRetryDelay: TimeInterval = 900
    private static let drainDelay: TimeInterval = 0.5
    private static let invalidBatchStatuses: Set<Int> = [400, 413, 422]
    /// Write-only PostHog project token and US Cloud ingest endpoint. The token
    /// is injected into the built app's Info.plist from a local release config;
    /// it is not stored in the repository. A `TALKTUCK_POSTHOG_HOST` override
    /// points at a fixture.
    static let projectToken = resolvedProjectToken()
    static let defaultEndpoint = URL(string: "https://us.i.posthog.com/batch/")!

    private let logger = Logger(subsystem: "com.xsg.talktuck", category: "usage-analytics")
    private let defaults: UserDefaults
    private let queue: DispatchQueue
    private let fileURL: URL?
    private let endpoint: URL?
    private let projectToken: String
    private let session: URLSession
    private let appVersion: String
    private let appBuild: String
    private var events: [UsageAnalyticsEvent] = []
    private var loaded = false
    private var flushing = false
    private var retryAfter: Date?
    private var failureStreak = 0
    private var drainGeneration = 0
    private var requestGeneration = 0
    private var currentTask: URLSessionDataTask?

    init(defaults: UserDefaults = .standard,
         fileURL: URL? = nil,
         endpoint: URL? = nil,
         session: URLSession? = nil,
         appVersion: String? = nil,
         appBuild: String? = nil,
         queue: DispatchQueue? = nil,
         projectToken: String? = nil) {
        self.defaults = defaults
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            self.fileURL = base?
                .appendingPathComponent("TalkTuck", isDirectory: true)
                .appendingPathComponent("UsageAnalytics", isDirectory: true)
                .appendingPathComponent("queue-v1.json")
        }
        self.endpoint = endpoint ?? Self.resolvedEndpoint()
        self.projectToken = projectToken ?? Self.projectToken
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 20
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: config)
        }
        self.appVersion = appVersion ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")
        self.appBuild = appBuild ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0")
        self.queue = queue ?? DispatchQueue(label: "com.xsg.talktuck.usage-analytics")
    }

    /// On by default; only an explicit opt-out stored in defaults disables it.
    var isEnabled: Bool {
        guard defaults.object(forKey: Self.enabledDefaultsKey) != nil else { return true }
        return defaults.bool(forKey: Self.enabledDefaultsKey)
    }

    /// Turning analytics off stops collection immediately and clears the queued
    /// events and install id so a later opt-in starts from a fresh identity.
    func setEnabled(_ on: Bool) {
        if on {
            guard !isEnabled else { return }
            _ = installIDIfNeeded()
            defaults.set(true, forKey: Self.enabledDefaultsKey)
            record("analytics_opt_in", ["enabled": true])
            flushIfNeeded(force: true)
        } else {
            defaults.set(false, forKey: Self.enabledDefaultsKey)
            defaults.removeObject(forKey: Self.installDefaultsKey)
            queue.async { [self] in
                currentTask?.cancel()
                currentTask = nil
                flushing = false
                requestGeneration &+= 1
                events = []
                retryAfter = nil
                failureStreak = 0
                drainGeneration &+= 1
                persistLocked()
            }
        }
    }

    func record(_ name: String, _ props: [String: Any] = [:]) {
        guard isEnabled, let sanitized = UsageAnalyticsSchema.sanitized(name: name, props: props) else { return }
        let event = UsageAnalyticsEvent(name: name, ts: Int64(Date().timeIntervalSince1970 * 1000), props: sanitized)
        queue.async { [self] in
            loadLockedIfNeeded()
            events.append(event)
            if events.count > Self.maxQueuedEvents {
                let overflow = events.count - Self.maxQueuedEvents
                events.removeFirst(overflow)
                logger.debug("queue full, dropped oldest \(overflow)")
            }
            persistLocked()
            if events.count >= Self.triggerThreshold { flushLocked() }
        }
    }

    /// Called when the app becomes active and after opt-in. Respects the
    /// failure backoff unless `force` is true (used once after opt-in).
    func flushIfNeeded(force: Bool = false) {
        logger.debug("flush requested")
        queue.async { [self] in flushLocked(force: force) }
    }

    // MARK: - Queue (all helpers below run on `queue`)

    private func loadLockedIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode([UsageAnalyticsEvent].self, from: data) else { return }
        let cutoff = Date().addingTimeInterval(-Self.maxEventAge)
        events = stored.filter { Date(timeIntervalSince1970: Double($0.ts) / 1000) >= cutoff }
    }

    private func persistLocked() {
        guard let fileURL else { return }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(events) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }

    private func installIDIfNeeded() -> String? {
        if let existing = defaults.string(forKey: Self.installDefaultsKey), UUID(uuidString: existing) != nil {
            return existing.lowercased()
        }
        let value = UUID().uuidString.lowercased()
        defaults.set(value, forKey: Self.installDefaultsKey)
        return value
    }

    private func scheduleDrainLocked(after delay: TimeInterval) {
        drainGeneration &+= 1
        let generation = drainGeneration
        queue.asyncAfter(deadline: .now() + max(0.05, delay)) { [weak self] in
            guard let self, self.drainGeneration == generation else { return }
            self.flushLocked()
        }
    }

    private func scheduleRetryLocked() {
        failureStreak = min(failureStreak + 1, 8)
        let delay = min(Self.baseRetryDelay * pow(2, Double(failureStreak - 1)), Self.maxRetryDelay)
        retryAfter = Date().addingTimeInterval(delay)
        scheduleDrainLocked(after: delay + 0.05)
        logger.debug("flush retry scheduled seconds=\(Int(delay))")
    }

    private func flushLocked(force: Bool = false) {
        guard !flushing else { logger.debug("flush skipped busy"); return }
        loadLockedIfNeeded()
        let current = Date()
        if !force, let retryAfter, current < retryAfter {
            logger.debug("flush skipped backoff")
            scheduleDrainLocked(after: retryAfter.timeIntervalSince(current))
            return
        }
        guard !events.isEmpty else { logger.debug("flush skipped empty"); return }
        let cutoff = current.addingTimeInterval(-Self.maxEventAge)
        events.removeAll { Date(timeIntervalSince1970: Double($0.ts) / 1000) < cutoff }
        guard !events.isEmpty else { persistLocked(); return }
        guard let endpoint, let installID = installIDIfNeeded() else { logger.debug("flush skipped no endpoint"); return }

        let batch = Array(events.prefix(Self.maxBatchEvents))
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let batchBody: [[String: Any]] = batch.map { event in
            var properties: [String: Any] = [
                "distinct_id": installID,
                "$lib": "talktuck-usage",
                "$process_person_profile": false,
                "$geoip_disable": true,
                "platform": "macos",
                "app_version": appVersion,
                "app_build": appBuild
            ]
            for (key, value) in event.props { properties[key] = value.jsonObject }
            return [
                "event": event.name,
                "distinct_id": installID,
                "timestamp": formatter.string(from: Date(timeIntervalSince1970: Double(event.ts) / 1000)),
                "properties": properties
            ]
        }
        guard !projectToken.isEmpty else { logger.debug("flush skipped no token"); return }
        let payload: [String: Any] = ["api_key": projectToken, "batch": batchBody]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { logger.debug("flush skipped encoding"); return }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        flushing = true
        let generation = requestGeneration
        let task = session.dataTask(with: request) { [weak self] _, response, error in
            guard let self else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            self.logger.debug("flush finished status=\(status) error=\(error.map { String(describing: $0) } ?? "none")")
            self.queue.async {
                // Opting out cancels the task and invalidates its callback so a
                // late response cannot touch a new queue or install identity.
                guard generation == self.requestGeneration else { return }
                self.currentTask = nil
                self.flushing = false
                if error != nil {
                    self.scheduleRetryLocked()
                    return
                }
                if (200..<300).contains(status) {
                    self.dropFirstLocked(batch.count)
                    self.failureStreak = 0
                    self.retryAfter = nil
                    if !self.events.isEmpty { self.scheduleDrainLocked(after: Self.drainDelay) }
                } else if Self.invalidBatchStatuses.contains(status) {
                    // Permanently invalid batch: remove it instead of retrying forever.
                    self.dropFirstLocked(batch.count)
                    self.failureStreak = 0
                    self.retryAfter = nil
                    if !self.events.isEmpty { self.scheduleDrainLocked(after: Self.drainDelay) }
                } else {
                    // Rate limits, auth/config problems and server errors keep the
                    // queue (bounded by maxQueuedEvents) and back off exponentially.
                    self.scheduleRetryLocked()
                }
            }
        }
        currentTask = task
        task.resume()
    }

    private func dropFirstLocked(_ count: Int) {
        events.removeFirst(min(count, events.count))
        persistLocked()
    }

    static func resolvedProjectToken(
        infoValue: Any? = Bundle.main.object(forInfoDictionaryKey: "TalkTuckPostHogToken"),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let raw = environment["TALKTUCK_POSTHOG_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return raw
        }
        if let raw = (infoValue as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) {
            return raw
        }
        return ""
    }

    static func resolvedEndpoint(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let raw = environment["TALKTUCK_POSTHOG_HOST"], !raw.isEmpty, let base = URL(string: raw) {
            let loopback = base.host == "localhost" || base.host == "127.0.0.1" || base.host == "::1"
            guard base.scheme == "https" || (base.scheme == "http" && loopback) else { return nil }
            return base.appendingPathComponent("batch/")
        }
        return defaultEndpoint
    }
}
