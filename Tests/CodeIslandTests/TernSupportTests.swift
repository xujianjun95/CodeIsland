import XCTest
@testable import CodeIsland
@testable import CodeIslandCore

/// Tern (so.stencil.tern) support. Tern is a multiplexing terminal: it sets
/// TERM_PROGRAM=tern and exports TERN_PANE for the block a hook runs in, but it
/// leaves __CFBundleIdentifier empty. Before this branch, a Tern session matched
/// no known terminal, so click-to-jump fell through to the generic fallback and
/// — when no known terminal was running — launched Terminal.app instead.
final class TernSupportTests: XCTestCase {

    private func makeSession(termApp: String?, termBundleId: String? = nil, ternPaneId: String? = nil) -> SessionSnapshot {
        var session = SessionSnapshot()
        session.source = "claude"
        session.termApp = termApp
        session.termBundleId = termBundleId
        session.ternPaneId = ternPaneId
        return session
    }

    /// Tern must be a recognized terminal, otherwise a session without a pane id
    /// (e.g. one whose hook lost the env) falls back to detectRunningTerminal() and
    /// can jump to the wrong app.
    func testTernIsRecognizedTerminal() {
        XCTAssertTrue(
            TerminalActivator.knownTerminals.contains { $0.bundleId == "so.stencil.tern" },
            "Tern must be in knownTerminals so click-to-jump routes to it deterministically"
        )
    }

    /// The badge must say Tern, not the TERM value Tern hands out (xterm-kitty) and
    /// not the Terminal.app fallback.
    func testTernSessionLabel() {
        let session = makeSession(termApp: "tern")
        XCTAssertEqual(session.terminalName, "Tern")
        XCTAssertFalse(session.isIDETerminal)
        XCTAssertFalse(session.isNativeAppMode)
    }

    func testTernBundleIdLabel() {
        let session = makeSession(termApp: nil, termBundleId: "so.stencil.tern")
        XCTAssertEqual(session.terminalName, "Tern")
    }

    /// A session reporting Tern but no block id is still Tern: app-level activation
    /// is correct, and nothing may route it to Terminal.app.
    func testTernWithoutPaneIdStillRoutesToTern() {
        let session = makeSession(termApp: "tern")
        XCTAssertNil(session.ternPaneId)
        XCTAssertEqual(session.terminalName, "Tern")
    }

    // MARK: - What reaches the tern command line

    /// TERN_PANE and TERN_WINDOW_KEY come from the hook. Only a block id (digits)
    /// and a plain window key go on `tern focus`'s command line; the first
    /// window's empty key is left out.
    func testFocusArgumentsTakeOnlyABlockIdAndAPlainWindowKey() {
        XCTAssertEqual(TernCLI.focusArguments(paneId: "8589934611", windowKey: nil), ["focus", "8589934611"])
        XCTAssertEqual(TernCLI.focusArguments(paneId: "8589934611", windowKey: ""), ["focus", "8589934611"])
        XCTAssertEqual(
            TernCLI.focusArguments(paneId: "8589934611", windowKey: "w2"),
            ["focus", "--window", "w2", "8589934611"]
        )

        for bad in [nil, "", "-1", "--help", "12 34", "12;rm", "１２", "0x1F", String(repeating: "9", count: 21)] {
            XCTAssertNil(TernCLI.focusArguments(paneId: bad, windowKey: nil), "block id \(bad ?? "nil")")
        }
        // A window key that is not a plain token is dropped, not passed on.
        for bad in ["--window", "-w", "a b", "a/b", "a\nb", "ключ", String(repeating: "k", count: 129)] {
            XCTAssertEqual(TernCLI.focusArguments(paneId: "42", windowKey: bad), ["focus", "42"], bad)
        }
    }

    func testListArgumentsAskTheBlocksOwnWindow() {
        XCTAssertEqual(TernCLI.listArguments(windowKey: nil), ["ls", "--json"])
        XCTAssertEqual(TernCLI.listArguments(windowKey: "w2"), ["ls", "--json", "--window", "w2"])
        XCTAssertEqual(TernCLI.listArguments(windowKey: "-x"), ["ls", "--json"])
    }

    // MARK: - Which block is on screen

    /// `tern ls --json` as Tern writes it: a focused block in every tab, and
    /// `shown` on the session and the tab the window shows.
    private let listing = Data("""
    {"sessions": [
      {"id": 1, "name": "Default", "shown": true, "tabs": [
        {"id": 11, "number": 1, "shown": true, "blocks": [
          {"id": 101, "focused": true, "live": true},
          {"id": 102, "focused": false, "live": true}]},
        {"id": 12, "number": 2, "shown": false, "blocks": [
          {"id": 103, "focused": true, "live": true}]}]},
      {"id": 2, "name": "Work", "shown": false, "tabs": [
        {"id": 21, "number": 1, "shown": true, "blocks": [
          {"id": 8589934611, "focused": true, "live": true}]}]}
    ], "detached": []}
    """.utf8)

    func testOnlyTheFocusedBlockOfTheShownTabOfTheShownSessionIsOnScreen() {
        XCTAssertTrue(TernCLI.isBlockShown("101", inListing: listing))
        XCTAssertFalse(TernCLI.isBlockShown("102", inListing: listing), "not the focused block")
        XCTAssertFalse(TernCLI.isBlockShown("103", inListing: listing), "focused, but in a hidden tab")
        XCTAssertFalse(TernCLI.isBlockShown("8589934611", inListing: listing), "focused, but in a hidden session")
        XCTAssertFalse(TernCLI.isBlockShown("999", inListing: listing), "not listed")
    }

    /// A listing without `shown` (another Tern version) tells nothing: the
    /// session counts as not visible, so its notification still goes out.
    func testAListingWithoutShownFlagsShowsNothing() {
        let bare = Data(#"{"sessions":[{"tabs":[{"blocks":[{"id":101,"focused":true}]}]}]}"#.utf8)
        XCTAssertFalse(TernCLI.isBlockShown("101", inListing: bare))
        XCTAssertFalse(TernCLI.isBlockShown("101", inListing: Data("not json".utf8)))
    }
}

/// Rex (com.superlogical.rex) support. Rex sets TERM_PROGRAM=rex and REX_BLOCK,
/// leaves __CFBundleIdentifier unset (shells come from the detached `rex server`)
/// and used to fall into `bringToFront("rex")`, matching `MenuBarExtra` apps.
final class RexSupportTests: XCTestCase {

    func testRexIsRecognizedTerminal() {
        XCTAssertTrue(TerminalActivator.knownTerminals.contains { $0.bundleId == "com.superlogical.rex" })
        XCTAssertEqual(TerminalActivator.rexBundleId, "com.superlogical.rex")
    }

    func testRexSessionLabels() {
        var s = SessionSnapshot()
        s.source = "codebuddy"
        s.termApp = "rex"
        XCTAssertEqual(s.terminalName, "Rex")
        XCTAssertFalse(s.isIDETerminal)
        XCTAssertFalse(s.isNativeAppMode)

        s.termApp = nil
        s.termBundleId = "com.superlogical.rex"
        XCTAssertEqual(s.terminalName, "Rex")
        XCTAssertFalse(s.isIDETerminal)

        s.termBundleId = nil
        s.rexBlockId = "block:01a2a302-1b6c-715f-937b-b269aac2bd89"
        XCTAssertEqual(s.terminalName, "Rex")
    }

    func testBlockIdValidation() {
        XCTAssertEqual(RexCLI.blockId("block:01a2a302-1b6c-715f-937b-b269aac2bd89"), "block:01a2a302-1b6c-715f-937b-b269aac2bd89")
        XCTAssertEqual(RexCLI.blockId("c2bd89"), "c2bd89")
        XCTAssertEqual(RexCLI.blockId("  c2bd89\n"), "c2bd89")
        for bad in [nil, "", "block:", "-1", "block:-1", "--help", "12 34", "block:12;rm", "block:$HOME", "１２", String(repeating: "a", count: 129)] as [String?] {
            XCTAssertNil(RexCLI.blockId(bad), "block id \(String(describing: bad))")
        }
    }

    func testServerValidation() {
        XCTAssertEqual(RexCLI.server("unix:///Users/x/Library/Application%20Support/rex/server.sock"), "unix:///Users/x/Library/Application%20Support/rex/server.sock")
        for bad in [nil, "", "unix://", "tcp://127.0.0.1:1", "-S unix:///tmp/x.sock", "unix:///tmp/a b.sock", "unix:///tmp/x.sock\nfoo"] as [String?] {
            XCTAssertNil(RexCLI.server(bad), "server \(String(describing: bad))")
        }
    }

    func testAppClientIdSelection() {
        let json = Data("""
        {"clients": [
          {"client_id": "client:peer-1", "principal": {"pid": 19705}},
          {"client_id": "client:cli-1", "info": {"kind": "cli"}, "principal": {"pid": 999}},
          {"client_id": "client:app-other", "info": {"kind": "app"}, "principal": {"pid": 111}, "connection_state": "connected"},
          {"client_id": "client:app-dead", "info": {"kind": "app"}, "principal": {"pid": 222}, "connection_state": "disconnected"},
          {"client_id": "client:app-rex", "info": {"kind": "app"}, "principal": {"pid": 19705}, "connection_state": "connected"}
        ]}
        """.utf8)
        XCTAssertEqual(RexCLI.appClientId(fromClientsJSON: json, preferredPid: 19705), "client:app-rex")
        XCTAssertEqual(RexCLI.appClientId(fromClientsJSON: json, preferredPid: nil), "client:app-other")
        XCTAssertEqual(RexCLI.appClientId(fromClientsJSON: json, preferredPid: 55555), "client:app-other")
        XCTAssertNil(RexCLI.appClientId(fromClientsJSON: Data("not json".utf8)))
    }

    func testBinaryUsesFixedPathsInPriorityOrder() {
        let bundled = "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
        XCTAssertEqual(RexCLI.binary(isExecutable: { _ in true }), bundled)
        XCTAssertEqual(RexCLI.binary(isExecutable: { $0 == "/opt/homebrew/bin/rex" }), "/opt/homebrew/bin/rex")
        XCTAssertNil(RexCLI.binary(isExecutable: { _ in false }))
    }

    func testRexOverridesSourceDesktopOnlyForRexSessions() {
        for source in ["codebuddy", "opencode"] {
            var session = SessionSnapshot()
            session.source = source
            XCTAssertNotNil(TerminalActivator.desktopFallback(for: session))
            session.termApp = "rex"
            XCTAssertNil(TerminalActivator.desktopFallback(for: session))
            session.termApp = nil
            session.rexBlockId = "block:abcd"
            XCTAssertNil(TerminalActivator.desktopFallback(for: session))
            session.termBundleId = "com.apple.Terminal"
            XCTAssertNotNil(TerminalActivator.desktopFallback(for: session))
        }
    }

    func testRexOnlySuppressesAndAcceptsJumpForFocusedBlockOfActiveWindow() {
        let windows = Data("""
        {"active_window_id":"window:2","windows":[
          {"window_id":"window:1","focused_block_id":"block:abcd"},
          {"window_id":"window:2","focused_block_id":"block:1234"}
        ]}
        """.utf8)
        installVisibilityProbe(.init(isTerminalFrontmost: { _ in true }, isSessionTabVisible: {
            RexCLI.isFocused($0.rexBlockId ?? "", inWindows: windows)
        }))
        var session = SessionSnapshot()
        session.termApp = "rex"
        session.rexBlockId = "block:abcd"
        XCTAssertFalse(TerminalVisibilityDetector.isSessionTabVisible(session))
        XCTAssertFalse(TerminalVisibilityDetector.didJumpLand(session))
        session.rexBlockId = "block:1234"
        XCTAssertTrue(TerminalVisibilityDetector.isSessionTabVisible(session))
        XCTAssertTrue(TerminalVisibilityDetector.didJumpLand(session))
        XCTAssertFalse(RexCLI.isFocused("block:1234", inWindows: Data("{}".utf8)))
    }

    func testUnavailableRexLookupDoesNotConfirmJumpOrUseAnotherServer() {
        installVisibilityProbe(.init(isTerminalFrontmost: { _ in true }, isSessionTabVisible: { _ in false }))
        var session = SessionSnapshot()
        session.rexBlockId = "block:abcd"
        XCTAssertFalse(TerminalVisibilityDetector.didJumpLand(session))
        XCTAssertNil(RexCLI.options("invalid"))
        session.rexBlockId = nil
        session.termApp = "rex"
        XCTAssertFalse(TerminalVisibilityDetector.didJumpLand(session))
        session.termApp = "Terminal"
        XCTAssertTrue(TerminalVisibilityDetector.didJumpLand(session))
    }
}
