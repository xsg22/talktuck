import Foundation
import OSLog

/// Anonymous product analytics events for the Mac app, on by default and
/// opt-out from Settings → 数据与隐私. Only allowlisted event names and
/// low-cardinality properties leave the device; no transcripts, recordings,
/// titles, account identities, device identifiers or advertising IDs are used.
/// Events carry a random, locally generated install id and are sent in batches
/// to the TalkTuck server, which relays them to PostHog without the client IP.
/// Mirrors the iOS client and shares the server-side allowlist in
/// `server/src/usage-analytics.ts`; adjust both together.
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

    static let events: [String: [String: Rule]] = [
        "app_open": [:],
        "page_view": ["page": .oneOf(pages)],
        "feature_use": ["feature": .oneOf(features)],
        "export": ["kind": .oneOf(exportKinds)],
        "recording_end": [
            "outcome": .oneOf(["saved", "failed"]),
            "duration": .oneOf(["lt1m", "1to10m", "10to60m", "gt60m"]),
            "auto": .flag
        ],
        "transcription_end": [
            "outcome": .oneOf(["success", "failed", "cancelled"]),
            "engine": .oneOf(["local", "cloud"])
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
    private static let maxQueuedEvents = 400
    private static let maxBatchEvents = 40
    private static let maxEventAge: TimeInterval = 14 * 24 * 3600
    private static let triggerThreshold = 10
    /// Same service origin as the account API. The route validates a platform
    /// header and relays allowlisted events to PostHog.
    static let defaultAPIBase = URL(string: "https://xueshengguo.com/talktuck")!

    private let logger = Logger(subsystem: "com.xsg.talktuck", category: "usage-analytics")
    private let defaults: UserDefaults
    private let queue: DispatchQueue
    private let fileURL: URL?
    private let endpoint: URL?
    private let session: URLSession
    private let appVersion: String
    private let appBuild: String
    private var events: [UsageAnalyticsEvent] = []
    private var loaded = false
    private var flushing = false
    private var retryAfter: Date?

    init(defaults: UserDefaults = .standard,
         fileURL: URL? = nil,
         endpoint: URL? = nil,
         session: URLSession? = nil,
         appVersion: String? = nil,
         appBuild: String? = nil,
         queue: DispatchQueue? = nil) {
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
        self.endpoint = endpoint ?? Self.batchEndpoint(base: Self.resolvedBaseURL())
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
            flushIfNeeded()
        } else {
            defaults.set(false, forKey: Self.enabledDefaultsKey)
            defaults.removeObject(forKey: Self.installDefaultsKey)
            queue.async { [self] in
                events = []
                retryAfter = nil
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
                events.removeFirst(events.count - Self.maxQueuedEvents)
            }
            persistLocked()
            if events.count >= Self.triggerThreshold { flushLocked() }
        }
    }

    /// Called when the app becomes active and after opt-in.
    func flushIfNeeded() {
        logger.debug("flush requested")
        queue.async { [self] in flushLocked(force: true) }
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

    private func flushLocked(force: Bool = false) {
        guard !flushing else { logger.debug("flush skipped busy"); return }
        loadLockedIfNeeded()
        let current = Date()
        if !force, let retryAfter, current < retryAfter { logger.debug("flush skipped backoff"); return }
        guard !events.isEmpty else { logger.debug("flush skipped empty"); return }
        let cutoff = current.addingTimeInterval(-Self.maxEventAge)
        events.removeAll { Date(timeIntervalSince1970: Double($0.ts) / 1000) < cutoff }
        guard !events.isEmpty else { persistLocked(); return }
        guard let endpoint, let installID = installIDIfNeeded() else { logger.debug("flush skipped no endpoint"); return }

        let batch = Array(events.prefix(Self.maxBatchEvents))
        let payload: [String: Any] = [
            "v": 1,
            "installId": installID,
            "platform": "macos",
            "appVersion": appVersion,
            "build": appBuild,
            "events": batch.map { event -> [String: Any] in
                var object: [String: Any] = ["name": event.name, "ts": event.ts]
                if !event.props.isEmpty { object["props"] = event.props.mapValues(\.jsonObject) }
                return object
            }
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { logger.debug("flush skipped encoding"); return }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        flushing = true
        session.dataTask(with: request) { [weak self] _, response, error in
            guard let self else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            self.logger.debug("flush finished status=\(status) error=\(error.map { String(describing: $0) } ?? "none")")
            self.queue.async {
                self.flushing = false
                if error != nil {
                    self.retryAfter = Date().addingTimeInterval(60)
                    return
                }
                if (200..<300).contains(status) {
                    self.dropFirstLocked(batch.count)
                    self.retryAfter = nil
                    if !self.events.isEmpty { self.flushLocked(force: true) }
                } else if (400..<500).contains(status) {
                    // Permanently invalid batch: remove it instead of retrying forever.
                    self.dropFirstLocked(batch.count)
                    self.retryAfter = nil
                } else {
                    self.retryAfter = Date().addingTimeInterval(120)
                }
            }
        }.resume()
    }

    private func dropFirstLocked(_ count: Int) {
        events.removeFirst(min(count, events.count))
        persistLocked()
    }

    static func resolvedBaseURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let override = environment["TALKTUCK_USAGE_API_BASE_URL"], !override.isEmpty {
            return URL(string: override)
        }
        return defaultAPIBase
    }

    static func batchEndpoint(base: URL?) -> URL? {
        guard let base else { return nil }
        let loopback = base.host == "localhost" || base.host == "127.0.0.1" || base.host == "::1"
        guard base.scheme == "https" || (base.scheme == "http" && loopback) else { return nil }
        return base.appendingPathComponent("v1/usage/batch")
    }
}
