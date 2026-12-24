import AppKit
import os.log
import CodeIslandCore

/// Identity shared by the island card, the native conversation view and the
/// local step store. A title is not unique and may change during a turn.
struct AntigravityApproval: Equatable, Sendable {
    let sessionId: String
    let step: Int
    let databasePath: String
    let isQuestion: Bool

    init?(sessionId: String, step: Int, session: SessionSnapshot,
          home: String = NSHomeDirectory()) {
        guard UUID(uuidString: sessionId) != nil, step >= 0,
              session.source == "google-antigravity", session.status == .waitingApproval || session.status == .waitingQuestion,
              session.termBundleId == TerminalActivator.antigravityBundleId, !session.isRemote,
              let path = AntigravityToolCallStore.databasePath(
                  transcriptPath: session.transcriptPath, conversationId: sessionId),
              path == home + "/.gemini/antigravity/conversations/\(sessionId).db" else { return nil }
        self.sessionId = sessionId
        self.step = step
        isQuestion = session.status == .waitingQuestion
        databasePath = path
    }

    func matchesConversation(_ url: URL) -> Bool {
        url.scheme == "http" && url.host == "127.0.0.1" && url.port != nil
            && url.user == nil && url.password == nil && url.path == "/c/" + sessionId
    }

    /// Recheck the live database immediately before acting. Limit native
    /// decisions to a single unambiguous wait with only not-yet-started steps after it.
    func isCurrent() -> Bool {
        AntigravityStepReader.solePendingStep(databasePath: databasePath) == step
    }
}

extension AntigravityApproval {
    enum Choice: Equatable { case allowOnce, deny, option(Int) }

    struct Prompt: Equatable, Sendable {
        let target: AntigravityApproval
        let title: String
        let optionID: String
        let options: [String]

        init?(target: AntigravityApproval, title: String, radios: [(id: String, label: String)],
              otherID: String, submitLabel: String) {
            guard target.isQuestion, !title.isEmpty, let first = radios.first,
                  first.id.hasPrefix("ask-opt-:"), first.id.hasSuffix(":-1"),
                  otherID == String(first.id.dropLast()) + "__write_in__",
                  ["Submit", "Submit ↵", "提交", "提交 ↵"].contains(submitLabel) else { return nil }
            var labels = [String]()
            for (index, radio) in radios.enumerated() {
                let number = String(index + 1)
                guard radio.id == String(first.id.dropLast()) + number,
                      radio.label.hasPrefix(number + " "), radio.label.count > number.count + 1 else { return nil }
                labels.append(String(radio.label.dropFirst(number.count + 1)))
            }
            self.target = target
            self.title = title
            optionID = first.id
            options = labels
        }

        init?(target: AntigravityApproval, title: String, yesID: String, noID: String,
              yesLabel: String, noLabel: String, submitLabel: String) {
            guard !target.isQuestion, title.hasPrefix("Allow running "), title.hasSuffix("?"),
                  title.count <= 120, !title.contains(where: { $0.isNewline }),
                  yesID.hasPrefix("ask-opt-:"), yesID.hasSuffix(":-1"),
                  noID == String(yesID.dropLast()) + "__write_in__",
                  yesLabel == "1 Yes, allow this time",
                  noLabel.hasPrefix("2 No (tell the agent what to do instead)"),
                  ["Submit", "Submit ↵", "提交", "提交 ↵"].contains(submitLabel) else { return nil }
            self.target = target
            self.title = title
            self.optionID = yesID
            options = []
        }

        /// Selecting an option and submitting are separate native actions.
        /// Never submit an unverified selection, or repeat a submission.
        func decide(_ choice: Choice, read: () -> Controls?, current: () -> Bool) -> Bool {
            switch choice {
            case .option(let index): guard target.isQuestion, options.indices.contains(index) else { return false }
            case .allowOnce, .deny: guard !target.isQuestion else { return false }
            }
            guard let first = read(), first.prompt == self, current() else { return false }
            let changing = first.selected != choice
            if changing && !first.select(choice) { return false }
            // Electron updates the checked value and the button asynchronously.
            // Only poll the result of one press. Never repeat either action.
            let deadline = Date().addingTimeInterval(0.6)
            while true {
                guard let checked = read(), checked.prompt == self, current() else { return false }
                if checked.selected == choice && checked.submitEnabled { return checked.submit() }
                guard target.isQuestion, changing, Date() < deadline,
                      checked.selected == nil || checked.selected == first.selected || checked.selected == choice
                else { return false }
                Thread.sleep(forTimeInterval: 0.04)
            }
        }
    }

    static func checkedOption(_ values: [Int?], other: Int?) -> Choice? {
        guard other == 0, values.allSatisfy({ $0 == 0 || $0 == 1 }),
              let index = values.firstIndex(of: 1), index == values.lastIndex(of: 1) else { return nil }
        return .option(index)
    }

    struct Controls {
        let prompt: Prompt
        let selected: Choice?
        let submitEnabled: Bool
        let select: (Choice) -> Bool
        let submit: () -> Bool
    }

    enum Inspection: Equatable, Sendable {
        case unavailable, needsAccess, stepChanged, notVisible, ready(Prompt)

        var status: String {
            switch self {
            case .unavailable: return "no desktop target"
            case .needsAccess: return "accessibility unavailable"
            case .stepChanged: return "no unique pending step"
            case .notVisible: return "native controls not visible"
            case .ready: return "matched"
            }
        }
    }

    private static let log = Logger(subsystem: "com.codeisland", category: "AntigravityApproval")

    static func observe(
        inspect: @Sendable () -> Inspection,
        delay: Duration = .seconds(3),
        report: @MainActor (Inspection) -> Void
    ) async {
        var last: Inspection?
        while !Task.isCancelled {
            let result = inspect()
            guard !Task.isCancelled else { return }
            if last != result {
                log.notice("Approval inspection: \(result.status, privacy: .public)")
                await report(result)
                last = result
            }
            switch result {
            case .ready, .unavailable: return
            case .notVisible, .stepChanged, .needsAccess:
                do { try await Task.sleep(for: delay) } catch { return }
            }
        }
    }

    func inspect() -> Inspection {
        guard !RuntimeEnvironment.isRunningTests else { return .unavailable }
        guard AXIsProcessTrusted() else { return .needsAccess }
        guard isCurrent() else { return .stepChanged }
        guard let prompt = NativeReader(target: self).read()?.prompt else { return .notVisible }
        return .ready(prompt)
    }

    func respond(_ choice: Choice, to prompt: Prompt) -> Bool {
        guard !RuntimeEnvironment.isRunningTests, AXIsProcessTrusted(), prompt.target == self else { return false }
        return prompt.decide(choice, read: { NativeReader(target: self).read() }, current: isCurrent)
    }

    private struct NativeReader {
        let target: AntigravityApproval
        let deadline = Date().addingTimeInterval(2)

        func read() -> Controls? {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: TerminalActivator.antigravityBundleId)
            guard apps.count == 1, let app = apps.first else { return nil }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.25)
            guard let windows = value(root, "AXWindows") as? [AXUIElement] else { return nil }
            var hasWebArea = false
            var matches: [AXUIElement] = []
            func visit(_ element: AXUIElement, inside: Bool, depth: Int) {
                guard depth < 55, Date() < deadline, matches.count < 2 else { return }
                let role = value(element, "AXRole") as? String
                var inConversation = inside
                if role == "AXWebArea" {
                    hasWebArea = true
                    guard let url = value(element, "AXURL") as? URL else { return }
                    inConversation = target.matchesConversation(url)
                }
                if inConversation, role == "AXGroup", classes(element).contains("agy-takeover-card") {
                    matches.append(element)
                    return
                }
                for child in children(element) { visit(child, inside: inConversation, depth: depth + 1) }
            }
            for window in windows { visit(window, inside: false, depth: 0) }
            if !hasWebArea && !windows.isEmpty && Date() < deadline {
                // Electron may defer creating its accessibility tree until requested.
                AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            }
            guard Date() < deadline, matches.count == 1, let card = matches.first else { return nil }
            return controls(card)
        }

        private func controls(_ card: AXUIElement) -> Controls? {
            guard let content = children(card).first else { return nil }
            let rows = children(content)
            if target.isQuestion { return questionControls(rows) }
            guard rows.count == 2, let title = value(rows[0], "AXValue") as? String,
                  let group = children(rows[1]).first, value(group, "AXRole") as? String == "AXRadioGroup"
            else { return nil }
            let items = children(group)
            guard items.count == 4,
                  let yes = children(items[0]).first, let no = children(items[1]).first,
                  [yes, no].allSatisfy({ value($0, "AXRole") as? String == "AXRadioButton" && enabled($0) }),
                  let input = children(items[1]).first(where: { value($0, "AXRole") as? String == "AXTextArea" }),
                  value(input, "AXValue") as? String == "",
                  value(items[3], "AXRole") as? String == "AXButton",
                  classes(items[3]).contains("bg-primary"),
                  let prompt = Prompt(target: target, title: title,
                      yesID: text(yes, "AXDOMIdentifier"), noID: text(no, "AXDOMIdentifier"),
                      yesLabel: text(yes, "AXTitle"), noLabel: text(no, "AXTitle"),
                      submitLabel: text(items[3], "AXTitle")) else { return nil }
            let selected = Self.selection(yes: classes(items[0]), no: classes(items[1]))
            return Controls(prompt: prompt, selected: selected, submitEnabled: enabled(items[3]),
                select: { choice in press(choice == .allowOnce ? yes : no) },
                submit: {
                    guard Self.selection(yes: classes(items[0]), no: classes(items[1])) == selected,
                          value(input, "AXValue") as? String == "", enabled(items[3]) else { return false }
                    return press(items[3])
                })
        }

        private func questionControls(_ rows: [AXUIElement]) -> Controls? {
            guard rows.count == 4, let heading = children(rows[0]).first,
                  let title = value(heading, "AXValue") as? String,
                  let group = children(rows[3]).first, text(group, "AXRole") == "AXRadioGroup" else { return nil }
            let items = children(group)
            guard items.count >= 4, let submit = items.last,
                  text(submit, "AXRole") == "AXButton", classes(submit).contains("bg-primary") else { return nil }
            let answers = Array(items.dropLast(3))
            let other = items[answers.count]
            guard let input = children(other).first(where: { text($0, "AXRole") == "AXTextArea" }),
                  value(input, "AXValue") as? String == "", let otherRadio = children(other).first,
                  text(otherRadio, "AXRole") == "AXRadioButton" else { return nil }
            let radios = answers.compactMap { children($0).first }
            guard radios.count == answers.count,
                  radios.allSatisfy({ text($0, "AXRole") == "AXRadioButton" && enabled($0) }),
                  let prompt = Prompt(target: target, title: title,
                      radios: radios.map { (text($0, "AXDOMIdentifier"), text($0, "AXTitle")) },
                      otherID: text(otherRadio, "AXDOMIdentifier"), submitLabel: text(submit, "AXTitle")) else { return nil }
            func selection() -> Choice? {
                AntigravityApproval.checkedOption(
                    radios.map { value($0, "AXValue") as? Int },
                    other: value(otherRadio, "AXValue") as? Int)
            }
            let selected = selection()
            return Controls(prompt: prompt, selected: selected, submitEnabled: enabled(submit),
                select: { choice in
                    // The outer answer row handles activation. Its radio exposes
                    // the checked state but pressing it does not change the answer.
                    guard case .option(let index) = choice, answers.indices.contains(index),
                          text(answers[index], "AXRole") == "AXGroup", enabled(answers[index]),
                          value(input, "AXValue") as? String == "" else { return false }
                    return press(answers[index])
                }, submit: {
                    guard selected != nil, selection() == selected, enabled(submit),
                          value(input, "AXValue") as? String == "" else { return false }
                    return press(submit)
                })
        }

        static func selection(yes: [String], no: [String]) -> Choice? {
            // Electron exposes AXSelected=false on both radios. The selected
            // row has an explicit border and background, the other a transparent border.
            func marked(_ row: [String]) -> Bool {
                row.contains("border-border") && row.contains("bg-secondary") && !row.contains("!border-transparent")
            }
            if marked(yes), no.contains("!border-transparent") { return .allowOnce }
            if marked(no), yes.contains("!border-transparent") { return .deny }
            return nil
        }

        private func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
            return result
        }

        private func text(_ element: AXUIElement, _ key: String) -> String {
            value(element, key) as? String ?? ""
        }

        private func children(_ element: AXUIElement) -> [AXUIElement] {
            value(element, "AXChildren") as? [AXUIElement] ?? []
        }

        private func classes(_ element: AXUIElement) -> [String] {
            value(element, "AXDOMClassList") as? [String] ?? []
        }

        private func enabled(_ element: AXUIElement) -> Bool {
            value(element, "AXEnabled") as? Bool == true
        }

        private func press(_ element: AXUIElement) -> Bool {
            AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
        }
    }
}
