import SQLite3
import XCTest
@testable import CodeIsland
@testable import CodeIslandCore

/// Google Antigravity's hooks say nothing while its own permission prompt is
/// up, and nothing when the call is declined or cancelled there: no
/// `PostToolUse`, no `Stop`. The card read "running" through the wait and for
/// as long afterwards as the CLI or Antigravity.app stayed open. The cleanup
/// tick now asks Antigravity's conversation store about a quiet card's open
/// calls (`AntigravityToolCallStore`).
@MainActor
final class AntigravityOpenToolCallTests: XCTestCase {
    private let sessionId = "d05be0b6-dfba-4362-84ba-49708f6d498e"
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("agy-steps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - The card

    func testACallAtAntigravitysPermissionPromptWaitsDisplayOnly() async throws {
        let appState = appStateReadingNothing()
        let probe = StepReadProbe()
        appState.storeReaders.antigravitySteps = { path, steps in
            probe.record(path: path, steps: steps)
            return .init(statuses: [6: 9], lastStepIndex: 6)
        }
        try openQuietToolCall(in: appState, step: 6)
        XCTAssertEqual(appState.sessions[sessionId]?.status, .running)

        appState.checkAntigravityOpenToolCalls()
        XCTAssertEqual(appState.sessions[sessionId]?.status, .running, "the tick did not wait for the read")
        await waitUntil("the prompt never showed on the card") {
            appState.sessions[self.sessionId]?.status == .waitingApproval
        }
        XCTAssertTrue(appState.permissionQueue.isEmpty, "nothing to answer on the island: the hook cannot approve")
        XCTAssertEqual(appState.displayOnlyWaitKind(forSession: sessionId), .approval)
        XCTAssertEqual(appState.sessions[sessionId]?.currentTool, "run_command")
        XCTAssertEqual(appState.sessions[sessionId]?.toolDescription, "touch /tmp/outside.txt")
        XCTAssertEqual(probe.steps, [6])
        XCTAssertEqual(probe.path, dir.path + "/antigravity-cli/conversations/\(sessionId).db")
        XCTAssertFalse(probe.ranOnMainThread)
    }

    func testAllowingTheCallInAntigravityPutsTheCardBackOnItsTool() async throws {
        let appState = appStateReadingNothing()
        let status = StepStatusBox(9)
        appState.storeReaders.antigravitySteps = { _, _ in .init(statuses: [6: status.value], lastStepIndex: 6) }
        try openQuietToolCall(in: appState, step: 6)
        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the prompt never showed on the card") {
            appState.sessions[self.sessionId]?.status == .waitingApproval
        }

        // Allowed: a long command runs on, and its PostToolUse is minutes away.
        status.value = 2
        await waitUntil("the read never landed") { !appState.antigravityStepReadsInFlight.contains(self.sessionId) }
        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the card stayed on the prompt") { appState.sessions[self.sessionId]?.status == .running }
        XCTAssertNil(appState.displayOnlyWaitKind(forSession: sessionId))
        XCTAssertEqual(appState.sessions[sessionId]?.currentTool, "run_command")
    }

    func testACallDeclinedAtThePromptSettlesTheCardIdle() async throws {
        let appState = appStateReadingNothing()
        let status = StepStatusBox(9)
        appState.storeReaders.antigravitySteps = { _, _ in .init(statuses: [6: status.value], lastStepIndex: 6) }
        try openQuietToolCall(in: appState, step: 6)
        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the prompt never showed on the card") {
            appState.sessions[self.sessionId]?.status == .waitingApproval
        }

        // "No, cancel": no PostToolUse, no Stop — only the step's status.
        status.value = 7
        await waitUntil("the read never landed") { !appState.antigravityStepReadsInFlight.contains(self.sessionId) }
        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the declined call left its card waiting") { appState.sessions[self.sessionId]?.status == .idle }
        XCTAssertNil(appState.sessions[sessionId]?.currentTool)
        XCTAssertNil(appState.sessions[sessionId]?.toolDescription)
        XCTAssertNil(appState.antigravityOpenToolCalls[sessionId])
    }

    func testARunningCallCancelledWithEscSettlesTheCardIdle() async throws {
        let appState = appStateReadingNothing()
        appState.storeReaders.antigravitySteps = { _, _ in .init(statuses: [17: 6], lastStepIndex: 17) }
        try openQuietToolCall(in: appState, step: 17)

        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the cancelled call left its card running") { appState.sessions[self.sessionId]?.status == .idle }
        XCTAssertNil(appState.sessions[sessionId]?.currentTool)
    }

    func testACutTurnReadsStoppedRatherThanDone() async throws {
        let appState = appStateReadingNothing()
        appState.storeReaders.antigravitySteps = { _, _ in .init(statuses: [17: 6], lastStepIndex: 17) }
        try openQuietToolCall(in: appState, step: 17)

        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the cancelled call left its card running") { appState.sessions[self.sessionId]?.status == .idle }
        let session = try XCTUnwrap(appState.sessions[sessionId])
        XCTAssertTrue(session.interrupted)
        XCTAssertEqual(SessionCardStatus(session), .stopped)

        // The next turn ends on its own terms.
        appState.handleEvent(try agyEvent("PreToolUse", step: 20))
        appState.handleEvent(try agyEvent("PostToolUse", step: 20))
        appState.handleEvent(try agyEvent("Stop", step: nil, extra: ["fullyIdle": true]))
        XCTAssertEqual(appState.sessions[sessionId]?.status, .idle)
        XCTAssertEqual(appState.sessions[sessionId]?.interrupted, false)
    }

    func testACallStillAtWorkLeavesItsCardRunning() async throws {
        let appState = appStateReadingNothing()
        let probe = StepReadProbe()
        appState.storeReaders.antigravitySteps = { path, steps in
            probe.record(path: path, steps: steps)
            return .init(statuses: [6: 2], lastStepIndex: 6)
        }
        try openQuietToolCall(in: appState, step: 6)

        appState.checkAntigravityOpenToolCalls()
        XCTAssertTrue(appState.antigravityStepReadsInFlight.contains(sessionId), "the store was asked")
        await waitUntil("the read never landed") { !appState.antigravityStepReadsInFlight.contains(self.sessionId) }
        XCTAssertEqual(probe.calls, 1)
        XCTAssertEqual(appState.sessions[sessionId]?.status, .running)
        XCTAssertEqual(appState.sessions[sessionId]?.currentTool, "run_command")
    }

    // MARK: - Which calls are open

    func testACallItsPostToolUseClosedIsNotAskedAbout() async throws {
        let appState = appStateReadingNothing()
        let probe = StepReadProbe()
        appState.storeReaders.antigravitySteps = { path, steps in
            probe.record(path: path, steps: steps)
            return .init(statuses: [6: 7], lastStepIndex: 6)
        }
        try openQuietToolCall(in: appState, step: 6)
        appState.handleEvent(try agyEvent("PostToolUse", step: 6))
        appState.sessions[sessionId]?.lastActivity = Date().addingTimeInterval(-10)

        appState.checkAntigravityOpenToolCalls()
        XCTAssertFalse(appState.antigravityStepReadsInFlight.contains(sessionId), "no read was started")
        XCTAssertEqual(probe.calls, 0)
        XCTAssertEqual(appState.sessions[sessionId]?.status, .processing)
    }

    func testOnlyTheCallsStillOpenAreAskedAbout() async throws {
        let appState = appStateReadingNothing()
        let probe = StepReadProbe()
        appState.storeReaders.antigravitySteps = { path, steps in
            probe.record(path: path, steps: steps)
            return .init(statuses: [3: 9], lastStepIndex: 4)
        }
        // Antigravity runs a planner step's tool calls side by side.
        appState.handleEvent(try agyEvent("PreToolUse", step: 2, tool: "read_file", args: ["AbsolutePath": "/tmp/a"]))
        appState.handleEvent(try agyEvent("PreToolUse", step: 3))
        appState.handleEvent(try agyEvent("PreToolUse", step: 4, tool: "read_file", args: ["AbsolutePath": "/tmp/b"]))
        appState.handleEvent(try agyEvent("PostToolUse", step: 2, tool: "read_file"))
        appState.sessions[sessionId]?.lastActivity = Date().addingTimeInterval(-10)

        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the prompt never showed on the card") {
            appState.sessions[self.sessionId]?.status == .waitingApproval
        }
        XCTAssertEqual(probe.steps, [3, 4])
        XCTAssertEqual(appState.sessions[sessionId]?.currentTool, "run_command", "the card names the call being asked about")
        XCTAssertEqual(appState.sessions[sessionId]?.toolDescription, "touch /tmp/outside.txt")
    }

    func testAHookForAnotherCallLeavesThePromptUp() async throws {
        let appState = appStateReadingNothing()
        let probe = StepReadProbe()
        appState.storeReaders.antigravitySteps = { path, steps in
            probe.record(path: path, steps: steps)
            return .init(statuses: [3: 9, 4: 2], lastStepIndex: 4)
        }
        appState.handleEvent(try agyEvent("PreToolUse", step: 3))
        appState.handleEvent(try agyEvent("PreToolUse", step: 4, tool: "read_file", args: ["AbsolutePath": "/tmp/b"]))
        appState.sessions[sessionId]?.lastActivity = Date().addingTimeInterval(-10)
        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the prompt never showed on the card") {
            appState.sessions[self.sessionId]?.status == .waitingApproval
        }

        // The other call finishes while the prompt is still up.
        appState.handleEvent(try agyEvent("PostToolUse", step: 4, tool: "read_file"))
        XCTAssertEqual(appState.sessions[sessionId]?.status, .waitingApproval)
        XCTAssertEqual(appState.displayOnlyWaitKind(forSession: sessionId), .approval)
        XCTAssertEqual(appState.sessions[sessionId]?.toolDescription, "touch /tmp/outside.txt")

        // Allowed, and done: the prompt's own PostToolUse moves the card on.
        appState.handleEvent(try agyEvent("PostToolUse", step: 3))
        XCTAssertEqual(appState.sessions[sessionId]?.status, .processing)
        XCTAssertNil(appState.displayOnlyWaitKind(forSession: sessionId))
        XCTAssertNil(appState.antigravityPromptSteps[sessionId])
    }

    func testAnAnsweredPromptHandsTheCardToTheNextOne() async throws {
        let appState = appStateReadingNothing()
        let first = StepStatusBox(9)
        appState.storeReaders.antigravitySteps = { _, _ in
            .init(statuses: [3: first.value, 4: 9], lastStepIndex: 4)
        }
        appState.handleEvent(try agyEvent("PreToolUse", step: 3))
        appState.handleEvent(try agyEvent("PreToolUse", step: 4, args: ["CommandLine": "rm /tmp/other.txt"]))
        appState.sessions[sessionId]?.lastActivity = Date().addingTimeInterval(-10)
        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the first prompt never showed on the card") {
            appState.sessions[self.sessionId]?.toolDescription == "touch /tmp/outside.txt"
                && appState.sessions[self.sessionId]?.status == .waitingApproval
        }

        first.value = 2
        await waitUntil("the read never landed") { !appState.antigravityStepReadsInFlight.contains(self.sessionId) }
        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the card kept naming the answered prompt") {
            appState.sessions[self.sessionId]?.toolDescription == "rm /tmp/other.txt"
        }
        XCTAssertEqual(appState.sessions[sessionId]?.status, .waitingApproval)
        XCTAssertEqual(appState.antigravityPromptSteps[sessionId], 4)
    }

    func testATurnsStopClosesItsCalls() async throws {
        let appState = appStateReadingNothing()
        let probe = StepReadProbe()
        appState.storeReaders.antigravitySteps = { path, steps in
            probe.record(path: path, steps: steps)
            return .init(statuses: [9: 2], lastStepIndex: 11)
        }
        // A command sent to the background: the turn ends while it runs.
        try openQuietToolCall(in: appState, step: 9)
        appState.handleEvent(try agyEvent("Stop", step: nil, extra: ["fullyIdle": false]))
        appState.sessions[sessionId]?.lastActivity = Date().addingTimeInterval(-10)

        appState.checkAntigravityOpenToolCalls()
        XCTAssertFalse(appState.antigravityStepReadsInFlight.contains(sessionId), "no read was started")
        XCTAssertNil(appState.antigravityOpenToolCalls[sessionId])
        XCTAssertEqual(appState.sessions[sessionId]?.status, .idle)

        // The command finishes: its PostToolUse, the model's word on it, Stop.
        appState.handleEvent(try agyEvent("PostToolUse", step: 9))
        appState.handleEvent(try agyEvent("Stop", step: nil, extra: ["fullyIdle": true]))
        XCTAssertNil(appState.antigravityOpenToolCalls[sessionId])
        XCTAssertEqual(appState.sessions[sessionId]?.status, .idle)
        XCTAssertEqual(probe.calls, 0)
    }

    func testAHookThatLandsWhileTheStoreIsReadWins() async throws {
        let appState = appStateReadingNothing()
        let probe = StepReadProbe()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        appState.storeReaders.antigravitySteps = { path, steps in
            probe.record(path: path, steps: steps)
            _ = release.wait(timeout: .now() + asyncTestTimeout)
            return .init(statuses: [6: 7], lastStepIndex: 6)
        }
        try openQuietToolCall(in: appState, step: 6)

        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the read never started") { probe.calls == 1 }
        appState.handleEvent(try agyEvent("PostToolUse", step: 6))
        release.signal()
        await waitUntil("the read never landed") { !appState.antigravityStepReadsInFlight.contains(self.sessionId) }
        XCTAssertEqual(appState.sessions[sessionId]?.status, .processing, "the card follows the hook, not the stale read")
    }

    func testACardThatJustHeardFromItsHooksIsLeftAlone() async throws {
        let appState = appStateReadingNothing()
        let probe = StepReadProbe()
        appState.storeReaders.antigravitySteps = { path, steps in
            probe.record(path: path, steps: steps)
            return .init(statuses: [6: 7], lastStepIndex: 6)
        }
        appState.handleEvent(try agyEvent("PreToolUse", step: 6))

        appState.checkAntigravityOpenToolCalls()
        XCTAssertFalse(appState.antigravityStepReadsInFlight.contains(sessionId),
                       "its PostToolUse may be a moment behind")
        XCTAssertEqual(probe.calls, 0)
        XCTAssertEqual(appState.sessions[sessionId]?.status, .running)
    }

    func testACardWhoseTranscriptIsAnotherConversationsIsNotAskedAbout() async throws {
        let appState = appStateReadingNothing()
        let probe = StepReadProbe()
        appState.storeReaders.antigravitySteps = { path, steps in
            probe.record(path: path, steps: steps)
            return .init(statuses: [6: 7], lastStepIndex: 6)
        }
        // Another conversation's step 6 says nothing about this card's.
        appState.handleEvent(try agyEvent("PreToolUse", step: 6, extra: [
            "transcript_path": dir.path
                + "/antigravity-cli/brain/0b1e2c3d-other/.system_generated/logs/transcript.jsonl",
        ]))
        appState.sessions[sessionId]?.lastActivity = Date().addingTimeInterval(-10)

        appState.checkAntigravityOpenToolCalls()
        XCTAssertFalse(appState.antigravityStepReadsInFlight.contains(sessionId), "no read was started")
        XCTAssertEqual(probe.calls, 0)
        XCTAssertEqual(appState.sessions[sessionId]?.status, .running)
    }

    func testAnotherAgentsToolCallsAreNotTracked() throws {
        let appState = appStateReadingNothing()
        appState.handleEvent(try agyEvent("PreToolUse", step: 6, source: "claude"))
        XCTAssertTrue(appState.antigravityOpenToolCalls.isEmpty)
    }

    // MARK: - Reading the store again

    func testAStoreNothingWasWrittenToIsNotReadAgain() async throws {
        let appState = appStateReadingNothing()
        let probe = StepReadProbe()
        let writes = StepStatusBox(1)
        appState.storeReaders.antigravityStoreStamp = { _ in Self.stamp(writes.value) }
        appState.storeReaders.antigravitySteps = { path, steps in
            probe.record(path: path, steps: steps)
            return .init(statuses: [6: 9], lastStepIndex: 6)
        }
        try openQuietToolCall(in: appState, step: 6)
        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the prompt never showed on the card") {
            appState.sessions[self.sessionId]?.status == .waitingApproval
        }
        await waitUntil("the read never landed") { !appState.antigravityStepReadsInFlight.contains(self.sessionId) }

        // The prompt stays up and Antigravity writes nothing: a tick only
        // takes the stamp.
        for _ in 0..<3 {
            appState.checkAntigravityOpenToolCalls()
            await waitUntil("the tick never finished") { !appState.antigravityStepReadsInFlight.contains(self.sessionId) }
        }
        XCTAssertEqual(probe.calls, 1, "a store nothing was written to was read again")
        XCTAssertEqual(appState.sessions[sessionId]?.status, .waitingApproval)
        XCTAssertEqual(appState.displayOnlyWaitKind(forSession: sessionId), .approval)

        // The user answers in Antigravity, which writes the step's status.
        writes.value = 2
        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the store was not read after a write") { probe.calls == 2 }
    }

    func testAHookSinceTheLastReadHasTheStoreReadAgain() async throws {
        let appState = appStateReadingNothing()
        let probe = StepReadProbe()
        appState.storeReaders.antigravityStoreStamp = { _ in Self.stamp(1) }
        appState.storeReaders.antigravitySteps = { path, steps in
            probe.record(path: path, steps: steps)
            return .init(statuses: [3: 2, 4: 2], lastStepIndex: 4)
        }
        appState.handleEvent(try agyEvent("PreToolUse", step: 3))
        appState.handleEvent(try agyEvent("PreToolUse", step: 4, tool: "read_file", args: ["AbsolutePath": "/tmp/b"]))
        appState.sessions[sessionId]?.lastActivity = Date().addingTimeInterval(-10)
        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the read never landed") {
            probe.calls == 1 && !appState.antigravityStepReadsInFlight.contains(self.sessionId)
        }

        // Another call ends; the stamp is the same, the card is not.
        appState.handleEvent(try agyEvent("PostToolUse", step: 4, tool: "read_file"))
        appState.sessions[sessionId]?.lastActivity = Date().addingTimeInterval(-10)
        appState.checkAntigravityOpenToolCalls()
        await waitUntil("the card was not asked about after its hook") { probe.calls == 2 }
        XCTAssertEqual(probe.steps, [3])
    }

    // MARK: - The store

    func testStepsAreReadFromTheConversationDatabase() throws {
        let path = try makeConversationDatabase(steps: [(5, 3), (6, 9), (7, 2)])
        XCTAssertEqual(
            AntigravityStepReader.read(databasePath: path, steps: [6, 7, 40]),
            .init(statuses: [6: 9, 7: 2], lastStepIndex: 7)
        )
    }

    func testADatabaseItsWriterClosedIsStillRead() throws {
        // `agy` back at its prompt holds no connection: WAL mode, no -wal/-shm.
        let path = try makeConversationDatabase(steps: [(16, 3), (17, 6)], closedWAL: true)
        XCTAssertEqual(
            AntigravityStepReader.read(databasePath: path, steps: [17]),
            .init(statuses: [17: 6], lastStepIndex: 17)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: path + "-wal"), "reading created -wal")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path + "-shm"), "reading created -shm")
    }

    func testAStoreThatIsMissingOrShapedDifferentlySaysNothing() throws {
        XCTAssertNil(AntigravityStepReader.read(databasePath: dir.path + "/nope.db", steps: [1]))

        let path = dir.appendingPathComponent("other.db").path
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE steps (id TEXT, state TEXT);", nil, nil, nil), SQLITE_OK)
        sqlite3_close_v2(db)
        XCTAssertNil(AntigravityStepReader.read(databasePath: path, steps: [1]))

        // Same column names, other types: "9" would sort after "10".
        let textPath = dir.appendingPathComponent("text.db").path
        XCTAssertEqual(sqlite3_open(textPath, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE steps (idx TEXT, status TEXT);
            INSERT INTO steps VALUES ('9', 'failed'), ('10', 'done');
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close_v2(db)
        XCTAssertNil(AntigravityStepReader.read(databasePath: textPath, steps: [9]))
    }

    func testReadingTheStoreLeavesItsStampWhereItWas() throws {
        XCTAssertNil(AntigravityStepReader.stamp(databasePath: dir.path + "/nope.db"))

        // `agy` holds the conversation open: WAL mode, -wal and -shm beside it.
        let path = try makeConversationDatabase(steps: [(5, 3), (6, 2)])
        var writer: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &writer), SQLITE_OK)
        defer { sqlite3_close_v2(writer) }
        XCTAssertEqual(sqlite3_exec(writer, """
            PRAGMA journal_mode=WAL;
            UPDATE steps SET status = 9 WHERE idx = 6;
            """, nil, nil, nil), SQLITE_OK)
        let asked = try XCTUnwrap(AntigravityStepReader.stamp(databasePath: path))
        XCTAssertNotNil(asked.writeAheadLog)

        XCTAssertEqual(AntigravityStepReader.read(databasePath: path, steps: [6])?.statuses, [6: 9])
        XCTAssertEqual(AntigravityStepReader.stamp(databasePath: path), asked,
                       "reading moved the stamp: every tick would read again")

        // Declined: Antigravity commits the step's new status.
        XCTAssertEqual(sqlite3_exec(writer, "UPDATE steps SET status = 7 WHERE idx = 6;", nil, nil, nil), SQLITE_OK)
        XCTAssertNotEqual(AntigravityStepReader.stamp(databasePath: path), asked)
        XCTAssertEqual(AntigravityStepReader.read(databasePath: path, steps: [6])?.statuses, [6: 7])
    }

    func testTheLastStepIsReadEvenWhenItIsNotAskedFor() throws {
        let path = try makeConversationDatabase(steps: [(6, 7), (7, 3), (8, 2)])
        XCTAssertEqual(
            AntigravityStepReader.read(databasePath: path, steps: [6]),
            .init(statuses: [6: 7], lastStepIndex: 8)
        )
    }

    func testNativePromptOpensWithoutDecisionAndClosesOnAnswer() throws {
        let state = appStateReadingNothing()
        try openQuietToolCall(in: state, step: 6)
        state.applyAntigravityToolCallState(.waitingForUser(step: 6), sessionId: sessionId)
        XCTAssertEqual(state.surface, .approvalCard(sessionId: sessionId))
        XCTAssertTrue(state.permissionQueue.isEmpty)
        XCTAssertEqual(state.performCardShortcut(.approve), .ignored)
        XCTAssertEqual(state.performCardShortcut(.deny), .ignored)
        XCTAssertEqual(state.surface, .approvalCard(sessionId: sessionId))
        state.applyAntigravityToolCallState(.running, sessionId: sessionId)
        XCTAssertEqual(state.surface, .collapsed)
    }

    func testSuccessfulStepWithoutPostHookClosesThePrompt() async throws {
        let state = appStateReadingNothing()
        try openQuietToolCall(in: state, step: 6)
        state.applyAntigravityToolCallState(.waitingForUser(step: 6), sessionId: sessionId)
        state.storeReaders.antigravitySteps = { _, _ in .init(statuses: [6: 3], lastStepIndex: 7) }
        state.checkAntigravityOpenToolCalls()
        await waitUntil("completed tool left a prompt on screen") { state.surface == .collapsed }
        XCTAssertFalse(state.showsAntigravityPrompt(sessionId))
    }

    func testHidingDoesNotAnswerOrReopenTheSamePrompt() throws {
        let state = appStateReadingNothing()
        try openQuietToolCall(in: state, step: 6)
        state.applyAntigravityToolCallState(.waitingForUser(step: 6), sessionId: sessionId)
        state.dismissAntigravityCard(sessionId)
        state.applyAntigravityToolCallState(.waitingForUser(step: 6), sessionId: sessionId)
        XCTAssertEqual(state.surface, .collapsed)
        XCTAssertTrue(state.showsAntigravityPrompt(sessionId))
        state.applyAntigravityToolCallState(.turnCut, sessionId: sessionId)
        XCTAssertFalse(state.showsAntigravityPrompt(sessionId))
    }

    func testPromptRespectsOpenListAndClosesAfterPostToolUse() throws {
        let state = appStateReadingNothing()
        try openQuietToolCall(in: state, step: 6)
        state.surface = .sessionList
        state.applyAntigravityToolCallState(.waitingForUser(step: 6), sessionId: sessionId)
        XCTAssertEqual(state.surface, .sessionList)
        state.surface = .approvalCard(sessionId: sessionId)
        state.handleEvent(try agyEvent("PostToolUse", step: 6))
        XCTAssertEqual(state.surface, .collapsed)
    }

    func testRestoreOnlyLatestConfirmedPrompt() async throws {
        let state = appStateReadingNothing()
        let path = try makeConversationDatabase(steps: [(4, 9), (5, 3), (6, 9)])
        let last = try XCTUnwrap(AntigravityStepReader.read(databasePath: path, steps: []))
        XCTAssertEqual(last.statuses, [6: 9])
        state.storeReaders.antigravitySteps = { _, _ in last }
        var session = SessionSnapshot()
        session.source = "google-antigravity"
        session.termBundleId = TerminalActivator.antigravityBundleId
        session.transcriptPath = dir.path + "/antigravity/brain/\(sessionId)/.system_generated/logs/transcript_full.jsonl"
        state.sessions[sessionId] = session
        state.restoreAntigravityPrompt(sessionId: sessionId, session: session)
        await waitUntil("missing restored approval") { state.surface == .approvalCard(sessionId: self.sessionId) }
        XCTAssertEqual(state.antigravityPromptSteps[sessionId], 6)
        state.removeSession(sessionId)
        XCTAssertEqual(state.surface, .collapsed)
    }

    func testNativeApprovalRequiresExactDesktopConversationAndCurrentStep() throws {
        var session = SessionSnapshot()
        session.source = "google-antigravity"
        session.status = .waitingApproval
        session.termBundleId = TerminalActivator.antigravityBundleId
        session.transcriptPath = dir.path + "/.gemini/antigravity/brain/\(sessionId)/.system_generated/logs/transcript_full.jsonl"
        let target = try XCTUnwrap(AntigravityApproval(sessionId: sessionId, step: 75, session: session, home: dir.path))
        XCTAssertTrue(target.matchesConversation(try XCTUnwrap(URL(string: "http://127.0.0.1:1234/c/\(sessionId)?view=chat"))))
        for path in ["http://localhost:1234/c/\(sessionId)", "http://127.0.0.1:1234/c/other?ref=\(sessionId)",
                     "http://127.0.0.1:1234/c/\(sessionId)/other"] {
            XCTAssertFalse(target.matchesConversation(try XCTUnwrap(URL(string: path))))
        }
        XCTAssertNil(AntigravityApproval(sessionId: UUID().uuidString, step: 75, session: session, home: dir.path))
        session.status = .running
        XCTAssertNil(AntigravityApproval(sessionId: sessionId, step: 75, session: session, home: dir.path))
        let path = try makeConversationDatabase(steps: [(74, 3), (75, 9)])
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: target.databasePath).deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: path, toPath: target.databasePath)
        XCTAssertTrue(target.isCurrent())
        XCTAssertNil(AntigravityStepReader.solePendingStep(databasePath: try makeConversationDatabase(steps: [(74, 9), (75, 9)])))
        XCTAssertNil(AntigravityStepReader.solePendingStep(databasePath: try makeConversationDatabase(steps: [(74, 9), (75, 3)])))
        XCTAssertNil(AntigravityStepReader.solePendingStep(databasePath: try makeConversationDatabase(steps: [(75, 7)])))
    }

    func testQuestionUsesNativeCheckedValuesAndRequiresOneAnswer() {
        typealias Request = AntigravityApproval
        XCTAssertEqual(Request.checkedOption([1, 0, 0], other: 0), .option(0))
        XCTAssertEqual(Request.checkedOption([0, 0, 1], other: 0), .option(2))
        for values: [Int?] in [[0, 0], [1, 1], [1, nil], [2, 1]] {
            XCTAssertNil(Request.checkedOption(values, other: 0))
        }
        XCTAssertNil(Request.checkedOption([1, 0], other: 1))
    }

    func testQuestionSubmitsOnlyTheVerifiedChoice() throws {
        typealias Request = AntigravityApproval
        var session = SessionSnapshot()
        session.source = "google-antigravity"
        session.status = .waitingQuestion
        session.termBundleId = TerminalActivator.antigravityBundleId
        session.transcriptPath = dir.path + "/.gemini/antigravity/brain/\(sessionId)/.system_generated/logs/transcript_full.jsonl"
        let target = try XCTUnwrap(Request(sessionId: sessionId, step: 12, session: session, home: dir.path))
        let prompt = try XCTUnwrap(Request.Prompt(target: target, title: "继续？",
            radios: [("ask-opt-:r1:-1", "1 确认"), ("ask-opt-:r1:-2", "2 暂缓")],
            otherID: "ask-opt-:r1:-__write_in__", submitLabel: "提交 ↵"))
        XCTAssertEqual(prompt.options, ["确认", "暂缓"])
        var selected: Request.Choice?
        var submitted: [Request.Choice] = []
        func read() -> Request.Controls? {
            .init(prompt: prompt, selected: selected, submitEnabled: selected != nil,
                  select: { selected = $0; return true },
                  submit: { guard let selected else { return false }; submitted.append(selected); return true })
        }
        XCTAssertFalse(prompt.decide(.allowOnce, read: read, current: { true }))
        XCTAssertFalse(prompt.decide(.option(2), read: read, current: { true }))
        XCTAssertFalse(prompt.decide(.option(0), read: read, current: { selected == nil }))
        XCTAssertTrue(prompt.decide(.option(1), read: read, current: { true }))
        XCTAssertEqual(submitted, [.option(1)])

        var presses = 0
        var reads = 0
        func delayedRead() -> Request.Controls? {
            reads += 1
            return .init(prompt: prompt, selected: reads < 3 ? nil : .option(0),
                         submitEnabled: reads >= 4,
                         select: { _ in presses += 1; return true },
                         submit: { submitted.append(.option(0)); return true })
        }
        XCTAssertTrue(prompt.decide(.option(0), read: delayedRead, current: { true }))
        XCTAssertEqual(presses, 1)
        XCTAssertEqual(submitted, [.option(1), .option(0)])
    }

    func testNativeDecisionRechecksSelectionIdentityAndStatusBeforeSubmission() throws {
        typealias Request = AntigravityApproval
        var session = SessionSnapshot()
        session.source = "google-antigravity"
        session.status = .waitingApproval
        session.termBundleId = TerminalActivator.antigravityBundleId
        session.transcriptPath = dir.path + "/.gemini/antigravity/brain/\(sessionId)/.system_generated/logs/transcript_full.jsonl"
        let target = try XCTUnwrap(Request(sessionId: sessionId, step: 165, session: session, home: dir.path))
        func make(_ id: String, yes: String = "1 Yes, allow this time") -> Request.Prompt? {
            .init(target: target, title: "Allow running update_focus?", yesID: "ask-opt-:\(id):-1",
                  noID: "ask-opt-:\(id):-__write_in__", yesLabel: yes,
                  noLabel: "2 No (tell the agent what to do instead) 录制语音备忘录", submitLabel: "提交 ↵")
        }
        XCTAssertNil(make("r1", yes: "1 Yes, always allow"))
        let prompt = try XCTUnwrap(make("r1"))
        let replacement = try XCTUnwrap(make("r2"))
        var selected: Request.Choice? = .allowOnce
        var submitted: [Request.Choice] = []
        var changeWorks = true
        var enabled = true
        var current = true
        var shown = prompt
        func read() -> Request.Controls? {
            .init(prompt: shown, selected: selected, submitEnabled: enabled, select: {
                if changeWorks { selected = $0 }
                return true
            }, submit: {
                if let selected { submitted.append(selected) }
                return true
            })
        }
        XCTAssertTrue(prompt.decide(.allowOnce, read: read, current: { current }))
        XCTAssertTrue(prompt.decide(.deny, read: read, current: { current }))
        changeWorks = false
        XCTAssertFalse(prompt.decide(.allowOnce, read: read, current: { current }))
        enabled = false
        XCTAssertFalse(prompt.decide(.deny, read: read, current: { current }))
        enabled = true
        XCTAssertFalse(prompt.decide(.deny, read: { defer { shown = replacement }; return read() }, current: { current }))
        shown = prompt
        XCTAssertFalse(prompt.decide(.deny, read: read, current: { defer { current = false }; return current }))
        XCTAssertEqual(submitted, [.allowOnce, .deny])
        let queued = try makeConversationDatabase(steps: [(165, 9), (166, 1), (167, 1)])
        XCTAssertEqual(AntigravityStepReader.solePendingStep(databasePath: queued), 165)
        XCTAssertEqual(AntigravityStepReader.read(databasePath: queued, steps: [])?.statuses, [165: 9])
    }

    func testInspectionRecoversWhenNativeControlsAppearAfterCard() async throws {
        typealias Request = AntigravityApproval
        var session = SessionSnapshot()
        session.source = "google-antigravity"
        session.status = .waitingApproval
        session.termBundleId = TerminalActivator.antigravityBundleId
        session.transcriptPath = dir.path + "/.gemini/antigravity/brain/\(sessionId)/.system_generated/logs/transcript_full.jsonl"
        let target = try XCTUnwrap(Request(sessionId: sessionId, step: 204, session: session, home: dir.path))
        let prompt = try XCTUnwrap(Request.Prompt(target: target, title: "Allow running update_focus?",
            yesID: "ask-opt-:r1bf:-1", noID: "ask-opt-:r1bf:-__write_in__",
            yesLabel: "1 Yes, allow this time", noLabel: "2 No (tell the agent what to do instead)", submitLabel: "提交 ↵"))
        let phase = StepStatusBox(0)
        var observations: [Request.Inspection] = []
        await Request.observe(inspect: {
            defer { phase.value += 1 }
            return phase.value < 2 ? .notVisible : .ready(prompt)
        }, delay: .milliseconds(1)) { observations.append($0) }
        XCTAssertEqual(observations, [.notVisible, .ready(prompt)])
        XCTAssertEqual(phase.value, 3)
    }

    func testQuestionUsesQuestionCardAndIgnoresApprovalShortcuts() throws {
        let state = appStateReadingNothing()
        let args: [String: Any] = ["questions": [["is_multi_select": false, "question": "继续？", "options": ["确认", "暂缓"]]]]
        state.handleEvent(try agyEvent("PreToolUse", step: 12, tool: "ask_question", args: args))
        state.applyAntigravityToolCallState(.waitingForUser(step: 12), sessionId: sessionId)
        XCTAssertEqual(state.sessions[sessionId]?.status, .waitingQuestion)
        XCTAssertEqual(state.surface, .questionCard(sessionId: sessionId))
        XCTAssertEqual(state.displayOnlyWaitKind(forSession: sessionId), .question)
        XCTAssertEqual(state.antigravityOpenToolCalls[sessionId]?[12]?.questions.first?.options, ["确认", "暂缓"])
        XCTAssertTrue(state.permissionQueue.isEmpty)
        XCTAssertEqual(state.performCardShortcut(.approve), .ignored)
        XCTAssertEqual(state.performCardShortcut(.deny), .ignored)
        state.handleEvent(try agyEvent("PostToolUse", step: 12, tool: "ask_question"))
        XCTAssertEqual(state.surface, .collapsed)
    }

    func testRestoredQuestionRequiresAdjacentStepAndSingleChoice() throws {
        let file = dir.appendingPathComponent("question.jsonl")
        let row = #"{"step_index":11,"tool_calls":[{"name":"ask_question","args":{"questions":[{"question":"继续？","is_multi_select":false,"options":["确认","暂缓"]}]}}]}"#
        try Data(row.utf8).write(to: file)
        let call = try XCTUnwrap(AntigravityOpenToolCall.restoredQuestion(path: file.path, step: 12))
        XCTAssertTrue(call.singleChoice)
        XCTAssertEqual(call.questions.first?.question, "继续？")
        XCTAssertNil(AntigravityOpenToolCall.restoredQuestion(path: file.path, step: 13))
        XCTAssertFalse(AntigravityOpenToolCall.question(["questions": [["question":"继续？", "is_multi_select":true]]]).singleChoice)
    }

    // MARK: - Helpers

    /// Readers that find nothing, so a test only exercises the one it installs.
    private func appStateReadingNothing() -> AppState {
        let appState = AppState()
        appState.storeReaders = .inert
        return appState
    }

    private func agyEvent(
        _ name: String,
        step: Int?,
        tool: String = "run_command",
        args: [String: Any] = ["CommandLine": "touch /tmp/outside.txt"],
        source: String = "google-antigravity",
        extra: [String: Any] = [:]
    ) throws -> HookEvent {
        var payload: [String: Any] = [
            "hook_event_name": name,
            "_source": source,
            "conversationId": sessionId,
            "session_id": sessionId,
            "transcript_path": dir.path
                + "/antigravity-cli/brain/\(sessionId)/.system_generated/logs/transcript.jsonl",
        ]
        if let step {
            payload["stepIdx"] = step
            payload["toolCall"] = ["name": tool, "args": args]
        }
        payload.merge(extra) { _, new in new }
        return try XCTUnwrap(HookEvent(from: JSONSerialization.data(withJSONObject: payload)))
    }

    /// A store stamp that moves when `writes` does.
    nonisolated private static func stamp(_ writes: Int) -> AntigravityStepReader.Stamp {
        .init(database: .init(inode: 1, size: Int64(writes), modifiedNanoseconds: Int64(writes)), writeAheadLog: nil)
    }

    /// A card whose `PreToolUse` for `step` was the last it heard, a while ago.
    private func openQuietToolCall(in appState: AppState, step: Int) throws {
        appState.handleEvent(try agyEvent("PreToolUse", step: step))
        appState.sessions[sessionId]?.lastActivity = Date().addingTimeInterval(-10)
    }

    /// The columns of Antigravity's `steps` table that are read, plus one that is not.
    private func makeConversationDatabase(steps: [(idx: Int, status: Int)], closedWAL: Bool = false) throws -> String {
        let path = dir.appendingPathComponent("\(UUID().uuidString).db").path
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        if closedWAL {
            XCTAssertEqual(sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil), SQLITE_OK)
        }
        let rows = steps.map { "(\($0.idx), 132, \($0.status))" }.joined(separator: ", ")
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE steps (
                idx integer, step_type integer NOT NULL DEFAULT 0, status integer NOT NULL DEFAULT 0,
                PRIMARY KEY (idx)
            );
            INSERT INTO steps (idx, step_type, status) VALUES \(rows);
            """, nil, nil, nil), SQLITE_OK)
        if closedWAL {
            XCTAssertEqual(sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil), SQLITE_OK)
        }
        sqlite3_close_v2(db)
        if closedWAL {
            for suffix in ["-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: path + suffix)
            }
        }
        return path
    }
}

private final class StepStatusBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Int
    init(_ value: Int) { _value = value }
    var value: Int {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

private final class StepReadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    private var _ranOnMainThread = false
    private var _path: String?
    private var _steps: Set<Int> = []

    func record(path: String, steps: Set<Int>) {
        lock.withLock {
            _calls += 1
            if Thread.isMainThread { _ranOnMainThread = true }
            _path = path
            _steps = steps
        }
    }

    var calls: Int { lock.withLock { _calls } }
    var ranOnMainThread: Bool { lock.withLock { _ranOnMainThread } }
    var path: String? { lock.withLock { _path } }
    var steps: Set<Int> { lock.withLock { _steps } }
}
