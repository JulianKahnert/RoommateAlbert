import Models
import SwiftUI

/// A device's number, barcode and display; every sheet that enters a device shows these rows.
struct DeviceFields: View {
    @Binding var serialNumber: String
    @Binding var barcode: String
    @Binding var integerDigits: Int
    @Binding var fractionDigits: Int
    /// The unit an energy meter's display shows; `nil` hides the picker.
    var displayUnit: Binding<MeterDevice.DisplayUnit>?
    /// Lines of text in new reference photos that could be the serial number.
    let serialNumberSuggestions: [String]

    var body: some View {
        LabeledContent {
            TextField(text: $serialNumber, prompt: Text("Printed on the meter", bundle: .module)) {
                Text("Serial Number", bundle: .module)
            }
            .multilineTextAlignment(.trailing)
            .autocorrectionDisabled()
        } label: {
            Text("Serial Number", bundle: .module)
        }
        if !serialNumberSuggestions.isEmpty {
            Menu {
                ForEach(serialNumberSuggestions, id: \.self) { text in
                    Button(text) { serialNumber = text }
                }
            } label: {
                Label { Text("Use Text from Photo", bundle: .module) } icon: { Image(systemName: "text.viewfinder") }
            }
        }
        LabeledContent {
            TextField(text: $barcode) {
                Text("Barcode", bundle: .module)
            }
            .multilineTextAlignment(.trailing)
            .autocorrectionDisabled()
        } label: {
            Text("Barcode", bundle: .module)
        }
        Stepper(value: $integerDigits, in: 1...9) {
            LabeledContent { Text(integerDigits, format: .number) } label: { Text("Digits", bundle: .module) }
        }
        Stepper(value: $fractionDigits, in: 0...3) {
            LabeledContent { Text(fractionDigits, format: .number) } label: { Text("Decimal Places", bundle: .module) }
        }
        if let displayUnit {
            LabeledContent {
                Picker(selection: displayUnit) {
                    ForEach(MeterDevice.DisplayUnit.allCases, id: \.self) { unit in
                        Text(unit.symbol)
                            .tag(unit)
                    }
                } label: {
                    Text("Display Unit", bundle: .module)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            } label: {
                Text("Display Unit", bundle: .module)
            }
        }
    }

    /// The rows in a section of their own, as adding a meter and the device sheet show them.
    func section(@ViewBuilder footer: () -> some View) -> some View {
        Section {
            self
        } header: {
            Text("Device", bundle: .module)
        } footer: {
            footer()
        }
    }
}

#Preview {
    Form {
        DeviceFields(
            serialNumber: .constant("1ESY1160123456"),
            barcode: .constant(""),
            integerDigits: .constant(6),
            fractionDigits: .constant(1),
            displayUnit: .constant(.kilowattHour),
            serialNumberSuggestions: ["1ESY1160123456"]
        )
        .section {
            Text("The serial number tells two meters of the same model apart in photos.", bundle: .module)
        }
    }
}
