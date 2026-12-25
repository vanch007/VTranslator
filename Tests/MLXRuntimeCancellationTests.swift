import XCTest
@testable import VTranslator

final class MLXRuntimeCancellationTests: XCTestCase {
    private actor ScopeCounter {
        var active = 0
        var peak = 0
        func enter() { active += 1; peak = max(peak, active) }
        func leave() { active -= 1 }
    }

    func testConcurrentOperationsAndCleanupShareOneExclusiveScope() async {
        let counter = ScopeCounter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    await MLXRuntime.withExclusiveAccess {
                        await counter.enter()
                        for _ in 0..<5 { await Task.yield() }
                        await counter.leave()
                    }
                }
            }
        }
        let peak = await counter.peak
        let active = await counter.active
        XCTAssertEqual(peak, 1)
        XCTAssertEqual(active, 0)
    }

    func testCancelledWaiterLeavesWhileCurrentOwnerStillHoldsGate() async throws {
        let gate = MLXRuntime.ExclusiveGate()
        await gate.acquireForCleanup()
        let waiter = Task { try await gate.acquireForInference() }
        let deadline = ContinuousClock.now + .seconds(3)
        while await gate.waitingCount == 0, ContinuousClock.now < deadline { await Task.yield() }
        let before = await gate.waitingCount
        XCTAssertEqual(before, 1)
        waiter.cancel()
        while await gate.waitingCount > 0, ContinuousClock.now < deadline { await Task.yield() }
        let after = await gate.waitingCount
        XCTAssertEqual(after, 0)
        await gate.release()
        do {
            try await waiter.value
            XCTFail("The cancelled waiter should never own the gate")
        } catch is CancellationError {}
        try await gate.acquireForInference()
        await gate.release()
    }

    func testCleanupStillRunsFromCancelledTask() async {
        let value = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await MLXRuntime.withExclusiveAccess { 42 }
        }.value
        XCTAssertEqual(value, 42)
    }

    func testCancelledRequestDoesNotExecuteModelBody() async throws {
        guard MLXRuntime.canRunModelsInCurrentProcess else { throw XCTSkip("MLX disabled on Simulator") }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await MLXRuntime.run { () async throws -> Int in
                XCTFail("A cancelled request must not execute model work")
                return 1
            }
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // Expected.
        }
    }

    func testTimeoutPropagatesSuccessFailureAndParentCancellation() async throws {
        let value = try await MLXRuntime.withTimeout(.seconds(3)) { 42 }
        XCTAssertEqual(value, 42)
        do {
            _ = try await MLXRuntime.withTimeout(.zero) {
                try await Task.sleep(for: .seconds(3))
                return 0
            }
            XCTFail("Expected timeout")
        } catch is MLXRuntime.Timeout {}

        let (events, start) = AsyncStream<Void>.makeStream()
        let task = Task {
            try await MLXRuntime.withTimeout(.seconds(3)) {
                start.yield()
                try await Task.sleep(for: .seconds(3))
            }
        }
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
        task.cancel()
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testThrowingBodyReleasesExclusiveAccess() async throws {
        guard MLXRuntime.canRunModelsInCurrentProcess else { throw XCTSkip("MLX disabled on Simulator") }
        enum Failure: Error { case expected }
        do {
            _ = try await MLXRuntime.run { () async throws -> Int in throw Failure.expected }
            XCTFail("Expected the operation to throw")
        } catch Failure.expected {
            // A later operation must still be able to acquire the gate.
        }
        let value = try await MLXRuntime.run { () async throws -> Int in 42 }
        XCTAssertEqual(value, 42)
    }
}
