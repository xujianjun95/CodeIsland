import Foundation

/// How CodeIsland answers Google Antigravity's (`agy`) `PreToolUse` hook (#339).
///
/// PreToolUse runs before normal permission checks, including for calls
/// that need no prompt. Hand the decision back immediately. The later
/// display-only card observes a native wait and cannot answer that hook.
/// Never send auto_approve from this observer.
/// https://antigravity.google/docs/hooks/
public enum AntigravityHookContract {
    /// `PreToolUse` stdout that leaves the decision to Antigravity itself.
    public static let deferToNativePermission = #"{"decision":"ask"}"#

    /// Sources whose `PreToolUse` comes from Antigravity. Gemini CLI never emits
    /// `PreToolUse` (its approval hook is `BeforeTool`), so a Gemini-tagged
    /// `PreToolUse` is `agy` reading hooks wired with `--source gemini` (#233).
    public static func isAntigravityPreToolUse(source: String?, eventName: String?) -> Bool {
        guard let eventName, EventNormalizer.normalize(eventName) == "PreToolUse" else { return false }
        switch SessionSnapshot.normalizedSupportedSource(source) {
        case "google-antigravity", "gemini":
            return true
        default:
            return false
        }
    }

    /// What the bridge must print for this hook invocation before anything
    /// else can exit it, or nil when the invocation owes Antigravity nothing.
    public static func hookStdout(source: String?, eventName: String?, toolName: String? = nil) -> String? {
        guard isAntigravityPreToolUse(source: source, eventName: eventName) else { return nil }
        // A questionnaire already owns the interaction. "allow" continues
        // through ordinary checks without requesting another permission UI.
        return toolName == "ask_question" ? #"{"decision":"allow"}"# : deferToNativePermission
    }
}
