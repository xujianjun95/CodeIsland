import XCTest
import SQLite3
@testable import CodeIsland

final class LocalSessionTitleTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: home.path) { try FileManager.default.removeItem(at: home) }
    }

    private func file(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    private func database(_ path: String, _ sql: String) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(try file(path).path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }

    func testNamesUseOnlyTheMatchingSessionAndPreferRenames() throws {
        try database(".workbuddy/workbuddy.db", """
            CREATE TABLE sessions(id, title, custom_title);
            INSERT INTO sessions VALUES ('a','生成',' 定稿 '), ('b','自动',' ');
            """)
        XCTAssertEqual(LocalSessionTitles.workbuddy.read(id: "a", home: home), "定稿")
        XCTAssertEqual(LocalSessionTitles.workbuddy.read(id: "b", home: home), "自动")
        XCTAssertNil(LocalSessionTitles.workbuddy.read(id: "a' OR 1=1", home: home))
        try database("Library/Application Support/Cursor/User/globalStorage/state.vscdb", """
            CREATE TABLE cursorDiskKV(key,value);
            INSERT INTO cursorDiskKV VALUES ('composerData:a','{"name":"修复布局"}'),('composerData:b','{}');
            """)
        for provider in [LocalSessionTitles.cursor, .cursorCLI] {
            XCTAssertEqual(provider.read(id: "a", home: home), "修复布局")
            XCTAssertNil(provider.read(id: "b", home: home))
        }
        try database(".codex/state_5.sqlite", """
            CREATE TABLE threads(id,name,title);
            INSERT INTO threads VALUES ('a','名称','正文'), ('b',NULL,'正文');
            """)
        XCTAssertEqual(SessionTitleStore.codexThreadName(sessionId: "a", roots: [home.appendingPathComponent(".codex").path]), "名称")
        XCTAssertNil(SessionTitleStore.codexThreadName(sessionId: "b", roots: [home.appendingPathComponent(".codex").path]))
    }

    func testPrefixedKeysAndPlaceholderTitles() throws {
        try database(".local/share/opencode/opencode.db", """
            CREATE TABLE session_v2(id,title);
            INSERT INTO session_v2 VALUES ('ses_a','已有标题'),('ses_b','New session - today');
            """)
        try database(".local/share/mimocode/mimocode.db", """
            CREATE TABLE session(id,title);
            INSERT INTO session VALUES ('ses_a','另一个标题');
            """)
        XCTAssertEqual(LocalSessionTitles.opencode.read(id: "ses_a", home: home), "已有标题")
        XCTAssertNil(LocalSessionTitles.opencode.read(id: "ses_b", home: home))
        XCTAssertEqual(LocalSessionTitles.mimo.read(id: "mimo-ses_a", home: home), "另一个标题")
    }

    func testTranscriptTitleWithChineseDirectoryAndSplitUTF8Boundary() throws {
        for (provider, folder) in [(LocalSessionTitles.codebuddy, ".codebuddy/projects/工作 目录"),
                                   (.codybuddycn, ".codybuddycn/projects/工作 目录"),
                                   (.qoderCLI, ".qoder-cn/projects/-test/transcript"),
                                   (.qoder, ".qoder/projects/-test")] {
            let url = try file(folder + "/a.jsonl")
            let content = """
            {"type":"ai-title","aiTitle":"测试","sessionId":"a"}
            {"type":"custom-title","customTitle":"其他","sessionId":"b"}
            """
            try (content + "\n" + String(repeating: "文", count: 50000)).write(to: url, atomically: true, encoding: .utf8)
            let cwd = folder.contains("qoder") ? "/test" : "/工作 目录"
            XCTAssertEqual(provider.read(id: "a", cwd: cwd, home: home), "测试")
            XCTAssertNil(provider.read(id: "b", cwd: cwd, transcriptPath: url.path, home: home))
            XCTAssertNil(provider.read(id: "../a", cwd: cwd, home: home))
        }
    }

    func testGrokRootAndKiroRecordIdentityAndZCodeOverride() throws {
        for root in ["first", "second"] {
            try database(root + "/sessions/session_search.sqlite", """
                CREATE TABLE session_docs(session_id,title);
                INSERT INTO session_docs VALUES ('a','\(root)');
                """)
        }
        let roots = ["first","second"].map { home.appendingPathComponent($0).path }
        XCTAssertEqual(LocalSessionTitles.grokTitle(id: "a", cwd: nil,
            transcriptPath: roots[1] + "/sessions/x/a/chat_history.jsonl", roots: roots), "second")
        let url = try file(".kiro/sessions/workspace/a/session.json")
        try #"{"id":"b","title":"其他"}"#.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertNil(LocalSessionTitles.kiro.read(id: "a", home: home))
        try #"{"id":"a","title":"匹配"}"#.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(LocalSessionTitles.kiro.read(id: "a", home: home), "匹配")
        try database(".zcode/v2/tasks-index.sqlite", "CREATE TABLE tasks(task_id,title); INSERT INTO tasks VALUES ('a','改名');")
        try database(".zcode/cli/db/db.sqlite", "CREATE TABLE session(id,title); INSERT INTO session VALUES ('a','旧名'),('b','保留');")
        XCTAssertEqual(LocalSessionTitles.zcode.read(id: "a", home: home), "改名")
        XCTAssertEqual(LocalSessionTitles.zcode.read(id: "b", home: home), "保留")
    }
}
