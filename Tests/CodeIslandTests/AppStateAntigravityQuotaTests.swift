import XCTest
import CodeIslandCore
@testable import CodeIsland

@MainActor
final class AppStateAntigravityQuotaTests: XCTestCase {
    private final class LoaderSequence: @unchecked Sendable {
        private let lock = NSLock()
        private var responses: [AntigravityQuotaFetch]
        private var count = 0

        init(_ responses: [AntigravityQuotaFetch]) {
            self.responses = responses
        }

        func next() -> AntigravityQuotaFetch {
            lock.lock()
            defer { lock.unlock() }
            count += 1
            if responses.count > 1 {
                return responses.removeFirst()
            }
            return responses.first ?? .failed
        }

        var callCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    private func makeSnapshot(remainingPercent: Double) -> AntigravityQuotaSnapshot {
        let group = AntigravityQuotaGroup(
            name: "Gemini Models",
            windows: [
                AntigravityQuotaWindow(
                    id: "gemini-5h",
                    label: "5h",
                    usedPercent: 100 - remainingPercent,
                    resetsAt: nil
                )
            ]
        )
        return AntigravityQuotaSnapshot(
            capturedAt: Date(),
            planName: nil,
            primaryGroup: group,
            groups: [group]
        )
    }

    private func makeAntigravityAppState(
        cooldown: TimeInterval = 0.2,
        enabled: @escaping () -> Bool = { true },
        loader: @escaping @Sendable () async -> AntigravityQuotaFetch
    ) -> AppState {
        let state = AppState()
        var session = SessionSnapshot()
        session.source = "google-antigravity"
        session.model = "gemini-4-neon"
        state.sessions["ag-1"] = session
        state.activeSessionId = "ag-1"
        state.antigravityQuotaCooldown = cooldown
        state.antigravityQuotaEnabledProvider = enabled
        state.antigravityQuotaLoader = loader
        return state
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool, timeout: TimeInterval = 2.0) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testCooldownCoalescesRepeatedRequestsAndRefreshesOnceOnExpiry() async {
        let first = makeSnapshot(remainingPercent: 90)
        let second = makeSnapshot(remainingPercent: 75)
        let sequence = LoaderSequence([.snapshot(first), .snapshot(second)])
        let state = makeAntigravityAppState(cooldown: 0.25) {
            sequence.next()
        }

        await state.refreshAntigravityQuota()
        XCTAssertEqual(sequence.callCount, 1)
        XCTAssertEqual(state.antigravityQuota, first)

        // Multiple requests inside the cooldown window (Stop event, panel expand, direct call)
        // must not fire immediately, and must coalesce into a single deferred refresh.
        if let stopEvent = HookEvent(json: [
            "hook_event_name": "Stop",
            "session_id": "ag-1",
            "source": "google-antigravity",
        ]) {
            state.handleEvent(stopEvent)
        } else {
            XCTFail("Failed to construct Stop HookEvent")
        }
        state.surface = .sessionList
        await state.refreshAntigravityQuota()
        await state.refreshAntigravityQuota()
        XCTAssertEqual(sequence.callCount, 1)

        await waitUntil { sequence.callCount == 2 }
        XCTAssertEqual(sequence.callCount, 2)
        XCTAssertEqual(state.antigravityQuota, second)

        // Wait past another cooldown window to prove only one coalesced refresh fired.
        try? await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(sequence.callCount, 2)
    }

    func testNotRunningClearsCachedSnapshotAndCollapsedChipWhileFailedPreservesSnapshot() async {
        let initial = makeSnapshot(remainingPercent: 88)
        let sequence = LoaderSequence([.snapshot(initial), .failed, .notRunning])
        let state = makeAntigravityAppState(cooldown: 0.05) {
            sequence.next()
        }

        // 1. Initial success populates snapshot and collapsed chip.
        await state.refreshAntigravityQuota()
        XCTAssertEqual(state.antigravityQuota, initial)
        XCTAssertFalse(state.antigravityQuotaReadFailed)
        XCTAssertFalse(state.antigravityQuotaNotRunning)
        let healthyChip = CollapsedQuotaChipModel.resolve(
            appState: state,
            showCodex: false,
            showGrok: false,
            showCursor: false,
            showAntigravity: true,
            l10n: L10n.shared,
            includeAllWindows: true
        )
        XCTAssertNotNil(healthyChip)
        XCTAssertEqual(healthyChip?.stale, false)

        // 2. Temporary CLI failure preserves cached snapshot and marks stale.
        try? await Task.sleep(nanoseconds: 80_000_000)
        await state.refreshAntigravityQuota()
        XCTAssertEqual(state.antigravityQuota, initial)
        XCTAssertTrue(state.antigravityQuotaReadFailed)
        XCTAssertFalse(state.antigravityQuotaNotRunning)
        let staleChip = CollapsedQuotaChipModel.resolve(
            appState: state,
            showCodex: false,
            showGrok: false,
            showCursor: false,
            showAntigravity: true,
            l10n: L10n.shared,
            includeAllWindows: true
        )
        XCTAssertNotNil(staleChip)
        XCTAssertEqual(staleChip?.stale, true)

        // 3. Missing `agy` (.notRunning) clears stale snapshot so neither expanded nor collapsed shows old %.
        try? await Task.sleep(nanoseconds: 80_000_000)
        await state.refreshAntigravityQuota()
        XCTAssertNil(state.antigravityQuota)
        XCTAssertTrue(state.antigravityQuotaNotRunning)
        XCTAssertFalse(state.antigravityQuotaReadFailed)
        let clearedChip = CollapsedQuotaChipModel.resolve(
            appState: state,
            showCodex: false,
            showGrok: false,
            showCursor: false,
            showAntigravity: true,
            l10n: L10n.shared,
            includeAllWindows: true
        )
        XCTAssertNil(clearedChip)
    }

    func testCancelPendingRefreshPreventsDeferredFetch() async {
        let first = makeSnapshot(remainingPercent: 95)
        let second = makeSnapshot(remainingPercent: 50)
        let sequence = LoaderSequence([.snapshot(first), .snapshot(second)])
        var enabled = true
        let state = makeAntigravityAppState(cooldown: 0.2, enabled: { enabled }) {
            sequence.next()
        }

        await state.refreshAntigravityQuota()
        XCTAssertEqual(sequence.callCount, 1)

        // Schedule a deferred refresh inside cooldown, then turn feature off and cancel.
        await state.refreshAntigravityQuota()
        enabled = false
        state.cancelPendingAntigravityQuotaRefresh()

        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(sequence.callCount, 1)
        XCTAssertEqual(state.antigravityQuota, first)
    }
}
