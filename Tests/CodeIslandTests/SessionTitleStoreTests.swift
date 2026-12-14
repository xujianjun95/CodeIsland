import XCTest
import SQLite3
@testable import CodeIsland

final class SessionTitleStoreTests: XCTestCase {
    func testAntigravityUsesMatchingLocalStoreAndFullID() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString.lowercased()
        for name in ["antigravity", "antigravity-cli", "antigravity-ide"] {
            let folder = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let path = folder.appendingPathComponent("conversation_summaries.db").path
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
            defer { sqlite3_close(db) }
            let sql = """
                CREATE TABLE conversation_summaries(conversation_id TEXT PRIMARY KEY, title TEXT);
                INSERT INTO conversation_summaries VALUES ('\(id)', '  会话 \(name)  ');
                """
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
            let transcript = folder.path + "/brain/" + id + "/.system_generated/logs/transcript_full.jsonl"
            func read(_ provider: String) -> ResolvedSessionTitle? {
                SessionTitleStore.antigravityTitle(sessionId: id, provider: provider,
                    transcriptPath: transcript, geminiRoot: root)
            }
            XCTAssertEqual(read("google-antigravity")?.title, "会话 \(name)")
            XCTAssertEqual(read("gemini")?.source, .antigravityConversationTitle)
            XCTAssertEqual(sqlite3_exec(db, "UPDATE conversation_summaries SET title='改名后'", nil, nil, nil), SQLITE_OK)
            XCTAssertEqual(read("google-antigravity")?.title, "改名后")
            XCTAssertEqual(sqlite3_exec(db, "UPDATE conversation_summaries SET title='  '", nil, nil, nil), SQLITE_OK)
            XCTAssertNil(read("google-antigravity"))
            XCTAssertNil(SessionTitleStore.antigravityTitle(sessionId: UUID().uuidString, provider: "google-antigravity",
                transcriptPath: transcript, geminiRoot: root))
        }
        XCTAssertFalse(SessionTitleStore.supports(provider: "gemini", transcriptPath: "/tmp/chat.json"))
        XCTAssertNil(SessionPersistence.persistedTitleSource(.antigravityConversationTitle))
    }

    func testCodexThreadNameLookupReturnsLatestMatchingTitle() throws {
        let lines = [
            #"{"id":"019d6330-beed-7a13-b61e-cacf03d3cefe","thread_name":"Old title","updated_at":"2026-04-06T14:20:00Z"}"#,
            #"{"id":"019d6330-beed-7a13-b61e-cacf03d3cefe","thread_name":"充分探索项目找到通用问题","updated_at":"2026-04-06T14:28:21Z"}"#
        ].joined(separator: "\n")

        let title = try SessionTitleStore.codexThreadName(
            sessionId: "019d6330-beed-7a13-b61e-cacf03d3cefe",
            indexContents: lines
        )

        XCTAssertEqual(title, "充分探索项目找到通用问题")
    }

    func testCodexThreadNameLookupIgnoresBlankTitlesAndBadLines() throws {
        let lines = [
            #"{"id":"019d6331-3593-7b53-9513-c1dd25d708b0","thread_name":"","updated_at":"2026-04-06T14:28:38Z"}"#,
            "not-json"
        ].joined(separator: "\n")

        let title = try SessionTitleStore.codexThreadName(
            sessionId: "019d6331-3593-7b53-9513-c1dd25d708b0",
            indexContents: lines
        )

        XCTAssertNil(title)
    }
}
