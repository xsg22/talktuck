import Foundation
import Security

// MARK: - 云端文本模型服务商（与 TalkTuck iPhone 的 BYOK 清单保持一致）

enum CloudTextProvider: String, CaseIterable, Identifiable {
    case deepseek, qwen, zhipu, minimax, kimi, doubao, mimo, openai, anthropic, meta, gemini
    case qwenCoding, qwenToken, zhipuPlan, minimaxPlan, kimiPlan, doubaoPlan, mimoPlan, opencodeGo

    var id: String { rawValue }
    static var apiProviders: [CloudTextProvider] { [.deepseek, .qwen, .zhipu, .minimax, .kimi, .doubao, .mimo, .openai, .anthropic, .meta, .gemini] }
    static var subscriptionProviders: [CloudTextProvider] { [.qwenCoding, .qwenToken, .zhipuPlan, .minimaxPlan, .kimiPlan, .doubaoPlan, .mimoPlan, .opencodeGo] }
    var isSubscription: Bool { !Self.apiProviders.contains(self) }

    var displayName: String {
        switch self {
        case .deepseek: return "DeepSeek"
        case .qwen: return L10n.text("阿里云百炼（Qwen）")
        case .qwenCoding: return L10n.text("百炼 Coding Plan")
        case .qwenToken: return L10n.text("百炼 Token Plan")
        case .zhipu: return L10n.text("智谱 GLM")
        case .zhipuPlan: return L10n.text("智谱 Coding Plan")
        case .minimax: return "MiniMax"
        case .minimaxPlan: return "MiniMax M Plan"
        case .kimi: return "Kimi"
        case .kimiPlan: return "Kimi Code"
        case .doubao: return L10n.text("豆包（火山方舟）")
        case .doubaoPlan: return L10n.text("火山方舟 Coding Plan")
        case .mimo: return L10n.text("小米 MiMo")
        case .mimoPlan: return L10n.text("小米 MiMo Token Plan")
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .meta: return "Meta"
        case .gemini: return "Gemini"
        case .opencodeGo: return "OpenCode Go"
        }
    }

    /// 列表副标题：计费方式 / 接口类型。
    var detail: String {
        isSubscription ? L10n.text("订阅套餐 · 专属 Key") : L10n.text("按量计费 · 官方 API")
    }

    var models: [String] {
        switch self {
        case .deepseek: return ["deepseek-flash", "deepseek-v4-pro"]
        case .qwen: return ["qwen3.8-flash", "qwen3.7-plus", "qwen3.8-max", "qwen4-max"]
        case .qwenCoding: return ["qwen3.8-flash", "qwen3.8-max", "qwen3.7-plus"]
        case .qwenToken: return ["qwen3.8-flash", "qwen3.7-plus", "qwen3.8-max", "qwen4-max"]
        case .zhipu: return ["glm-5.3-flash", "glm-5.3"]
        case .zhipuPlan: return ["glm-5.3-flash", "glm-5.3"]
        case .minimax: return ["MiniMax-M3.1-Flash", "MiniMax-M3"]
        case .minimaxPlan: return ["MiniMax-M3.1-Flash"]
        case .kimi: return ["kimi-k3.1-pro", "kimi-k3.1-pro-highspeed"]
        case .kimiPlan: return ["k3.1-pro", "k3.1-pro-highspeed", "k3", "k3-256k"]
        case .doubao: return ["doubao-seed-2-1-pro-260915"]
        case .doubaoPlan: return ["ark-code-latest", "glm-latest", "minimax-latest", "kimi-latest", "deepseek-latest"]
        case .mimo: return ["mimo-v2.6-flash", "mimo-v2.6-pro", "mimo-v2.6-pro-ultraspeed"]
        case .mimoPlan: return ["mimo-v2.6-flash", "mimo-v2.6-pro"]
        case .meta: return ["muse-spark-1.3", "muse-ember-1.0", "muse-wonder-1.0"]
        case .anthropic: return ["claude-sonnet-5-5", "claude-haiku-5-5", "claude-opus-5-5", "claude-fable-5-2"]
        case .openai: return ["gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-terra", "gpt-6.1-sol", "gpt-6.3-astra"]
        case .gemini: return ["gemini-3.8-flash", "gemini-4-hydrogen", "gemini-4-neon", "gemini-4-argon"]
        case .opencodeGo: return ["glm-5.3-flash", "glm-5.3", "deepseek-v4.1-flash", "deepseek-v4-pro", "kimi-k3", "kimi-k2.7-code", "mimo-v2.6-pro", "mimo-v2.6-flash"]
        }
    }

    var defaultModel: String { models.first ?? "" }

    /// 与 iPhone 端 BYOKKey 相同的钥匙串身份，方便两端排查与迁移。
    var keyID: String { self == .deepseek ? "deepseek" : rawValue }

    var defaultBaseURL: URL {
        let address: String
        switch self {
        case .deepseek: address = "https://api.deepseek.com/v1"
        case .qwen: address = "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .qwenCoding: address = "https://coding.dashscope.aliyuncs.com/v1"
        case .qwenToken: address = "https://token-plan.cn-beijing.maas.aliyuncs.com/compatible-mode/v1"
        case .zhipu: address = "https://open.bigmodel.cn/api/paas/v4"
        case .zhipuPlan: address = "https://open.bigmodel.cn/api/coding/paas/v4"
        case .minimax, .minimaxPlan: address = "https://api.minimax.io/v1"
        case .kimi: address = "https://api.moonshot.cn/v1"
        case .kimiPlan: address = "https://api.kimi.com/coding/v1"
        case .doubao: address = "https://ark.cn-beijing.volces.com/api/v3"
        case .doubaoPlan: address = "https://ark.cn-beijing.volces.com/api/coding/v3"
        case .mimo: address = "https://api.xiaomimimo.com/v1"
        case .mimoPlan: address = "https://token-plan-cn.xiaomimimo.com/v1"
        case .meta: address = "https://api.meta.ai/v1"
        case .anthropic: address = "https://api.anthropic.com/v1"
        case .openai: address = "https://api.openai.com/v1"
        case .gemini: address = "https://generativelanguage.googleapis.com/v1beta/openai"
        case .opencodeGo: address = "https://opencode.ai/inference/go/openai/v1"
        }
        return URL(string: address)!
    }

    var keyURL: URL {
        let address: String
        switch self {
        case .deepseek: address = "https://platform.deepseek.com/api_keys"
        case .qwen: address = "https://bailian.console.aliyun.com/cn-beijing/model/settings/api-key"
        case .qwenCoding: address = "https://bailian.console.aliyun.com/cn-beijing/subscription/coding-plan"
        case .qwenToken: address = "https://bailian.console.aliyun.com/cn-beijing/subscription/token-plan/personal"
        case .zhipu: address = "https://bigmodel.cn/usercenter/proj-mgmt/apikeys"
        case .zhipuPlan: address = "https://bigmodel.cn/apikey/coding-plan-per"
        case .minimax: address = "https://platform.minimax.io/console/keys"
        case .minimaxPlan: address = "https://platform.minimax.io/console/plan"
        case .kimi: address = "https://platform.kimi.com/console/api-keys"
        case .kimiPlan: address = "https://www.kimi.com/code/console"
        case .doubao, .doubaoPlan: address = "https://console.volcengine.com/ark/region:ark+cn-beijing/apikey"
        case .mimo, .mimoPlan: address = "https://platform.xiaomimimo.com/"
        case .meta: address = "https://dev.meta.ai/"
        case .anthropic: address = "https://platform.claude.com/settings/keys"
        case .openai: address = "https://platform.openai.com/api-keys"
        case .gemini: address = "https://aistudio.google.com/apikey"
        case .opencodeGo: address = "https://opencode.ai/console"
        }
        return URL(string: address)!
    }

    /// 订阅套餐的 Key 有独立前缀，混用会调不通，所以保存前先检查。
    func accepts(_ value: String) -> Bool {
        switch self {
        case .minimaxPlan: return value.hasPrefix("sk-cp-")
        case .minimax: return !value.hasPrefix("sk-cp-")
        case .qwenCoding, .qwenToken: return value.hasPrefix("sk-sp-")
        case .qwen: return !value.hasPrefix("sk-sp-")
        case .mimoPlan: return value.hasPrefix("tp-") || value.hasPrefix("ttp-")
        case .mimo: return !value.hasPrefix("tp-") && !value.hasPrefix("ttp-")
        default: return true
        }
    }

    var credentialHint: String? {
        switch self {
        case .minimaxPlan: return L10n.text("M Plan 的 Key 以 sk-cp- 开头。")
        case .minimax: return L10n.text("按量计费的 Key 不以 sk-cp- 开头。")
        case .qwenCoding, .qwenToken: return L10n.text("订阅套餐的 Key 以 sk-sp- 开头。")
        case .qwen: return L10n.text("按量计费的 Key 不以 sk-sp- 开头。")
        case .mimoPlan: return L10n.text("Token Plan 的 Key 以 tp- 或 ttp- 开头。")
        case .mimo: return L10n.text("按量计费的 Key 不以 tp- 或 ttp- 开头。")
        default: return nil
        }
    }
}

// MARK: - 云端语音模型服务商（与 iPhone 端云端语音转写一致）

enum CloudSpeechProvider: String, CaseIterable, Identifiable {
    case bailian, deepgram, bailianToken, mimoPlan, minimaxPlan

    var id: String { rawValue }
    static var apiProviders: [CloudSpeechProvider] { [.bailian, .deepgram] }
    static var subscriptionProviders: [CloudSpeechProvider] { [.bailianToken, .mimoPlan, .minimaxPlan] }
    var isSubscription: Bool { !Self.apiProviders.contains(self) }

    var title: String {
        switch self {
        case .bailian: return L10n.text("百炼 API")
        case .deepgram: return "Deepgram"
        case .bailianToken: return L10n.text("百炼 Token Plan")
        case .mimoPlan: return L10n.text("小米 MiMo Token Plan")
        case .minimaxPlan: return "MiniMax M Plan"
        }
    }

    var detail: String {
        switch self {
        case .bailian: return L10n.text("按量计费 · 阿里云百炼语音识别")
        case .deepgram: return L10n.text("按量计费 · Deepgram 语音识别")
        case .bailianToken: return L10n.text("订阅套餐 · 语音识别")
        case .mimoPlan: return L10n.text("订阅套餐 · 语音识别")
        case .minimaxPlan: return L10n.text("订阅套餐 · 语音识别")
        }
    }

    var keyURL: URL {
        let address: String
        switch self {
        case .bailian: address = "https://bailian.console.aliyun.com/cn-beijing/model/settings/api-key"
        case .deepgram: address = "https://console.deepgram.com/signup?jump=keys"
        case .bailianToken: address = "https://bailian.console.aliyun.com/cn-beijing/subscription/token-plan/personal"
        case .mimoPlan: address = "https://platform.xiaomimimo.com/"
        case .minimaxPlan: address = "https://platform.minimax.io/console/plan"
        }
        return URL(string: address)!
    }

    /// 与 iPhone 端一致的 Key 前缀规则（订阅套餐与按量计费不共用 Key）。
    func accepts(_ value: String) -> Bool {
        switch self {
        case .minimaxPlan: return value.hasPrefix("sk-cp-")
        case .bailianToken: return value.hasPrefix("sk-sp-")
        case .mimoPlan: return value.hasPrefix("tp-") || value.hasPrefix("ttp-")
        default: return true
        }
    }

    var credentialHint: String? {
        switch self {
        case .minimaxPlan: return L10n.text("M Plan 的 Key 以 sk-cp- 开头。")
        case .bailianToken: return L10n.text("订阅套餐的 Key 以 sk-sp- 开头。")
        case .mimoPlan: return L10n.text("Token Plan 的 Key 以 tp- 或 ttp- 开头。")
        default: return nil
        }
    }
}

// MARK: - 钥匙串

/// 文本模型 Key：`com.xsg.talktuck.<id>.byok` / account `api-key`，与 iPhone 端 BYOKKey 同一身份。
/// 语音模型 Key：`com.xsg.talktuck.cloud-asr.<provider>` / account `credentials`，与 iPhone 端 CloudASRCredentials 同一身份。
enum CloudKeyStore {
    enum Kind { case text(String), speech(String) }
    /// 预览/截图时用内存存储，避免自动化流程读取登录钥匙串触发系统授权弹窗。
    private static var memory: [String: String] = [:]
    private static var usesMemory: Bool { ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_PAGE"] != nil }

    private static func identity(_ kind: Kind) -> (service: String, account: String, id: String) {
        switch kind {
        case .text(let id): return ("com.xsg.talktuck.\(id).byok", "api-key", "text:" + id)
        case .speech(let raw): return ("com.xsg.talktuck.cloud-asr.\(raw)", "credentials", "speech:" + raw)
        }
    }
    private static func query(_ kind: Kind) -> [String: Any] {
        let id = identity(kind)
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: id.service, kSecAttrAccount as String: id.account, kSecAttrSynchronizable as String: false]
    }
    static func read(_ kind: Kind) -> String? {
        let memoryKey = identity(kind).id
        if usesMemory { return memory[memoryKey] }
        var query = query(kind); query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        switch kind {
        case .text: return String(data: data, encoding: .utf8)
        case .speech:
            let values = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
            return values["API Key"]
        }
    }
    static func save(_ kind: Kind, _ value: String) -> Bool {
        let memoryKey = identity(kind).id
        if usesMemory { memory[memoryKey] = value; return true }
        let data: Data?
        switch kind {
        case .text: data = value.data(using: .utf8)
        case .speech: data = try? JSONEncoder().encode(["API Key": value])
        }
        guard let data else { return false }
        let base = query(kind)
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        return SecItemAdd(base.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }
    static func delete(_ kind: Kind) -> Bool {
        let memoryKey = identity(kind).id
        if usesMemory { memory.removeValue(forKey: memoryKey); return true }
        let status = SecItemDelete(query(kind) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

// MARK: - 云端模型选择（启用了哪个服务商、每个服务商用哪个模型）

@MainActor final class CloudModelSettings: ObservableObject {
    static let shared = CloudModelSettings()
    private let defaults: UserDefaults
    private static let textKey = "talktuck.byok.text.enabled"
    private static let speechKey = "talktuck.cloud-asr.enabled"
    @Published private(set) var textEnabled: String?
    @Published private(set) var speechEnabled: String?
    @Published private(set) var revision = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        textEnabled = defaults.string(forKey: Self.textKey)
        speechEnabled = defaults.string(forKey: Self.speechKey)
    }

    var enabledTextProvider: CloudTextProvider? { textEnabled.flatMap(CloudTextProvider.init(rawValue:)) }
    var enabledSpeechProvider: CloudSpeechProvider? { speechEnabled.flatMap(CloudSpeechProvider.init(rawValue:)) }

    /// 读取已保存的 Key；Key 前缀不合规时仍返回原文，由界面提示「Key 格式不符」。
    func storedKey(_ kind: CloudKeyStore.Kind) -> String? {
        _ = revision
        return CloudKeyStore.read(kind)
    }
    func savedKey(for provider: CloudTextProvider) -> String? {
        guard let value = storedKey(.text(provider.keyID)), provider.accepts(value) else { return nil }
        return value
    }
    func savedKey(for provider: CloudSpeechProvider) -> String? {
        guard let value = storedKey(.speech(provider.rawValue)), provider.accepts(value) else { return nil }
        return value
    }

    @discardableResult
    func saveKey(_ kind: CloudKeyStore.Kind, _ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline), CloudKeyStore.save(kind, trimmed) else { return false }
        revision += 1
        return true
    }
    func removeKey(_ kind: CloudKeyStore.Kind) {
        guard CloudKeyStore.delete(kind) else { return }
        switch kind {
        case .text(let id):
            if textEnabled == id { setTextEnabled(nil) }
        case .speech(let raw):
            if speechEnabled == raw { setSpeechEnabled(nil) }
        }
        revision += 1
    }

    func setTextEnabled(_ provider: CloudTextProvider?) {
        textEnabled = provider?.rawValue
        if let raw = provider?.rawValue { defaults.set(raw, forKey: Self.textKey) } else { defaults.removeObject(forKey: Self.textKey) }
    }
    func setSpeechEnabled(_ provider: CloudSpeechProvider?) {
        speechEnabled = provider?.rawValue
        if let raw = provider?.rawValue { defaults.set(raw, forKey: Self.speechKey) } else { defaults.removeObject(forKey: Self.speechKey) }
    }

    func model(for provider: CloudTextProvider) -> String {
        let saved = (defaults.string(forKey: "talktuck.byok.model." + provider.rawValue) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return saved.isEmpty ? provider.defaultModel : saved
    }
    func setModel(_ value: String, for provider: CloudTextProvider) {
        guard !value.isEmpty, !value.contains(where: \.isNewline) else { return }
        defaults.set(value, forKey: "talktuck.byok.model." + provider.rawValue)
        revision += 1
    }
}

/// 进程内共享的本地文本模型存储：下载几 GB 的权重后校验耗时较长，切换菜单再回来不重复核验。
@MainActor enum SharedModelStores {
    static let optionalModels = OptionalModelStore()
}