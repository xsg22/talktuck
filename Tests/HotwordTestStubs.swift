import Foundation
@MainActor enum HotwordModelRuntime {
    static var configurationAvailable: Bool { false }
    static func generate(system: String, prompt: String) async throws -> String { "[]" }
}
enum TranscriptionError: LocalizedError { case message(String) }
struct LibrarySyncAccess { var server: URL; var token: String; var userId: UUID }
