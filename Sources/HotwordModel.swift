import Foundation

/// 热词候选提取复用「设置 → 文本模型」中当前启用的模型：
/// 本地 Gemma、内置云端文本模型和自定义兼容接口都走同一入口。
/// 不再单独下载和维护热词模型。
@MainActor enum HotwordModelRuntime {
    static var configurationAvailable: Bool { TextModelSummaryRunner.activeModel() != nil }

    static func generate(system: String, prompt: String) async throws -> String {
        guard let active = TextModelSummaryRunner.activeModel() else {
            throw TranscriptionError.message("尚未启用文本模型，请先在「设置 → 文本模型」中启用一个可用模型。")
        }
        switch active {
        case .localGemma:
            return try await GemmaRuntime.shared.generate(system: system, prompt: prompt, onToken: { _ in })
        case .cloud(let provider, let key, let model, let effort):
            return try await CloudTextClient.complete(provider: provider, key: key, model: model, effort: effort,
                                                      system: system, prompt: prompt, maxTokens: 400)
        case .custom(let provider, let key, let effort):
            return try await CloudCustomTextClient.complete(provider: provider, key: key, effort: effort,
                                                            system: system, prompt: prompt, maxTokens: 400)
        }
    }
}
