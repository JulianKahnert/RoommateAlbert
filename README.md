# RoommateAlbert

An iOS app that turns the meter photos you already take into meter readings. It scans the photo library for pictures of your electricity, gas, water and heat meters, reads the value and the capture time, and proposes a reading that you confirm with one tap. Consumption and charts follow from the confirmed readings, and the costs follow from the tariffs you add to a meter.

Version 2.0.0 is a rewrite. The code of the earlier app, up to release 1.4.4, is not part of this repository.

## Layout

- `RoommateAlbertKit/` holds all logic as a local Swift package, one target per role. It builds for iOS 26 and macOS 26.
- `App/` holds the thin iOS app shell, `RoommateAlbert.xcodeproj`, which is edited in Xcode.

## Build and test

```sh
cd RoommateAlbertKit
swift build
swift test
swift build -c release
git checkout -- Package.resolved
```

The release build catches references to DEBUG-only code, which would break an App Store archive the same way. The committed `Package.resolved` is the app's, with the `inspector` pin that Xcode Cloud needs; `swift build` rewrites it without that pin, and the checkout restores it.

Lint from the repository root, so `.swiftlint.yml` applies:

```sh
swiftlint --strict
```

Build the app for the simulator:

```sh
xcodebuild -project App/RoommateAlbert.xcodeproj -scheme RoommateAlbert \
  -destination 'generic/platform=iOS Simulator' build
```

Run the command-line tool, which shares the pipeline with the app:

```sh
cd RoommateAlbertKit
swift run roommate-albert --help
```

It has three commands: `calibrate` measures the photo matching on labeled photos, `scan` writes suggestions from a folder of photos into a database, and `import` reads a backup, export or store of the old app into a database.

## License

MIT, see [LICENSE](LICENSE).
