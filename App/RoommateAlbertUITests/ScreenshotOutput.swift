import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// `-AppleLanguages`/`-AppleLocale`, and the output folder each shot's PNG lands in. The same
/// locale picks the fixture language and the folder, so the two cannot disagree.
enum ScreenshotLocale: CaseIterable {
    case deDE
    case enUS

    var launchArguments: [String] {
        switch self {
        case .deDE: ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        case .enUS: ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        }
    }

    var folderName: String {
        switch self {
        case .deDE: "de-DE"
        case .enUS: "en-US"
        }
    }
}

/// The store's exact pixel size per device family (Apple's App Store Connect specifications).
enum ScreenshotDevice {
    case iphone
    case ipad

    static var current: Self {
        UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
    }

    var storeSize: CGSize {
        switch self {
        case .iphone: CGSize(width: 1260, height: 2736)
        case .ipad: CGSize(width: 2752, height: 2064)
        }
    }

    var folderName: String {
        switch self {
        case .iphone: "iphone"
        case .ipad: "ipad"
        }
    }
}

extension XCUIApplication {
    /// Polls for `text` as a substring of a label or a value anywhere in the hierarchy. Contains
    /// rather than exact, because SwiftUI renders some ready text combined with something a
    /// capture cannot predict up front (a formatted number's unit, a month header's year).
    func waitForVisibleText(_ text: String, timeout: TimeInterval = 10) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        return descendants(matching: .any).matching(predicate).firstMatch.waitForExistence(timeout: timeout)
    }
}

enum ScreenshotError: Error {
    case wrongCaptureSize(got: CGSize, expected: CGSize)
    case wrongOutput(width: Int, height: Int, hasAlpha: Bool)
    case renderingFailed
}

enum ScreenshotOutput {
    /// Writes an upload-ready PNG: gates the capture's size against `device.storeSize` (its axes
    /// may be swapped — an iPad capture always comes back portrait), drops the alpha channel,
    /// turns a swapped capture upright by an exact quarter turn, and re-reads the file to prove
    /// size and opacity. Never resamples: a store screenshot is never softened.
    static func write(_ screenshot: XCUIScreenshot, case screenshotCase: String, locale: ScreenshotLocale, device: ScreenshotDevice) throws {
        guard let cgImage = screenshot.image.cgImage else {
            throw ScreenshotError.renderingFailed
        }
        let storeSize = device.storeSize
        let capturedSize = CGSize(width: cgImage.width, height: cgImage.height)
        let swapped = CGSize(width: storeSize.height, height: storeSize.width)
        guard capturedSize == storeSize || capturedSize == swapped else {
            throw ScreenshotError.wrongCaptureSize(got: capturedSize, expected: storeSize)
        }

        let rendered = try render(cgImage, storeSize: storeSize, rotate: capturedSize == swapped)
        let directory = outputDirectory(locale: locale, device: device)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "\(screenshotCase).png")
        try write(rendered, to: url)
        try verify(url, storeSize: storeSize)
    }

    private static func render(_ cgImage: CGImage, storeSize: CGSize, rotate: Bool) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let context = CGContext(
                data: nil,
                width: Int(storeSize.width),
                height: Int(storeSize.height),
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        else {
            throw ScreenshotError.renderingFailed
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: storeSize))
        if rotate {
            context.translateBy(x: storeSize.width, y: 0)
            context.rotate(by: .pi / 2)
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: storeSize.height, height: storeSize.width))
        } else {
            context.draw(cgImage, in: CGRect(origin: .zero, size: storeSize))
        }
        guard let image = context.makeImage() else {
            throw ScreenshotError.renderingFailed
        }
        return image
    }

    private static func write(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ScreenshotError.renderingFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ScreenshotError.renderingFailed
        }
    }

    private static func verify(_ url: URL, storeSize: CGSize) throws {
        guard
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw ScreenshotError.renderingFailed
        }
        let hasAlpha: Bool
        switch image.alphaInfo {
        case .none, .noneSkipLast, .noneSkipFirst: hasAlpha = false
        default: hasAlpha = true
        }
        guard image.width == Int(storeSize.width), image.height == Int(storeSize.height), !hasAlpha else {
            throw ScreenshotError.wrongOutput(width: image.width, height: image.height, hasAlpha: hasAlpha)
        }
    }

    /// The repository root, derived from this file's own path, so a plain test run lands the
    /// output correctly from any checkout: `App/RoommateAlbertUITests/` is two levels below it.
    private static func outputDirectory(locale: ScreenshotLocale, device: ScreenshotDevice) -> URL {
        let repoRoot = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return repoRoot
            .appending(path: "assets/screenshots", directoryHint: .isDirectory)
            .appending(path: locale.folderName, directoryHint: .isDirectory)
            .appending(path: device.folderName, directoryHint: .isDirectory)
    }
}
