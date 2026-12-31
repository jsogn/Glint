import GlintCore
import Foundation
import Translation
import XCTest
import os
@testable import GlintMac

@MainActor
private extension SystemTranslationCoordinator {
    convenience init(
        availabilityProvider:
            @escaping @MainActor () async ->
            SystemTranslationAvailability,
        driverReadyTimeout: Duration = .seconds(2)
    ) {
        self.init(
            direction: .simplifiedChineseToEnglish,
            availabilityProvider: { _ in
                await availabilityProvider()
            },
            driverReadyTimeout: driverReadyTimeout
        )
    }

    func refreshAvailability() async {
        await refreshAvailability(for: currentDirection)
    }

    func prepareLanguagePack() async throws {
        try await prepareLanguagePack(for: currentDirection)
    }

    @discardableResult
    func prepareInstalledSessionIfAvailable() async -> Bool {
        await prepareInstalledSessionIfAvailable(for: currentDirection)
    }

    func translate(_ text: String) async throws -> String {
        try await translate(text, direction: currentDirection)
    }
}

@MainActor
final class SystemTranslationCoordinatorTests: XCTestCase {
    func testAvailabilityUsesConfiguredJapaneseDirection() async {
        let recorded = OSAllocatedUnfairLock<[TranslationDirection]>(
            initialState: []
        )
        let coordinator = SystemTranslationCoordinator(
            direction: .simplifiedChineseToJapanese,
            availabilityProvider: { direction in
                recorded.withLock { $0.append(direction) }
                return .available
            }
        )

        await coordinator.refreshAvailability(
            for: .simplifiedChineseToJapanese
        )

        XCTAssertEqual(
            coordinator.currentDirection,
            .simplifiedChineseToJapanese
        )
        XCTAssertEqual(
            recorded.withLock { $0 },
            [.simplifiedChineseToJapanese]
        )
        XCTAssertEqual(coordinator.availability, .available)
    }

    func testAvailabilityUsesEveryConfiguredTargetDirection() async {
        for target in TranslationTarget.allCases
        where target != .english {
            let direction = TranslationDirection(target: target)
            let recorded = OSAllocatedUnfairLock<[TranslationDirection]>(
                initialState: []
            )
            let coordinator = SystemTranslationCoordinator(
                direction: direction,
                availabilityProvider: { requested in
                    recorded.withLock { $0.append(requested) }
                    return .available
                }
            )

            await coordinator.refreshAvailability(for: direction)

            XCTAssertEqual(coordinator.currentDirection, direction)
            XCTAssertEqual(
                recorded.withLock { $0 },
                [direction]
            )
            XCTAssertEqual(coordinator.availability, .available)
        }
    }

    func testAvailabilityRefreshForDifferentDirectionAdoptsRequest()
        async
    {
        let recorded = OSAllocatedUnfairLock<[TranslationDirection]>(
            initialState: []
        )
        let coordinator = SystemTranslationCoordinator(
            direction: .simplifiedChineseToEnglish,
            availabilityProvider: { direction in
                recorded.withLock { $0.append(direction) }
                return .available
            }
        )

        await coordinator.refreshAvailability(
            for: .simplifiedChineseToJapanese
        )

        XCTAssertEqual(
            coordinator.currentDirection,
            .simplifiedChineseToJapanese
        )
        XCTAssertEqual(
            recorded.withLock { $0 },
            [.simplifiedChineseToJapanese]
        )
        XCTAssertEqual(coordinator.availability, .available)
    }

    func testPreparedConfigurationUsesNewTargetAfterDirectionChange()
        async
    {
        let cases: [(TranslationDirection, TranslationDirection)] = [
            (
                .simplifiedChineseToEnglish,
                .simplifiedChineseToJapanese
            ),
            (
                .simplifiedChineseToJapanese,
                .simplifiedChineseToEnglish
            ),
        ]

        for (initialDirection, changedDirection) in cases {
            let availability = LockedAvailability(.installed)
            let coordinator = SystemTranslationCoordinator(
                direction: initialDirection,
                availabilityProvider: { _ in
                    availability.value
                }
            )
            let initialDriver = FakeSystemTranslationDriver()
            let initialHostTask = Task {
                await coordinator.run(driver: initialDriver)
            }
            await Task.yield()
            let initialPrepared =
                await coordinator
                .prepareInstalledSessionIfAvailable(
                    for: initialDirection
                )
            XCTAssertTrue(initialPrepared)
            XCTAssertEqual(
                coordinator.configuration?.target,
                Locale.Language(
                    identifier: initialDirection.target.rawValue
                )
            )

            await coordinator.setDirection(changedDirection)
            let changedDriver = FakeSystemTranslationDriver()
            let generationBeforeChange =
                coordinator.currentSessionGeneration
            let changedPreparation = Task {
                await coordinator.prepareInstalledSessionIfAvailable(
                    for: changedDirection
                )
            }
            await waitUntil {
                coordinator.currentSessionGeneration
                    != generationBeforeChange
            }
            let changedHostTask = Task {
                await coordinator.run(driver: changedDriver)
            }
            let changedPrepared = await changedPreparation.value

            XCTAssertTrue(changedPrepared)
            XCTAssertEqual(
                coordinator.configuration?.source,
                Locale.Language(
                    identifier: changedDirection.source.rawValue
                )
            )
            XCTAssertEqual(
                coordinator.configuration?.target,
                Locale.Language(
                    identifier: changedDirection.target.rawValue
                )
            )

            coordinator.shutdown()
            await changedHostTask.value
            await initialHostTask.value
        }
    }

    func testTranslationRejectsMismatchedDirection() async throws {
        let availability = LockedAvailability(.installed)
        let driver = FakeSystemTranslationDriver()
        driver.onPrepare = {
            availability.value = .installed
        }
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()
        try await coordinator.prepareLanguagePack()

        do {
            _ = try await coordinator.translate(
                "你好",
                direction: .simplifiedChineseToJapanese
            )
            XCTFail("Mismatched direction must not use the active session")
        } catch let error as SystemTranslationError {
            XCTAssertEqual(error, .sessionUnavailable)
        }

        coordinator.shutdown()
        await hostTask.value
    }

    func testPreparationMarksLanguagePackInstalled() async throws {
        let availability = LockedAvailability(.available)
        let driver = FakeSystemTranslationDriver()
        driver.onPrepare = {
            availability.value = .installed
        }
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()

        await coordinator.refreshAvailability()
        XCTAssertEqual(coordinator.availability, .available)
        try await coordinator.prepareLanguagePack()

        XCTAssertEqual(driver.prepareCalls, 1)
        XCTAssertEqual(coordinator.availability, .installed)
        XCTAssertNotNil(coordinator.configuration)

        coordinator.shutdown()
        await hostTask.value
    }

    func testDeactivateSessionClearsConfigurationAndAllowsReactivation()
        async
    {
        let availability = LockedAvailability(.installed)
        let driver = FakeSystemTranslationDriver()
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()

        let prepared =
            await coordinator
            .prepareInstalledSessionIfAvailable()
        XCTAssertTrue(prepared)
        XCTAssertNotNil(coordinator.configuration)
        let generation = coordinator.currentSessionGeneration

        coordinator.deactivateSession()

        XCTAssertNil(coordinator.configuration)
        XCTAssertGreaterThan(
            coordinator.currentSessionGeneration,
            generation
        )
        await hostTask.value

        let reactivatedDriver = FakeSystemTranslationDriver()
        let reactivatedHostTask = Task {
            await coordinator.run(driver: reactivatedDriver)
        }
        await Task.yield()
        let reactivated =
            await coordinator
            .prepareInstalledSessionIfAvailable()

        XCTAssertTrue(reactivated)
        XCTAssertNotNil(coordinator.configuration)

        coordinator.shutdown()
        await reactivatedHostTask.value
    }

    func testReturnedPromptWithoutInstalledPackPublishesAvailable()
        async throws
    {
        let availability = LockedAvailability(.available)
        let driver = FakeSystemTranslationDriver()
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            },
            driverReadyTimeout: .milliseconds(100)
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()

        try await coordinator.prepareLanguagePack()

        XCTAssertEqual(driver.prepareCalls, 1)
        XCTAssertEqual(coordinator.availability, .available)

        coordinator.shutdown()
        await hostTask.value
    }

    func testAvailabilityRefreshReportsAvailableWhenPackIsNotInstalled()
        async throws
    {
        let availability = LockedAvailability(.available)
        let driver = FakeSystemTranslationDriver()
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()

        try await coordinator.prepareLanguagePack()
        await coordinator.refreshAvailability()

        XCTAssertEqual(driver.prepareCalls, 1)
        XCTAssertEqual(coordinator.availability, .available)

        coordinator.shutdown()
        await hostTask.value
    }

    func testAvailabilityRefreshKeepsMonitoringInstallingPack()
        async throws
    {
        let availability = LockedAvailability(.installing)
        let driver = FakeSystemTranslationDriver()
        driver.prepareError = TestPreparationError.windowClosed
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()

        try? await coordinator.prepareLanguagePack()
        await coordinator.refreshAvailability()
        availability.value = .installed
        await waitUntil(timeout: .seconds(2)) {
            coordinator.availability == .installed
        }

        XCTAssertEqual(coordinator.availability, .installed)

        coordinator.shutdown()
        await hostTask.value
    }

    func testSuccessfulPromptObservationFindsBackgroundInstall()
        async throws
    {
        let availability = LockedAvailability(.available)
        let driver = FakeSystemTranslationDriver()
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()

        try await coordinator.prepareLanguagePack()
        XCTAssertEqual(coordinator.availability, .available)
        availability.value = .installed
        await waitUntil(timeout: .seconds(2)) {
            coordinator.availability == .installed
        }

        XCTAssertEqual(coordinator.availability, .installed)

        coordinator.shutdown()
        await hostTask.value
    }

    func testInstallingAvailabilityStaysVisibleWhileObservingInstall()
        async throws
    {
        let availability = LockedAvailability(.available)
        let driver = FakeSystemTranslationDriver()
        driver.onPrepare = {
            availability.value = .installing
        }
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()

        try await coordinator.prepareLanguagePack()

        XCTAssertEqual(coordinator.availability, .installing)

        coordinator.shutdown()
        await hostTask.value
    }

    func testSupersededPreparationDoesNotPublishOldDirectionAvailability()
        async throws
    {
        let gate = PrepareGate()
        let driver = FakeSystemTranslationDriver()
        driver.onPrepareStart = {
            gate.markStarted()
        }
        driver.waitForPrepareRelease = {
            await gate.waitForRelease()
        }
        let coordinator = SystemTranslationCoordinator(
            direction: .simplifiedChineseToJapanese,
            availabilityProvider: { _ in
                .available
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()
        await coordinator.refreshAvailability(
            for: .simplifiedChineseToJapanese
        )

        let preparation = Task {
            try await coordinator.prepareLanguagePack(
                for: .simplifiedChineseToJapanese
            )
        }
        await gate.waitUntilStarted()
        await coordinator.setDirection(
            .simplifiedChineseToFrench
        )
        gate.release()
        try await preparation.value

        XCTAssertEqual(
            coordinator.currentDirection,
            .simplifiedChineseToFrench
        )
        XCTAssertNil(coordinator.availability)

        coordinator.shutdown()
        await hostTask.value
    }

    func testNewDirectionPreparationCanStartWhileOldDirectionIsPreparing()
        async throws
    {
        let oldGate = PrepareGate()
        let newGate = PrepareGate()
        let oldDriver = FakeSystemTranslationDriver()
        oldDriver.onPrepareStart = {
            oldGate.markStarted()
        }
        oldDriver.waitForPrepareRelease = {
            await oldGate.waitForRelease()
        }
        let newDriver = FakeSystemTranslationDriver()
        newDriver.onPrepareStart = {
            newGate.markStarted()
        }
        newDriver.waitForPrepareRelease = {
            await newGate.waitForRelease()
        }
        let coordinator = SystemTranslationCoordinator(
            direction: .simplifiedChineseToJapanese,
            availabilityProvider: { _ in
                .available
            }
        )
        let oldHost = Task {
            await coordinator.run(driver: oldDriver)
        }
        await Task.yield()
        let oldPreparation = Task {
            try await coordinator.prepareLanguagePack(
                for: .simplifiedChineseToJapanese
            )
        }
        await oldGate.waitUntilStarted()

        await coordinator.setDirection(
            .simplifiedChineseToFrench
        )
        let newPreparation = Task {
            try await coordinator.prepareLanguagePack(
                for: .simplifiedChineseToFrench
            )
        }
        try await Task.sleep(for: .milliseconds(30))
        let newHost = Task {
            await coordinator.run(driver: newDriver)
        }
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(newDriver.prepareCalls, 1)

        oldGate.release()
        newGate.release()
        try await oldPreparation.value
        try await newPreparation.value

        coordinator.shutdown()
        await oldHost.value
        await newHost.value
    }

    func testSupersededInstalledSessionPreparationReturnsFailure()
        async throws
    {
        let gate = PrepareGate()
        let driver = FakeSystemTranslationDriver()
        driver.onPrepareStart = {
            gate.markStarted()
        }
        driver.waitForPrepareRelease = {
            await gate.waitForRelease()
        }
        let coordinator = SystemTranslationCoordinator(
            direction: .simplifiedChineseToJapanese,
            availabilityProvider: { _ in
                .installed
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()

        let preparation = Task {
            await coordinator.prepareInstalledSessionIfAvailable(
                for: .simplifiedChineseToJapanese
            )
        }
        await gate.waitUntilStarted()
        await coordinator.setDirection(
            .simplifiedChineseToFrench
        )
        gate.release()
        let prepared = await preparation.value

        XCTAssertFalse(prepared)

        coordinator.shutdown()
        await hostTask.value
    }

    func testTranslationsRunSerially() async throws {
        let availability = LockedAvailability(.installed)
        let driver = FakeSystemTranslationDriver(
            translationDelay: .milliseconds(10)
        )
        driver.onPrepare = {
            availability.value = .installed
        }
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()
        await coordinator.refreshAvailability()
        try await coordinator.prepareLanguagePack()

        async let first = coordinator.translate("first")
        async let second = coordinator.translate("second")
        let results = try await [first, second]

        XCTAssertEqual(results, ["EN:first", "EN:second"])
        XCTAssertEqual(driver.maximumConcurrentTranslations, 1)

        coordinator.shutdown()
        await hostTask.value
    }

    func testTranslationWithoutSessionFailsImmediately() async {
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                .available
            }
        )

        do {
            _ = try await coordinator.translate("missing session")
            XCTFail("Missing session must not queue a request")
        } catch let error as SystemTranslationError {
            XCTAssertEqual(error, .sessionUnavailable)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testPreparationFailureIsVisibleInAvailability() async {
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                .available
            },
            driverReadyTimeout: .milliseconds(20)
        )

        do {
            try await coordinator.prepareLanguagePack()
            XCTFail("Preparation should fail")
        } catch let error as SystemTranslationError {
            XCTAssertEqual(
                coordinator.availability,
                .failed(error.localizedDescription)
            )
            XCTAssertEqual(error, .sessionUnavailable)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCancelledPreparationReturnsToAvailable() async {
        let availability = LockedAvailability(.available)
        let driver = FakeSystemTranslationDriver()
        driver.prepareError = CancellationError()
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()

        try? await coordinator.prepareLanguagePack()

        XCTAssertEqual(coordinator.availability, .available)
        coordinator.shutdown()
        await hostTask.value
    }

    @available(macOS 26.0, *)
    func testAppleCancelledPreparationReturnsToAvailable() async {
        let availability = LockedAvailability(.available)
        let driver = FakeSystemTranslationDriver()
        driver.prepareError = TranslationError.alreadyCancelled
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()

        try? await coordinator.prepareLanguagePack()

        XCTAssertEqual(coordinator.availability, .available)
        coordinator.shutdown()
        await hostTask.value
    }

    func testClosingLanguagePackWindowLeavesInstallableState() async {
        let availability = LockedAvailability(.available)
        let driver = FakeSystemTranslationDriver()
        driver.prepareError = TestPreparationError.windowClosed
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()

        do {
            try await coordinator.prepareLanguagePack()
        } catch {
            XCTFail(
                "Closing the system download window must remain installable: \(error)"
            )
        }

        XCTAssertEqual(coordinator.availability, .available)
        coordinator.shutdown()
        await hostTask.value
    }

    func testBackgroundLanguagePackDownloadUpdatesAvailability() async {
        let availability = LockedAvailability(.available)
        let driver = FakeSystemTranslationDriver()
        driver.prepareError = TestPreparationError.windowClosed
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        var observedAvailability: [(TranslationDirection, SystemTranslationAvailability)] = []
        coordinator.onAvailabilityChange = { direction, availability in
            observedAvailability.append((direction, availability))
        }
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()

        try? await coordinator.prepareLanguagePack()
        availability.value = .installed
        await waitUntil(timeout: .seconds(2)) {
            coordinator.availability == .installed
        }

        XCTAssertEqual(coordinator.availability, .installed)
        XCTAssertEqual(
            observedAvailability.last?.0,
            .simplifiedChineseToEnglish
        )
        XCTAssertEqual(observedAvailability.last?.1, .installed)
        coordinator.shutdown()
        await hostTask.value
    }

    func testContinuingLanguagePackInstallUsesFreshSession() async {
        let availability = LockedAvailability(.available)
        let firstDriver = FakeSystemTranslationDriver()
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let firstHostTask = Task {
            await coordinator.run(driver: firstDriver)
        }
        await Task.yield()
        try? await coordinator.prepareLanguagePack()
        XCTAssertEqual(firstDriver.prepareCalls, 1)
        XCTAssertEqual(coordinator.availability, .available)
        let firstSessionGeneration =
            coordinator.currentSessionGeneration

        let secondDriver = FakeSystemTranslationDriver()
        secondDriver.onPrepare = {
            availability.value = .installed
        }
        let retryTask = Task {
            try await coordinator.prepareLanguagePack()
        }
        await waitUntil(timeout: .seconds(1)) {
            coordinator.currentSessionGeneration
                != firstSessionGeneration
        }
        var secondHostTask: Task<Void, Never>?
        if coordinator.currentSessionGeneration
            != firstSessionGeneration
        {
            secondHostTask = Task {
                await coordinator.run(driver: secondDriver)
            }
        }

        _ = await retryTask.result
        await waitUntil {
            coordinator.availability == .installed
        }

        XCTAssertEqual(secondDriver.prepareCalls, 1)
        XCTAssertEqual(coordinator.availability, .installed)
        coordinator.shutdown()
        await secondHostTask?.value
        await firstHostTask.value
    }

    func testCancelledAvailabilityPollCannotOverwriteInstallAttempt() async {
        let availability = GatedAvailabilityProvider(
            value: .available,
            gatedCall: 3
        )
        let driver = FakeSystemTranslationDriver()
        driver.prepareError = TestPreparationError.windowClosed
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                await availability.next()
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()
        try? await coordinator.prepareLanguagePack()

        await waitUntil(timeout: .seconds(2)) {
            availability.callCount == 3
        }
        let retryTask = Task {
            try await coordinator.prepareLanguagePack()
        }
        await waitUntil {
            coordinator.availability == .installing
        }
        availability.releaseGatedCall()
        try? await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(coordinator.availability, .installing)
        coordinator.shutdown()
        _ = await retryTask.result
        await hostTask.value
    }

    func testInstalledSessionPreparationTimesOutWithoutHost() async {
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                .installed
            },
            driverReadyTimeout: .milliseconds(20)
        )

        let isReady =
            await coordinator.prepareInstalledSessionIfAvailable()

        XCTAssertFalse(isReady)
        XCTAssertEqual(coordinator.availability, .installed)
    }

    func testLateHostNotifiesDriverReady() async {
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                .installed
            },
            driverReadyTimeout: .milliseconds(20)
        )
        let readyDirections = OSAllocatedUnfairLock<
            [TranslationDirection]
        >(initialState: [])
        coordinator.onDriverReady = { direction in
            readyDirections.withLock { $0.append(direction) }
        }

        let isReady =
            await coordinator.prepareInstalledSessionIfAvailable()
        XCTAssertFalse(isReady)

        let hostTask = Task {
            await coordinator.run(
                driver: FakeSystemTranslationDriver()
            )
        }
        await waitUntil {
            !readyDirections.withLock { $0.isEmpty }
        }
        XCTAssertEqual(
            readyDirections.withLock { $0 },
            [.simplifiedChineseToEnglish]
        )

        coordinator.shutdown()
        await hostTask.value
    }

    func testInstalledSessionPreparationWaitsForLateHost() async {
        let availability = LockedAvailability(.installed)
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            },
            driverReadyTimeout: .milliseconds(100)
        )
        let hostTask = Task {
            try? await Task.sleep(for: .milliseconds(10))
            await coordinator.run(
                driver: FakeSystemTranslationDriver()
            )
        }

        let isReady =
            await coordinator.prepareInstalledSessionIfAvailable()

        XCTAssertTrue(isReady)
        XCTAssertEqual(coordinator.availability, .installed)
        coordinator.shutdown()
        await hostTask.value
    }

    func testPendingQueueIsBounded() async {
        let availability = LockedAvailability(.installed)
        let driver = FakeSystemTranslationDriver(
            translationDelay: .milliseconds(30)
        )
        driver.onPrepare = {
            availability.value = .installed
        }
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()
        try? await coordinator.prepareLanguagePack()
        var queuedTasks: [Task<String, any Error>] = []
        for index in 0..<8 {
            queuedTasks.append(
                Task {
                    try await coordinator.translate("queued-\(index)")
                }
            )
        }
        let activeTask = Task {
            try await coordinator.translate("active")
        }
        await Task.yield()

        do {
            _ = try await coordinator.translate("overflow")
            XCTFail("The tenth request must fail")
        } catch let error as SystemTranslationError {
            XCTAssertEqual(error, .tooManyPendingRequests)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        for task in queuedTasks + [activeTask] {
            task.cancel()
        }
        for task in queuedTasks + [activeTask] {
            _ = await task.result
        }
        coordinator.shutdown()
        await hostTask.value
    }

    func testCancelledQueuedTranslationThrowsCancellation() async throws {
        let availability = LockedAvailability(.installed)
        let driver = FakeSystemTranslationDriver(
            translationDelay: .milliseconds(30)
        )
        driver.onPrepare = {
            availability.value = .installed
        }
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()
        try await coordinator.prepareLanguagePack()
        let activeTask = Task {
            try await coordinator.translate("active")
        }
        await Task.yield()
        let queuedTask = Task {
            try await coordinator.translate("cancelled")
        }
        await Task.yield()
        queuedTask.cancel()

        do {
            _ = try await queuedTask.value
            XCTFail("Cancelled request must not return a translation")
        } catch is CancellationError {
            // Expected.
        }

        _ = await activeTask.result
        coordinator.shutdown()
        await hostTask.value
    }

    func testShutdownDuringTranslationReturnsCancellation() async throws {
        let availability = LockedAvailability(.installed)
        let driver = FakeSystemTranslationDriver(
            translationDelay: .milliseconds(20)
        )
        driver.onPrepare = {
            availability.value = .installed
        }
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()
        try await coordinator.prepareLanguagePack()

        let request = Task {
            try await coordinator.translate("shutdown")
        }
        await Task.yield()
        coordinator.shutdown()

        do {
            _ = try await request.value
            XCTFail("Shutdown must cancel the active request")
        } catch is CancellationError {
            // Expected.
        }
        await hostTask.value
    }

    func testEngineMapsSystemResponseToSingleResult() async throws {
        let availability = LockedAvailability(.installed)
        let driver = FakeSystemTranslationDriver()
        driver.onPrepare = {
            availability.value = .installed
        }
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()
        try await coordinator.prepareLanguagePack()
        let engine = SystemTranslationEngine(
            coordinator: coordinator
        )

        let result = try await engine.translate(
            TranslationRequest(
                candidate: Candidate(text: "你好", kind: .word),
                direction: .simplifiedChineseToEnglish
            )
        )

        XCTAssertEqual(result?.options.count, 1)
        XCTAssertEqual(result?.text, "EN:你好")

        coordinator.shutdown()
        await hostTask.value
    }

    func testEngineFailureKeepsLanguagePackInstalled() async throws {
        let availability = LockedAvailability(.installed)
        let driver = FakeSystemTranslationDriver()
        driver.onPrepare = {
            availability.value = .installed
        }
        driver.translationError = TestPreparationError.failed
        let coordinator = SystemTranslationCoordinator(
            availabilityProvider: {
                availability.value
            }
        )
        let hostTask = Task {
            await coordinator.run(driver: driver)
        }
        await Task.yield()
        try await coordinator.prepareLanguagePack()
        let engine = SystemTranslationEngine(
            coordinator: coordinator
        )

        do {
            _ = try await engine.translate(
                TranslationRequest(
                    candidate: Candidate(text: "你好", kind: .word),
                    direction: .simplifiedChineseToEnglish
                )
            )
            XCTFail("Translation should fail")
        } catch {
            XCTAssertEqual(
                coordinator.availability,
                .installed
            )
        }

        coordinator.shutdown()
        await hostTask.value
    }
}

@MainActor
private final class FakeSystemTranslationDriver:
    SystemTranslationSessionDriving
{
    let translationDelay: Duration
    var onPrepareStart: (() -> Void)?
    var waitForPrepareRelease: (() async -> Void)?
    var onPrepare: (() -> Void)?
    var prepareError: (any Error)?
    var translationError: (any Error)?
    private(set) var prepareCalls = 0
    private(set) var activeTranslations = 0
    private(set) var maximumConcurrentTranslations = 0

    init(translationDelay: Duration = .zero) {
        self.translationDelay = translationDelay
    }

    func prepareTranslation() async throws {
        prepareCalls += 1
        if let prepareError {
            throw prepareError
        }
        onPrepareStart?()
        await waitForPrepareRelease?()
        onPrepare?()
    }

    func translate(_ text: String) async throws -> String {
        if let translationError {
            throw translationError
        }
        activeTranslations += 1
        maximumConcurrentTranslations = max(
            maximumConcurrentTranslations,
            activeTranslations
        )
        defer { activeTranslations -= 1 }
        if translationDelay > .zero {
            try await Task.sleep(for: translationDelay)
        }
        return "EN:\(text)"
    }
}

@MainActor
private final class PrepareGate {
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var isStarted = false
    private var isReleased = false

    func markStarted() {
        isStarted = true
        startedContinuation?.resume()
        startedContinuation = nil
    }

    func waitUntilStarted() async {
        guard !isStarted else { return }
        await withCheckedContinuation {
            startedContinuation = $0
        }
    }

    func waitForRelease() async {
        guard !isReleased else { return }
        await withCheckedContinuation {
            releaseContinuation = $0
        }
    }

    func release() {
        isReleased = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private enum TestPreparationError: LocalizedError {
    case failed
    case windowClosed

    var errorDescription: String? {
        switch self {
        case .failed:
            "Preparation failed"
        case .windowClosed:
            "The system download window was closed"
        }
    }
}

private final class LockedAvailability: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: SystemTranslationAvailability

    init(_ value: SystemTranslationAvailability) {
        stored = value
    }

    var value: SystemTranslationAvailability {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            stored = newValue
        }
    }
}

@MainActor
private final class GatedAvailabilityProvider {
    private let value: SystemTranslationAvailability
    private let gatedCall: Int
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var callCount = 0

    init(
        value: SystemTranslationAvailability,
        gatedCall: Int
    ) {
        self.value = value
        self.gatedCall = gatedCall
    }

    func next() async -> SystemTranslationAvailability {
        callCount += 1
        if callCount == gatedCall {
            await withCheckedContinuation {
                continuation = $0
            }
        }
        return value
    }

    func releaseGatedCall() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private func waitUntil(
    timeout: Duration = .seconds(1),
    condition: @MainActor () -> Bool
) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() {
            return
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(condition(), "Condition was not met before timeout")
}
