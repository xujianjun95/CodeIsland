import Foundation
import SQLite3
import CodeIslandCore

struct ResolvedSessionTitle: Sendable, Equatable {
    let title: String
    let source: SessionTitleSource
}

enum SessionTitleStore {
    static func supports(provider: String, transcriptPath: String? = nil) -> Bool {
        switch provider {
        case "gemini":
            // agy can inherit Gemini hooks, but Gemini Desktop owns its own titles.
            return transcriptPath?.contains("/.system_generated/") == true
        case "codex", "claude", "google-antigravity":
            return true
        default:
            return LocalSessionTitles(rawValue: provider) != nil
        }
    }

    static func title(
        for sessionId: String,
        provider: String,
        cwd: String? = nil,
        transcriptPath: String? = nil,
        claudeDesktopSessionId: String? = nil,
        desktopTitles: ClaudeDesktopTitles = .shared
    ) -> ResolvedSessionTitle? {
        switch provider {
        case "google-antigravity", "gemini":
            return antigravityTitle(sessionId: sessionId, provider: provider, transcriptPath: transcriptPath)
        case "codex":
            guard let title = codexThreadName(sessionId: sessionId) else { return nil }
            return ResolvedSessionTitle(title: title, source: .codexThreadName)
        case "claude":
            // A Code-tab session's title is what the Claude app's sidebar
            // shows, renames included; any other session reads its transcript.
            if let claudeDesktopSessionId,
               let title = desktopTitles.title(hostSessionId: claudeDesktopSessionId, cliSessionId: sessionId) {
                return ResolvedSessionTitle(title: title, source: .claudeDesktopTitle)
            }
            return claudeTitle(sessionId: sessionId, cwd: cwd, transcriptPath: transcriptPath)
        default:
            guard let title = LocalSessionTitles(rawValue: provider)?.read(
                id: sessionId, cwd: cwd, transcriptPath: transcriptPath
            ) else { return nil }
            return ResolvedSessionTitle(title: title, source: .localSessionTitle)
        }
    }

    static func antigravityTitle(
        sessionId: String, provider: String, transcriptPath: String?,
        geminiRoot: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")
    ) -> ResolvedSessionTitle? {
        guard UUID(uuidString: sessionId) != nil else { return nil }
        let roots = ["antigravity", "antigravity-cli", "antigravity-ide"].map {
            geminiRoot.appendingPathComponent($0)
        }
        let candidates: [URL]
        if let path = transcriptPath, !path.isEmpty {
            guard let root = roots.first(where: {
                path.hasPrefix($0.path + "/brain/" + sessionId + "/.system_generated/")
            }) else { return nil }
            candidates = [root]
        } else {
            guard provider == "google-antigravity" else { return nil }
            candidates = roots
        }
        for root in candidates {
            let path = root.appendingPathComponent("conversation_summaries.db").path
            if let title = lookup(path, sql: "SELECT title FROM conversation_summaries WHERE conversation_id = ?1", id: sessionId) {
                return ResolvedSessionTitle(title: title, source: .antigravityConversationTitle)
            }
        }
        return nil
    }

    static func lookup(_ path: String, sql: String, id: String) -> String? {
        guard !id.isEmpty, !id.utf8.contains(0) else { return nil }
        return SQLiteReader.withSQLiteDatabase(at: path) { db in
            guard let statement = SQLiteReader.prepareSQLiteStatement(db: db, sql: sql) else { return nil }
            defer { sqlite3_finalize(statement) }
            SQLiteReader.bindSQLiteText(id, to: statement, index: 1)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return SQLiteReader.nonEmptySQLiteColumnString(statement, index: 0)
        }
    }

    static func codexThreadName(sessionId: String, roots: [String] = SessionDiscovery.codexStateRoots()) -> String? {
        for root in roots {
            if let contents = try? String(contentsOfFile: root + "/session_index.jsonl", encoding: .utf8),
               let title = try? codexThreadName(sessionId: sessionId, indexContents: contents) {
                return title
            }
        }
        // threads.title can contain the opening prompt. Only read the sidebar name.
        for root in roots {
            if let title = lookup(root + "/state_5.sqlite", sql: "SELECT name FROM threads WHERE id = ?1", id: sessionId) {
                return title
            }
        }
        return nil
    }

    static func codexThreadName(sessionId: String, indexContents: String) throws -> String? {
        struct Entry: Decodable {
            let id: String
            let thread_name: String?
            let updated_at: String?
        }

        let decoder = JSONDecoder()
        let iso8601 = ISO8601DateFormatter()
        var latestMatch: (updatedAt: Date, title: String)?

        for line in indexContents.split(whereSeparator: \.isNewline) {
            guard let data = String(line).data(using: .utf8),
                  let entry = try? decoder.decode(Entry.self, from: data),
                  entry.id == sessionId,
                  let rawTitle = entry.thread_name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawTitle.isEmpty
            else {
                continue
            }

            let updatedAt = entry.updated_at.flatMap(iso8601.date(from:)) ?? .distantPast
            if let latestMatch, latestMatch.updatedAt > updatedAt {
                continue
            }

            latestMatch = (updatedAt, rawTitle)
        }

        return latestMatch?.title
    }

    static func claudeTitle(sessionId: String, cwd: String?, transcriptPath: String? = nil) -> ResolvedSessionTitle? {
        // The hook's transcript_path first: a session whose cwd changed keeps
        // its transcript under the project dir it started in.
        let path: String?
        if let transcriptPath, FileManager.default.fileExists(atPath: transcriptPath) {
            path = transcriptPath
        } else if let cwd {
            // The transcript sits under whichever config dir (account) ran it.
            path = ClaudeConfigPaths.transcriptPath(projectDir: cwd.claudeProjectDirEncoded(), sessionId: sessionId)
        } else {
            path = nil
        }
        guard let path else { return nil }
        return transcriptTitle(at: path, sessionId: sessionId)
    }

    static func transcriptTitle(at path: String, sessionId: String) -> ResolvedSessionTitle? {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return nil
        }
        defer { handle.closeFile() }

        let fileSize = handle.seekToEndOfFile()
        let readSize: UInt64 = min(fileSize, 65536)

        handle.seek(toFileOffset: 0)
        let headData = handle.readData(ofLength: Int(readSize))

        let tailData: Data
        if fileSize > readSize {
            handle.seek(toFileOffset: fileSize - readSize)
            tailData = handle.readDataToEndOfFile()
        } else {
            tailData = headData
        }

        // The byte boundary can split a multibyte character on an unrelated line.
        let tailTitles = latestClaudeTitles(in: String(decoding: tailData, as: UTF8.self), sessionId: sessionId)
        let headTitles = latestClaudeTitles(in: String(decoding: headData, as: UTF8.self), sessionId: sessionId)

        if let customTitle = tailTitles.custom ?? headTitles.custom {
            return ResolvedSessionTitle(title: customTitle, source: .claudeCustomTitle)
        }
        if let aiTitle = tailTitles.ai ?? headTitles.ai {
            return ResolvedSessionTitle(title: aiTitle, source: .claudeAiTitle)
        }
        return nil
    }

    private static func latestClaudeTitles(in contents: String, sessionId: String) -> (custom: String?, ai: String?) {
        var latestCustomTitle: String?
        var latestAiTitle: String?

        for line in contents.split(whereSeparator: \.isNewline) {
            guard let data = String(line).data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (json["sessionId"] as? String ?? sessionId) == sessionId,
                  let type = json["type"] as? String
            else {
                continue
            }

            switch type {
            case "custom-title":
                if let title = trimmedTitle(json["customTitle"]) {
                    latestCustomTitle = title
                }
            case "ai-title":
                if let title = trimmedTitle(json["aiTitle"]) {
                    latestAiTitle = title
                }
            default:
                continue
            }
        }

        return (latestCustomTitle, latestAiTitle)
    }

    private static func trimmedTitle(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
