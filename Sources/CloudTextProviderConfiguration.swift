import Foundation
import Darwin

// MARK: - 思考强度（与 iPhone BYOKThinkingEffort 一致）

enum CloudThinkingEffort: String, CaseIterable, Identifiable {
    case off, low, medium, high, xhigh, max, enabled
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return L10n.text("关闭")
        case .low: return L10n.text("低")
        case .medium: return L10n.text("中")
        case .high: return L10n.text("高")
        case .xhigh: return L10n.text("很高")
        case .max: return L10n.text("最高")
        case .enabled: return L10n.text("深度思考")
        }
    }
}

// MARK: - 官方参考价（端口自 iPhone BYOKPricing）

struct CloudModelPrice: Equatable {
    enum Currency: String { case cny = "¥", usd = "$" }
    enum Note: String {
        case peak = "高峰时段价，空闲时段减半"
        case scheduledIncrease = "价格将按官网公布的时间上调"
        case longContext = "长上下文价格更高"
        case limitedTime = "限时折扣价"
    }
    var input: Double
    var output: Double
    var currency: Currency
    var note: Note?
    init(input: Double, output: Double, currency: Currency, note: Note? = nil) {
        self.input = input; self.output = output; self.currency = currency; self.note = note
    }
}

enum CloudTextPricing {
    /// 标准按量官方标价（每百万 tokens），与 iPhone 端同一份清单。
    private static let rates: [CloudTextProvider: [String: CloudModelPrice]] = [
        .deepseek: [
            "deepseek-flash": .init(input: 2, output: 8, currency: .cny, note: .peak),
            "deepseek-v4-pro": .init(input: 9, output: 27, currency: .cny, note: .peak),
        ],
        .qwen: [
            "qwen3.7-plus": .init(input: 2, output: 8, currency: .cny),
            "qwen3.8-max": .init(input: 12, output: 36, currency: .cny),
            "qwen3.8-flash": .init(input: 0.8, output: 2.7, currency: .cny, note: .limitedTime),
        ],
        .zhipu: [
            "glm-5.3": .init(input: 8, output: 28, currency: .cny),
            "glm-5.3-flash": .init(input: 0.8, output: 2.8, currency: .cny),
        ],
        .minimax: [
            "MiniMax-M3.1-Flash": .init(input: 1, output: 4, currency: .cny),
            "MiniMax-M4": .init(input: 5, output: 20, currency: .cny),
            "MiniMax-M4-Highspeed": .init(input: 10, output: 40, currency: .cny),
            "DeepSeek-Flash": .init(input: 2, output: 8, currency: .cny, note: .peak),
            "MiniMax-M3": .init(input: 2.1, output: 8.4, currency: .cny, note: .longContext),
        ],
        .kimi: [
            "kimi-k3.1-pro": .init(input: 13, output: 68, currency: .cny),
            "kimi-k3.1-pro-highspeed": .init(input: 26, output: 136, currency: .cny),
        ],
        .doubao: [
            "doubao-seed-2-1-pro-260915": .init(input: 6, output: 30, currency: .cny),
        ],
        .mimo: [
            "mimo-v2.6-pro": .init(input: 3, output: 6, currency: .cny),
            "mimo-v2.6-flash": .init(input: 1, output: 2, currency: .cny),
            "mimo-v2.6-pro-ultraspeed": .init(input: 30, output: 60, currency: .cny),
        ],
        .meta: [
            "muse-spark-1.3": .init(input: 1.25, output: 4.25, currency: .usd),
            "muse-wonder-1.0": .init(input: 4, output: 20, currency: .usd),
            "muse-ember-1.0": .init(input: 0.1, output: 0.5, currency: .usd),
        ],
        .anthropic: [
            "claude-opus-5-5": .init(input: 4, output: 20, currency: .usd),
            "claude-sonnet-5-5": .init(input: 2, output: 10, currency: .usd),
            "claude-haiku-5-5": .init(input: 0.1, output: 0.5, currency: .usd, note: .longContext),
            "claude-fable-5-2": .init(input: 8, output: 40, currency: .usd),
        ],
        .openai: [
            "gpt-6.2-sol": .init(input: 2, output: 10, currency: .usd),
            "gpt-6.2-astra": .init(input: 8, output: 40, currency: .usd),
            "gpt-6.1-terra": .init(input: 1, output: 5, currency: .usd),
            "gpt-6.1-sol": .init(input: 2, output: 10, currency: .usd),
            "gpt-6.3-astra": .init(input: 8, output: 40, currency: .usd),
        ],
        .gemini: [
            "gemini-3.8-flash": .init(input: 0.75, output: 3.75, currency: .usd, note: .scheduledIncrease),
            "gemini-4-hydrogen": .init(input: 1.5, output: 7.5, currency: .usd),
            "gemini-4-neon": .init(input: 3, output: 15, currency: .usd),
            "gemini-4-argon": .init(input: 2, output: 10, currency: .usd, note: .scheduledIncrease),
        ],
    ]

    static func price(for provider: CloudTextProvider, model: String) -> CloudModelPrice? {
        rates[provider]?[model]
    }

    /// 当前选中模型的一句话价格说明（详情页「模型」卡片）。
    static func summary(for provider: CloudTextProvider, model: String) -> String {
        if provider.isSubscription { return L10n.text("按订阅套餐计费，超出套餐的部分按服务商规则计价。") }
        guard let price = price(for: provider, model: model) else {
            return L10n.text("未列出官方单价，请以服务商价格页为准。")
        }
        let unit = L10n.text("百万 tokens")
        var text = L10n.format("官方参考价：输入 {0} / {1}，输出 {2} / {3}",
                               amount(price.input, price.currency), unit,
                               amount(price.output, price.currency), unit)
        if let note = price.note { text += " " + L10n.text(note.rawValue) }
        return text
    }

    /// 价格清单里每个模型一行的紧凑写法。
    static func compact(for provider: CloudTextProvider, model: String) -> String {
        if provider.isSubscription { return L10n.text("套餐内") }
        guard let price = price(for: provider, model: model) else { return L10n.text("以官网为准") }
        return L10n.format("输入 {0} · 输出 {1} / 百万 tokens",
                           amount(price.input, price.currency),
                           amount(price.output, price.currency))
    }

    static func pricingURL(for provider: CloudTextProvider) -> URL? {
        let address: String
        switch provider {
        case .deepseek: address = "https://api-docs.deepseek.com/zh-cn/quick_start/pricing"
        case .qwen: address = "https://help.aliyun.com/zh/model-studio/model-pricing"
        case .qwenCoding: address = "https://bailian.console.aliyun.com/cn-beijing/subscription/coding-plan"
        case .qwenToken: address = "https://bailian.console.aliyun.com/cn-beijing/subscription/token-plan/personal"
        case .zhipu, .zhipuPlan: address = "https://bigmodel.cn/pricing"
        case .minimax: address = "https://platform.minimaxi.com/docs/guides/pricing-paygo"
        case .minimaxPlan: address = "https://platform.minimaxi.com/subscribe/token-plan"
        case .kimi: address = "https://platform.kimi.com/docs/pricing/chat"
        case .kimiPlan: address = "https://www.kimi.com/code"
        case .doubao, .doubaoPlan: address = "https://www.volcengine.com/product/ark"
        case .mimo: address = "https://mimo.mi.com/docs/zh-CN/pricing"
        case .mimoPlan: address = "https://mimo.mi.com/docs/zh-CN/price/token-plan"
        case .openai: address = "https://platform.openai.com/docs/pricing"
        case .anthropic: address = "https://platform.claude.com/docs/en/about-claude/pricing"
        case .meta: address = "https://dev.meta.ai/"
        case .gemini: address = "https://ai.google.dev/gemini-api/docs/pricing?hl=zh-cn"
        case .opencodeGo: address = "https://opencode.ai/docs/console/go"
        }
        return URL(string: address)
    }

    private static func amount(_ value: Double, _ currency: CloudModelPrice.Currency) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let number = formatter.string(from: NSNumber(value: value)) ?? String(value)
        return currency.rawValue + number
    }
}

// MARK: - 接口地址校验与覆盖（与 iPhone CustomProviderValidation / BYOKEndpointStore 一致）

enum CloudEndpointValidation {
    static func baseURLError(_ raw: String, allowsPublicHTTP: Bool = false) -> String? {
        let invalid = L10n.text("请输入有效的 Base URL")
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: value), let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return invalid }
        guard scheme == "https" || scheme == "http" else { return invalid }
        if scheme == "http", !allowsPublicHTTP, !isLocalHost(host) { return L10n.text("公网地址必须使用 https") }
        return nil
    }

    static func normalizedBaseURL(_ raw: String, allowsPublicHTTP: Bool = false) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: value), let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return nil }
        guard scheme == "https" || scheme == "http" else { return nil }
        if scheme == "http", !allowsPublicHTTP, !isLocalHost(host) { return nil }
        components.scheme = scheme
        components.host = host.lowercased()
        var path = components.percentEncodedPath
        while path.contains("//") { path = path.replacingOccurrences(of: "//", with: "/") }
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        components.percentEncodedPath = path
        return components.url
    }

    static func isLocalHost(_ host: String) -> Bool {
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if name == "localhost" { return true }
        var v4 = in_addr()
        if inet_pton(AF_INET, name, &v4) == 1 {
            return withUnsafeBytes(of: &v4) { localIPv4(Array($0)) }
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, name, &v6) == 1 {
            return withUnsafeBytes(of: &v6) { raw in
                let b = Array(raw)
                if b.prefix(10).allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {
                    return localIPv4(Array(b[12..<16]))
                }
                return (b.prefix(15).allSatisfy { $0 == 0 } && b[15] == 1)
                    || (b[0] & 0xfe == 0xfc) || (b[0] == 0xfe && b[1] & 0xc0 == 0x80)
            }
        }
        if name.allSatisfy({ $0.isNumber }) { return false }
        return name.hasSuffix(".local") || (!name.contains(".") && !name.contains(":"))
    }

    private static func localIPv4(_ b: [UInt8]) -> Bool {
        b.count == 4 && (b[0] == 10 || b[0] == 127 ||
            (b[0] == 172 && (16...31).contains(b[1])) ||
            (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254))
    }
}

enum CloudEndpointStore {
    static func key(_ provider: CloudTextProvider) -> String { "talktuck.byok.baseURL." + provider.rawValue }

    static func saved(_ provider: CloudTextProvider, defaults: UserDefaults = .standard) -> String? {
        guard let value = defaults.string(forKey: key(provider)) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func resolved(for provider: CloudTextProvider, defaults: UserDefaults = .standard) -> URL {
        guard let value = saved(provider, defaults: defaults),
              CloudEndpointValidation.baseURLError(value) == nil,
              let url = CloudEndpointValidation.normalizedBaseURL(value) else { return provider.defaultBaseURL }
        return url
    }

    /// 保存规范化后的地址：空字符串表示恢复官方地址；返回面向用户的错误，成功返回 nil。
    static func save(_ raw: String, for provider: CloudTextProvider, defaults: UserDefaults = .standard) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { clear(for: provider, defaults: defaults); return nil }
        if let error = CloudEndpointValidation.baseURLError(trimmed) { return error }
        guard let url = CloudEndpointValidation.normalizedBaseURL(trimmed) else {
            return L10n.text("请输入有效的 Base URL")
        }
        defaults.set(url.absoluteString, forKey: key(provider))
        return nil
    }

    static func clear(for provider: CloudTextProvider, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(provider))
    }

    static func saveForPreview(_ raw: String, for provider: CloudTextProvider) {
        _ = save(raw, for: provider)
    }
}

// MARK: - 连接测试客户端（请求形态与 iPhone BYOKClient 一致）

enum CloudTextError: Error, Equatable {
    case missingKey, authentication, balance, rateLimit, timeout, offline, tls, network, invalidResponse

    var message: String {
        switch self {
        case .missingKey: return L10n.text("请先保存 API Key。")
        case .authentication: return L10n.text("API Key 无效或无权访问模型，请检查配置。")
        case .balance: return L10n.text("模型账户余额不足（HTTP 402），请检查服务商账户。")
        case .rateLimit: return L10n.text("模型请求被限流（HTTP 429），请稍后重试。")
        case .timeout: return L10n.text("请求超时，请检查网络后重试。")
        case .offline: return L10n.text("设备当前没有网络连接，请联网后重试。")
        case .tls: return L10n.text("安全连接失败，请检查网络或代理设置。")
        case .network: return L10n.text("网络或服务暂不可用，请稍后重试。")
        case .invalidResponse: return L10n.text("模型返回的内容不完整或无法解析。")
        }
    }
}

enum CloudTextClient {
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// 发送一条最小对话请求；用于「测试」按钮。
    static func testConnection(provider: CloudTextProvider, key: String, model: String, effort: CloudThinkingEffort) async throws {
        _ = try await complete(provider: provider, key: key, model: model, effort: effort,
                               system: "Reply briefly.", prompt: "Hello.", maxTokens: 1800)
    }

    static func complete(provider: CloudTextProvider, key: String, model: String, effort: CloudThinkingEffort,
                         system: String, prompt: String, maxTokens: Int) async throws -> String {
        let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else { throw CloudTextError.missingKey }
        let base = provider.baseURL
        let usesAnthropic = provider == .anthropic
        let usesResponses = provider == .openai && model.hasPrefix("gpt-6")
        let url: URL
        if usesAnthropic { url = base.appendingPathComponent("messages") }
        else if usesResponses { url = base.appendingPathComponent("responses") }
        else { url = provider.completionURL }

        // 与 iPhone 一致：启用思考时给推理留足 token 预算。
        let limit = effort == .off ? maxTokens : max(16384, maxTokens)
        var body: [String: Any]
        if usesAnthropic {
            body = ["model": model, "messages": [["role": "user", "content": prompt]],
                    "max_tokens": limit, "thinking": ["type": "adaptive"],
                    "output_config": ["effort": effort.rawValue], "system": system, "stream": false]
        } else if usesResponses {
            body = ["model": model,
                    "input": [["role": "system", "content": system], ["role": "user", "content": prompt]],
                    "store": false, "stream": false, "include": ["reasoning.encrypted_content"],
                    "reasoning": ["effort": effort == .off ? "none" : effort.rawValue],
                    "max_output_tokens": limit]
        } else {
            body = ["model": model,
                    "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]],
                    "stream": false, "max_tokens": limit]
            provider.applyThinking(to: &body, effort: effort)
            if provider == .mimo || provider == .mimoPlan, let value = body.removeValue(forKey: "max_tokens") {
                body["max_completion_tokens"] = value
            }
        }

        var request = URLRequest(url: url, timeoutInterval: usesAnthropic || usesResponses ? 300 : 90)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if usesAnthropic {
            request.setValue(secret, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
            if provider == .opencodeGo {
                request.setValue("talktuck-" + UUID().uuidString.lowercased(), forHTTPHeaderField: "x-opencode-session")
            }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = request.timeoutInterval
        config.timeoutIntervalForResource = usesAnthropic || usesResponses ? 600 : 180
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
        return try decode(data: data, usesAnthropic: usesAnthropic, usesResponses: usesResponses)
    }

    private static func decode(data: Data, usesAnthropic: Bool, usesResponses: Bool) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudTextError.invalidResponse
        }
        if usesAnthropic {
            guard let stop = root["stop_reason"] as? String, stop == "end_turn" || stop == "tool_use",
                  let blocks = root["content"] as? [[String: Any]] else { throw CloudTextError.invalidResponse }
            let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CloudTextError.invalidResponse }
            return text
        }
        if usesResponses {
            guard let status = root["status"] as? String, status == "completed",
                  let output = root["output"] as? [[String: Any]] else { throw CloudTextError.invalidResponse }
            var text = ""
            for item in output where item["type"] as? String == "message" {
                for part in item["content"] as? [[String: Any]] ?? [] {
                    if part["type"] as? String == "refusal" { throw CloudTextError.invalidResponse }
                    if part["type"] as? String == "output_text", let value = part["text"] as? String { text += value }
                }
            }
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