import ComposableArchitecture
import Models
import PhotosUI
import SwiftUI

/// One side's meter above the history: whom it belongs to after saving, the photo next to the swap
/// and the number. ``SwapMeterCards`` lays both sides out; the entered meter's card also picks its
/// reference photo.
struct SwapMeterCard {
    /// Picking the entered meter's reference photo on its card, and taking a picked one off again.
    struct PhotoPicking {
        let isProcessing: Bool
        let isDisabled: Bool
        /// `nil` while the card shows an entry's photo rather than the picked one.
        let remove: (() -> Void)?
        let onPhoto: (Data) -> Void
        let onLoadFailed: (any Error) -> Void
    }

    let role: MeterSwapFeature.Role
    let side: MeterSwapFeature.Side
    let date: Date
    let serialNumber: String?
    let photo: MeterSwapFeature.Photo?
    /// The date of the entry next to the swap on this side.
    let boundaryDate: Date?
    /// Only on the entered meter's card.
    var photoPicking: PhotoPicking?
    let zoom: () -> Void
}

/// The two cards side by side, one grid row per line, so a title wrapping on one side moves the
/// photo and the number down on both: they stay level at every text size.
struct SwapMeterCards: View {
    let before: SwapMeterCard
    let after: SwapMeterCard

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 6) {
            GridRow {
                header(before)
                header(after)
            }
            GridRow {
                photo(before)
                photo(after)
            }
            GridRow {
                number(before)
                number(after)
            }
            if before.boundaryDate != nil || after.boundaryDate != nil {
                GridRow {
                    boundaryDate(before)
                    boundaryDate(after)
                }
            }
        }
    }

    private func header(_ card: SwapMeterCard) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            SwapRoleText(role: card.role)
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 0)
            Group {
                switch card.side {
                case .before: Text("until \(card.date, format: .dateTime.day().month())", bundle: .module)
                case .after: Text("from \(card.date, format: .dateTime.day().month())", bundle: .module)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func photo(_ card: SwapMeterCard) -> some View {
        Group {
            if card.photo == nil, let photoPicking = card.photoPicking {
                SwapAddPhotoMenu(picking: photoPicking)
            } else {
                Button(action: card.zoom) {
                    SwapPhotoFrame(photo: card.photo)
                }
                .buttonStyle(.plain)
                .disabled(card.photo == nil)
                .accessibilityLabel(Text("Show Photo", bundle: .module))
                .overlay(alignment: .topTrailing) {
                    if let remove = card.photoPicking?.remove {
                        Button(action: remove) {
                            Image(systemName: "xmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                                .font(.title3)
                                // Inside the label: moved outside the Button, the hit area shrinks to the glyph.
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Remove Photo", bundle: .module))
                    }
                }
            }
        }
        // Offered extra height, the 4:3 frame would fit itself to that instead of to the column's width.
        .gridCellUnsizedAxes(.vertical)
    }

    private func number(_ card: SwapMeterCard) -> some View {
        Group {
            if let serialNumber = card.serialNumber {
                Text(serialNumber)
                    .monospaced()
            } else {
                Text("No Serial Number", bundle: .module)
            }
        }
        .font(.footnote)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    @ViewBuilder private func boundaryDate(_ card: SwapMeterCard) -> some View {
        if let boundaryDate = card.boundaryDate {
            Group {
                switch card.side {
                case .before: Text("Newest Photo · \(boundaryDate, format: .dateTime.day().month().year())", bundle: .module)
                case .after: Text("Oldest Photo · \(boundaryDate, format: .dateTime.day().month().year())", bundle: .module)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
            Color.clear
                .gridCellUnsizedAxes([.horizontal, .vertical])
        }
    }
}

/// A photo filling a 4:3 frame around its value, or a placeholder in the frame without one.
struct SwapPhotoFrame: View {
    enum Placeholder {
        /// There is none to show.
        case noPhoto
        /// The entered meter's frame, which a tap fills.
        case addPhoto
        /// A picked photo is being read.
        case loading
    }

    let photo: MeterSwapFeature.Photo?
    var placeholder = Placeholder.noPhoto

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            // `.fill`: offered a width and no height, the frame takes the width and reports 3/4 of it.
            .aspectRatio(4 / 3, contentMode: .fill)
            // As a sibling in a stack, the filled photo would stretch the frame to its own aspect.
            .overlay {
                if let photo {
                    FocusedPhotoImage(data: photo.data, focus: photo.focus)
                } else {
                    placeholderView
                }
            }
            .clipShape(.rect(cornerRadius: 10))
    }

    @ViewBuilder private var placeholderView: some View {
        switch placeholder {
        case .noPhoto:
            VStack(spacing: 4) {
                Image(systemName: "photo")
                Text("No Photo", bundle: .module)
                    .font(.caption)
            }
            .foregroundStyle(.secondary)

        case .addPhoto:
            VStack(spacing: 4) {
                Image(systemName: "photo.badge.plus")
                Text("Add Photo", bundle: .module)
                    .font(.caption)
            }
            .foregroundStyle(.tint)

        case .loading:
            ProgressView()
        }
    }
}

/// The entered meter's empty frame: a menu picking its reference photo from the library or the
/// camera, the two choices the "New Meter" page offers as rows.
private struct SwapAddPhotoMenu: View {
    let picking: SwapMeterCard.PhotoPicking
    @State private var pickerItem: PhotosPickerItem?
    @State private var isShowingPicker = false
    @State private var isShowingCamera = false
    @Environment(\.hasCamera) private var hasCamera

    var body: some View {
        Menu {
            Button {
                isShowingPicker = true
            } label: {
                Label { Text("Choose Photo", bundle: .module) } icon: { Image(systemName: "photo.on.rectangle") }
            }
            #if os(iOS)
                if hasCamera ?? UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button {
                        isShowingCamera = true
                    } label: {
                        Label { Text("Take Photo", bundle: .module) } icon: { Image(systemName: "camera") }
                    }
                }
            #endif
        } label: {
            SwapPhotoFrame(photo: nil, placeholder: picking.isProcessing ? .loading : .addPhoto)
        }
        .buttonStyle(.plain)
        .disabled(picking.isDisabled || picking.isProcessing)
        .accessibilityLabel(Text("Add Photo", bundle: .module))
        .photosPicker(isPresented: $isShowingPicker, selection: $pickerItem, matching: .images)
        .task(id: pickerItem) { await pickerItemChanged() }
        #if os(iOS)
            .fullScreenCover(isPresented: $isShowingCamera) {
                CameraPicker(onCapture: picking.onPhoto)
                    .ignoresSafeArea()
            }
        #endif
    }

    // A row's task restarts each time the row scrolls back into view, so a handled photo clears the
    // selection, and one whose load was cancelled that way stays selected and loads again.
    private func pickerItemChanged() async {
        guard let item = pickerItem else { return }
        do {
            let data = try await item.loadTransferable(type: Data.self)
            pickerItem = nil
            if let data {
                picking.onPhoto(data)
            }
        } catch is CancellationError {
            return
        } catch {
            pickerItem = nil
            picking.onLoadFailed(error)
        }
    }
}

/// The meter a side belongs to after saving, as the cards, the group titles and the entry page name it.
struct SwapRoleText: View {
    let role: MeterSwapFeature.Role

    var body: some View {
        switch role {
        case .old: Text("Old Meter", bundle: .module)
        case .current: Text("Current Meter", bundle: .module)
        case .new: Text("New Meter", bundle: .module)
        case .other: Text("Meter", bundle: .module)
        }
    }
}

/// The header of one side's section in the history: the meter and its number, in the form's
/// own header style.
struct SwapGroupHeader: View {
    let role: MeterSwapFeature.Role
    let serialNumber: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            SwapRoleText(role: role)
            Text(verbatim: "·")
            if let serialNumber {
                Text(serialNumber)
                    .monospaced()
            } else {
                Text("No Serial Number", bundle: .module)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Green for a confirmed reading, orange for a suggestion still to check in the review.
struct SwapEntryStatus: View {
    let kind: MeterSwapFeature.HistoryEntry.Kind
    var showsTitle = true

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: kind == .reading ? "checkmark.circle.fill" : "questionmark.circle.fill")
                .accessibilityHidden(true)
            if showsTitle {
                title
            }
        }
        .font(.footnote)
        .foregroundStyle(kind == .reading ? Color.green : Color.orange)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }

    private var title: Text {
        switch kind {
        case .reading: Text("Confirmed", bundle: .module)
        case .suggestion: Text("Suggestion", bundle: .module)
        }
    }
}

/// One entry of the history on a line: whether it is confirmed as a symbol in front, its values,
/// its date at the end; the date goes under the values of two registers when the line is full.
struct SwapEntryRow: View {
    /// `nil` when nothing was read off the photo.
    let values: String?
    let date: Date
    let kind: MeterSwapFeature.HistoryEntry.Kind

    var body: some View {
        HStack(spacing: 10) {
            SwapEntryStatus(kind: kind, showsTitle: false)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    valuesText
                    Spacer(minLength: 0)
                    dateText
                }
                VStack(alignment: .leading, spacing: 2) {
                    valuesText
                    dateText
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var valuesText: some View {
        if let values {
            Text(verbatim: values)
                .monospacedDigit()
        } else {
            Text("No Value Read", bundle: .module)
                .foregroundStyle(.secondary)
        }
    }

    private var dateText: some View {
        Text(date, format: .dateTime.day().month().year())
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }
}

/// The row that expands a collapsed side: how many entries it hides and when they were taken.
struct SwapShowAllRow: View {
    let side: MeterSwapFeature.Side
    /// Oldest first.
    let hidden: [MeterSwapFeature.HistoryEntry]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: side == .before ? "chevron.up" : "chevron.down")
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    switch side {
                    case .before: Text("Show \(hidden.count) Older Entries", bundle: .module)
                    case .after: Text("Show \(hidden.count) More Entries", bundle: .module)
                    }
                    span
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var span: some View {
        if let first = hidden.first, let last = hidden.last {
            switch side {
            case .before:
                Text("\(first.date, format: .dateTime.day().month().year()) to \(last.date, format: .dateTime.day().month().year())", bundle: .module)

            case .after:
                Text("until \(last.date, format: .dateTime.day().month().year())", bundle: .module)
            }
        }
    }
}

/// "Found on Photos" over the history: how many questions the review has about this meter, and
/// the number the sheet answers.
struct SwapFoundMetersRow: View {
    let count: Int
    let answered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Found on Photos", bundle: .module)
            HStack(spacing: 4) {
                Text("\(count) Questions", bundle: .module)
                if let answered {
                    Text(verbatim: "·")
                    Text("Answered: \(answered)", bundle: .module)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }
}

/// The sentence under the step bar saying why the sheet opened.
struct SwapHintText: View {
    let hint: MeterSwapFeature.Hint

    var body: some View {
        switch hint {
        case let .photos(count, serialNumber, isPreviousMeter):
            if let serialNumber {
                switch (count == 1, isPreviousMeter) {
                case (true, true): Text("A photo shows a meter with the number \(serialNumber), probably the one before the current one.", bundle: .module)
                case (true, false): Text("A photo shows a meter with the number \(serialNumber), probably a new one.", bundle: .module)
                case (false, true): Text("\(count) photos show a meter with the number \(serialNumber), probably the one before the current one.", bundle: .module)
                case (false, false): Text("\(count) photos show a meter with the number \(serialNumber), probably a new one.", bundle: .module)
                }
            } else {
                switch (count == 1, isPreviousMeter) {
                case (true, true): Text("A photo shows another meter, probably the one before the current one.", bundle: .module)
                case (true, false): Text("A photo shows another meter, probably a new one.", bundle: .module)
                case (false, true): Text("\(count) photos show another meter, probably the one before the current one.", bundle: .module)
                case (false, false): Text("\(count) photos show another meter, probably a new one.", bundle: .module)
                }
            }

        case let .falling(date):
            Text("The reading of \(date, format: .dateTime.day().month().year()) is below the one before.", bundle: .module)
        }
    }
}

/// A pushed page showing one entry: its photo, its values, when and from which meter it was read,
/// and its neighbours on the same side of the swap. Read only: confirming happens in the review
/// after saving, correcting in the meter detail, so nothing lands on a device the swap moves it off.
struct SwapEntryPage: View {
    let store: StoreOf<MeterSwapFeature>
    let entryID: MeterSwapFeature.HistoryEntry.ID
    let zoom: (MeterSwapFeature.Photo) -> Void

    var body: some View {
        let state = store.state
        let entry = state.entries.first { $0.id == entryID }
        Form {
            if let entry {
                content(entry, in: state)
            }
        }
        .navigationTitle(entry?.kind == .suggestion ? Text("Suggestion", bundle: .module) : Text("Reading", bundle: .module))
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder
    private func content(_ entry: MeterSwapFeature.HistoryEntry, in state: MeterSwapFeature.State) -> some View {
        let photo = state.entryPhotos[entry.id]
        let side: MeterSwapFeature.Side = entry.date < state.date ? .before : .after
        let digits = state.displayFractionDigits(of: entry)
        let values = state.registerValues(of: entry)
        let format = Date.FormatStyle.dateTime.day().month().year().hour().minute()
        Section {
            Button {
                if let photo { zoom(photo) }
            } label: {
                SwapPhotoFrame(photo: photo)
            }
            .buttonStyle(.plain)
            .disabled(photo == nil)
            .accessibilityLabel(Text("Show Photo", bundle: .module))
        }
        .listRowInsets(EdgeInsets())
        Section {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                LabeledContent {
                    HStack(spacing: 8) {
                        ReadingValueText(value: value.value, scale: state.displayScale(of: entry), fractionDigits: digits)
                        if index == 0 {
                            SwapEntryStatus(kind: entry.kind)
                        }
                    }
                } label: {
                    if let register = value.register {
                        Text(register.name)
                    } else {
                        Text("Value", bundle: .module)
                    }
                }
            }
            if values.isEmpty {
                LabeledContent {
                    SwapEntryStatus(kind: entry.kind)
                } label: {
                    Text("No Value Read", bundle: .module)
                }
            }
            LabeledContent {
                Text(entry.date, format: format)
            } label: {
                switch entry.kind {
                case .reading: Text("Read On", bundle: .module)
                case .suggestion: Text("Taken On", bundle: .module)
                }
            }
            LabeledContent {
                Group {
                    if let number = entry.kind == .suggestion ? entry.readSerialNumber : state.device(entry.deviceID)?.serialNumber {
                        Text(number)
                            .monospaced()
                    } else if entry.kind == .suggestion {
                        Text("No Legible Number", bundle: .module)
                    } else {
                        Text("No Serial Number", bundle: .module)
                    }
                }
            } label: {
                Text("Read Number", bundle: .module)
            }
            LabeledContent {
                VStack(alignment: .trailing, spacing: 2) {
                    SwapRoleText(role: state.role(of: side))
                    switch side {
                    case .before: Text("until \(state.date, format: format)", bundle: .module)
                    case .after: Text("from \(state.date, format: format)", bundle: .module)
                    }
                }
            } label: {
                Text("Meter", bundle: .module)
            }
        }
        ForEach(state.listedRegisters.filter { state.registerValue(of: entry, register: $0.id) != nil }) { register in
            let neighbours = state.neighbours(of: entry, register: register.id)
            // The entry alone has no neighbour to compare with.
            if neighbours.count > 1 {
                Section {
                    ForEach(neighbours) { neighbour in
                        SwapNeighbourRow(neighbour: neighbour, isShown: neighbour.id == entry.id, scale: state.displayScale(of: entry), fractionDigits: digits)
                    }
                } header: {
                    Text("Nearby Entries · \(register.name)", bundle: .module)
                } footer: {
                    Text("Only entries on the same side of the replacement; across it, the consumption says nothing.", bundle: .module)
                }
            }
        }
    }
}

/// The review's questions about this meter's photos, pushed from "Found on Photos"; a tap answers
/// one, which moves the date and the order, so the history splits anew.
struct SwapFoundMetersPage: View {
    let store: StoreOf<MeterSwapFeature>

    var body: some View {
        Form {
            FoundMetersSection(
                cards: store.suggestions,
                photos: store.suggestionPhotos,
                selected: store.prefill.suggestionID,
                preparing: store.preparingSuggestion,
                isDisabled: store.preparingSuggestion != nil || store.isProcessingPhoto || store.isSaving,
                showsMeter: false
            ) { id in
                store.send(.suggestionTapped(id))
            } footer: {
                Text("A tap fills in the number, date, photo and readings.", bundle: .module)
            }
        }
        .navigationTitle(Text("Found on Photos", bundle: .module))
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// An entry next to the one shown, with the consumption per day since the one before it, red when
/// it fell.
private struct SwapNeighbourRow: View {
    let neighbour: MeterSwapFeature.Neighbour
    /// The entry the page shows.
    let isShown: Bool
    let scale: DisplayScale
    let fractionDigits: Int

    var body: some View {
        HStack {
            SwapEntryStatus(kind: neighbour.kind, showsTitle: false)
            Text(neighbour.date, format: .dateTime.day().month().year())
            Spacer()
            VStack(alignment: .trailing) {
                ReadingValueText(value: neighbour.value, scale: scale, fractionDigits: fractionDigits)
                    .fontWeight(isShown ? .semibold : nil)
                change
                    .font(.footnote)
                    .foregroundStyle(isFalling ? Color.red : Color.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var isFalling: Bool {
        if case .fall = neighbour.change { return true }
        return false
    }

    @ViewBuilder private var change: some View {
        switch neighbour.change {
        case let .fall(amount):
            ReadingValueText(value: amount, scale: scale, fractionDigits: fractionDigits)

        case let .perDay(amount):
            Text("\(scale.measurement(amount), format: ReadingValue.style(fractionDigits: fractionDigits)) per day", bundle: .module)
                .monospacedDigit()

        case nil:
            EmptyView()
        }
    }
}

#Preview("Meter cards", traits: .previewCatalog) {
    @Previewable @State var photo: Data?
    // German wraps "Aktueller Zähler" onto two lines; the rows have to stay level regardless.
    Form {
        Section {
            SwapMeterCards(
                before: SwapMeterCard(
                    role: .current,
                    side: .before,
                    date: Date(timeIntervalSince1970: 1_752_138_000),
                    serialNumber: "4KRT0291756208",
                    photo: photo.map { MeterSwapFeature.Photo(data: $0, focus: nil) },
                    boundaryDate: Date(timeIntervalSince1970: 1_751_000_000)
                ) {},
                after: SwapMeterCard(
                    role: .new,
                    side: .after,
                    date: Date(timeIntervalSince1970: 1_752_138_000),
                    serialNumber: nil,
                    photo: nil,
                    boundaryDate: nil,
                    photoPicking: SwapMeterCard.PhotoPicking(isProcessing: false, isDisabled: false, remove: nil, onPhoto: { _ in }, onLoadFailed: { _ in })
                ) {}
            )
            .padding(.vertical, 4)
        }
    }
    .environment(\.locale, Locale(identifier: "de_DE"))
    .task {
        @Dependency(PhotoLibraryClient.self) var photoLibrary
        guard let asset = try? await photoLibrary.assets(since: nil).first else { return }
        photo = try? await photoLibrary.image(asset.localIdentifier, 900)
    }
}

/// A photo opened from the sheet, to pinch and pan.
struct ZoomedPhoto: Identifiable {
    let id: String
    let photo: MeterSwapFeature.Photo
}

/// A photo filling the screen, zoomed onto its value, with Done to close it.
struct ZoomedPhotoView: View {
    let zoomed: ZoomedPhoto
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZoomableImage(data: zoomed.photo.data, focus: zoomed.photo.focus)
                .ignoresSafeArea(edges: .bottom)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { dismiss() } label: { Text("Done", bundle: .module) }
                    }
                }
        }
    }
}
