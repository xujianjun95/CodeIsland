import XCTest
@testable import CodeIslandCore

final class AntigravityQuotaTests: XCTestCase {
    func testParseCLIUsageOutputMatchesAgyJSON() {
        let json = """
        {
          "conversation_id": "",
          "status": "SUCCESS",
          "response": "Gemini Models\\tWeekly Limit Remaining\\t95%\\t2026-11-28T16:39:32Z\\n",
          "duration_seconds": 0,
          "num_turns": 0,
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "description": "Models within this group: Gemini 4 Neon, Gemini 4 Hydrogen, Orchestrator (Neon), Gemini 3.8 Flash",
                  "buckets": [
                    {
                      "id": "gemini-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 0.9473769068717957,
                      "reset_time": "2026-11-28T16:39:32Z"
                    },
                    {
                      "id": "gemini-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 0.8708192110061646,
                      "reset_time": "2026-11-21T21:39:32Z"
                    }
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "description": "Models within this group: Claude Opus 5.5, Claude Sonnet 5.5, GPT-OSS 120B",
                  "buckets": [
                    {
                      "id": "3p-weekly",
                      "window": "weekly",
                      "remaining_fraction": 1,
                      "reset_time": "2026-11-28T17:06:07Z"
                    },
                    {
                      "id": "3p-5h",
                      "window": "5h",
                      "remaining_fraction": 1,
                      "reset_time": "2026-11-21T22:06:07Z"
                    }
                  ]
                },
                {
                  "name": "Gemini 4 Argon",
                  "buckets": [
                    {
                      "id": "gemini-argon-wtu-weekly",
                      "window": "weekly",
                      "remaining_fraction": 1,
                      "reset_time": "2026-11-28T17:06:07Z"
                    }
                  ]
                }
              ]
            }
          }
        }
        """
        let now = Date(timeIntervalSince1970: 1_795_280_000)
        let snapshot = AntigravityQuotaLoader.parseCLIUsage(Data(json.utf8), capturedAt: now)
        XCTAssertNotNil(snapshot)
        XCTAssertEqual(snapshot?.primaryGroup.name, "Gemini Models")
        XCTAssertEqual(snapshot?.primaryGroup.windows.count, 2)
        XCTAssertEqual(snapshot?.primaryGroup.windows[0].id, "gemini-5h")
        XCTAssertEqual(snapshot?.primaryGroup.windows[0].label, "5h")
        XCTAssertEqual(snapshot?.primaryGroup.windows[0].usedPercent ?? -1, 12.918, accuracy: 0.01)
        XCTAssertEqual(snapshot?.primaryGroup.windows[1].id, "gemini-weekly")
        XCTAssertEqual(snapshot?.primaryGroup.windows[1].label, "weekly")
        XCTAssertEqual(snapshot?.primaryGroup.windows[1].usedPercent ?? -1, 5.262, accuracy: 0.01)
        XCTAssertEqual(snapshot?.groups.count, 3)
    }

    func testLoadReturnsNotRunningWhenAGYMissing() async {
        let result = await AntigravityQuotaLoader.load(
            agyExecutable: nil,
            findExecutable: { nil },
            runCLI: { _, _ in
                XCTFail("Should not invoke CLI when agy is not installed")
                return nil
            }
        )
        XCTAssertEqual(result, .notRunning)
    }

    func testLoadReturnsFailedWhenCLIFailsWithoutFallback() async {
        let result = await AntigravityQuotaLoader.load(
            agyExecutable: "/usr/local/bin/agy",
            runCLI: { _, _ in nil }
        )
        XCTAssertEqual(result, .failed)
    }

    func testFindAGYExecutableChecksHomeLocalBinFirst() {
        let found = AntigravityQuotaLoader.findAGYExecutable(
            homeDirectory: "/Users/demo",
            environmentPath: "/usr/bin:/custom/bin",
            isExecutable: { $0 == "/Users/demo/.local/bin/agy" }
        )
        XCTAssertEqual(found, "/Users/demo/.local/bin/agy")
    }

    func testGroupForModelMatchesAllThreePoolsAndShortNames() {
        let gemini = AntigravityQuotaGroup(
            name: "Gemini Models",
            description: "Models within this group: Gemini 4 Neon, Gemini 4 Hydrogen, Orchestrator (Neon), Gemini 3.8 Flash",
            windows: [.init(id: "gemini-5h", label: "5h", usedPercent: 8, resetsAt: nil)]
        )
        let thirdParty = AntigravityQuotaGroup(
            name: "Claude and GPT models",
            description: "Models within this group: Claude Opus 5.5, Claude Sonnet 5.5, GPT-OSS 120B",
            windows: [.init(id: "3p-5h", label: "5h", usedPercent: 0, resetsAt: nil)]
        )
        let argon = AntigravityQuotaGroup(
            name: "Gemini 4 Argon",
            description: "For paid Pro plans, Argon quota is separate.",
            windows: [.init(id: "gemini-argon-wtu-weekly", label: "weekly", usedPercent: 0, resetsAt: nil)]
        )
        let snapshot = AntigravityQuotaSnapshot(
            capturedAt: Date(),
            planName: nil,
            primaryGroup: gemini,
            groups: [gemini, thirdParty, argon]
        )

        XCTAssertEqual(gemini.shortName, "Gemini")
        XCTAssertEqual(thirdParty.shortName, "Claude/GPT")
        XCTAssertEqual(argon.shortName, "Argon")

        XCTAssertEqual(snapshot.group(forModel: "gemini-4-neon").name, "Gemini Models")
        XCTAssertEqual(snapshot.group(forModel: "claude-opus-5-5").name, "Claude and GPT models")
        XCTAssertEqual(snapshot.group(forModel: "gpt-oss-120b").name, "Claude and GPT models")
        XCTAssertEqual(snapshot.group(forModel: "gemini-4-argon").name, "Gemini 4 Argon")
        XCTAssertEqual(snapshot.group(forModel: "auto").name, "Gemini Models")
        XCTAssertEqual(snapshot.group(forModel: nil).name, "Gemini Models")
    }

    func testRemainingPercentClampsBounds() {
        let normal = AntigravityQuotaWindow(id: "w1", label: "5h", usedPercent: 12.9, resetsAt: nil)
        let over = AntigravityQuotaWindow(id: "w2", label: "5h", usedPercent: 120, resetsAt: nil)
        let negative = AntigravityQuotaWindow(id: "w3", label: "5h", usedPercent: -5, resetsAt: nil)

        XCTAssertEqual(normal.remainingPercent, 87.1, accuracy: 0.001)
        XCTAssertEqual(over.remainingPercent, 0, accuracy: 0.001)
        XCTAssertEqual(negative.remainingPercent, 100, accuracy: 0.001)
    }

    func testLowestRemainingWindowPicksTighterWindowAndBreaksTiesWithShortWindow() {
        let tighterWeekly = AntigravityQuotaGroup(
            name: "Gemini Models",
            windows: [
                .init(id: "gemini-5h", label: "5h", usedPercent: 10, resetsAt: nil),
                .init(id: "gemini-weekly", label: "weekly", usedPercent: 90, resetsAt: nil),
            ]
        )
        XCTAssertEqual(tighterWeekly.lowestRemainingWindow()?.id, "gemini-weekly")

        let tied = AntigravityQuotaGroup(
            name: "Claude and GPT models",
            windows: [
                .init(id: "3p-5h", label: "5h", usedPercent: 0, resetsAt: nil),
                .init(id: "3p-weekly", label: "weekly", usedPercent: 0, resetsAt: nil),
            ]
        )
        XCTAssertEqual(tied.lowestRemainingWindow()?.id, "3p-5h")
    }

    func testRunCommandTimesOutTerminatesProcessAndRecovers() {
        let start = Date()
        let timedOut = AntigravityQuotaLoader.runCommand("/bin/sleep", arguments: ["30"], timeout: 0.2)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertNil(timedOut)
        XCTAssertLessThan(elapsed, 2.0, "Hanging subprocess must time out promptly instead of blocking")

        let recovered = AntigravityQuotaLoader.runCommand("/bin/echo", arguments: ["ok"], timeout: 2.0)
        XCTAssertEqual(recovered?.trimmingCharacters(in: .whitespacesAndNewlines), "ok")
    }

    func testLoadTimesOutOnHangingExecutableAndSubsequentQueryRecovers() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("AntigravityQuotaTimeout-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let hangingScript = tempDir.appendingPathComponent("fake-agy-hang")
        try "#!/bin/sh\nexec /bin/sleep 30\n".write(to: hangingScript, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hangingScript.path)

        let start = Date()
        let hungResult = await AntigravityQuotaLoader.load(
            agyExecutable: hangingScript.path,
            commandTimeout: 0.25
        )
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(hungResult, .failed)
        XCTAssertLessThan(elapsed, 2.0, "Hanging agy CLI must return .failed promptly after hard timeout")

        let healthyScript = tempDir.appendingPathComponent("fake-agy-ok")
        let healthyBody = """
        #!/bin/sh
        cat <<'EOF'
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.85}]}]}}}
        EOF
        """
        try healthyBody.write(to: healthyScript, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: healthyScript.path)

        let recovered = await AntigravityQuotaLoader.load(
            agyExecutable: healthyScript.path,
            commandTimeout: 2.0
        )
        guard case .snapshot(let snapshot) = recovered else {
            XCTFail("Expected subsequent healthy query to recover, got \(recovered)")
            return
        }
        XCTAssertEqual(snapshot.primaryGroup.name, "Gemini Models")
        XCTAssertEqual(snapshot.primaryGroup.windows.first?.remainingPercent ?? -1, 85, accuracy: 0.01)
    }
}
