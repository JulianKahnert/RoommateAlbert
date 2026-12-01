import AppDiagnostics
import StoreKit
import Testing

@Suite struct BuildEnvironmentTests {
    @Test func namesTheStoreEnvironment() {
        #expect(BuildEnvironment(.production) == .appStore)
        #expect(BuildEnvironment(.sandbox) == .testFlight)
        #expect(BuildEnvironment(.xcode) == .xcode)
    }

    @Test func onlyAppStoreBuildsKeepDebugLinesOutOfTheReport() {
        let levels = [BuildEnvironment.debug, .xcode, .testFlight, .appStore, .unknown].map(\.diagnosticsLevel)
        #expect(levels == [.debug, .debug, .debug, .info, .debug])
    }
}
