import Foundation

/// Typed server adapter shared by the iPhone and Mac implementations. Callers
/// must persist operation IDs for retries and never silently change providers.
@MainActor final class TalkTuckCloudClient {
    struct Usage: Decodable {
        struct Membership: Decodable { let status: String; let plan: String?; let expiresAt: Int64? }
        let scale: Int
        let monthlyUnits: Int64
        let purchasedUnits: Int64
        let availableUnits: Int64
        let reservedUnits: Int64
        let nextExpiry: Int64?
        let membership: Membership?
        let purchasesAvailable: Bool?
    }
    struct UsageEntry: Decodable, Identifiable { let id: Int64; let kind: String; let amount: Int64; let createdAt: Int64 }
    struct UsagePage: Decodable { let scale: Int; let entries: [UsageEntry]; let nextBefore: Int64? }
    struct Message: Codable { let role: String; let content: String }
    struct TextResult: Decodable { let state: String; let response: String?; let finishReason: String?; let inputTokens: Int?; let outputTokens: Int? }
    struct TranscriptSegment: Decodable { let startMs: Int; let endMs: Int; let speakerIndex: Int?; let text: String }
    struct AsrResult: Decodable { let recordingId: UUID; let state: String; let transcript: [TranscriptSegment]? }
    private struct TextRequest: Encodable { let operationId: UUID; let messages: [Message]; let maxOutputTokens: Int }
    private struct AsrRequest: Encodable { let operationId: UUID; let recordingId: UUID; let language: String? }
    private let transport: TalkTuckMembershipTransport
    init(transport: TalkTuckMembershipTransport) { self.transport = transport }

    func usage() async throws -> Usage {
        try JSONDecoder().decode(Usage.self, from: await transport.get("v2/me/ai-usage"))
    }
    func usageEntries(before: Int64? = nil) async throws -> UsagePage {
        try JSONDecoder().decode(UsagePage.self, from: await transport.usageEntries(before: before))
    }
    func submitText(operationID: UUID, messages: [Message], maxOutputTokens: Int) async throws -> TextResult {
        let body = TextRequest(operationId: operationID, messages: messages, maxOutputTokens: maxOutputTokens)
        return try JSONDecoder().decode(TextResult.self, from: await transport.postJSON("v2/ai/text", body: body))
    }
    func textResult(operationID: UUID) async throws -> TextResult {
        try JSONDecoder().decode(TextResult.self, from: await transport.get("v2/ai/text/" + operationID.uuidString.lowercased()))
    }
    func submitASR(operationID: UUID, recordingID: UUID, language: String? = nil) async throws -> AsrResult {
        let body = AsrRequest(operationId: operationID, recordingId: recordingID, language: language)
        return try JSONDecoder().decode(AsrResult.self, from: await transport.postJSON("v2/asr/operations", body: body))
    }
    func asrResult(operationID: UUID) async throws -> AsrResult {
        try JSONDecoder().decode(AsrResult.self, from: await transport.get("v2/asr/operations/" + operationID.uuidString.lowercased()))
    }
}
