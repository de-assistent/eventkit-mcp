@testable import EventKitMCPCore
import EventKitMCPTestSupport
import Foundation
import Testing

@Suite struct WatchedStoreTests {
    /// How long the oldest counted call has been running, once one is counted. Waits for it
    /// instead of sleeping a fixed time, so a busy CI runner that starts a task late does not fail
    /// the test.
    func counted(_ watched: WatchedStore) async throws -> Duration? {
        for _ in 0..<300 {
            if let running = watched.longestRunning { return running }
            try await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    @Test func aCallThatNeverEndsIsForgottenAfterAWhile() async throws {
        let inner = FakeStore(lists: ["Reminders"], calendars: ["Family"])
        // The slow call runs far longer than the test looks at it, also on a slow runner.
        let watched = WatchedStore(SlowStore(inner, delay: .seconds(5)), forgetAfter: .seconds(1))
        #expect(watched.longestRunning == nil)
        let call = Task { try await watched.calendars() }
        let early = try #require(try await counted(watched))
        #expect(early < .seconds(1))
        // Still running, but older than the limit: no longer counted.
        try await Task.sleep(for: .milliseconds(1100))
        #expect(watched.longestRunning == nil)
        // A new call next to it is.
        let next = Task { try await watched.calendars() }
        let fresh = try #require(try await counted(watched))
        #expect(fresh < .seconds(1))
        _ = try await call.value
        _ = try await next.value
        #expect(watched.longestRunning == nil)
    }
}
