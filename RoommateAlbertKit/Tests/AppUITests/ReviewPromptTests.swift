@testable import AppUI
import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import Models
import Testing
import TestSupport

extension AppUISuite {
    @MainActor
    @Suite struct ReviewPromptTests {
        @Test(arguments: [("2.0.1", "2.0"), ("2.1", "2.1"), ("3", "3.0"), ("", "")])
        func aVersionReducesToItsMajorAndMinor(version: String, expected: String) {
            #expect(ReviewPrompt.majorMinor(of: version) == expected)
        }

        @Test func theFifthEntryAsksOncePerMajorMinorVersion() async {
            let requests = LockIsolated(0)
            let version = LockIsolated("2.0.1")
            await withDependencies {
                $0[AppReviewClient.self].appVersion = { version.value }
                $0[AppReviewClient.self].requestReview = { requests.withValue { $0 += 1 }; return true }
            } operation: {
                @Shared(.reviewRequestedVersion) var requested
                for _ in 1...4 { await ReviewPrompt.readingsEntered() }
                #expect(requests.value == 0)
                await ReviewPrompt.readingsEntered()
                #expect(requests.value == 1)
                #expect(requested == "2.0")
                await ReviewPrompt.readingsEntered()
                #expect(requests.value == 1)
                version.setValue("2.0.2")
                await ReviewPrompt.readingsEntered()
                #expect(requests.value == 1)
                version.setValue("2.1.0")
                await ReviewPrompt.readingsEntered()
                #expect(requests.value == 2)
                #expect(requested == "2.1")
            }
        }

        @Test func withoutAForegroundSceneTheNextEntryAsksAgain() async {
            let answers = LockIsolated([false, true])
            let requests = LockIsolated(0)
            await withDependencies {
                $0[AppReviewClient.self].appVersion = { "2.0.0" }
                $0[AppReviewClient.self].requestReview = {
                    requests.withValue { $0 += 1 }
                    return answers.withValue { $0.removeFirst() }
                }
            } operation: {
                @Shared(.enteredReadings) var entered
                @Shared(.reviewRequestedVersion) var requested
                $entered.withLock { $0 = 4 }
                await ReviewPrompt.readingsEntered()
                #expect(requested == nil)
                await ReviewPrompt.readingsEntered()
                #expect(requested == "2.0")
                #expect(requests.value == 2)
            }
        }

        @Test func twoEntriesSavedTogetherAskOnce() async {
            let requests = LockIsolated(0)
            await withDependencies {
                $0[AppReviewClient.self].appVersion = { "2.0.0" }
                $0[AppReviewClient.self].requestReview = { requests.withValue { $0 += 1 }; return true }
            } operation: {
                @Shared(.enteredReadings) var entered
                $entered.withLock { $0 = 4 }
                async let first: Void = ReviewPrompt.readingsEntered()
                async let second: Void = ReviewPrompt.readingsEntered()
                _ = await (first, second)
                #expect(requests.value == 1)
                #expect(entered == 6)
            }
        }

        @Test func theFifthConfirmationInTheReviewAsksForAReview() async throws {
            let requests = LockIsolated(0)
            @Shared(.enteredReadings) var entered
            $entered.withLock { $0 = 4 }
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[AppReviewClient.self].appVersion = { "2.0.1" }
                $0[AppReviewClient.self].requestReview = { requests.withValue { $0 += 1 }; return true }
                $0[PhotoLibraryClient.self].authorizationStatus = { .authorized }
                $0[PhotoLibraryClient.self].localIdentifier = { "local/\($0)" }
                $0[PhotoLibraryClient.self].image = { _, _ in Data([9]) }
                $0[MeterRecognizer.self].featurePrint = { _ in FeaturePrint(data: Data([7]), revision: 2) }
            }
            await store.send(.confirmButtonTapped(UUID(-1))) {
                $0.confirming = [UUID(-1)]
            }
            await store.finish()
            #expect(requests.value == 1)
            #expect(entered == 5)
        }
    }
}
