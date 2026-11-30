import XCTest
import CodeIslandCore
import Darwin
@testable import CodeIsland

@MainActor
final class AppStateAntigravityQuotaTests: XCTestCase {
    func testQuotaLoaderAndLegacyPreferenceAreDisconnectedFromApp() throws {
        let violations = try quotaWiringFiles()
        XCTAssertTrue(violations.isEmpty, "Keep Antigravity quota loading out of the app and ignore the retired preference: \(violations)")
    }

    private func quotaWiringFiles() throws -> [String] {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var violations: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" {
            if file == sources.appendingPathComponent("CodeIslandCore/AntigravityQuota.swift") { continue }
            let source = try String(contentsOf: file, encoding: .utf8)
            if ["AntigravityQuotaLoader", "showAntigravityQuota", "refreshAntigravityQuota"].contains(where: source.contains) {
                violations.append(file.lastPathComponent)
            }
        }
        return violations.sorted()
    }

    func testOpeningSwitchingAndFinishingAntigravitySessionsDoesNotLaunchAGY() async throws {
        let environment = ProcessInfo.processInfo.environment
        let probeLog = environment["CODEISLAND_AGY_PROBE_LOG"].map { URL(fileURLWithPath: $0) }
        if let probeLog {
            let home = try XCTUnwrap(environment["CFFIXED_USER_HOME"])
            let realHome = String(cString: try XCTUnwrap(getpwuid(getuid())?.pointee.pw_dir))
            let probeDirectory = URL(fileURLWithPath: home).appendingPathComponent(".local/bin")
            let executable = probeDirectory.appendingPathComponent("agy")
            guard home == NSHomeDirectory(), home != realHome,
                  probeDirectory.path == probeLog.deletingLastPathComponent().path,
                  FileManager.default.isExecutableFile(atPath: executable.path) else {
                XCTFail("Use an isolated home containing an executable .local/bin/agy probe and an adjacent log path")
                return
            }
        } else {
            // Do not set the historical preference if a regression could run the real CLI.
            let violations = try quotaWiringFiles()
            guard violations.isEmpty else {
                XCTFail("Run with an isolated agy probe to exercise quota wiring in \(violations)")
                return
            }
        }

        let defaults = UserDefaults.standard
        let legacyKey = "showAntigravityQuota"
        let previousValue = defaults.object(forKey: legacyKey)
        defer { defaults.set(previousValue, forKey: legacyKey) }

        for wasEnabled in [false, true] {
            defaults.set(wasEnabled, forKey: legacyKey)
            let appState = AppState()
            for id in ["ag-1", "ag-2"] {
                var session = SessionSnapshot()
                session.source = "google-antigravity"
                session.status = .processing
                appState.sessions[id] = session
            }
            appState.activeSessionId = "ag-1"
            appState.surface = .sessionList
            appState.activeSessionId = "ag-2"
            appState.surface = .collapsed
            appState.surface = .sessionList
            let stopEvent = try XCTUnwrap(HookEvent(json: [
                "hook_event_name": "Stop",
                "session_id": "ag-2",
                "_source": "google-antigravity",
            ]))
            appState.handleEvent(stopEvent)
            XCTAssertEqual(appState.sessions["ag-2"]?.status, .idle)
            XCTAssertEqual(appState.quotaAgent, .antigravity)
            for includeAllWindows in [false, true] {
                XCTAssertNil(CollapsedQuotaChipModel.resolve(
                    appState: appState,
                    showCodex: true,
                    showGrok: true,
                    showCursor: true,
                    l10n: L10n.shared,
                    includeAllWindows: includeAllWindows
                ))
            }
            XCTAssertEqual(defaults.object(forKey: legacyKey) as? Bool, wasEnabled)
            if let probeLog {
                try await Task.sleep(for: .milliseconds(350))
                XCTAssertFalse(FileManager.default.fileExists(atPath: probeLog.path), "agy launched with legacy preference \(wasEnabled)")
            }
        }
    }
}
