# Release checks and Xcode Cloud

## Release app check

`xcodebuild -project App/RoommateAlbert.xcodeproj -scheme RoommateAlbert -configuration Release -destination 'generic/platform=iOS Simulator' -derivedDataPath <dir> CODE_SIGNING_ALLOWED=NO build`; in `<dir>/Build/Products/Release-iphonesimulator/RoommateAlbert.app`, `nm RoommateAlbert | grep -c InspectorKit` prints 0, and `nm -u RoommateAlbert | grep 8StoreKit | xcrun swift-demangle --simplified` lists only `AppStore.requestReview(in:)`, `AppStore.Environment`, `VerificationResult` and `AppTransaction` (the last two from `BuildEnvironment`, Release only); a `Product` or a `Transaction.` without the App prefix means purchase code is back (mangled names hide `Product.products` from a plain grep), `Info.plist` has no `NSBonjourServices`, there is no `RoommateAlbertKit_RecognitionDemo.bundle`, and `plutil -extract NSPrivacyAccessedAPITypes xml1 -o - <app>/PrivacyInfo.xcprivacy` lists `NSPrivacyAccessedAPICategoryFileTimestamp` with `C617.1` and `3B52.1` and `NSPrivacyAccessedAPICategoryUserDefaults` with `CA92.1`; the app carries no `electricity.jpg`/`water.jpg`.

## Xcode Cloud

Xcode Cloud has two workflows, both on `App/RoommateAlbert.xcodeproj`, scheme `RoommateAlbert`, clean builds, auto-cancel on a newer push:

- `develop`: every push to `develop` archives for internal TestFlight only (`INTERNAL_ONLY`), without tests.
- `release`: every push to a `release/*` branch runs the scheme's test action on the recommended iPhones with iOS 27.0, then archives as `APP_STORE_ELIGIBLE`. A failing test stops the archive; build 88 stopped that way. The tests it runs are the ones the scheme's test action lists, so a test target missing there is not run.

Both workflows are locked for editing in App Store Connect; `asc xcode-cloud workflows --app 1617545224` prints them. `App/ci_scripts/ci_post_clone.sh` writes the macro fingerprints from `RoommateAlbertKit/Package.resolved` into `macros.json`; without them build 77 failed on the packages' macros. A new macro package gets its `packageIdentity targetName` line in that script. `App/ci_scripts/ci_post_xcodebuild.sh` puts the last ten commit subjects into TestFlight's "What to Test".

## `Package.resolved` history

Xcode Cloud resolves with automatic resolution disabled and rejected the file without the pin (build 76, 2026-09-27). On 2026-10-18, Xcode 27.1's `xcodebuild -resolvePackageDependencies` wrote the file without the `inspector` pin; `xcodebuild … -disableAutomaticPackageResolution build` passes only with the file left unchanged, which is the check Xcode Cloud makes. The rule that follows from it is in `CLAUDE.md`.
