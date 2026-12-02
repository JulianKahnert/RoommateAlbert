#if os(iOS)
    @testable import AppUI
    import Dependencies
    import DependenciesTestSupport
    import Foundation
    import LegacyImport
    import RecognitionDemo
    import SnapshotTesting
    import SwiftUI
    import Testing

    // Recorded on Xcode 27.0, iPhone 17 simulator, iOS 27.0. A different triple renders
    // differently: re-record deliberately, in one commit.
    /// Every snapshot suite extends this one: the preview catalog, a fixed clock and UTC, so a
    /// reference never depends on the simulator's time zone or today's date.
    @Suite(
        .dependencies {
            try $0.bootstrapPreviewCatalog()
            $0.calendar = .snapshotCalendar
            $0.date.now = Date(timeIntervalSince1970: 1_752_138_000)
            $0.locale = Locale(identifier: "en_US")
            $0.timeZone = .gmt
            $0.uuid = .incrementing
            // `AppFeature.task` records the end of every sync; the screens show no sync in progress.
            $0[CloudSyncClient.self].isSynchronizing = { .finished }
            // The introduction looks for the previous version's data at launch; a simulator has none.
            $0[LegacyImporter.self].previousVersionData = { PreviousVersionData() }
            $0[LegacyImporter.self].previousVersionHasReadings = { false }
        },
        .snapshots(record: .missing)
    )
    struct SnapshotSuite {}

    extension Calendar {
        static let snapshotCalendar: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            return calendar
        }()
    }

    /// Renders `view` full screen on an iPhone in `locale` and UTC, and compares it with the reference.
    @MainActor
    func assertScreen(
        _ view: some View,
        locale: String = "en_US",
        height: CGFloat? = nil,
        fileID: StaticString = #fileID,
        file filePath: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line,
        column: UInt = #column
    ) {
        let screen = view
            .environment(\.locale, Locale(identifier: locale))
            .environment(\.timeZone, .gmt)
            .environment(\.calendar, .snapshotCalendar)
            .environment(\.hasCamera, true)
        var config = ViewImageConfig.iPhone13
        if let height, let size = config.size {
            config.size = CGSize(width: size.width, height: height)
        }
        assertSnapshot(
            of: UIHostingController(rootView: screen),
            as: .image(on: config, perceptualPrecision: 0.98),
            fileID: fileID,
            file: filePath,
            testName: testName,
            line: line,
            column: column
        )
    }
#endif
