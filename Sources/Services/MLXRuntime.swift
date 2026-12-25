import Foundation
import Darwin
import MLX

enum MLXRuntime {
    struct ExclusiveAccess { fileprivate init() {} }

    actor ExclusiveGate {
        private var isLocked = false
        private var waiters: [(id: UUID?, continuation: CheckedContinuation<Bool, Never>)] = []
        var waitingCount: Int { waiters.count }

        // Cleanup must acquire even when its caller has already been cancelled.
        func acquireForCleanup() async {
            _ = await acquire(id: nil)
        }

        func acquireForInference() async throws {
            try Task.checkCancellation()
            if !isLocked {
                isLocked = true
                return
            }
            let id = UUID()
            let acquired = await withTaskCancellationHandler {
                await acquire(id: id)
            } onCancel: {
                Task { await self.cancel(id: id) }
            }
            guard acquired else { throw CancellationError() }
        }

        private func acquire(id: UUID?) async -> Bool {
            if id != nil && Task.isCancelled { return false }
            if !isLocked {
                isLocked = true
                return true
            }
            return await withCheckedContinuation { continuation in
                waiters.append((id, continuation))
            }
        }

        private func cancel(id: UUID) {
            guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
            waiters.remove(at: index).continuation.resume(returning: false)
        }

        func release() {
            guard !waiters.isEmpty else {
                isLocked = false
                return
            }
            waiters.removeFirst().continuation.resume(returning: true)
        }
    }

    private static let exclusiveGate = ExclusiveGate()

    private static let processConfiguration: Void = {
        #if targetEnvironment(simulator)
        setenv("MLX_METAL_GPU_ARCH", "applegpu_g15s", 0)
        #endif
        #if os(iOS)
        Memory.cacheLimit = 32 * 1024 * 1024
        #endif
    }()

    static func configureForCurrentProcess() {
        _ = processConfiguration
    }

    static var isSimulatorBuild: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    static var canRunModelsInCurrentProcess: Bool {
        #if targetEnvironment(simulator) && !ALLOW_MLX_SIMULATOR
        false
        #else
        true
        #endif
    }

    static var currentProcessUnavailableReason: String? {
        canRunModelsInCurrentProcess ? nil : simulatorUnsupportedMessage
    }

    static func run<R>(_ body: () async throws -> R) async throws -> R {
        configureForCurrentProcess()
        #if targetEnvironment(simulator) && !ALLOW_MLX_SIMULATOR
        throw VTranslatorError.backendUnavailable(Self.simulatorUnsupportedMessage)
        #else
        try await exclusiveGate.acquireForInference()
        return try await performAndRelease { _ in
            try Task.checkCancellation()
            let result = try await body()
            try Task.checkCancellation()
            return result
        }
        #endif
    }

    struct Timeout: Error {}

    // A non-cooperative model may continue to hold the gate. Stop waiting immediately,
    // but let the actual inference owner release it when its work exits.
    static func withTimeout<T: Sendable>(
        _ duration: Duration, operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let (results, continuation) = AsyncStream<Result<T, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let work = Task {
            do {
                try Task.checkCancellation()
                let value = try await operation()
                continuation.yield(.success(value))
            } catch {
                continuation.yield(.failure(error))
            }
        }
        let timer = Task {
            do {
                try await Task.sleep(for: duration)
                continuation.yield(.failure(Timeout()))
            } catch { /* The operation finished or its caller cancelled. */ }
        }
        defer {
            continuation.finish()
            work.cancel()
            timer.cancel()
        }
        var iterator = results.makeAsyncIterator()
        guard let first = await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return try first.get()
    }

    // Cleanup also uses the gate, including on Simulator and after cancellation.
    // Never acquire this scope recursively; resource owners each acquire their own scope.
    static func withExclusiveAccess<R>(_ body: () async throws -> R) async rethrows -> R {
        try await withExclusiveAccess { _ in try await body() }
    }

    static func withExclusiveAccess<R>(_ body: (ExclusiveAccess) async throws -> R) async rethrows -> R {
        await exclusiveGate.acquireForCleanup()
        return try await performAndRelease(body)
    }

    private static func performAndRelease<R>(_ body: (ExclusiveAccess) async throws -> R) async rethrows -> R {
        do {
            let result = try await body(ExclusiveAccess())
            await exclusiveGate.release()
            return result
        } catch {
            await exclusiveGate.release()
            throw error
        }
    }

    private static let simulatorUnsupportedMessage = "MLX model execution is disabled in iOS Simulator by default because Simulator Metal has a much smaller max buffer than real iPhone hardware. Use a real iPhone for production MLX validation, or build smoke tests with ALLOW_MLX_SIMULATOR."
}
