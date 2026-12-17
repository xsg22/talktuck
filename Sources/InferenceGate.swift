import Foundation

/// One optional heavy worker at a time, independent of window visibility.
/// The audio callback never waits here. A recording may keep its recognizer
/// loaded between requests, but releases both inference locks while idle.
enum InferenceGate {
    private static let lock = NSRecursiveLock()
    static func enter() { lock.lock() }
    static func leave() { lock.unlock() }
    static var coordinationPath: String { FileManager.default.temporaryDirectory.appendingPathComponent("talktuck-inference.lock").path }
}
