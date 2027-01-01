import Foundation
import Security

// MARK: - 云端文本模型服务商（与 TalkTuck iPhone 的 BYOK 清单保持一致）

/// 国内服务商按地区提供独立域名，Key 与接口地址不能跨地区混用。
enum CloudTextRegion: String, CaseIterable {
    case china, global, us
    var title: String {
        switch self {
        case .china: return L10n.text("中国")
        case .global: return L10n.text("海外")
        case .us: return L10n.text("美国")
        }
    }
}

enum CloudTextProvider: String, CaseIterable, Identifiable {
    case deepseek, qwen, zhipu, minimax, kimi, doubao, mimo, openai, anthropic, meta, gemini
    case qwenCoding, qwenToken, zhipuPlan, minimaxPlan, kimiPlan, doubaoPlan, mimoPlan, opencodeGo

    var id: String { rawValue }
    static var apiProviders: [CloudTextProvider] { [.deepseek, .qwen, .zhipu, .minimax, .kimi, .doubao, .mimo, .openai, .anthropic, .meta, .gemini] }
    static var subscriptionProviders: [CloudTextProvider] { [.qwenCoding, .qwenToken, .zhipuPlan, .minimaxPlan, .kimiPlan, .doubaoPlan, .mimoPlan, .opencodeGo] }
    var isSubscription: Bool { !Self.apiProviders.contains(self) }

    /// 与 iPhone 一致：中文界面国内服务商在前，英文界面海外服务商在前。
    static func orderedAPIProviders(language: String) -> [CloudTextProvider] {
        let domestic: [CloudTextProvider] = [.deepseek, .qwen, .zhipu, .minimax, .kimi, .doubao, .mimo]
        let overseas: [CloudTextProvider] = [.openai, .anthropic, .meta, .gemini]
        return language.hasPrefix("zh") ? domestic + overseas : overseas + domestic
    }
    static func orderedSubscriptionProviders(language: String) -> [CloudTextProvider] {
        let domestic: [CloudTextProvider] = [.qwenCoding, .qwenToken, .zhipuPlan, .minimaxPlan, .kimiPlan, .doubaoPlan, .mimoPlan]
        return language.hasPrefix("zh") ? domestic + [.opencodeGo] : [.opencodeGo] + domestic
    }

    /// 品牌名（隐私说明等文案使用，与 iPhone `BYOKProvider.name` 一致）。
    var name: String {
        switch self {
        case .deepseek: return "DeepSeek"
        case .qwen, .qwenCoding, .qwenToken: return L10n.text("阿里云百炼 (Qwen)")
        case .zhipu, .zhipuPlan: return L10n.text("智谱 GLM")
        case .minimax, .minimaxPlan: return "MiniMax"
        case .kimi, .kimiPlan: return "Kimi"
        case .doubao, .doubaoPlan: return L10n.text("豆包（火山方舟）")
        case .mimo, .mimoPlan: return L10n.text("小米 MiMo")
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .meta: return "Meta"
        case .gemini: return "Gemini"
        case .opencodeGo: return "OpenCode"
        }
    }

    /// 列表与标题使用的名称；订阅套餐显示套餐名。
    var displayName: String {
        switch self {
        case .qwenCoding: return L10n.text("百炼 Coding Plan")
        case .qwenToken: return L10n.text("百炼 Token Plan")
        case .zhipuPlan: return L10n.text("智谱 Coding Plan")
        case .minimaxPlan: return "MiniMax M Plan"
        case .kimiPlan: return "Kimi Code"
        case .doubaoPlan: return L10n.text("火山方舟 Coding Plan")
        case .mimoPlan: return L10n.text("小米 MiMo Token Plan")
        case .opencodeGo: return "OpenCode Go"
        default: return name
        }
    }

    /// 列表副标题：计费方式 / 接口类型。
    var detail: String {
        isSubscription ? L10n.text("订阅套餐 · 专属 Key") : L10n.text("按量计费 · 官方 API")
    }

    /// 品牌 Logo，与 iPhone 的 asset 同名。
    var logoAsset: String {
        switch self {
        case .deepseek: return "logo_deepseek"
        case .qwen: return "logo_qwen"
        case .qwenCoding, .qwenToken: return "logo_bailian"
        case .zhipu, .zhipuPlan: return "logo_zhipu"
        case .minimax, .minimaxPlan: return "logo_minimax"
        case .kimi, .kimiPlan: return "logo_kimi"
        case .doubao: return "logo_doubao"
        case .doubaoPlan: return "logo_volcengine"
        case .mimo, .mimoPlan: return "logo_mimo"
        case .openai: return "logo_openai"
        case .anthropic: return "logo_anthropic"
        case .meta: return "logo_meta"
        case .gemini: return "logo_googlegemini"
        case .opencodeGo: return "logo_opencode"
        }
    }
    var logoFileExtension: String { self == .mimo || self == .mimoPlan || self == .gemini ? "png" : "svg" }

    var models: [String] {
        switch self {
        case .deepseek: return ["deepseek-flash", "deepseek-v4-pro"]
        case .qwen: return ["qwen3.8-flash", "qwen3.7-plus", "qwen3.8-max", "qwen4-max"]
        case .qwenCoding: return ["qwen3.8-flash", "qwen3.8-max", "qwen3.7-plus"]
        case .qwenToken: return ["qwen3.8-flash", "qwen3.7-plus", "qwen3.8-max", "qwen4-max"]
        case .zhipu: return ["glm-5.3-flash", "glm-5.3"]
        case .zhipuPlan: return ["glm-5.3-flash", "glm-5.3"]
        case .minimax: return ["MiniMax-M3.1-Flash", "MiniMax-M4", "MiniMax-M4-Highspeed", "DeepSeek-Flash", "MiniMax-M3"]
        case .minimaxPlan: return ["MiniMax-M3.1-Flash", "MiniMax-M4", "DeepSeek-Flash"]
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
    /// 与 iPhone 一致：除 ChatGPT 订阅外都允许填写预设之外的模型 ID。
    var allowsCustomModel: Bool { true }

    /// 思考常开且支持五档强度的 MiniMax 模型。
    static let minimaxDepthModels: Set<String> = ["MiniMax-M3.1-Flash", "MiniMax-M4", "MiniMax-M4-Highspeed"]

    /// 与 iPhone 一致的旧预设：升级后不再静默保留。
    private static let retiredModels: [CloudTextProvider: Set<String>] = [
        .qwen: ["qwen-plus", "qwen-flash", "qwen4-max-preview"],
        .qwenCoding: ["qwen3.6-plus", "glm-5", "kimi-k2.5", "MiniMax-M2.5"],
        .qwenToken: ["qwen4-max-preview"],
        .zhipu: ["glm-5.2"],
        .kimiPlan: ["kimi-for-coding", "kimi-for-coding-highspeed"],
        .openai: ["gpt-4.1-mini", "gpt-4.1", "gpt-4.1-nano", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna", "gpt-6-astra", "gpt-6-luna", "gpt-6-sol"],
        .gemini: ["gemini-2.5-flash", "gemini-3.6-flash", "gemini-3.7-flash", "gemini-3.1-pro-preview"]
    ]
    func isRetiredModel(_ value: String) -> Bool { Self.retiredModels[self]?.contains(value) == true }

    /// 与 iPhone 端 BYOKKey 相同的钥匙串身份，方便两端排查与迁移。
    var keyID: String { self == .deepseek ? "deepseek" : rawValue }

    var defaultBaseURL: URL {
        let region = selectedRegion
        let address: String
        switch self {
        case .deepseek: address = "https://api.deepseek.com/v1"
        case .qwen:
            address = region == .us ? "https://dashscope-us.aliyuncs.com/compatible-mode/v1"
                : region == .global ? "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"
                : "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .qwenCoding:
            address = region == .global ? "https://coding-intl.dashscope.aliyuncs.com/v1"
                : "https://coding.dashscope.aliyuncs.com/v1"
        case .qwenToken:
            address = region == .global ? "https://token-plan.ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1"
                : "https://token-plan.cn-beijing.maas.aliyuncs.com/compatible-mode/v1"
        case .zhipu: address = region == .global ? "https://api.z.ai/api/paas/v4" : "https://open.bigmodel.cn/api/paas/v4"
        case .zhipuPlan: address = region == .global ? "https://api.z.ai/api/coding/paas/v4" : "https://open.bigmodel.cn/api/coding/paas/v4"
        case .minimax, .minimaxPlan:
            address = region == .global ? "https://api.minimax.io/v1" : "https://api.minimax.cn/v1"
        case .kimi: address = region == .global ? "https://api.moonshot.ai/v1" : "https://api.moonshot.cn/v1"
        case .kimiPlan: address = region == .global ? "https://api.kimi.ai/coding/v1" : "https://api.kimi.com/coding/v1"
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

    /// 当前生效的接口地址（用户在详情页保存过自定义网关时优先）。
    var baseURL: URL { CloudEndpointStore.resolved(for: self) }
    var completionURL: URL {
        if self == .deepseek && CloudEndpointStore.saved(self) == nil {
            return URL(string: "https://api.deepseek.com/chat/completions")!
        }
        return baseURL.appendingPathComponent("chat/completions")
    }

    var keyURL: URL {
        let region = selectedRegion
        let address: String
        switch self {
        case .deepseek: address = "https://platform.deepseek.com/api_keys"
        case .qwen:
            address = region == .china ? "https://bailian.console.aliyun.com/cn-beijing/model/settings/api-key"
                : "https://modelstudio.console.alibabacloud.com/"
        case .qwenCoding:
            address = region == .china ? "https://bailian.console.aliyun.com/cn-beijing/subscription/coding-plan"
                : "https://modelstudio.console.alibabacloud.com/"
        case .qwenToken:
            address = region == .china ? "https://bailian.console.aliyun.com/cn-beijing/subscription/token-plan/personal"
                : "https://modelstudio.console.alibabacloud.com/"
        case .zhipu: address = region == .global ? "https://z.ai/manage-apikey/apikey-list" : "https://bigmodel.cn/usercenter/proj-mgmt/apikeys"
        case .zhipuPlan: address = region == .global ? "https://z.ai/manage-apikey/apikey-list" : "https://bigmodel.cn/apikey/coding-plan-per"
        case .minimax: address = region == .global ? "https://platform.minimax.io/console/keys" : "https://platform.minimax.cn/console/keys"
        case .minimaxPlan: address = region == .global ? "https://platform.minimax.io/console/plan" : "https://platform.minimax.cn/console/plan"
        case .kimi: address = region == .global ? "https://platform.kimi.ai/console/api-keys" : "https://platform.kimi.com/console/api-keys"
        case .kimiPlan: address = region == .global ? "https://www.kimi.ai/code/console" : "https://www.kimi.com/code/console"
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

    /// 官方模型列表文档，方便查询新模型上线后需要填写的模型 ID。
    var modelDocsURL: URL? {
        let address: String
        switch self {
        case .deepseek: address = "https://api-docs.deepseek.com/zh-cn/quick_start/pricing"
        case .qwen: address = "https://help.aliyun.com/zh/model-studio/getting-started/models"
        case .qwenCoding: address = "https://help.aliyun.com/zh/model-studio/coding-plan"
        case .qwenToken: address = "https://help.aliyun.com/zh/model-studio/token-plan"
        case .zhipu: address = "https://docs.bigmodel.cn/cn/guide/start/model-overview"
        case .zhipuPlan: address = "https://docs.bigmodel.cn/cn/coding-plan/overview"
        case .minimax, .minimaxPlan:
            address = selectedRegion == .global ? "https://platform.minimax.io/docs/guides/text-generation" : "https://platform.minimax.cn/docs/guides/text-generation"
        case .kimi: address = selectedRegion == .global ? "https://platform.kimi.ai/docs/models" : "https://platform.kimi.com/docs/models"
        case .kimiPlan: address = selectedRegion == .global ? "https://www.kimi.ai/code/docs/" : "https://www.kimi.com/code/docs/"
        case .doubao, .doubaoPlan: address = "https://www.volcengine.com/docs/82379/1330310"
        case .mimo, .mimoPlan: address = "https://mimo.mi.com/docs/zh-CN/models"
        case .openai: address = "https://platform.openai.com/docs/models"
        case .anthropic: address = "https://platform.claude.com/docs/en/about-claude/models/overview"
        case .gemini: address = "https://ai.google.dev/gemini-api/docs/models"
        case .opencodeGo: address = "https://opencode.ai/docs/console/go"
        case .meta: return nil
        }
        return URL(string: address)
    }

    /// 订阅套餐的 Key 有独立前缀，混用会调不通，所以保存前先检查。
    func acceptsCredential(_ value: String) -> Bool {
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
    func accepts(_ value: String) -> Bool { acceptsCredential(value) }

    /// 与 iPhone 保存时一致的按服务商提示文案。
    func credentialSaveError(_ value: String) -> String? {
        guard !acceptsCredential(value) else { return nil }
        switch self {
        case .minimaxPlan: return L10n.text("请输入以 sk-cp- 开头的 M Plan 订阅 Key。")
        case .minimax: return L10n.text("此 Key 属于 M Plan，请在订阅接入中配置。")
        case .qwenCoding, .qwenToken: return L10n.text("请输入以 sk-sp- 开头的套餐专属 Key。")
        case .qwen: return L10n.text("此 Key 属于套餐，请在订阅接入中配置。")
        case .mimoPlan: return L10n.text("请输入以 tp- 开头的 Token Plan API Key。")
        case .mimo: return L10n.text("此 Key 属于 Token Plan，请在订阅接入中配置。")
        default: return L10n.text("Key 格式不符，请检查后重试。")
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

    /// API Key 卡片顶部的订阅说明（与 iPhone 一致）。
    var keyCardHint: String? {
        switch self {
        case .minimaxPlan: return L10n.text("请使用 MiniMax M Plan 的订阅专属 Key。订阅 Key 与按量付费 API Key 分开保存。")
        case .qwenCoding, .qwenToken: return L10n.text("请使用当前套餐专属 Key，Coding Plan 与 Token Plan 的 Key 和地址不能混用。")
        default: return isSubscription ? L10n.text("请使用此套餐的专属 Key；套餐支持的使用范围以服务商规则为准。") : nil
        }
    }

    func supportsPhotoAnalysis(model: String) -> Bool {
        switch self {
        case .deepseek: return model == "deepseek-flash"
        case .qwen, .qwenToken: return model.hasPrefix("qwen3.8") || model.hasPrefix("qwen4")
        case .qwenCoding: return model.hasPrefix("qwen3.8") || model == "qwen3.7-plus"
        case .zhipu, .zhipuPlan: return model == "glm-5.3-flash"
        case .minimax, .minimaxPlan, .kimi, .kimiPlan, .doubao, .mimo, .mimoPlan, .openai, .anthropic, .meta, .gemini: return true
        case .doubaoPlan, .opencodeGo: return false
        }
    }

    /// 与 iPhone 一致的思考强度档位。
    func efforts(for model: String) -> [CloudThinkingEffort] {
        switch self {
        case .deepseek: return [.off, .low, .high, .max]
        case .qwen, .qwenCoding, .qwenToken:
            if model.hasPrefix("qwen3.8") || model == "qwen4-max-preview" { return [.off, .low, .medium, .xhigh] }
            return model.hasPrefix("qwen") ? [.off, .low, .high] : [.off]
        case .minimax, .minimaxPlan:
            if Self.minimaxDepthModels.contains(model) { return [.low, .medium, .high, .xhigh, .max] }
            if model == "DeepSeek-Flash" { return [.off, .low, .high, .max] }
            return [.off]
        case .kimi, .kimiPlan: return [.low, .high, .max]
        case .meta: return [.low, .medium, .high, .xhigh, .max]
        case .anthropic: return [.low, .medium, .high, .xhigh, .max]
        case .zhipu, .zhipuPlan, .doubao, .doubaoPlan, .opencodeGo: return [.off]
        // MiMo 的 Chat API 只有开 / 关思考，没有分档。
        case .mimo, .mimoPlan: return [.off, .enabled]
        case .openai:
            if ["gpt-6-astra", "gpt-6.1-sol", "gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.3-astra"].contains(model) { return [.low, .medium, .high, .xhigh, .max] }
            return (model.hasPrefix("gpt-5.6") || model.hasPrefix("gpt-6")) ? [.off, .low, .medium, .high, .xhigh, .max] : [.off]
        case .gemini: return [.low, .medium, .high]
        }
    }

    /// 写入请求体的思考参数（与 iPhone `applyThinking` 一致）。
    func applyThinking(to body: inout [String: Any], effort: CloudThinkingEffort) {
        let model = body["model"] as? String ?? defaultModel
        let effort = efforts(for: model).contains(effort) ? effort : .off
        switch self {
        case .deepseek:
            body["thinking"] = ["type": effort == .off ? "disabled" : "enabled"]
            if effort != .off { body["reasoning_effort"] = effort.rawValue }
        case .qwen, .qwenCoding, .qwenToken:
            if model.hasPrefix("qwen") {
                body["enable_thinking"] = effort != .off
                if model.hasPrefix("qwen3.8") || model == "qwen4-max-preview" {
                    body["reasoning_effort"] = effort == .off ? "none" : effort.rawValue
                } else if effort != .off {
                    body["thinking_budget"] = effort == .low ? 1024 : 8192
                }
            }
        case .openai:
            if model.hasPrefix("gpt-5.6") {
                body["reasoning_effort"] = effort == .off ? "none" : effort.rawValue
                if let limit = body.removeValue(forKey: "max_tokens") { body["max_completion_tokens"] = limit }
                body.removeValue(forKey: "temperature"); body.removeValue(forKey: "top_p")
            }
        case .minimax, .minimaxPlan:
            if Self.minimaxDepthModels.contains(model) {
                body["reasoning_effort"] = effort.rawValue; body["reasoning_split"] = true
            } else if model == "DeepSeek-Flash" {
                body["thinking"] = ["type": effort == .off ? "disabled" : "enabled"]
                if effort != .off { body["reasoning_effort"] = effort.rawValue }
            }
        case .kimi, .kimiPlan, .meta:
            body["reasoning_effort"] = effort.rawValue
        case .mimo, .mimoPlan:
            // V2.6 默认开启思考，关闭时必须显式写 disabled。
            body["thinking"] = ["type": effort == .off ? "disabled" : "enabled"]
        case .gemini:
            body["reasoning_effort"] = effort == .off ? "none" : effort.rawValue
        case .zhipu, .zhipuPlan, .doubao, .doubaoPlan, .anthropic, .opencodeGo:
            break
        }
    }
}

// MARK: - 云端语音模型服务商（与 iPhone 端 CloudASRProvider / CloudASRCredentials 一致）

enum CloudASRRegion: String, CaseIterable, Identifiable {
    case china, singapore, europe, global
    var id: String { rawValue }
    static let field = "asrRegion"
    var title: String {
        switch self {
        case .china: return L10n.text("中国")
        case .singapore: return L10n.text("新加坡")
        case .europe: return L10n.text("欧洲")
        case .global: return L10n.text("海外")
        }
    }
}

enum CloudSpeechProvider: String, CaseIterable, Identifiable {
    case bailian, tencent, mimoPlan, bailianToken, minimaxPlan, deepgram

    var id: String { rawValue }
    static var apiProviders: [CloudSpeechProvider] { [.bailian, .tencent, .deepgram] }
    static var subscriptionProviders: [CloudSpeechProvider] { [.mimoPlan, .bailianToken, .minimaxPlan] }
    var isSubscription: Bool { !Self.apiProviders.contains(self) }
    /// 长录音分段转写的订阅套餐（对应 iPhone 的 WindowedASRProvider）。
    var isWindowed: Bool { self == .mimoPlan || self == .bailianToken || self == .minimaxPlan }
    var allowsCustomModel: Bool { isWindowed }

    var title: String {
        switch self {
        case .bailian: return L10n.text("百炼 API")
        case .tencent: return L10n.text("腾讯云 API")
        case .mimoPlan: return L10n.text("小米 MiMo Token Plan")
        case .bailianToken: return L10n.text("百炼 Token Plan")
        case .minimaxPlan: return "MiniMax M Plan"
        case .deepgram: return "Deepgram"
        }
    }

    /// 与 iPhone 端 `logoAsset` 同名；Deepgram 在 iPhone 上用的是 `waveform` 符号。
    var logoAsset: String {
        switch self {
        case .bailian, .bailianToken: return "logo_bailian"
        case .tencent: return "logo_tencentcloud"
        case .mimoPlan: return "logo_mimo"
        case .minimaxPlan: return "logo_minimax"
        case .deepgram: return "waveform"
        }
    }
    var logoFileExtension: String { self == .mimoPlan ? "png" : "svg" }
    var logoIsSymbol: Bool { self == .deepgram }
    var logoIsMonochrome: Bool { self == .tencent }

    var regions: [CloudASRRegion] {
        switch self {
        case .bailian, .bailianToken: return [.china, .singapore]
        case .mimoPlan: return [.china, .singapore, .europe]
        case .minimaxPlan: return [.china, .global]
        case .tencent, .deepgram: return []
        }
    }
    /// 未知节点值视为不可用（需要重新填写凭据），与 iPhone `region(in:)` 一致。
    func region(in values: [String: String]) -> CloudASRRegion? {
        guard let raw = values[CloudASRRegion.field] else { return .china }
        return regions.first { $0.rawValue == raw }
    }

    /// 列表副标题：按量计费 API 显示计费说明；已配置了节点的服务商在后面追加节点名。
    func settingsDetail(region: CloudASRRegion?) -> String? {
        let feature: String?
        switch self {
        case .bailian: feature = L10n.text("按 Token 计费 · 约 0.1 元/小时起")
        case .tencent: feature = L10n.text("0.8 元/小时")
        case .deepgram: feature = L10n.text("新用户赠 200 美元试用额度")
        default: feature = nil
        }
        switch (feature, region?.title) {
        case let (feature?, region?): return feature + " · " + region
        case let (feature?, nil): return feature
        case let (nil, region?): return region
        case (nil, nil): return nil
        }
    }

    var fields: [String] {
        self == .tencent ? ["AppID", "SecretID", "SecretKey", "COS Bucket", "COS Region"] : ["API Key"]
    }
    var secureFields: Set<String> { self == .tencent ? ["AppID", "SecretID", "SecretKey"] : ["API Key"] }

    var keyURL: URL {
        let address: String
        switch self {
        case .deepgram: address = "https://console.deepgram.com/signup?jump=keys"
        case .bailian: address = "https://help.aliyun.com/zh/model-studio/get-api-key/"
        case .tencent: address = "https://console.cloud.tencent.com/cam/capi"
        case .mimoPlan: address = "https://platform.xiaomimimo.com/"
        case .bailianToken: address = "https://bailian.console.aliyun.com/cn-beijing/subscription/token-plan/personal"
        case .minimaxPlan: address = "https://platform.minimax.cn/console/plan"
        }
        return URL(string: address)!
    }

    /// 非中国节点跳转到对应地区的官网 Key 页面（与 iPhone 一致）。
    func keyURL(for region: CloudASRRegion) -> URL {
        guard region != .china else { return keyURL }
        switch self {
        case .bailian: return URL(string: "https://www.alibabacloud.com/help/en/model-studio/get-api-key")!
        case .bailianToken: return URL(string: "https://www.alibabacloud.com/help/en/model-studio/token-plan-speech-recognition")!
        case .mimoPlan: return URL(string: "https://mimo.mi.com/platform/console/plan-manage")!
        case .minimaxPlan: return URL(string: "https://platform.minimax.io/console/plan")!
        default: return keyURL
        }
    }

    // MARK: 模型

    var windowedModel: String {
        switch self {
        case .mimoPlan: return "mimo-v2.5-asr"
        case .bailianToken: return "qwen-audio-3.0-asr-flash"
        case .minimaxPlan: return "asr-1.0"
        default: return ""
        }
    }
    static let modelField = "asrModel"
    func selectedModel(in values: [String: String]) -> String {
        isWindowed ? (values[Self.modelField] ?? windowedModel) : ""
    }
    static func validModel(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 &&
        !value.lowercased().hasPrefix("sk-") && !validMiMoPlanKey(value.lowercased()) &&
        value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || ".-_:/".utf8.contains($0) }
    }
    var modelDetails: String {
        switch self {
        case .mimoPlan: return L10n.text("MiMo 使用 Token Plan 语音识别，按本地句子时间轴分段发送；仅支持中文（含粤语等方言）与英文，不返回说话人和词级时间戳。")
        case .bailianToken: return L10n.text("长录音会在本机切段，再由百炼 Token Plan 转写。可用的词级时间戳会保留。此模型不区分说话人。")
        case .minimaxPlan: return L10n.text("录音会在本机优先按停顿边界切段（单段不超过 8 分钟），再通过 MiniMax M Plan 转写。每段返回句段时间戳和说话人；长录音会用本机声纹匹配跨段说话人，无法可靠匹配的段落不标说话人。")
        default: return ""
        }
    }
    static let bailianModel = "qwen-audio-3.1-asr-flash-filetrans"
    static let deepgramModel = "nova-3"

    // MARK: 凭据规则（与 iPhone CloudASRCredentials 一致）

    static func validMiMoPlanKey(_ value: String) -> Bool {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.hasPrefix("tp-") || key.hasPrefix("ttp-")
    }
    static func validBailianTokenKey(_ key: String) -> Bool {
        key.hasPrefix("sk-sp-") && key.count > 6 && !key.contains(where: \.isWhitespace)
    }
    static func validMiniMaxPlanKey(_ key: String) -> Bool {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.hasPrefix("sk-cp-") && value.count > 6 && !value.contains(where: \.isWhitespace)
    }
    static func validPrintableKey(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.count <= 512 && key.utf8.allSatisfy { (33...126).contains($0) }
    }
    func acceptsKey(_ value: String) -> Bool {
        switch self {
        case .bailian, .deepgram: return Self.validPrintableKey(value)
        case .mimoPlan: return Self.validMiMoPlanKey(value)
        case .bailianToken: return Self.validBailianTokenKey(value)
        case .minimaxPlan: return Self.validMiniMaxPlanKey(value)
        case .tencent: return true
        }
    }
    /// 腾讯云：SecretID 只能是字母数字（≤128），SecretKey 非空（≤256），与 iPhone `TencentCloudCredentials` 一致。
    static func validTencentCredentials(_ values: [String: String]) -> Bool {
        let secretID = values["SecretID"] ?? "", secretKey = values["SecretKey"] ?? ""
        guard !secretID.isEmpty, !secretKey.isEmpty,
              secretID.utf8.count <= 128, secretKey.utf8.count <= 256,
              secretID.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else { return false }
        return true
    }
    /// 腾讯云：私有 COS 存储桶需以 `-AppID` 结尾，桶名与地域需符合 COS 命名规则。
    static func validTencentStorage(_ values: [String: String]) -> Bool {
        guard let bucket = values["COS Bucket"], let region = values["COS Region"], let appID = values["AppID"],
              !appID.isEmpty, bucket.hasSuffix("-" + appID) else { return false }
        let bucketPattern = #"^[a-z0-9][a-z0-9-]{0,48}-[0-9]{5,20}$"#
        let regionPattern = #"^[a-z]{2}-[a-z0-9-]{2,30}$"#
        return bucket.range(of: bucketPattern, options: .regularExpression) != nil
            && region.range(of: regionPattern, options: .regularExpression) != nil
    }

    /// 与 iPhone `CloudASRCredentials.configured` 一致：节点可用、字段齐全、格式通过校验。
    func isConfigured(with values: [String: String]) -> Bool {
        guard region(in: values) != nil else { return false }
        guard fields.allSatisfy({ !(values[$0] ?? "").isEmpty }) else { return false }
        switch self {
        case .deepgram, .bailian:
            return acceptsKey(values["API Key"] ?? "")
        case .mimoPlan, .bailianToken, .minimaxPlan:
            return acceptsKey(values["API Key"] ?? "") && Self.validModel(selectedModel(in: values))
        case .tencent:
            return Self.validTencentCredentials(values) && Self.validTencentStorage(values)
        }
    }
    /// 保存前的校验提示；通过返回 nil。
    func saveValidationError(_ values: [String: String], region: CloudASRRegion, model: String) -> String? {
        let key = (values["API Key"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .deepgram:
            return Self.validPrintableKey(key) ? nil : L10n.text("请粘贴完整的 Deepgram API Key，不要包含空格。")
        case .bailian:
            return Self.validPrintableKey(key) ? nil : L10n.text("请输入有效的 API Key")
        case .mimoPlan:
            return Self.validMiMoPlanKey(key) ? (Self.validModel(model) ? nil : L10n.text("请填写有效的语音模型 ID，不含空格。"))
                : L10n.text("请检查 Token Plan API Key（应以 tp- 开头）。")
        case .bailianToken:
            return Self.validBailianTokenKey(key) ? (Self.validModel(model) ? nil : L10n.text("请填写有效的语音模型 ID，不含空格。"))
                : L10n.text("请检查百炼 Token Plan API Key，应以 sk-sp- 开头。")
        case .minimaxPlan:
            return Self.validMiniMaxPlanKey(key) ? (Self.validModel(model) ? nil : L10n.text("请填写有效的语音模型 ID，不含空格。"))
                : L10n.text("请检查 MiniMax M Plan 订阅 Key（应以 sk-cp- 开头）。")
        case .tencent:
            guard Self.validTencentCredentials(values) else { return L10n.text("腾讯云凭据、权限或服务状态有误，请检查后重试。") }
            guard Self.validTencentStorage(values) else { return L10n.text("请检查 COS 存储桶、地域和 AppID。") }
            return nil
        }
    }

    func credentialHint(region: CloudASRRegion) -> String {
        switch self {
        case .deepgram: return L10n.text("在 Deepgram 控制台创建 API Key，粘贴到这里。Key 仅保存在本机。")
        case .bailian: return L10n.format("请使用{0}节点的百炼 API Key。Key 仅保存在本机。", region.title)
        case .mimoPlan: return L10n.format("请使用{0}节点的 MiMo 套餐 Key（tp- 或 ttp- 开头）。Key 仅保存在本机。", region.title)
        case .bailianToken: return L10n.format("请使用{0}节点的百炼套餐 Key（sk-sp- 开头）。Key 仅保存在本机。", region.title)
        case .minimaxPlan: return L10n.format("请使用{0}节点的 MiniMax M Plan 订阅 Key（sk-cp- 开头）。Key 仅保存在本机。", region.title)
        case .tencent: return L10n.text("请填写腾讯云账号的 AppID、SecretID 和 SecretKey。凭据仅保存在本机。")
        }
    }

    var testHelp: String {
        switch self {
        case .deepgram: return L10n.text("测试只向 Deepgram 发送约 3 秒的合成语音，可能消耗额度。不会读取你的录音。")
        case .bailian: return L10n.text("用上面填写的 API Key 和所选节点上传约 3 秒的合成语音并识别，不会读取你的录音。测试可能产生少量费用。")
        case .tencent: return L10n.text("用上面填写的凭据把约 3 秒的合成语音上传到你的 COS 存储桶并识别，不会读取你的录音。测试可能产生少量费用。")
        default: return L10n.text("用上面填写的 Key 和模型发送约 3 秒的合成语音，不会读取你的录音。测试可能消耗套餐额度。")
        }
    }
    var privacyNote: String {
        switch self {
        case .bailian: return L10n.text("百炼仅在你开始转写后接收音频和已确认的个人热词。凭据仅保存在本机。")
        case .tencent: return L10n.text("腾讯云仅在你开始转写后接收音频和已确认的个人热词，音频会写入你配置的私有 COS 存储桶。凭据仅保存在本机。")
        default: return testHelp
        }
    }
    var disableHelp: String {
        self == .deepgram
            ? L10n.text("停用后保留本机 Key，停止发起新的转写。已发出的请求仍可能产生费用。")
            : L10n.text("停用后不会发起新的转写；已提交的任务仍会查询结果。Key 保留在本机。")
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
    static func seedMemory(_ kind: Kind, _ value: String) {
        memory[identity(kind).id] = value
    }
    /// 预览用：写入语音模型凭据（与 iPhone 相同的 JSON 字段结构）。
    static func seedSpeechMemory(_ provider: CloudSpeechProvider, _ values: [String: String]) {
        memory[identity(.speech(provider.rawValue)).id] = encodeSpeech(values)
    }
    private static func encodeSpeech(_ values: [String: String]) -> String {
        guard let data = try? JSONEncoder().encode(values) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    private static func decodeSpeech(_ raw: String) -> [String: String] {
        guard let data = raw.data(using: .utf8),
              let values = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return values
    }
    static func read(_ kind: Kind) -> String? {
        let memoryKey = identity(kind).id
        switch kind {
        case .text:
            if usesMemory { return memory[memoryKey] }
            var query = query(kind); query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        case .speech(let raw):
            let values = readSpeech(rawValue: raw)
            return values["API Key"]
        }
    }
    static func readSpeech(_ provider: CloudSpeechProvider) -> [String: String] {
        readSpeech(rawValue: provider.rawValue)
    }
    private static func readSpeech(rawValue: String) -> [String: String] {
        let kind = Kind.speech(rawValue)
        let memoryKey = identity(kind).id
        if usesMemory { return decodeSpeech(memory[memoryKey] ?? "") }
        var query = query(kind); query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let values = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return values
    }
    static func saveSpeech(_ values: [String: String], for provider: CloudSpeechProvider) -> Bool {
        let kind = Kind.speech(provider.rawValue)
        let memoryKey = identity(kind).id
        if usesMemory { memory[memoryKey] = encodeSpeech(values); return true }
        guard let data = try? JSONEncoder().encode(values) else { return false }
        let base = query(kind)
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        return SecItemAdd(base.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess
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
    /// 当前选中的云端文本模型服务商（API 接入与订阅套餐共用，与 iPhone `ProviderRef.selected` 一致）。
    @Published private(set) var textEnabled: String?
    @Published private(set) var speechEnabled: String?
    @Published private(set) var customProviders: [CloudCustomProvider] = []
    @Published private(set) var revision = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        textEnabled = defaults.string(forKey: Self.textKey)
        speechEnabled = defaults.string(forKey: Self.speechKey)
        customProviders = CloudCustomProviderStore.load(from: defaults)
        seedPreviewFixturesIfNeeded()
    }

    /// 当前真正生效的云端文本模型：必须已选中、已保存合规 Key 且同意发送。
    var enabledTextProvider: CloudTextProvider? {
        _ = revision
        guard let raw = textEnabled, let provider = CloudTextProvider(rawValue: raw), isConfigured(provider) else { return nil }
        return provider
    }
    /// 当前生效的云端语音服务：必须已保存完整凭据且处于启用状态。
    var enabledSpeechProvider: CloudSpeechProvider? {
        _ = revision
        guard let raw = speechEnabled, let provider = CloudSpeechProvider(rawValue: raw) else { return nil }
        return isSpeechConfigured(provider) ? provider : nil
    }

    /// 读取已保存的 Key；Key 前缀不合规时仍返回原文，由界面提示。
    func storedKey(_ kind: CloudKeyStore.Kind) -> String? {
        _ = revision
        return CloudKeyStore.read(kind)
    }
    func storedKey(for provider: CloudTextProvider) -> String? { storedKey(.text(provider.keyID)) }
    func hasStoredKey(for provider: CloudTextProvider) -> Bool {
        guard let value = storedKey(for: provider), !value.isEmpty else { return false }
        return true
    }
    /// 与 iPhone `BYOKKey.read` 一致：Key 已保存、格式合规，且用户同意发送。
    func isConfigured(_ provider: CloudTextProvider) -> Bool {
        guard let value = storedKey(for: provider), !value.isEmpty, provider.acceptsCredential(value) else { return false }
        return isConsentGranted(provider)
    }
    func savedKey(for provider: CloudTextProvider) -> String? {
        guard isConfigured(provider) else { return nil }
        return storedKey(for: provider)
    }

    // MARK: 云端语音模型凭据（与 iPhone CloudASRCredentials 相同字段与校验）

    func storedSpeechValues(_ provider: CloudSpeechProvider) -> [String: String] {
        _ = revision
        return CloudKeyStore.readSpeech(provider)
    }
    /// 与 iPhone `CloudASRCredentials.configured` 一致。
    func isSpeechConfigured(_ provider: CloudSpeechProvider) -> Bool {
        let values = storedSpeechValues(provider)
        guard !values.isEmpty else { return false }
        return provider.isConfigured(with: values)
    }
    /// 已配置服务商当前使用的节点；未配置时返回 nil（列表上不显示节点）。
    func speechRegion(for provider: CloudSpeechProvider) -> CloudASRRegion? {
        guard isSpeechConfigured(provider) else { return nil }
        let values = storedSpeechValues(provider)
        return provider.region(in: values)
    }
    func storedSpeechModel(for provider: CloudSpeechProvider) -> String {
        provider.selectedModel(in: storedSpeechValues(provider))
    }
    func isSpeechEnabled(_ provider: CloudSpeechProvider) -> Bool {
        speechEnabled == provider.rawValue
    }
    func speechConcurrency(for provider: CloudSpeechProvider) -> Int {
        guard provider.isWindowed else { return 2 }
        let value = defaults.integer(forKey: "talktuck.cloud-asr.\(provider.rawValue).concurrency")
        return (1...5).contains(value) ? value : 2
    }
    func setSpeechConcurrency(_ value: Int, for provider: CloudSpeechProvider) {
        guard provider.isWindowed, (1...5).contains(value) else { return }
        defaults.set(value, forKey: "talktuck.cloud-asr.\(provider.rawValue).concurrency")
        revision += 1
    }
    /// 写入与 iPhone 相同的字段字典（`API Key` / `AppID` / `SecretID` / `SecretKey` / `COS Bucket` / `COS Region` / `asrRegion` / `asrModel`）。
    @discardableResult
    func saveSpeechCredentials(_ values: [String: String], for provider: CloudSpeechProvider) -> Bool {
        guard CloudKeyStore.saveSpeech(values, for: provider) else { return false }
        revision += 1
        return true
    }
    @discardableResult
    func removeSpeechCredentials(_ provider: CloudSpeechProvider) -> Bool {
        guard CloudKeyStore.delete(.speech(provider.rawValue)) else { return false }
        if speechEnabled == provider.rawValue { setSpeechEnabled(nil) }
        revision += 1
        return true
    }

    // MARK: 自定义文本提供商（与 iPhone CustomProviderStore / ProviderRef.custom 一致）

    var enabledCustomTextProvider: CloudCustomProvider? {
        _ = revision
        guard let id = CloudCustomProviderStore.selectedID(from: textEnabled),
              let provider = customProvider(id), isCustomConfigured(provider) else { return nil }
        return provider
    }
    func customProvider(_ id: UUID) -> CloudCustomProvider? {
        customProviders.first { $0.id == id }
    }
    func isCustomSelected(_ id: UUID) -> Bool {
        textEnabled == CloudCustomProviderStore.selectionRaw(id)
    }
    func customStoredKey(_ id: UUID) -> String? {
        storedKey(.text(CloudCustomProviderStore.keyID(id)))
    }
    func isCustomConsentGranted(_ id: UUID) -> Bool {
        _ = revision
        return defaults.bool(forKey: CloudCustomProviderStore.consentKey(id))
    }
    func setCustomConsent(_ granted: Bool, id: UUID) {
        defaults.set(granted, forKey: CloudCustomProviderStore.consentKey(id))
        revision += 1
    }
    /// 与 iPhone 一致：模型 ID、接口地址有效，且已同意发送；API Key 可留空（本地服务）。
    func isCustomConfigured(_ provider: CloudCustomProvider) -> Bool {
        let trimmedModel = provider.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty, !trimmedModel.contains(where: \.isNewline),
              CloudCustomProviderValidation.resolvedURL(baseURL: provider.baseURL, api: provider.api, usesFullURL: provider.usesFullURLResolved) != nil,
              isCustomConsentGranted(provider.id) else { return false }
        if let key = customStoredKey(provider.id), !provider.acceptsCredential(key) { return false }
        return true
    }
    func isCustomActive(_ provider: CloudCustomProvider) -> Bool {
        isCustomSelected(provider.id) && isCustomConfigured(provider)
    }
    func customEffort(for provider: CloudCustomProvider) -> CloudThinkingEffort {
        _ = revision
        let options = provider.efforts
        let saved = CloudThinkingEffort(rawValue: defaults.string(forKey: CloudCustomProviderStore.effortKey(provider.id)) ?? "") ?? .off
        if options.contains(saved) { return saved }
        return options.contains(.medium) ? .medium : (options.first ?? .off)
    }
    func setCustomEffort(_ value: CloudThinkingEffort, for provider: CloudCustomProvider) {
        guard provider.efforts.contains(value) else { return }
        defaults.set(value.rawValue, forKey: CloudCustomProviderStore.effortKey(provider.id))
        revision += 1
    }
    /// 保存自定义提供商；返回面向用户的错误，成功返回 nil。
    func saveCustomProvider(_ provider: CloudCustomProvider) -> String? {
        if let error = CloudCustomProviderValidation.nameError(provider.name, excluding: provider.id, in: customProviders) { return error }
        var list = customProviders
        if let index = list.firstIndex(where: { $0.id == provider.id }) { list[index] = provider } else { list.append(provider) }
        guard CloudCustomProviderStore.saveAll(list, to: defaults) else { return L10n.text("保存失败") }
        customProviders = list
        revision += 1
        return nil
    }
    /// 与 iPhone `deleteCustomProvider` 一致：清理 Key、同意状态与思考强度偏好，并取消选中。
    func deleteCustomProvider(_ id: UUID) {
        _ = CloudKeyStore.delete(.text(CloudCustomProviderStore.keyID(id)))
        defaults.removeObject(forKey: CloudCustomProviderStore.consentKey(id))
        defaults.removeObject(forKey: CloudCustomProviderStore.effortKey(id))
        if isCustomSelected(id) { setTextEnabled(nil) }
        let list = customProviders.filter { $0.id != id }
        let saved = CloudCustomProviderStore.saveAll(list, to: defaults)
        if saved { customProviders = list }
        KeyConfigAnalytics.recordKeyConfig(kind: "text", provider: "custom", keyMode: "custom", action: "delete", success: saved, reason: saved ? nil : "storage_failed")
        revision += 1
    }
    func setCustomTextEnabled(_ id: UUID) {
        textEnabled = CloudCustomProviderStore.selectionRaw(id)
        defaults.set(textEnabled ?? "", forKey: Self.textKey)
    }

    /// 与 iPhone `BYOKConsent` 相同的默认键。
    private static func consentKey(_ provider: CloudTextProvider) -> String {
        "talktuck.byok.consent." + (provider == .gemini ? "v2." : "v1.") + provider.rawValue
    }
    func isConsentGranted(_ provider: CloudTextProvider) -> Bool {
        _ = revision
        return defaults.bool(forKey: Self.consentKey(provider))
    }
    func setConsent(_ granted: Bool, for provider: CloudTextProvider) {
        defaults.set(granted, forKey: Self.consentKey(provider))
        revision += 1
    }

    @discardableResult
    func saveKey(_ kind: CloudKeyStore.Kind, _ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline), CloudKeyStore.save(kind, trimmed) else { return false }
        revision += 1
        return true
    }
    @discardableResult
    func removeKey(_ kind: CloudKeyStore.Kind) -> Bool {
        guard CloudKeyStore.delete(kind) else { return false }
        switch kind {
        case .text:
            // 与 iPhone 一致：删除 Key 不改选中项；没有合规 Key 时该服务商自然不再生效。
            break
        case .speech(let raw):
            if speechEnabled == raw { setSpeechEnabled(nil) }
        }
        revision += 1
        return true
    }

    func setTextEnabled(_ provider: CloudTextProvider?) {
        textEnabled = provider?.rawValue
        if let raw = provider?.rawValue { defaults.set(raw, forKey: Self.textKey) } else { defaults.removeObject(forKey: Self.textKey) }
    }
    func setSpeechEnabled(_ provider: CloudSpeechProvider?) {
        speechEnabled = provider?.rawValue
        if let raw = provider?.rawValue { defaults.set(raw, forKey: Self.speechKey) } else { defaults.removeObject(forKey: Self.speechKey) }
    }

    /// 与 iPhone `BYOKProvider.model` 一致：保存的旧预设回退为默认模型，自定义模型 ID 保留。
    func model(for provider: CloudTextProvider) -> String {
        _ = revision
        let saved = (defaults.string(forKey: "talktuck.byok.model." + provider.rawValue) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if provider.isRetiredModel(saved) { return provider.defaultModel }
        guard !saved.isEmpty, !saved.contains(where: \.isNewline),
              provider.allowsCustomModel || provider.models.contains(saved) else { return provider.defaultModel }
        return saved
    }
    func setModel(_ value: String, for provider: CloudTextProvider) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline),
              provider.allowsCustomModel || provider.models.contains(trimmed),
              !provider.isRetiredModel(trimmed) else { return }
        defaults.set(trimmed, forKey: "talktuck.byok.model." + provider.rawValue)
        revision += 1
    }

    /// 与 iPhone `BYOKProvider.effort` 一致：不合法时回退到「中」或第一档。
    func effort(for provider: CloudTextProvider) -> CloudThinkingEffort {
        _ = revision
        let model = model(for: provider)
        let options = provider.efforts(for: model)
        let saved = CloudThinkingEffort(rawValue: defaults.string(forKey: "talktuck.byok.effort." + provider.rawValue) ?? "") ?? .off
        if options.contains(saved) { return saved }
        return options.contains(.medium) ? .medium : (options.first ?? .off)
    }
    func setEffort(_ value: CloudThinkingEffort, for provider: CloudTextProvider) {
        guard provider.efforts(for: model(for: provider)).contains(value) else { return }
        defaults.set(value.rawValue, forKey: "talktuck.byok.effort." + provider.rawValue)
        revision += 1
    }

    /// 首次配置任意服务商后会自动启用；之后的配置不会隐式切换当前服务商。
    var hasAnyStoredTextKey: Bool {
        CloudTextProvider.allCases.contains { hasStoredKey(for: $0) }
    }

    /// 预览/截图用：每次启动先清空预览进程的模型偏好，再按 `TALKTUCK_PREVIEW_PROVIDER_SEED` / `TALKTUCK_PREVIEW_SPEECH_SEED` 种入固定状态。
    /// 文本例：`deepseek:key=sk-demo,consent=1,selected=1;qwen:key=sk-demo`。
    /// 语音例：`bailian:key=sk-demo,region=singapore,enabled=1;tencent:appid=1250000000,secretid=AKIDdemo,secretkey=demo,bucket=voice-1250000000,cosregion=ap-shanghai`。
    private func seedPreviewFixturesIfNeeded() {
        guard ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_PAGE"] != nil else { return }
        for provider in CloudTextProvider.allCases {
            defaults.removeObject(forKey: Self.consentKey(provider))
            defaults.removeObject(forKey: "talktuck.byok.model." + provider.rawValue)
            defaults.removeObject(forKey: "talktuck.byok.effort." + provider.rawValue)
            CloudEndpointStore.clear(for: provider, defaults: defaults)
        }
        defaults.removeObject(forKey: Self.textKey)
        textEnabled = nil
        for provider in CloudSpeechProvider.allCases {
            _ = CloudKeyStore.delete(.speech(provider.rawValue))
            defaults.removeObject(forKey: "talktuck.cloud-asr.\(provider.rawValue).concurrency")
        }
        defaults.removeObject(forKey: Self.speechKey)
        speechEnabled = nil
        for provider in customProviders {
            _ = CloudKeyStore.delete(.text(CloudCustomProviderStore.keyID(provider.id)))
            defaults.removeObject(forKey: CloudCustomProviderStore.consentKey(provider.id))
            defaults.removeObject(forKey: CloudCustomProviderStore.effortKey(provider.id))
        }
        defaults.removeObject(forKey: CloudCustomProviderStore.defaultsKey)
        customProviders = []

        if let seed = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_CUSTOM_SEED"], !seed.isEmpty {
            var seeded: [CloudCustomProvider] = []
            let entries = seed.split(separator: ";").enumerated()
            for (index, entry) in entries {
                let parts = entry.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                let options = Self.seedOptions(parts[1])
                let id = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index + 1)) ?? UUID()
                let api = CustomAPI(rawValue: options["api"] ?? "") ?? .openAICompletions
                let thinking = CustomThinkingStyle(rawValue: options["thinking"] ?? "") ?? .none
                let base = options["base"] ?? "https://api.example.com/v1"
                let model = options["model"] ?? "demo-model"
                let now = Date()
                let provider = CloudCustomProvider(id: id, name: options["name"] ?? L10n.text("自定义提供商"), api: api,
                                                   baseURL: base, usesFullURL: options["full"] == "1" ? true : nil,
                                                   modelID: model, thinking: api == .openAICompletions ? thinking : .none,
                                                   createdAt: now, updatedAt: now)
                seeded.append(provider)
                if let key = options["key"] { CloudKeyStore.seedMemory(.text(CloudCustomProviderStore.keyID(id)), key) }
                if options["consent"] == "1" { defaults.set(true, forKey: CloudCustomProviderStore.consentKey(id)) }
                if let effort = options["effort"] { defaults.set(effort, forKey: CloudCustomProviderStore.effortKey(id)) }
                if options["selected"] == "1" {
                    defaults.set(CloudCustomProviderStore.selectionRaw(id), forKey: Self.textKey)
                    textEnabled = CloudCustomProviderStore.selectionRaw(id)
                }
            }
            if CloudCustomProviderStore.saveAll(seeded, to: defaults) { customProviders = seeded }
        }

        if let seed = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_PROVIDER_SEED"], !seed.isEmpty {
            for entry in seed.split(separator: ";") {
                let parts = entry.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2, let provider = CloudTextProvider(rawValue: parts[0]) else { continue }
                let options = Self.seedOptions(parts[1])
                if let key = options["key"] { CloudKeyStore.seedMemory(.text(provider.keyID), key) }
                if options["consent"] == "1" { defaults.set(true, forKey: Self.consentKey(provider)) }
                if let model = options["model"] { defaults.set(model, forKey: "talktuck.byok.model." + provider.rawValue) }
                if let effort = options["effort"] { defaults.set(effort, forKey: "talktuck.byok.effort." + provider.rawValue) }
                if let endpoint = options["endpoint"] { CloudEndpointStore.saveForPreview(endpoint, for: provider) }
                if options["selected"] == "1" { defaults.set(provider.rawValue, forKey: Self.textKey); textEnabled = provider.rawValue }
            }
        }
        if let seed = ProcessInfo.processInfo.environment["TALKTUCK_PREVIEW_SPEECH_SEED"], !seed.isEmpty {
            for entry in seed.split(separator: ";") {
                let parts = entry.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2, let provider = CloudSpeechProvider(rawValue: parts[0]) else { continue }
                let options = Self.seedOptions(parts[1])
                var values: [String: String] = [:]
                if provider == .tencent {
                    let mapping = ["appid": "AppID", "secretid": "SecretID", "secretkey": "SecretKey", "bucket": "COS Bucket", "cosregion": "COS Region"]
                    for (option, field) in mapping { if let value = options[option] { values[field] = value } }
                } else if let key = options["key"] {
                    values["API Key"] = key
                }
                if let region = options["region"] { values[CloudASRRegion.field] = region }
                if let model = options["model"], provider.isWindowed { values[CloudSpeechProvider.modelField] = model }
                if !values.isEmpty { CloudKeyStore.seedSpeechMemory(provider, values) }
                if let concurrency = options["concurrency"], let number = Int(concurrency), provider.isWindowed {
                    defaults.set(number, forKey: "talktuck.cloud-asr.\(provider.rawValue).concurrency")
                }
                if options["enabled"] == "1" { defaults.set(provider.rawValue, forKey: Self.speechKey); speechEnabled = provider.rawValue }
            }
        }
    }

    private static func seedOptions(_ raw: String) -> [String: String] {
        Dictionary(uniqueKeysWithValues: raw.split(separator: ",").compactMap { item -> (String, String)? in
            let pair = item.split(separator: "=", maxSplits: 1).map(String.init)
            return pair.count == 2 ? (pair[0], pair[1]) : nil
        })
    }
}

/// 进程内共享的本地文本模型存储：下载几 GB 的权重后校验耗时较长，切换菜单再回来不重复核验。
@MainActor enum SharedModelStores {
    static let optionalModels = OptionalModelStore()
}
// MARK: - 文本模型服务节点（与 iPhone BYOKRegion 一致）

extension CloudTextProvider {
    /// 该服务商实际提供的地区端点。
    var regions: [CloudTextRegion] {
        switch self {
        case .qwen: return [.china, .global, .us]
        case .qwenCoding, .qwenToken, .zhipu, .zhipuPlan, .minimax, .minimaxPlan, .kimi, .kimiPlan:
            return [.china, .global]
        default:
            return []
        }
    }

    var selectedRegion: CloudTextRegion {
        guard regions.count > 1,
              let raw = UserDefaults.standard.string(forKey: "talktuck.byok.region." + rawValue),
              let stored = CloudTextRegion(rawValue: raw), regions.contains(stored) else { return .china }
        return stored
    }

    func setRegion(_ region: CloudTextRegion) {
        guard regions.contains(region) else { return }
        UserDefaults.standard.set(region.rawValue, forKey: "talktuck.byok.region." + rawValue)
    }
}

extension CloudTextProvider {
    var analyticsKeyMode: String { isSubscription ? "subscription" : "api" }
}

extension CloudSpeechProvider {
    var analyticsKeyMode: String { isSubscription ? "subscription" : "api" }
}

/// Low-cardinality key configuration analytics for the Mac client. Only fixed
/// enums and booleans are reported; credentials, endpoints and provider IDs
/// never leave the device.
enum KeyConfigAnalytics {
    static func recordKeyView(_ kind: String, provider: String, keyMode: String) {
        UsageAnalytics.shared.record("key_view", ["kind": kind, "provider": provider, "key_mode": keyMode])
    }

    static func recordKeyConfig(kind: String, provider: String, keyMode: String, action: String, success: Bool, reason: String? = nil) {
        var props: [String: Any] = [
            "kind": kind, "provider": provider, "key_mode": keyMode,
            "action": action, "result": success ? "success" : "failed"
        ]
        if !success { props["reason"] = reason ?? "unknown" }
        UsageAnalytics.shared.record("key_config", props)
    }

    @MainActor static func recordState() {
        let settings = CloudModelSettings.shared
        let textProviders = CloudTextProvider.allCases.filter { settings.hasStoredKey(for: $0) }
        let textCustom = !settings.customProviders.isEmpty
        let text = !textProviders.isEmpty || textCustom
        let speechProviders = CloudSpeechProvider.allCases.filter { settings.isSpeechConfigured($0) }
        let speech = !speechProviders.isEmpty
        UsageAnalytics.shared.record("key_state", [
            "text_configured": text,
            "text_api_configured": textProviders.contains { !$0.isSubscription },
            "text_subscription_configured": textProviders.contains { $0.isSubscription },
            "text_custom_configured": textCustom,
            "speech_configured": speech,
            "speech_api_configured": speechProviders.contains { !$0.isSubscription },
            "speech_subscription_configured": speechProviders.contains { $0.isSubscription },
            "search_configured": false
        ])
    }

    static func featureErrorReason(_ error: Error, cancelled: Bool = false) -> String {
        if cancelled || error is CancellationError { return "cancelled" }
        if let error = error as? CloudTextError {
            switch error {
            case .missingKey: return "missing_key"
            case .authentication: return "auth"
            case .balance: return "quota"
            case .rateLimit: return "rate_limit"
            case .timeout: return "timeout"
            case .offline, .tls, .network: return "network"
            case .invalidResponse: return "service"
            }
        }
        if let error = error as? CloudSpeechProbeError { return speechFailureReason(error) }
        if error is DecodingError { return "invalid_format" }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return nsError.code == NSURLErrorTimedOut ? "timeout" : "network"
        }
        if nsError.domain == NSCocoaErrorDomain || nsError.domain == NSPOSIXErrorDomain { return "storage_failed" }
        return "unknown"
    }

    private static func speechFailureReason(_ error: CloudSpeechProbeError) -> String {
        switch error {
        case .invalid: return "invalid_format"
        case .http(let status): return httpReason(status)
        case .empty, .response, .tencent(.service): return "service"
        case .network: return "network"
        case .tencent(.quota): return "quota"
        case .tencent(.credentials): return "auth"
        case .tencent(.storage), .tencent(.invalidResponse): return "invalid_format"
        }
    }

    static func failureReason(_ error: Error) -> String {
        if let error = error as? CloudTextError {
            switch error {
            case .missingKey: return "empty"
            case .authentication: return "auth"
            case .balance: return "quota"
            case .rateLimit: return "rate_limit"
            case .timeout, .offline, .tls, .network: return "network"
            case .invalidResponse: return "service"
            }
        }
        if let error = error as? CloudSpeechProbeError {
            switch error {
            case .invalid: return "invalid_format"
            case .http(let status): return httpReason(status)
            case .empty, .response: return "service"
            case .network: return "network"
            case .tencent(let failure):
                switch failure {
                case .quota: return "quota"
                case .credentials: return "auth"
                case .storage, .invalidResponse: return "invalid_format"
                case .service: return "service"
                }
            }
        }
        if let error = error as? TencentProbeFailure {
            switch error {
            case .quota: return "quota"
            case .credentials: return "auth"
            case .storage, .invalidResponse: return "invalid_format"
            case .service: return "service"
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain { return "network" }
        return "unknown"
    }

    private static func httpReason(_ status: Int) -> String {
        if status == 401 || status == 403 { return "auth" }
        if status == 402 { return "quota" }
        if status == 429 { return "rate_limit" }
        if (500...599).contains(status) { return "service" }
        if status == 400 || status == 422 { return "invalid_format" }
        return "unknown"
    }
}
