import Models
import SwiftUI

/// The review's questions about photos with another number as choices: one row per number, with
/// its oldest photo, so a sheet entering a meter can take it over with one tap.
struct FoundMetersSection<Footer: View>: View {
    let cards: [InboxRequest.ReplacementCard]
    let photos: [InboxRequest.ReplacementCard.ID: Data]
    let selected: InboxRequest.ReplacementCard.ID?
    let preparing: InboxRequest.ReplacementCard.ID?
    /// While a question's photo loads, a picked photo is read or the sheet saves.
    let isDisabled: Bool
    /// Names the meter the photos look like, where the sheet belongs to no meter yet.
    let showsMeter: Bool
    let select: (InboxRequest.ReplacementCard.ID) -> Void
    @ViewBuilder let footer: Footer

    var body: some View {
        Section {
            ForEach(cards) { card in
                Button {
                    select(card.id)
                } label: {
                    row(card)
                }
                .foregroundStyle(.primary)
                .disabled(isDisabled)
                .accessibilityAddTraits(selected == card.id ? .isSelected : [])
            }
        } header: {
            Text("Found on Photos", bundle: .module)
        } footer: {
            footer
        }
    }

    private func row(_ card: InboxRequest.ReplacementCard) -> some View {
        let format = Date.FormatStyle.dateTime.day().month().year()
        return HStack(spacing: 12) {
            thumbnail(card)
            VStack(alignment: .leading, spacing: 2) {
                Group {
                    if let serialNumber = card.serialNumber {
                        Text(serialNumber)
                            .monospaced()
                    } else if card.showsNoNumber {
                        Text("No Legible Number", bundle: .module)
                    } else {
                        Text("Several Numbers", bundle: .module)
                    }
                }
                Group {
                    if showsMeter {
                        Text("Looks like \(card.meter.name)", bundle: .module)
                    } else if card.isPreviousMeter {
                        Text("Old Meter", bundle: .module)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    // An old meter ran at least until its newest photo, a new one from its oldest.
                    if card.isPreviousMeter, let newest = card.candidates.map(\.capturedAt).max() {
                        Text("until \(newest, format: format)", bundle: .module)
                    } else {
                        Text("from \(card.earliest.capturedAt, format: format)", bundle: .module)
                    }
                    Text(verbatim: "·")
                    Text("Photos: \(card.candidates.count)", bundle: .module)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Spacer()
            ZStack {
                Image(systemName: "checkmark")
                    .foregroundStyle(.tint)
                    .opacity(selected == card.id && preparing != card.id ? 1 : 0)
                ProgressView()
                    .opacity(preparing == card.id ? 1 : 0)
            }
            .accessibilityHidden(true)
        }
    }

    private func thumbnail(_ card: InboxRequest.ReplacementCard) -> some View {
        ZStack {
            Rectangle()
                .fill(.quaternary)
            if let photo = photos[card.id] {
                FocusedPhotoImage(data: photo, focus: card.earliest.readValues.first?.boundingBox)
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}
