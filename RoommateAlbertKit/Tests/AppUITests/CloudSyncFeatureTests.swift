@testable import AppUI
import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import Models
import Testing
import TestSupport

extension AppUISuite {
    @MainActor
    @Suite struct CloudSyncFeatureTests {
        struct SyncFailed: Error, LocalizedError {
            var errorDescription: String? { "iCloud is down" }
        }

        private var checkedNow: CloudSyncFeature.State.Checked {
            .init(records: [], at: .utc(2025, 7, 10, hour: 9))
        }

        private func enableSync() {
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = true }
        }

        @Test func syncIsOnUntilTheUserTurnsItOff() {
            #expect(CloudSyncFeature.State().isEnabled)
        }

        @Test func withoutAnEngineTheSwitchShowsOffAndCannotBeTurned() {
            var state = CloudSyncFeature.State()
            state.accountStatus = .syncUnavailable
            #expect(!state.showsSyncOn)
            #expect(!state.canToggle)
        }

        @Test(.timeLimit(.minutes(1)))
        func theEndOfEachExchangeWithICloudIsRecordedAsTheLastSync() async throws {
            let synchronizing = AsyncStream.makeStream(of: Bool.self)
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .denied }
                $0[CloudSyncClient.self].isSynchronizing = { synchronizing.stream }
                $0.date = .constant(.utc(2026, 10, 5, hour: 9, minute: 12))
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            @Shared(.lastCloudSyncAt) var lastCloudSyncAt

            let task = await store.send(.task)
            // The current value first: not synchronizing yet is no exchange that ended.
            synchronizing.continuation.yield(false)
            synchronizing.continuation.yield(true)
            await Task.yield()
            #expect(lastCloudSyncAt == nil)
            synchronizing.continuation.yield(false)
            synchronizing.continuation.finish()
            for await value in $lastCloudSyncAt.publisher.values where value != nil {
                break
            }

            #expect(lastCloudSyncAt == .utc(2026, 10, 5, hour: 9, minute: 12))
            #expect(CloudSyncFeature.State().lastSyncedAt == .utc(2026, 10, 5, hour: 9, minute: 12))
            await task.cancel()
        }

        @Test func theScreenReadsTheAccountAndFollowsTheEngine() async {
            enableSync()
            let synchronizing = AsyncStream.makeStream(of: Bool.self)
            let store = TestStore(initialState: CloudSyncFeature.State()) {
                CloudSyncFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].accountStatus = { .available }
                $0[CloudSyncClient.self].accountChanges = { .finished }
                $0[CloudSyncClient.self].isSynchronizing = { synchronizing.stream }
            }

            let task = await store.send(.task)
            await store.receive(\.accountStatusLoaded.success) {
                $0.accountStatus = .available
            }
            await store.receive(\.refreshStatus) { $0.cloudCheck = .checking(previous: nil) }
            await store.receive(\.localRecordsLoaded.success) { $0.localRecords = [] }
            await store.receive(\.cloudRecordsLoaded.success) { $0.cloudCheck = .checked(checkedNow) }
            synchronizing.continuation.yield(true)
            await store.receive(\.synchronizingChanged) {
                $0.isSynchronizing = true
            }
            synchronizing.continuation.yield(false)
            await store.receive(\.synchronizingChanged) {
                $0.isSynchronizing = false
            }
            await store.receive(\.refreshStatus) { $0.cloudCheck = .checking(previous: checkedNow) }
            await store.receive(\.localRecordsLoaded.success)
            await store.receive(\.cloudRecordsLoaded.success) { $0.cloudCheck = .checked(checkedNow) }
            synchronizing.continuation.finish()
            await task.cancel()
        }

        @Test func anAccountChangeReadsTheStatusAgain() async {
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = false }
            let accountChanges = AsyncStream.makeStream(of: Void.self)
            let status = LockIsolated(CloudAccountStatus.available)
            let store = TestStore(initialState: CloudSyncFeature.State()) {
                CloudSyncFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].accountStatus = { status.value }
                $0[CloudSyncClient.self].accountChanges = { accountChanges.stream }
                $0[CloudSyncClient.self].isSynchronizing = { .finished }
            }

            let task = await store.send(.task)
            await store.receive(\.accountStatusLoaded.success) {
                $0.accountStatus = .available
            }
            await store.receive(\.refreshStatus)
            await store.receive(\.localRecordsLoaded.success) { $0.localRecords = [] }
            status.setValue(.noAccount)
            accountChanges.continuation.yield()
            await store.receive(\.accountStatusLoaded.success) {
                $0.accountStatus = .noAccount
            }
            await store.receive(\.refreshStatus)
            await store.receive(\.localRecordsLoaded.success)
            #expect(!store.state.canToggle)
            accountChanges.continuation.finish()
            await task.cancel()
        }

        @Test func anUnreadableAccountCannotBeDetermined() async {
            let store = TestStore(initialState: CloudSyncFeature.State()) {
                CloudSyncFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].accountStatus = { throw SyncFailed() }
                $0[CloudSyncClient.self].accountChanges = { .finished }
                $0[CloudSyncClient.self].isSynchronizing = { .finished }
            }

            await store.send(.task)
            await store.receive(\.accountStatusLoaded.failure) {
                $0.accountStatus = .couldNotDetermine
            }
        }

        @Test func turningSyncOnStartsTheEngine() async {
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = false }
            let started = LockIsolated(0)
            var state = CloudSyncFeature.State()
            state.accountStatus = .available
            let store = TestStore(initialState: state) {
                CloudSyncFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].start = { started.withValue { $0 += 1 } }
            }

            await store.send(.syncToggled(true)) {
                $0.$isEnabled.withLock { $0 = true }
                $0.isStarting = true
            }
            // Off again midway would hand the pending changes to no engine; the switch waits.
            #expect(!store.state.canToggle)
            await store.receive(\.started) {
                $0.isStarting = false
            }
            await store.receive(\.refreshStatus) { $0.cloudCheck = .checking(previous: nil) }
            await store.receive(\.localRecordsLoaded.success) { $0.localRecords = [] }
            await store.receive(\.cloudRecordsLoaded.success) { $0.cloudCheck = .checked(checkedNow) }
            #expect(started.value == 1)
            #expect(store.state.canToggle)
        }

        @Test func aFailedStartTurnsTheSwitchOffAgain() async {
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = false }
            var state = CloudSyncFeature.State()
            state.accountStatus = .available
            let store = TestStore(initialState: state) {
                CloudSyncFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].start = { throw SyncFailed() }
            }

            await store.send(.syncToggled(true)) {
                $0.$isEnabled.withLock { $0 = true }
                $0.isStarting = true
            }
            await store.receive(\.startFailed) {
                $0.isStarting = false
                $0.$isEnabled.withLock { $0 = false }
                $0.alert = .syncStartFailed(SyncFailed())
            }
        }

        @Test func turningSyncOffStopsTheEngine() async {
            let stopped = LockIsolated(0)
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = true }
            var state = CloudSyncFeature.State()
            state.accountStatus = .available
            let store = TestStore(initialState: state) {
                CloudSyncFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].stop = { stopped.withValue { $0 += 1 } }
            }

            await store.send(.syncToggled(false)) {
                $0.$isEnabled.withLock { $0 = false }
            }
            await store.receive(\.refreshStatus)
            await store.receive(\.localRecordsLoaded.success) { $0.localRecords = [] }
            #expect(stopped.value == 1)
        }

        @Test func withoutAnAccountTheSwitchStaysOff() async {
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = false }
            var state = CloudSyncFeature.State()
            state.accountStatus = .noAccount
            let store = TestStore(initialState: state) {
                CloudSyncFeature()
            }

            await store.send(.syncToggled(true))
            #expect(!store.state.isEnabled)
        }

        @Test func syncNowWaitsForTheEngine() async {
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = true }
            var state = CloudSyncFeature.State()
            state.accountStatus = .available
            let store = TestStore(initialState: state) {
                CloudSyncFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].syncNow = {}
            }

            await store.send(.syncNowButtonTapped) {
                $0.isSyncingNow = true
            }
            await store.receive(\.syncNowFinished) {
                $0.isSyncingNow = false
            }
            await store.receive(\.refreshStatus) { $0.cloudCheck = .checking(previous: nil) }
            await store.receive(\.localRecordsLoaded.success) { $0.localRecords = [] }
            await store.receive(\.cloudRecordsLoaded.success) { $0.cloudCheck = .checked(checkedNow) }
        }

        @Test func aFailedSyncNowShowsTheError() async {
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = true }
            var state = CloudSyncFeature.State()
            state.accountStatus = .available
            let store = TestStore(initialState: state) {
                CloudSyncFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].syncNow = { throw SyncFailed() }
            }

            await store.send(.syncNowButtonTapped) {
                $0.isSyncingNow = true
            }
            await store.receive(\.syncNowFailed) {
                $0.isSyncingNow = false
                $0.alert = .syncFailed(SyncFailed())
            }
        }

        @Test func syncNowDoesNothingWhileSyncIsOff() async {
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = false }
            var state = CloudSyncFeature.State()
            state.accountStatus = .available
            let store = TestStore(initialState: state) {
                CloudSyncFeature()
            }

            await store.send(.syncNowButtonTapped)
        }

        @Test func syncNowDoesNothingWithoutAnAccount() async {
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = true }
            var state = CloudSyncFeature.State()
            state.accountStatus = .noAccount
            let store = TestStore(initialState: state) {
                CloudSyncFeature()
            }

            await store.send(.syncNowButtonTapped)
        }

        // MARK: - Data section

        private func record(_ table: String, _ id: String, pending: Bool = false) -> LocalSyncRecord {
            LocalSyncRecord(table: table, id: id, isOnDevice: true, isPendingUpload: pending, confirmedChangeTag: pending ? nil : "a")
        }

        private func available() -> CloudSyncFeature.State {
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = true }
            var state = CloudSyncFeature.State()
            state.accountStatus = .available
            return state
        }

        @Test func theTaskLoadsLocalRecordsBeforeTheCloudAnswers() async {
            let cloud = AsyncStream.makeStream(of: [CloudSyncRecord].self)
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = true }
            let local = [record("meters", "1")]
            let store = TestStore(initialState: CloudSyncFeature.State()) {
                CloudSyncFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].accountStatus = { .available }
                $0[CloudSyncClient.self].accountChanges = { .finished }
                $0[CloudSyncClient.self].isSynchronizing = { .finished }
                $0[CloudSyncClient.self].localRecords = { local }
                $0[CloudSyncClient.self].cloudRecords = { await cloud.stream.first { _ in true } ?? [] }
                $0.date.now = .utc(2026, 10, 7, hour: 9)
            }

            await store.send(.task)
            await store.receive(\.accountStatusLoaded.success) { $0.accountStatus = .available }
            await store.receive(\.refreshStatus) { $0.cloudCheck = .checking(previous: nil) }
            await store.receive(\.localRecordsLoaded.success) { $0.localRecords = local }
            // The local numbers show while the cloud check is still out.
            #expect(store.state.rows.first { $0.category == .meters }?.onDevice == 1)
            #expect(store.state.rows.first { $0.category == .meters }?.inCloud == nil)

            cloud.continuation.yield([CloudSyncRecord(table: "meters", id: "1", changeTag: "a")])
            await store.receive(\.cloudRecordsLoaded.success) {
                $0.cloudCheck = .checked(.init(records: [CloudSyncRecord(table: "meters", id: "1", changeTag: "a")], at: .utc(2026, 10, 7, hour: 9)))
            }
            #expect(store.state.status == .everythingInCloud)
            cloud.continuation.finish()
        }

        @Test func withSyncOffTheCloudIsNotChecked() async {
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = false }
            var state = CloudSyncFeature.State()
            state.accountStatus = .available
            let store = TestStore(initialState: state) {
                CloudSyncFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].localRecords = { [] }
                $0[CloudSyncClient.self].cloudRecords = { Issue.record("The cloud was checked"); return [] }
            }

            await store.send(.refreshStatus)
            await store.receive(\.localRecordsLoaded.success) { $0.localRecords = [] }
            #expect(store.state.cloudCheck == .notChecked)
            #expect(store.state.rows.allSatisfy { $0.inCloud == nil })
        }

        @Test func theEndOfAnExchangeChecksAgain() async {
            let synchronizing = AsyncStream.makeStream(of: Bool.self)
            let store = TestStore(initialState: available()) {
                CloudSyncFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].accountStatus = { .available }
                $0[CloudSyncClient.self].accountChanges = { .finished }
                $0[CloudSyncClient.self].isSynchronizing = { synchronizing.stream }
                $0[CloudSyncClient.self].localRecords = { [] }
                $0[CloudSyncClient.self].cloudRecords = { [] }
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            let task = await store.send(.task)
            await store.skipReceivedActions()
            synchronizing.continuation.yield(true)
            await store.receive(\.synchronizingChanged)
            synchronizing.continuation.yield(false)
            await store.receive(\.synchronizingChanged)
            await store.receive(\.refreshStatus)
            await store.receive(\.cloudRecordsLoaded.success)
            synchronizing.continuation.finish()
            await task.cancel()
        }

        @Test func aFailedCheckKeepsTheLastOne() async {
            struct Offline: Error {}
            let previous = CloudSyncFeature.State.Checked(records: [], at: .utc(2026, 10, 7, hour: 8))
            var state = available()
            state.cloudCheck = .checked(previous)
            let store = TestStore(initialState: state) {
                CloudSyncFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].localRecords = { [] }
                $0[CloudSyncClient.self].cloudRecords = { throw Offline() }
            }

            await store.send(.refreshStatus) { $0.cloudCheck = .checking(previous: previous) }
            await store.receive(\.localRecordsLoaded.success) { $0.localRecords = [] }
            await store.receive(\.cloudRecordsLoaded.failure) { $0.cloudCheck = .failed(previous: previous) }
        }

        @Test func aFailedLocalLoadHidesTheSection() async {
            struct Broken: Error {}
            var state = available()
            state.localRecords = []
            let store = TestStore(initialState: state) {
                CloudSyncFeature()
            }
            await store.send(.localRecordsLoaded(.failure(Broken()))) { $0.localRecords = nil }
        }

        @Test func theStatusFollowsTheCounts() {
            var state = available()
            let checked = CloudSyncFeature.State.Checked(records: [], at: .utc(2026, 10, 7))
            state.localRecords = [record("meters", "1")]
            #expect(state.status == .syncOn)

            state.cloudCheck = .checked(.init(records: [CloudSyncRecord(table: "meters", id: "1", changeTag: "a")], at: checked.at))
            #expect(state.status == .everythingInCloud)

            state.isStarting = true
            #expect(state.status == .syncing)
            state.isStarting = false

            state.localRecords = [record("meters", "1"), record("readings", "2", pending: true), record("readings", "3", pending: true)]
            #expect(state.status == .notInCloud(2))
            state.isSynchronizing = true
            #expect(state.status == .uploading)

            state.localRecords = []
            state.cloudCheck = .checked(.init(records: [CloudSyncRecord(table: "readings", id: "9", changeTag: "a")], at: checked.at))
            #expect(state.status == .downloading)
            state.isSynchronizing = false
            #expect(state.status == .notOnDevice(1))

            state.isSynchronizing = true
            state.cloudCheck = .checked(checked)
            #expect(state.status == .syncing)
        }

        @Test func theStatusDoesNotAssureWithoutLocalRecordsAndKeepsTheLastCheckWhileChecking() {
            var state = available()
            let checked = CloudSyncFeature.State.Checked(records: [], at: .utc(2026, 10, 7))
            state.cloudCheck = .checked(checked)
            #expect(state.localRecords == nil)
            #expect(state.status == .syncOn)

            state.localRecords = []
            #expect(state.status == .everythingInCloud)
            state.cloudCheck = .checking(previous: checked)
            #expect(state.status == .everythingInCloud)
            state.cloudCheck = .checking(previous: nil)
            #expect(state.status == .syncOn)
            state.cloudCheck = .failed(previous: checked)
            #expect(state.status == .syncOn)
        }

        @Test func theStatusKeepsTheAccountTexts() {
            @Shared(.isCloudSyncEnabled) var isEnabled
            $isEnabled.withLock { $0 = true }
            var state = CloudSyncFeature.State()
            #expect(state.status == .checkingAccount)
            state.accountStatus = .noAccount
            #expect(state.status == .noAccount)
            state.accountStatus = .syncUnavailable
            #expect(state.status == .syncUnavailable)
            $isEnabled.withLock { $0 = false }
            state.accountStatus = .available
            #expect(state.status == .off)
        }
    }
}
