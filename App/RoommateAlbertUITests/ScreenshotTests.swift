import XCTest

/// One `testCapture…` per shot in `ScreenshotCase`, each looping both locales. `scripts/screenshots.sh`
/// runs this target's `Screenshots` scheme on the iPhone Air and iPad Pro 13-inch (M5) simulators.
final class ScreenshotTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = ScreenshotDevice.current == .ipad ? .landscapeLeft : .portrait
    }

    func testCaptureInbox() throws {
        // The meter name is visible as soon as the candidate row's data resolves, before its photo
        // has loaded — and the photo view is `.accessibilityHidden`, so nothing in it can be waited
        // on directly. The settle delay covers the (fast, local-disk) gap between the two.
        try capture("01-inbox", readyText: (deDE: "Strom", enUS: "Electricity"), settleDelay: 1)
    }

    func testCaptureSuggestion() throws {
        // Not the formatted value: it is already on the inbox card behind the sheet, so waiting on
        // it can pass before the sheet opens. "Taken" is a row label the sheet alone shows.
        try capture("02-suggestion", readyText: (deDE: "Aufgenommen", enUS: "Taken"))
    }

    func testCaptureStatistics() throws {
        try capture("03-statistics", readyText: (deDE: "Januar", enUS: "January"))
    }

    func testCaptureMeter() throws {
        try capture("04-meter", readyText: (deDE: "W-20231187", enUS: "W-20231187"))
    }

    func testCaptureImport() throws {
        // Not the nav title: a large title is not reliably exposed to `descendants(matching: .any)`.
        try capture("05-import", readyText: (deDE: "Datei oder Ordner wählen", enUS: "Choose File or Folder"))
    }

    private func capture(_ screenshotCase: String, readyText: (deDE: String, enUS: String), settleDelay: TimeInterval = 0) throws {
        for locale in ScreenshotLocale.allCases {
            let app = XCUIApplication()
            app.launchArguments = ["-screenshotCase", screenshotCase, "-screenshotPhotos", Self.photosPath] + locale.launchArguments
            app.launch()

            let text = locale == .deDE ? readyText.deDE : readyText.enUS
            XCTAssertTrue(app.waitForVisibleText(text), "\(screenshotCase) (\(locale)) never showed \"\(text)\"")
            if settleDelay > 0 {
                Thread.sleep(forTimeInterval: settleDelay)
            }
            // Focus comes back last: the wait above hands it to the test runner.
            app.activate()

            try ScreenshotOutput.write(XCUIScreen.main.screenshot(), case: screenshotCase, locale: locale, device: .current)
            app.terminate()
        }
    }

    /// `Photos/` next to this file; the app reads it directly on the simulator.
    private static let photosPath: String =
        URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Photos").path(percentEncoded: false)
}
