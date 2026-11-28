import Foundation

public struct AntigravityQuotaWindow: Equatable, Sendable {
    public let id: String
    public let label: String
    public let usedPercent: Double
    public let resetsAt: Date?

    public var remainingPercent: Double {
        min(max(100.0 - usedPercent, 0), 100)
    }

    public init(id: String, label: String, usedPercent: Double, resetsAt: Date?) {
        self.id = id
        self.label = label
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }
}

public struct AntigravityQuotaGroup: Equatable, Sendable {
    public let name: String
    public let description: String?
    public let windows: [AntigravityQuotaWindow]

    public var shortName: String {
        let lowered = name.lowercased()
        if lowered.contains("argon") { return "Argon" }
        if lowered.contains("claude") || lowered.contains("gpt") { return "Claude/GPT" }
        if lowered.contains("gemini") { return "Gemini" }
        return name
    }

    public func lowestRemainingWindow() -> AntigravityQuotaWindow? {
        windows.min { lhs, rhs in
            if lhs.remainingPercent != rhs.remainingPercent {
                return lhs.remainingPercent < rhs.remainingPercent
            }
            return false
        }
    }

    public init(name: String, description: String? = nil, windows: [AntigravityQuotaWindow]) {
        self.name = name
        self.description = description
        self.windows = windows
    }
}

public struct AntigravityQuotaSnapshot: Equatable, Sendable {
    public let capturedAt: Date
    public let planName: String?
    public let primaryGroup: AntigravityQuotaGroup
    public let groups: [AntigravityQuotaGroup]

    public init(
        capturedAt: Date,
        planName: String?,
        primaryGroup: AntigravityQuotaGroup,
        groups: [AntigravityQuotaGroup]
    ) {
        self.capturedAt = capturedAt
        self.planName = planName
        self.primaryGroup = primaryGroup
        self.groups = groups
    }

    public func group(forModel model: String?) -> AntigravityQuotaGroup {
        guard let model = model?.trimmingCharacters(in: .whitespacesAndNewlines),
              !model.isEmpty,
              model.lowercased() != "auto" else {
            return primaryGroup
        }
        let normalizedModel = Self.normalizeToken(model)
        guard !normalizedModel.isEmpty else { return primaryGroup }

        if normalizedModel.contains("argon"),
           let argon = groups.first(where: { $0.name.lowercased().contains("argon") }) {
            return argon
        }

        for group in groups {
            guard let description = group.description else { continue }
            if Self.normalizeToken(description).contains(normalizedModel) {
                return group
            }
        }

        let thirdPartyTokens = ["claude", "opus", "sonnet", "haiku", "gpt", "o1", "o3", "o4"]
        if thirdPartyTokens.contains(where: { normalizedModel.contains($0) }),
           let thirdParty = groups.first(where: {
               let lowered = $0.name.lowercased()
               return lowered.contains("claude") || lowered.contains("gpt")
           }) {
            return thirdParty
        }

        let geminiTokens = ["gemini", "neon", "hydrogen", "flash", "orchestrator"]
        if geminiTokens.contains(where: { normalizedModel.contains($0) }),
           let gemini = groups.first(where: {
               let lowered = $0.name.lowercased()
               return lowered.contains("gemini") && !lowered.contains("argon")
           }) {
            return gemini
        }

        return primaryGroup
    }

    private static func normalizeToken(_ text: String) -> String {
        let mapped = text.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(mapped)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}

public enum AntigravityQuotaFetch: Equatable, Sendable {
    case snapshot(AntigravityQuotaSnapshot)
    case notRunning
    case failed
}

/// Reads quota windows strictly via the official `agy` CLI (`agy -p "/usage" --output-format json`).
/// Never inspects local daemon processes, refreshes credentials, or contacts Google APIs directly.
public enum AntigravityQuotaLoader {
    public static let defaultCommandTimeout: TimeInterval = 20

    public static func load(
        agyExecutable: String? = nil,
        findExecutable: (() -> String?)? = nil,
        runCLI: ((String, [String]) -> String?)? = nil,
        commandTimeout: TimeInterval = defaultCommandTimeout
    ) async -> AntigravityQuotaFetch {
        let locate = findExecutable ?? { findAGYExecutable() }
        guard let executable = agyExecutable ?? locate() else {
            return .notRunning
        }
        let invoke = runCLI ?? { runCommand($0, arguments: $1, timeout: commandTimeout) }
        guard let output = invoke(executable, ["-p", "/usage", "--output-format", "json"]),
              let snapshot = parseCLIUsage(Data(output.utf8)) else {
            return .failed
        }
        return .snapshot(snapshot)
    }

    public static func findAGYExecutable(
        homeDirectory: String = NSHomeDirectory(),
        environmentPath: String? = ProcessInfo.processInfo.environment["PATH"],
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String? {
        var candidates: [String] = [
            (homeDirectory as NSString).appendingPathComponent(".local/bin/agy"),
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]
        if let environmentPath {
            for dir in environmentPath.split(separator: ":").map(String.init) where !dir.isEmpty {
                let candidate = (dir as NSString).appendingPathComponent("agy")
                if !candidates.contains(candidate) {
                    candidates.append(candidate)
                }
            }
        }
        return candidates.first(where: isExecutable)
    }

    /// Parses `agy -p "/usage" --output-format json` output.
    public static func parseCLIUsage(_ data: Data, capturedAt: Date = Date()) -> AntigravityQuotaSnapshot? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let status = object["status"] as? String, status.uppercased() != "SUCCESS" {
            return nil
        }
        if let command = object["command"] as? [String: Any],
           let commandData = command["data"] as? [String: Any] {
            return parseGroupsContainer(commandData, capturedAt: capturedAt)
        }
        return parseGroupsContainer(object, capturedAt: capturedAt)
    }

    // MARK: - Private helpers

    private static func parseGroupsContainer(_ object: [String: Any], capturedAt: Date) -> AntigravityQuotaSnapshot? {
        guard let rawGroups = object["groups"] as? [[String: Any]], !rawGroups.isEmpty else { return nil }

        var groups: [AntigravityQuotaGroup] = []
        for rawGroup in rawGroups {
            let name = nonEmpty(rawGroup["displayName"] as? String ?? rawGroup["display_name"] as? String ?? rawGroup["name"] as? String) ?? "Antigravity"
            let description = nonEmpty(rawGroup["description"] as? String)
            let rawBuckets = (rawGroup["buckets"] as? [[String: Any]]) ?? []
            var windows: [AntigravityQuotaWindow] = []
            for bucket in rawBuckets {
                guard let used = usedPercent(from: bucket) else { continue }
                let id = nonEmpty(bucket["bucketId"] as? String ?? bucket["bucket_id"] as? String ?? bucket["id"] as? String)
                    ?? nonEmpty(bucket["window"] as? String)
                    ?? UUID().uuidString
                let windowLabel = nonEmpty(bucket["window"] as? String) ?? inferWindowLabel(from: id)
                let reset = parseResetDate(bucket["resetTime"] ?? bucket["reset_time"])
                windows.append(AntigravityQuotaWindow(id: id, label: windowLabel, usedPercent: used, resetsAt: reset))
            }
            guard !windows.isEmpty else { continue }
            windows.sort(by: windowSortOrder)
            groups.append(AntigravityQuotaGroup(name: name, description: description, windows: windows))
        }

        guard let primary = selectPrimaryGroup(from: groups) else { return nil }
        let planName = nonEmpty(object["planName"] as? String ?? object["plan_name"] as? String)
        return AntigravityQuotaSnapshot(
            capturedAt: capturedAt,
            planName: planName,
            primaryGroup: primary,
            groups: groups
        )
    }

    private final class CommandOutputBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var closed = false
        private var eofSignaled = false

        func append(_ chunk: Data) {
            lock.lock()
            defer { lock.unlock() }
            guard !closed else { return }
            data.append(chunk)
        }

        func markEOF() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if eofSignaled { return false }
            eofSignaled = true
            return true
        }

        func finish() -> Data {
            lock.lock()
            defer { lock.unlock() }
            closed = true
            return data
        }
    }

    static func runCommand(
        _ executable: String,
        arguments: [String],
        timeout: TimeInterval = defaultCommandTimeout
    ) -> String? {
        let effectiveTimeout = max(timeout, 0.05)
        let deadline = Date().addingTimeInterval(effectiveTimeout)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let readHandle = stdoutPipe.fileHandleForReading
        let writeHandle = stdoutPipe.fileHandleForWriting
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        let buffer = CommandOutputBuffer()
        let readDone = DispatchSemaphore(value: 0)
        let exitDone = DispatchSemaphore(value: 0)

        readHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                if buffer.markEOF() {
                    readDone.signal()
                }
            } else {
                buffer.append(chunk)
            }
        }

        process.terminationHandler = { _ in
            exitDone.signal()
        }

        do {
            try process.run()
        } catch {
            readHandle.readabilityHandler = nil
            try? readHandle.close()
            try? writeHandle.close()
            return nil
        }

        let waitResult = exitDone.wait(timeout: .now() + effectiveTimeout)
        if waitResult == .timedOut {
            if process.isRunning {
                process.terminate()
                if exitDone.wait(timeout: .now() + 0.5) == .timedOut, process.isRunning {
                    let pid = process.processIdentifier
                    if pid > 0 {
                        _ = kill(pid, SIGKILL)
                    }
                    _ = exitDone.wait(timeout: .now() + 0.5)
                }
            }
            readHandle.readabilityHandler = nil
            try? readHandle.close()
            try? writeHandle.close()
            _ = buffer.finish()
            return nil
        }

        let drainTimeout = min(1.0, max(0.05, deadline.timeIntervalSinceNow))
        _ = readDone.wait(timeout: .now() + drainTimeout)
        readHandle.readabilityHandler = nil
        try? readHandle.close()
        try? writeHandle.close()

        let data = buffer.finish()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func usedPercent(from bucket: [String: Any]) -> Double? {
        if let remaining = number(bucket["remainingFraction"] ?? bucket["remaining_fraction"]), remaining.isFinite {
            return clampPercent((1.0 - remaining) * 100.0)
        }
        if let usedFraction = number(bucket["usedFraction"] ?? bucket["used_fraction"]), usedFraction.isFinite {
            return clampPercent(usedFraction * 100.0)
        }
        if let usedPct = number(bucket["usedPercent"] ?? bucket["used_percent"]), usedPct.isFinite {
            return clampPercent(usedPct)
        }
        if bucket["resetTime"] != nil || bucket["reset_time"] != nil {
            return 100.0
        }
        return nil
    }

    private static func clampPercent(_ value: Double) -> Double {
        min(max(value, 0), 100)
    }

    private static func inferWindowLabel(from id: String) -> String {
        let lowered = id.lowercased()
        if lowered.contains("week") { return "weekly" }
        if lowered.contains("5h") { return "5h" }
        return "cycle"
    }

    private static func windowSortOrder(_ lhs: AntigravityQuotaWindow, _ rhs: AntigravityQuotaWindow) -> Bool {
        windowRank(lhs.label) < windowRank(rhs.label)
    }

    private static func windowRank(_ label: String) -> Int {
        let lowered = label.lowercased()
        if lowered.contains("5h") || lowered.contains("hour") { return 0 }
        if lowered.contains("day") || lowered.contains("24h") { return 1 }
        if lowered.contains("week") { return 2 }
        return 3
    }

    private static func selectPrimaryGroup(from groups: [AntigravityQuotaGroup]) -> AntigravityQuotaGroup? {
        if let gemini = groups.first(where: { $0.name.lowercased().contains("gemini") }) {
            return gemini
        }
        return groups.first
    }

    private static func parseResetDate(_ value: Any?) -> Date? {
        if let text = value as? String {
            if let iso = ClaudeUsageScanner.parseISO8601(text) { return iso }
            if let seconds = Double(text), seconds > 0, seconds.isFinite {
                return seconds > 10_000_000_000
                    ? Date(timeIntervalSince1970: seconds / 1000)
                    : Date(timeIntervalSince1970: seconds)
            }
            return nil
        }
        if let seconds = number(value), seconds > 0, seconds.isFinite {
            return seconds > 10_000_000_000
                ? Date(timeIntervalSince1970: seconds / 1000)
                : Date(timeIntervalSince1970: seconds)
        }
        return nil
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? NSNumber { return value.doubleValue }
        if let value = value as? String { return Double(value) }
        return nil
    }
}
