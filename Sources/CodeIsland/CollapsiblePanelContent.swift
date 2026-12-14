import Observation
import SwiftUI

@MainActor
@Observable
final class PanelContentVisibility {
    var isVisible: Bool
    init(isVisible: Bool) { self.isVisible = isVisible }
}

private struct PanelContentVisibilityKey: EnvironmentKey {
    static let defaultValue: PanelContentVisibility? = nil
}

extension EnvironmentValues {
    var panelContentVisibility: PanelContentVisibility? {
        get { self[PanelContentVisibilityKey.self] }
        set { self[PanelContentVisibilityKey.self] = newValue }
    }
}

private struct PanelContentHiddenAction: ViewModifier {
    @Environment(\.panelContentVisibility) private var visibility
    let action: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: visibility?.isVisible ?? true) { _, visible in
            if !visible { action() }
        }
    }
}

/// Once a minute while the panel's content is on screen, on the minute of
/// `anchor` (a session's age turns over on its own minute), and never while
/// retained content is hidden: a TimelineView kept in the collapsed list
/// would otherwise wake the island every minute for nobody to see. When the
/// content shows again the timeline starts from the current minute.
struct PanelMinuteSchedule: TimelineSchedule {
    var anchor = Date(timeIntervalSinceReferenceDate: 0)
    var paused: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(upcoming: startDate, anchor: anchor, paused: paused)
    }

    struct Entries: Sequence, IteratorProtocol {
        var upcoming: Date?
        let anchor: Date
        let paused: Bool

        mutating func next() -> Date? {
            guard let date = upcoming else { return nil }
            if paused {
                upcoming = nil
            } else {
                let minutes = (date.timeIntervalSince(anchor) / 60).rounded(.down) + 1
                upcoming = anchor.addingTimeInterval(minutes * 60)
            }
            return date
        }
    }
}

extension View {
    /// Mirrors disappear cleanup when retained content is clipped shut.
    func onPanelContentHidden(perform action: @escaping () -> Void) -> some View {
        modifier(PanelContentHiddenAction(action: action))
    }
}

/// Reveals already laid-out content without rebuilding or reflowing its rows.
///
/// The content is laid out in the room the panel offers whether it shows or
/// not: its rows keep one size while the panel opens and closes, and the
/// session list's scroll area still shrinks to fit the window. Held at its
/// natural height instead, the list ran past a window shorter than the list's
/// budget (a taller notch, the remove-idle banner, a clamped window).
///
/// Once the panel has finished closing, the content waits outside the window.
/// Clipped and transparent, it still answered the pointer where it sat, under
/// the collapsed island: `.onHover` and `.help` ignore `allowsHitTesting`,
/// so moving across a browser's tabs below the notch showed card tooltips and
/// opened the island.
struct CollapsiblePanelContent<Content: View>: View {
    let expanded: Bool
    let width: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visibility = PanelContentVisibility(isVisible: false)
    /// Closed, and done closing: the content is out of the window.
    @State private var settledClosed = true
    @State private var settleTask: Task<Void, Never>?

    var body: some View {
        RevealLayout(revealed: expanded ? 1 : 0) {
            VStack(spacing: 0) { content }
                .frame(width: width)
        }
        .clipped()
        // Keep the parking distance out of the spring that reveals the shell.
        .offset(y: settledClosed ? -100_000 : 0)
        .animation(reduceMotion ? nil : fade) { view in
            view.opacity(expanded ? 1 : 0)
        }
        .allowsHitTesting(expanded)
        .accessibilityHidden(!expanded)
        .environment(\.panelContentVisibility, visibility)
        .onChange(of: expanded, initial: true) { _, visible in
            visibility.isVisible = visible
            settleTask?.cancel()
            settleTask = nil
            if visible {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { settledClosed = false }
            } else if !settledClosed {
                // The closing animation still shows the content shrinking away.
                settleTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(Self.closingDuration))
                    guard !Task.isCancelled else { return }
                    settledClosed = true
                }
            }
        }
        .onDisappear { settleTask?.cancel() }
    }

    private var fade: Animation {
        if !expanded { return .easeOut(duration: NotchAnimationMetrics.closeResponse * 0.20) }
        let response = NotchAnimationMetrics.openResponse
        return .easeOut(duration: response * 0.34).delay(response * 0.65)
    }

    /// How long the panel's close spring takes to settle, at the user's
    /// animation speed.
    static var closingDuration: TimeInterval {
        Spring(response: NotchAnimationMetrics.closeResponse, dampingRatio: 1).settlingDuration
    }
}

/// Lays its one subview out at the size its parent offers and takes up the
/// `revealed` fraction of that height, top first. Opening and closing animate
/// this one number: the subview is offered the same size on every frame, so
/// SwiftUI reuses its measurement instead of laying the rows out again.
struct RevealLayout: Layout {
    var revealed: CGFloat

    var animatableData: CGFloat {
        get { revealed }
        set { revealed = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(proposal)
        return CGSize(width: size.width, height: size.height * revealed)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
    }
}
