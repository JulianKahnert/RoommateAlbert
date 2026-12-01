import Models
import SwiftUI

extension Meter.Kind {
    var name: LocalizedStringKey {
        switch self {
        case .electricity: return "Electricity"
        case .gas: return "Gas"
        case .coldWater: return "Cold Water"
        case .hotWater: return "Hot Water"
        case .heat: return "Heat"
        }
    }

    var systemImage: String {
        switch self {
        case .electricity: return "bolt.fill"
        case .gas: return "flame.fill"
        case .coldWater: return "drop.fill"
        case .hotWater: return "drop.degreesign.fill"
        case .heat: return "heater.vertical.fill"
        }
    }

    var color: Color {
        switch self {
        case .electricity: return .yellow
        case .gas: return .orange
        case .coldWater: return .blue
        case .hotWater: return .red
        case .heat: return .pink
        }
    }

    /// The display most meters of this kind have, so the form rarely needs a stepper touched.
    var usualDigits: (integer: Int, fraction: Int) {
        switch self {
        case .electricity: return (6, 1)
        case .heat: return (6, 0)
        case .gas, .coldWater, .hotWater: return (5, 3)
        }
    }

    /// The unit every register of this kind counts in, which is why the form asks for no unit.
    var unit: Register.Unit {
        switch self {
        case .electricity, .heat: return .wattHour
        case .gas, .coldWater, .hotWater: return .liter
        }
    }
}

/// The meter kind's symbol on a tinted rounded square, as list rows and cards show it.
struct MeterKindIcon: View {
    let kind: Meter.Kind
    // Symbols differ in width; a square tile needs one size, and this one follows Dynamic Type.
    @ScaledMetric private var size = 30

    var body: some View {
        Image(systemName: kind.systemImage)
            .font(.body)
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(kind.color.gradient, in: .rect(cornerRadius: size / 4))
            .accessibilityHidden(true)
    }
}
