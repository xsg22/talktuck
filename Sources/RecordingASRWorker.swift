import Foundation
import Darwin

/// Owned by one progressive recording. Only the serial inference queue can
/// submit work. Cancellation and memory pressure can interrupt a blocked read.
final class RecordingASRWorker: @unchecked Sendable {
    private final class Connection {
        let child = Process()
        let socket: FileHandle

        init(model: URL, executable: URL, language: String) throws {
            var pair: [Int32] = [-1, -1]
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw Failure.transport }
            socket = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
            let remote = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
            defer { try? remote.close() }
            var enabled: Int32 = 1
            var timeout = timeval(tv_sec: 90, tv_usec: 0)
            guard fcntl(pair[0], F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(pair[1], F_SETFD, FD_CLOEXEC) == 0,
                  setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
                  setsockopt(pair[0], SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
                  setsockopt(pair[0], SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
                throw Failure.transport
            }
            child.executableURL = executable
            child.arguments = ["--recording-stream", model.path, language]
            var env = ProcessInfo.processInfo.environment
            env["TALKTUCK_INFERENCE_LOCK"] = InferenceGate.coordinationPath
            child.environment = env
            child.standardInput = remote
            child.standardOutput = remote
            child.standardError = FileHandle.nullDevice
            try child.run()
        }

        func read(_ count: Int) throws -> Data {
            var data = Data(count: count)
            try data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                var received = 0
                while received < count {
                    let n = Darwin.read(socket.fileDescriptor, bytes.baseAddress!.advanced(by: received), count - received)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw Failure.transport }
                    received += n
                }
            }
            return data
        }

        func stop() {
            shutdown(socket.fileDescriptor, SHUT_RDWR)
            if child.isRunning { child.terminate() }
        }
    }

    enum Failure: Error { case transport, invalidResult }
    private let lock = NSLock()
    private let model: URL
    private let executable: URL
    private let language: String
    private var connection: Connection?
    private var closed = false
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))

    init(model: URL, executable: URL, language: String) {
        self.model = model
        self.executable = executable
        self.language = language
        pressure.setEventHandler { [weak self] in self?.close() }
        pressure.resume()
    }

    deinit { pressure.cancel(); close() }

    func close() {
        lock.lock()
        closed = true
        let old = connection
        connection = nil
        lock.unlock()
        old?.stop()
    }

    private func acquire() throws -> Connection {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { throw Failure.transport }
        if let connection, connection.child.isRunning { return connection }
        let next = try Connection(model: model, executable: executable, language: language)
        connection = next
        return next
    }

    /// A failed or incompatible worker cannot publish partial text. The caller
    /// replays the original immutable range through the regular recovery path.
    func request(_ send: (FileHandle) throws -> Void) throws -> Data {
        InferenceGate.enter()
        defer { InferenceGate.leave() }
        do {
            let current = try acquire()
            try send(current.socket)
            let size = try current.read(4).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            guard size > 0, size <= 1024 * 1024 else { throw Failure.invalidResult }
            return try current.read(size)
        } catch {
            close()
            throw error
        }
    }
}
