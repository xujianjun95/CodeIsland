import Foundation
import CodeIslandCore

/// Local providers whose sidebar titles can change independently of hook events.
enum LocalSessionTitles: String {
    case cursor, cursorCLI = "cursor-cli", grok, opencode, mimo, workbuddy, codebuddy
    case codybuddycn, qoder, qoderCLI = "qoder-cli", kiro, zcode

    func read(
        id: String, cwd: String? = nil, transcriptPath: String? = nil,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.utf8.contains(0) else { return nil }
        switch self {
        case .cursor, .cursorCLI:
            let path = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
            return SessionTitleStore.lookup(path.path, sql: """
                SELECT json_extract(value, '$.name') FROM cursorDiskKV
                WHERE key = ?1 AND json_valid(value) AND json_type(value, '$.name') = 'text'
                """, id: "composerData:" + id)
        case .grok:
            let roots = ExtraConfigDirs.roots(primary: SessionDiscovery.defaultGrokRoot, extras: ConfigInstaller.grokHomes())
            return Self.grokTitle(id: id, cwd: cwd, transcriptPath: transcriptPath, roots: roots)
        case .opencode, .mimo:
            let path = self == .mimo ? OpenCodeDiscovery.mimoDatabasePath(home: home)
                : OpenCodeDiscovery.openCodeDatabasePath(home: home)
            let prefix = rawValue + "-"
            let key = id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : id
            guard let title = SessionTitleStore.lookup(path, sql: "SELECT title FROM session_v2 WHERE id = ?1", id: key)
                ?? SessionTitleStore.lookup(path, sql: "SELECT title FROM session WHERE id = ?1", id: key),
                  title.range(of: #"^(New|Child) session\b"#, options: [.regularExpression, .caseInsensitive]) == nil
            else { return nil }
            return title
        case .workbuddy, .codebuddy, .codybuddycn, .qoder, .qoderCLI:
            if self == .workbuddy, let title = SessionTitleStore.lookup(
                home.appendingPathComponent(".workbuddy/workbuddy.db").path,
                sql: "SELECT COALESCE(NULLIF(trim(custom_title), ''), title) FROM sessions WHERE id = ?1", id: id
            ) { return title }
            let isQoder = self == .qoder || self == .qoderCLI
            let roots = isQoder ? FlatStoreDiscovery.qoderConfigRoots : ["." + rawValue]
            for root in roots {
                let projects = home.appendingPathComponent(root + "/projects")
                if let transcriptPath, transcriptPath.hasPrefix(projects.path + "/"),
                   URL(fileURLWithPath: transcriptPath).standardizedFileURL.path == transcriptPath,
                   transcriptPath.hasSuffix("/" + id + ".jsonl"),
                   let title = SessionTitleStore.transcriptTitle(at: transcriptPath, sessionId: id) {
                    return title.title
                }
                guard let cwd else { continue }
                let project = isQoder ? cwd.claudeProjectDirEncoded() : cwd.codeBuddyProjectDirEncoded()
                guard !project.isEmpty, project != ".", project != ".." else { continue }
                for folder in isQoder ? [project, project + "/transcript"] : [project] {
                    let file = projects.appendingPathComponent(folder + "/" + id + ".jsonl")
                    if let title = SessionTitleStore.transcriptTitle(at: file.path, sessionId: id) {
                        return title.title
                    }
                }
            }
            return nil
        case .kiro:
            let root = home.appendingPathComponent(".kiro/sessions")
            guard let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            else { return nil }
            for folder in folders {
                let file = folder.appendingPathComponent(id + "/session.json")
                if let record = Self.record(file), record["id"] as? String == id {
                    return Self.title(record["title"])
                }
            }
            return nil
        case .zcode:
            return SessionTitleStore.lookup(home.appendingPathComponent(".zcode/v2/tasks-index.sqlite").path,
                sql: "SELECT title FROM tasks WHERE task_id = ?1 GROUP BY task_id HAVING count(*) = 1", id: id)
                ?? SessionTitleStore.lookup(home.appendingPathComponent(".zcode/cli/db/db.sqlite").path,
                    sql: "SELECT title FROM session WHERE id = ?1", id: id)
        }
    }

    static func grokTitle(id: String, cwd: String?, transcriptPath: String?, roots: [String]) -> String? {
        let matchingRoot = roots.first { transcriptPath?.hasPrefix($0 + "/sessions/") == true }
        for root in matchingRoot.map({ [$0] }) ?? roots {
            let sessions = root + "/sessions"
            if let name = SessionTitleStore.lookup(sessions + "/session_search.sqlite",
                sql: "SELECT title FROM session_docs WHERE session_id = ?1", id: id) { return name }
            guard let cwd, let project = GrokDiscovery.grokEncodedCwd(cwd),
                  let summary = record(URL(fileURLWithPath: sessions + "/" + project + "/" + id + "/summary.json")),
                  let info = summary["info"] as? [String: Any], info["id"] as? String == id,
                  let name = title(summary["generated_title"]) else { continue }
            return name
        }
        return nil
    }

    private static func record(_ url: URL) -> [String: Any]? {
        guard let bytes = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
    }

    private static func title(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }
}
