import SwiftUI

/// A section footer's reason why an action is disabled; without one it keeps its line, so the footer does not jump.
struct BlockerReasonLabel: View {
    let reason: Text?

    var body: some View {
        Label {
            reason ?? Text(verbatim: " ")
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .foregroundStyle(.orange)
        .opacity(reason == nil ? 0 : 1)
        // The field reads the reason as its hint, so VoiceOver never reads this one, shown or hidden.
        .accessibilityHidden(true)
    }
}

extension View {
    /// Tints the field orange while `reason` is set and lets VoiceOver read the reason with it.
    /// Modifiers, not a branch, which would end typing.
    func blockerTint(_ reason: Text?) -> some View {
        tint(reason == nil ? nil : .orange)
            .foregroundStyle(reason == nil ? AnyShapeStyle(.foreground) : AnyShapeStyle(.orange))
            .accessibilityHint(reason ?? Text(verbatim: ""))
    }
}
