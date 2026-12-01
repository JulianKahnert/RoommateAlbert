import Models
import SwiftUI

/// A reading in the history: value, time, and where it came from.
struct ReadingRow: View {
    let reading: Reading
    let register: Register
    /// Of the reading's device's display.
    let scale: DisplayScale
    let fractionDigits: Int
    /// Where one list mixes registers, as the statistics tab's month does.
    var showsRegisterName = false

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                ReadingValueText(value: reading.value, scale: scale, fractionDigits: fractionDigits)
                HStack(spacing: 4) {
                    if showsRegisterName {
                        Text(register.name)
                        Text(verbatim: "·")
                            .accessibilityHidden(true)
                    }
                    Text(reading.readAt, format: .dateTime.day().month().year().hour().minute())
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Spacer()
            source
                .font(.footnote)
                .foregroundStyle(.secondary)
                .labelStyle(.iconOnly)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var source: some View {
        switch reading.source {
        case .manual:
            Label { Text("Entered by hand", bundle: .module) } icon: { Image(systemName: "hand.point.up.left") }

        case .photo:
            Label { Text("From a photo", bundle: .module) } icon: { Image(systemName: "camera") }

        case .import:
            Label { Text("Imported", bundle: .module) } icon: { Image(systemName: "square.and.arrow.down") }
        }
    }
}

#Preview {
    let register = Register(id: UUID(1), meterID: UUID(1), name: "HT", unit: .wattHour)
    List {
        ReadingRow(
            reading: Reading(id: UUID(1), registerID: UUID(1), deviceID: UUID(1), value: 1_155_000, readAt: .now, source: .photo),
            register: register,
            scale: .kilowattHours,
            fractionDigits: 1
        )
        ReadingRow(
            reading: Reading(id: UUID(2), registerID: UUID(1), deviceID: UUID(1), value: 1_000_000, readAt: .now, source: .manual),
            register: register,
            scale: .kilowattHours,
            fractionDigits: 1,
            showsRegisterName: true
        )
    }
}
