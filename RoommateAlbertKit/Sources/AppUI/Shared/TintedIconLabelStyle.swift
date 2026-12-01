import SwiftUI

/// Only the icon carries the tint; the title keeps the text color, also inside a button.
struct TintedIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        TintedIconLabel(configuration: configuration)
    }
}

extension LabelStyle where Self == TintedIconLabelStyle {
    static var tintedIcon: Self { Self() }
}

private struct TintedIconLabel: View {
    let configuration: LabelStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        // `Color`, not `.primary`: inside a button the hierarchical styles resolve to its tint. Being
        // explicit, they also have to dim a disabled button.
        Label {
            configuration.title
                .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
        } icon: {
            configuration.icon
                .foregroundStyle(isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.secondary))
        }
    }
}
