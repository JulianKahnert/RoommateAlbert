import Foundation
import Logging
import Models
import Testing

@Suite struct ErrorLogMetadataTests {
    private enum Failure: Error {
        case unknown
    }

    @Test func namesTheTypeThatPrintsAsOneWord() {
        let metadata = Logger.Metadata.details(of: Failure.unknown)

        #expect(metadata["description"] == "unknown")
        #expect(metadata["errorType"]?.description.hasSuffix("Failure") == true)
    }

    @Test func carriesDomainAndCode() {
        let metadata = Logger.Metadata.details(of: NSError(domain: "StoreKit.StoreKitError", code: 4))

        #expect(metadata["errorDomain"] == "StoreKit.StoreKitError")
        #expect(metadata["errorCode"] == "4")
    }

    @Test func carriesTheUnderlyingError() {
        let underlying = NSError(domain: "ASDErrorDomain", code: 500, userInfo: [NSLocalizedDescriptionKey: "No connection"])
        let metadata = Logger.Metadata.details(of: NSError(domain: "StoreKit.StoreKitError", code: 1, userInfo: [NSUnderlyingErrorKey: underlying]))

        #expect(metadata["underlyingDomain"] == "ASDErrorDomain")
        #expect(metadata["underlyingCode"] == "500")
        #expect(metadata["underlyingDescription"] == "No connection")
    }

    @Test func leavesOutTheUnderlyingErrorWithoutOne() {
        #expect(Logger.Metadata.details(of: Failure.unknown)["underlyingDomain"] == nil)
    }
}
