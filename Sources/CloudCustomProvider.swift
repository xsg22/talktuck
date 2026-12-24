import Foundation

// MARK: - 自定义提供商（与 iPhone BYOK.swift 的 CustomProvider / CustomAPI / CustomThinkingStyle 一致）

enum CustomAPI: String, Codable, CaseIterable, Identifiable {
    case openAICompletions, anthropicMessages
    var id: String { rawValue }
    var title: String {
        switch self {
        case .openAICompletions: return "OpenAI Chat Completions"
        case .anthropicMessages: return "Anthropic Messages"
        }
    }
}

enum CustomThinkingStyle: String, Codable, CaseIterable, Identifiable {
    case none, reasoningEffort, thinkingType, enableThinking
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return L10n.text("不发送")
        case .reasoningEffort: return "reasoning_effort"
        case .thinkingType: return "thinking.type"
        case .enableThinking: return "enable_thinking"
        }
    }
}

struct CloudCustomProvider: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var api: CustomAPI
    var baseURL: String
    var usesFullURL: Bool?
    var modelID: String
    var thinking: CustomThinkingStyle
    var createdAt: Date
    var updatedAt: Date

    var usesFullURLResolved: Bool { usesFullURL == true }
    var displayName: String { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L10n.text("自定义提供商") : name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var endpoint: URL? { CloudCustomProviderValidation.endpointURL(for: self) }
    var isInsecure: Bool { URL(string: baseURL)?.scheme?.lowercased() == "http" }

    /// 与 iPhone `CustomProvider.efforts` 一致：仅 OpenAI Chat Completions 支持思考参数。
    var efforts: [CloudThinkingEffort] {
        guard api == .openAICompletions else { return [.off] }
        switch thinking {
        case .none: return [.off]
        case .reasoningEffort: return [.off, .low, .medium, .high, .xhigh, .max]
        case .thinkingType: return [.off, .enabled]
        case .enableThinking: return [.off, .low, .high]
        }
    }

    func applyThinking(to body: inout [String: Any], effort: CloudThinkingEffort) {
        guard api == .openAICompletions else { return }
        switch thinking {
        case .none: break
        case .reasoningEffort:
            if effort != .off { body["reasoning_effort"] = effort.rawValue }
        case .thinkingType:
            body["thinking"] = ["type": effort == .off ? "disabled" : "enabled"]
        case .enableThinking:
            body["enable_thinking"] = effort != .off
            if effort == .low { body["thinking_budget"] = 1024 }
            if effort == .high { body["thinking_budget"] = 8192 }
        }
    }

    func acceptsCredential(_ value: String) -> Bool { !value.contains(where: \.isNewline) }
}

// MARK: - 校验规则（与 iPhone CustomProviderValidation 一致）

enum CloudCustomProviderValidation {
    static let reservedNames: [String] = {
        var names: [String] = []
        for provider in CloudTextProvider.allCases {
            names.append(contentsOf: [provider.name, provider.displayName, provider.rawValue])
        }
        names.append(contentsOf: [
            "阿里云百炼 (Qwen)", "Alibaba Cloud Bailian (Qwen)", "百炼", "智谱 GLM", "Zhipu GLM",
            "豆包（火山方舟）", "Doubao (Volcano Ark)", "MiniMax (海螺)", "MiniMax (Hailuo)",
            "Kimi (Moonshot)", "Moonshot", "小米 MiMo", "Xiaomi MiMo", "Meta", "OpenAI",
            "Anthropic", "Google", "Gemini", "ChatGPT", "GPT", "Claude", "火山方舟", "Volcano Ark",
            "OpenCode Go", "自定义提供商"
        ])
        return names
    }()

    static func normalizedName(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func nameError(_ value: String, excluding id: UUID?, in providers: [CloudCustomProvider]) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...24).contains(trimmed.count), !trimmed.contains(where: \.isNewline),
              trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return L10n.text("请输入 1–24 个字符的名称")
        }
        let normalized = normalizedName(trimmed)
        if providers.contains(where: { $0.id != id && normalizedName($0.name) == normalized }) {
            return L10n.text("名称已被使用")
        }
        if reservedNames.contains(where: { normalizedName($0) == normalized }) {
            return L10n.text("名称已被使用")
        }
        return nil
    }

    private static func normalizedAddress(_ raw: String, allowsPublicHTTP: Bool, allowsQuery: Bool) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: value), let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              allowsQuery || components.query == nil, components.fragment == nil else { return nil }
        guard scheme == "https" || scheme == "http" else { return nil }
        if scheme == "http", !allowsPublicHTTP, !CloudEndpointValidation.isLocalHost(host) { return nil }
        components.scheme = scheme
        components.host = host.lowercased()
        var path = components.percentEncodedPath
        while path.contains("//") { path = path.replacingOccurrences(of: "//", with: "/") }
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        components.percentEncodedPath = path
        return components.url
    }

    static func strippingEndpointSuffix(from url: URL, api: CustomAPI) -> URL {
        let suffix: String
        switch api {
        case .openAICompletions: suffix = "/chat/completions"
        case .anthropicMessages: suffix = "/messages"
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var path = components.percentEncodedPath
        guard path.count > suffix.count, path.lowercased().hasSuffix(suffix) else { return url }
        path.removeLast(suffix.count)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        components.percentEncodedPath = path
        return components.url ?? url
    }

    static func normalizedBaseURL(_ raw: String, api: CustomAPI, allowsPublicHTTP: Bool = true) -> URL? {
        guard let url = normalizedAddress(raw, allowsPublicHTTP: allowsPublicHTTP, allowsQuery: false) else { return nil }
        return strippingEndpointSuffix(from: url, api: api)
    }

    static func normalizedEndpointURL(_ raw: String, api: CustomAPI, usesFullURL: Bool, allowsPublicHTTP: Bool = true) -> URL? {
        if usesFullURL {
            return normalizedAddress(raw, allowsPublicHTTP: allowsPublicHTTP, allowsQuery: true)
        }
        return normalizedBaseURL(raw, api: api, allowsPublicHTTP: allowsPublicHTTP)
    }

    static func endpointError(_ raw: String, usesFullURL: Bool) -> String? {
        let invalid = L10n.text(usesFullURL ? "请输入有效的完整 URL" : "请输入有效的 Base URL")
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: value), let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              usesFullURL || components.query == nil, components.fragment == nil else { return invalid }
        guard scheme == "https" || scheme == "http" else { return invalid }
        return nil
    }

    /// 保存/请求使用的完整 URL；无效时返回 nil。
    static func resolvedURL(baseURL: String, api: CustomAPI, usesFullURL: Bool) -> URL? {
        guard let normalized = normalizedEndpointURL(baseURL, api: api, usesFullURL: usesFullURL, allowsPublicHTTP: true) else { return nil }
        if usesFullURL { return normalized }
        switch api {
        case .openAICompletions: return normalized.appendingPathComponent("chat/completions")
        case .anthropicMessages: return normalized.appendingPathComponent("messages")
        }
    }

    static func endpointURL(for provider: CloudCustomProvider) -> URL? {
        resolvedURL(baseURL: provider.baseURL, api: provider.api, usesFullURL: provider.usesFullURLResolved)
    }
}

// MARK: - 获取模型列表（与 iPhone CustomModelCatalog 一致）

enum CloudCustomModelCatalogError: Error, Equatable {
    case authentication, notFound, rateLimit, server, invalidResponse, timeout, network

    var message: String {
        switch self {
        case .authentication: return L10n.text("API Key 无效或无权读取模型列表。")
        case .notFound: return L10n.text("未找到模型列表接口，请检查 Base URL。")
        case .rateLimit: return L10n.text("请求过于频繁，请稍后重试。")
        case .server: return L10n.text("模型服务暂时不可用，请稍后重试。")
        case .invalidResponse: return L10n.text("服务返回的模型列表无法识别。")
        case .timeout: return L10n.text("请求超时，请检查网络后重试。")
        case .network: return L10n.text("无法连接，请检查 Base URL 和网络。")
        }
    }
}

enum CloudCustomModelCatalog {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func candidateURLs(for baseURL: URL) -> [URL] {
        let primary = baseURL.appendingPathComponent("models")
        let path = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.isEmpty {
            return [primary, baseURL.appendingPathComponent("v1").appendingPathComponent("models")]
        }
        return [primary]
    }

    static func candidateURLs(for url: URL, usesFullURL: Bool, api: CustomAPI) -> [URL] {
        guard usesFullURL else { return candidateURLs(for: url) }
        let base = CloudCustomProviderValidation.strippingEndpointSuffix(from: url, api: api)
        if base != url { return candidateURLs(for: base) }
        var candidates = candidateURLs(for: url.deletingLastPathComponent())
        if var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.path = "/v1/models"
            components.percentEncodedPath = "/v1/models"
            if let fallback = components.url, !candidates.contains(fallback) { candidates.append(fallback) }
        }
        return candidates
    }

    static func fetch(baseURL: URL, api: CustomAPI, key: String, usesFullURL: Bool = false) async throws -> [String] {
        let credential = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !credential.contains(where: \.isNewline) else { throw CloudCustomModelCatalogError.authentication }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.urlCache = nil
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var lastError = CloudCustomModelCatalogError.network
        for url in candidateURLs(for: baseURL, usesFullURL: usesFullURL, api: api) {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            switch api {
            case .openAICompletions:
                if !credential.isEmpty { request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization") }
            case .anthropicMessages:
                if !credential.isEmpty { request.setValue(credential, forHTTPHeaderField: "x-api-key") }
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            }
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw CloudCustomModelCatalogError.invalidResponse }
                if (200..<300).contains(http.statusCode) {
                    guard data.count <= 1_048_576 else { throw CloudCustomModelCatalogError.invalidResponse }
                    return try parse(data)
                }
                if http.statusCode == 404 {
                    lastError = .notFound
                    continue
                }
                switch http.statusCode {
                case 401, 403: throw CloudCustomModelCatalogError.authentication
                case 429: throw CloudCustomModelCatalogError.rateLimit
                case 500...599: throw CloudCustomModelCatalogError.server
                default: throw CloudCustomModelCatalogError.invalidResponse
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as CloudCustomModelCatalogError {
                if error == .notFound { lastError = error; continue }
                throw error
            } catch let error as URLError {
                if error.code == .timedOut { throw CloudCustomModelCatalogError.timeout }
                if error.code == .cancelled { throw CancellationError() }
                throw CloudCustomModelCatalogError.network
            } catch {
                throw CloudCustomModelCatalogError.network
            }
        }
        throw lastError
    }

    static func parse(_ data: Data) throws -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { throw CloudCustomModelCatalogError.invalidResponse }
        var raw: [String] = []
        if let object = json as? [String: Any] {
            if let items = object["data"] as? [[String: Any]] {
                raw = items.compactMap { $0["id"] as? String }
            } else if let items = object["models"] as? [[String: Any]] {
                raw = items.compactMap { item in
                    if let id = item["id"] as? String { return id }
                    guard let name = item["name"] as? String else { return nil }
                    return name.hasPrefix("models/") ? String(name.dropFirst("models/".count)) : name
                }
            } else if let items = object["data"] as? [String] {
                raw = items
            }
        } else if let items = json as? [[String: Any]] {
            raw = items.compactMap { ($0["id"] as? String) ?? ($0["name"] as? String) }
        } else if let items = json as? [String] {
            raw = items
        }
        var seen = Set<String>(), ids: [String] = []
        for value in raw {
            let id = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !id.contains(where: \.isNewline), seen.insert(id).inserted else { continue }
            ids.append(id)
        }
        guard !ids.isEmpty else { throw CloudCustomModelCatalogError.invalidResponse }
        return ids
    }
}

// MARK: - 存储（与 iPhone CustomProviderStore 同一 UserDefaults 键与 Keychain 身份）

enum CloudCustomProviderStore {
    static let defaultsKey = "talktuck.customProviders.v1"

    static func load(from defaults: UserDefaults = .standard) -> [CloudCustomProvider] {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([CloudCustomProvider].self, from: data) else { return [] }
        var seen: Set<UUID> = [], output: [CloudCustomProvider] = []
        for provider in decoded where !seen.contains(provider.id) { seen.insert(provider.id); output.append(provider) }
        return output
    }

    static func saveAll(_ providers: [CloudCustomProvider], to defaults: UserDefaults = .standard) -> Bool {
        guard let data = try? JSONEncoder().encode(providers) else { return false }
        defaults.set(data, forKey: defaultsKey)
        return true
    }

    /// Keychain service 为 `com.xsg.talktuck.custom.<uuid 小写>.byok`，与 iPhone `BYOKKey.query(_ ref:)` 一致。
    static func keyID(_ id: UUID) -> String { "custom." + id.uuidString.lowercased() }
    static func consentKey(_ id: UUID) -> String { "talktuck.byok.consent.v1.custom." + id.uuidString }
    static func effortKey(_ id: UUID) -> String { "talktuck.byok.effort.custom." + id.uuidString }
    /// 与 iPhone `ProviderRef.rawValue` 对自定义提供商的写法一致：`custom:<uuid 小写>`。
    static func selectionRaw(_ id: UUID) -> String { "custom:" + id.uuidString.lowercased() }
    static func selectedID(from raw: String?) -> UUID? {
        guard let raw, raw.lowercased().hasPrefix("custom:") else { return nil }
        return UUID(uuidString: String(raw.dropFirst("custom:".count)))
    }
}

// MARK: - 自定义提供商连接测试（请求形态与 iPhone BYOKClient 一致）

enum CloudCustomTextClient {
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func testConnection(provider: CloudCustomProvider, key: String, effort: CloudThinkingEffort) async throws {
        _ = try await complete(provider: provider, key: key, effort: effort,
                               system: "Reply briefly.", prompt: "Hello.", maxTokens: 1800)
    }

    static func complete(provider: CloudCustomProvider, key: String, effort: CloudThinkingEffort,
                         system: String, prompt: String, maxTokens: Int) async throws -> String {
        guard let url = provider.endpoint else { throw CloudTextError.network }
        let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard provider.acceptsCredential(secret) else { throw CloudTextError.missingKey }
        let usesAnthropic = provider.api == .anthropicMessages
        let appliedEffort = provider.efforts.contains(effort) ? effort : .off
        let limit = appliedEffort == .off ? maxTokens : max(16384, maxTokens)
        var body: [String: Any]
        if usesAnthropic {
            body = ["model": provider.modelID, "messages": [["role": "user", "content": prompt]],
                    "max_tokens": limit, "system": system, "stream": false]
        } else {
            body = ["model": provider.modelID,
                    "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]],
                    "stream": false, "max_tokens": limit]
            provider.applyThinking(to: &body, effort: appliedEffort)
        }

        var request = URLRequest(url: url, timeoutInterval: usesAnthropic ? 300 : 90)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if usesAnthropic {
            if !secret.isEmpty { request.setValue(secret, forHTTPHeaderField: "x-api-key") }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else if !secret.isEmpty {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = request.timeoutInterval
        config.timeoutIntervalForResource = usesAnthropic ? 600 : 180
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw CloudTextError.timeout
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: throw CloudTextError.offline
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid:
                throw CloudTextError.tls
            default: throw CloudTextError.network
            }
        } catch {
            throw CloudTextError.network
        }
        guard let http = response as? HTTPURLResponse else { throw CloudTextError.invalidResponse }
        switch http.statusCode {
        case 200: break
        case 401, 403: throw CloudTextError.authentication
        case 402: throw CloudTextError.balance
        case 429: throw CloudTextError.rateLimit
        default: throw CloudTextError.network
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CloudTextError.invalidResponse }
        if usesAnthropic {
            guard let stop = root["stop_reason"] as? String, stop == "end_turn" || stop == "tool_use",
                  let blocks = root["content"] as? [[String: Any]] else { throw CloudTextError.invalidResponse }
            let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CloudTextError.invalidResponse }
            return text
        }
        guard let choices = root["choices"] as? [[String: Any]], let first = choices.first,
              let message = first["message"] as? [String: Any], let content = message["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              first["finish_reason"] as? String == "stop" else { throw CloudTextError.invalidResponse }
        return content
    }
}