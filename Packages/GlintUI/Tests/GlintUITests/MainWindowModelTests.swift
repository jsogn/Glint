import CryptoKit
import Foundation
import GlintCore
import GlintPlugins
import XCTest
@testable import GlintUI

final class MainWindowModelTests: XCTestCase {
    @MainActor
    func testDictionaryCapabilityFollowsLoadedRoutesAndCurrentTarget() async throws {
        let context = try makeMultilingualContext()
        defer { context.cleanup() }
        context.model.actions.translation.changeTarget = { .ready($0) }
        context.model.dictionaryTargets = [.english]
        XCTAssertTrue(context.model.hasDictionary)
        await context.model.setTranslationTarget(.french)
        XCTAssertFalse(context.model.hasDictionary)
        context.model.dictionaryTargets.insert(.french)
        XCTAssertTrue(context.model.hasDictionary)
        context.model.dictionaryTargets.remove(.french)
        XCTAssertFalse(context.model.hasDictionary)
    }

    @MainActor
    func testVoicePreviewUsesCurrentTranslationTarget() throws {
        let context = try makeContext()
        defer { context.cleanup() }
        var previewedTargets: [TranslationTarget] = []
        context.model.actions.translation.previewSpeech = {
            previewedTargets.append($0)
        }

        context.model.previewTranslationSpeech()

        XCTAssertEqual(previewedTargets, [.english])
    }

    @MainActor
    func testLanguageSwitchUpdatesPerLanguageModelSelection() async throws {
        let context = try makeMultilingualContext()
        defer { context.cleanup() }
        context.model.actions.translation.changeTarget = { target in
            .ready(target)
        }

        await context.model.setTranslationTarget(.japanese)

        XCTAssertEqual(context.model.translationTarget, .japanese)
        XCTAssertEqual(
            context.model.activeModelID,
            SystemTranslationModel.appleTranslationID
        )
        XCTAssertEqual(
            context.store.selectedModelID(for: .english),
            SystemTranslationModel.appleTranslationID
        )
    }

    @MainActor
    func testLanguageSwitchFallsBackFromUnavailableStoredModel()
        async throws
    {
        let context = try makeMultilingualContext()
        defer { context.cleanup() }
        let unavailableModelID = "missing-spanish-model"
        context.store.selectModel(
            unavailableModelID,
            for: .spanish
        )
        var selectedModels: [String] = []
        context.model.actions.translation.changeTarget = { target in
            selectedModels.append(
                context.store.selectedModelID(for: target)
            )
            return .ready(target)
        }

        await context.model.setTranslationTarget(.spanish)

        XCTAssertEqual(
            context.model.activeModelID,
            SystemTranslationModel.appleTranslationID
        )
        XCTAssertEqual(
            selectedModels,
            [SystemTranslationModel.appleTranslationID]
        )
        XCTAssertEqual(
            context.store.selectedModelID(for: .spanish),
            SystemTranslationModel.appleTranslationID
        )
    }

    @MainActor
    func testRapidLanguageSwitchIgnoresStaleReadiness() async throws {
        let context = try makeMultilingualContext()
        defer { context.cleanup() }
        context.model.actions.translation.changeTarget = { target in
            if target == .japanese {
                try? await Task.sleep(for: .milliseconds(30))
            }
            return .ready(target)
        }

        let firstSwitch = Task {
            await context.model.setTranslationTarget(.japanese)
        }
        try await Task.sleep(for: .milliseconds(5))
        await context.model.setTranslationTarget(.english)
        await firstSwitch.value

        XCTAssertEqual(context.model.translationTarget, .english)
        XCTAssertEqual(
            context.model.translationReadiness,
            .ready(.english)
        )
        XCTAssertFalse(context.model.isChangingTranslationTarget)
    }

    @MainActor
    func testRepeatedTargetSwitchIgnoresOlderSameTargetCompletion()
        async throws
    {
        let context = try makeMultilingualContext()
        defer { context.cleanup() }
        let probe = TranslationTargetSwitchProbe()
        context.model.actions.translation.changeTarget = { target in
            await probe.respond(to: target)
        }

        let olderJapaneseSwitch = Task {
            await context.model.setTranslationTarget(.japanese)
        }
        await probe.waitUntilFirstJapaneseSwitchStarts()
        await context.model.setTranslationTarget(.english)
        let latestJapaneseSwitch = Task {
            await context.model.setTranslationTarget(.japanese)
        }
        await latestJapaneseSwitch.value

        XCTAssertEqual(
            context.model.translationReadiness,
            .ready(.japanese)
        )

        probe.releaseFirstJapaneseSwitch()
        await olderJapaneseSwitch.value

        XCTAssertEqual(context.model.translationTarget, .japanese)
        XCTAssertEqual(
            context.model.translationReadiness,
            .ready(.japanese)
        )
        XCTAssertFalse(context.model.isChangingTranslationTarget)
    }

    @MainActor
    func testRepeatedModelSelectionIgnoresOlderSameModelCompletion()
        async throws
    {
        let context = try makeMultilingualContext()
        defer { context.cleanup() }
        let probe = TranslationModelSelectionProbe()
        context.model.actions.translation.selectModel = { modelID, target in
            await probe.respond(modelID: modelID, target: target)
        }

        let olderModelSelection = Task {
            await context.model.setTranslationModel(
                "model-a",
                for: .english
            )
        }
        await probe.waitUntilFirstModelSelectionStarts()
        await context.model.setTranslationModel(
            "model-b",
            for: .english
        )
        await context.model.setTranslationModel(
            "model-a",
            for: .english
        )

        XCTAssertEqual(context.model.activeModelID, "model-a")
        XCTAssertEqual(
            context.model.translationReadiness,
            .ready(.english)
        )

        probe.releaseFirstModelSelection()
        await olderModelSelection.value

        XCTAssertEqual(context.model.activeModelID, "model-a")
        XCTAssertEqual(
            context.model.translationReadiness,
            .ready(.english)
        )
        XCTAssertFalse(context.model.isChangingTranslationTarget)
    }

    @MainActor
    func testRetryTranslationConfigurationUsesActiveModel()
        async throws
    {
        let context = try makeMultilingualContext()
        defer { context.cleanup() }
        context.model.updateTranslationReadiness(
            .failed(.english, "系统翻译会话不可用")
        )
        var attempts: [(String, TranslationTarget)] = []
        context.model.actions.translation.selectModel = { modelID, target in
            attempts.append((modelID, target))
            return .ready(target)
        }

        await context.model.retryTranslationConfiguration()

        XCTAssertEqual(attempts.count, 1)
        XCTAssertEqual(attempts.first?.0, context.model.activeModelID)
        XCTAssertEqual(attempts.first?.1, .english)
        XCTAssertEqual(
            context.model.translationReadiness,
            .ready(.english)
        )
        XCTAssertFalse(context.model.isChangingTranslationTarget)
    }

    @MainActor
    func testNonEnglishTargetsFilterEnglishOnlyModels() {
        let manifest = translationManifest(
            id: "english-only",
            targets: [.english]
        )

        for target in TranslationTarget.allCases
        where target != .english {
            XCTAssertFalse(
                MainWindowModel.supports(
                    manifest,
                    target: target
                )
            )
        }
        XCTAssertTrue(
            MainWindowModel.supports(
                manifest,
                target: .english
            )
        )
    }

    @MainActor
    func testUndeclaredTargetsDoNotFilterModels() {
        let manifest = translationManifest(
            id: "unrestricted",
            targets: nil
        )

        for target in TranslationTarget.allCases {
            XCTAssertTrue(
                MainWindowModel.supports(
                    manifest,
                    target: target
                )
            )
        }
    }

    @MainActor
    func testSystemTranslationPreparationDoesNotChangeSelection()
        async throws
    {
        let context = try makeContext()
        defer { context.cleanup() }
        context.model.actions.translation.refreshSystemTranslation = {
            .available
        }
        context.model.actions.translation.prepareSystemTranslation = {
            .installed
        }

        await context.model.refreshSystemTranslationSupport()
        XCTAssertEqual(
            context.model.systemTranslationAvailability,
            .available
        )
        XCTAssertEqual(
            context.model.activeModelID,
            TranslationSelectionStore.defaultModelID
        )

        await context.model.prepareSystemTranslationSupport()

        XCTAssertEqual(
            context.model.systemTranslationAvailability,
            .installed
        )
        XCTAssertEqual(
            context.model.activeModelID,
            TranslationSelectionStore.defaultModelID
        )
    }

    @MainActor
    func testLanguageSwitchClearsPreviousSystemTranslationAvailability()
        async throws
    {
        let context = try makeMultilingualContext()
        defer { context.cleanup() }
        context.model.actions.translation.changeTarget = { target in
            .needsSetup(target, "需要安装 Apple 翻译语言包")
        }
        context.model.updateSystemTranslationAvailability(.installed)

        await context.model.setTranslationTarget(.spanish)

        XCTAssertEqual(context.model.translationTarget, .spanish)
        XCTAssertNil(context.model.systemTranslationAvailability)
        XCTAssertNil(context.model.systemTranslationSetupState)
    }

    @MainActor
    func testCancelledSystemTranslationPreparationStaysAvailable()
        async throws
    {
        let context = try makeContext()
        defer { context.cleanup() }
        context.model.actions.translation.refreshSystemTranslation = {
            .available
        }
        context.model.actions.translation.prepareSystemTranslation = {
            throw CancellationError()
        }
        await context.model.refreshSystemTranslationSupport()

        await context.model.prepareSystemTranslationSupport()

        XCTAssertEqual(
            context.model.systemTranslationAvailability,
            .available
        )
        XCTAssertNil(context.model.systemTranslationError)
        XCTAssertFalse(context.model.isPreparingSystemTranslation)
    }

    @MainActor
    func testSystemTranslationSetupStateOnlyAppearsForActiveSystemModel()
        async throws
    {
        let localContext = try makeContext(
            selectedModelID: "local-translation-model"
        )
        defer { localContext.cleanup() }
        localContext.model.updateSystemTranslationAvailability(.available)
        XCTAssertNil(localContext.model.systemTranslationSetupState)

        let systemContext = try makeContext(
            selectedModelID:
                SystemTranslationModel.appleTranslationID
        )
        defer { systemContext.cleanup() }
        systemContext.model.updateSystemTranslationAvailability(.available)
        XCTAssertEqual(
            systemContext.model.systemTranslationSetupState,
            .installationRequired
        )

        systemContext.model.updateSystemTranslationAvailability(.installed)
        XCTAssertNil(systemContext.model.systemTranslationSetupState)
    }

    @MainActor
    func testSystemTranslationInstallationRequestsOverviewPresentation()
        async throws
    {
        let context = try makeContext(
            selectedModelID:
                SystemTranslationModel.appleTranslationID
        )
        defer { context.cleanup() }
        context.model.updateSystemTranslationAvailability(.available)
        context.model.actions.translation.prepareSystemTranslation = {
            .installed
        }
        var presentationCount = 0
        context.model.actions.translation.presentSystemTranslation = {
            presentationCount += 1
        }

        await context.model.prepareSystemTranslationSupport()

        XCTAssertEqual(
            context.model.systemTranslationAvailability,
            .installed
        )
        XCTAssertEqual(presentationCount, 1)
        XCTAssertEqual(
            context.model.systemTranslationPresentationEvent,
            1
        )
    }

    @MainActor
    func testCancelledSystemTranslationInstallationShowsInlineGuidance()
        async throws
    {
        let context = try makeContext(
            selectedModelID:
                SystemTranslationModel.appleTranslationID
        )
        defer { context.cleanup() }
        context.model.updateSystemTranslationAvailability(.available)
        context.model.actions.translation.prepareSystemTranslation = {
            throw CancellationError()
        }
        var presentationCount = 0
        context.model.actions.translation.presentSystemTranslation = {
            presentationCount += 1
        }

        await context.model.prepareSystemTranslationSupport()

        XCTAssertEqual(
            context.model.systemTranslationSetupState,
            .installationIncomplete
        )
        XCTAssertEqual(presentationCount, 0)
    }

    @MainActor
    func testInterruptedSystemTranslationInstallationShowsIncompleteState()
        async throws
    {
        let context = try makeContext(
            selectedModelID:
                SystemTranslationModel.appleTranslationID
        )
        defer { context.cleanup() }
        context.model.updateSystemTranslationAvailability(.available)
        context.model.actions.translation.prepareSystemTranslation = {
            .available
        }

        await context.model.prepareSystemTranslationSupport()

        XCTAssertEqual(
            context.model.systemTranslationSetupState,
            .installationIncomplete
        )
        XCTAssertFalse(context.model.isPreparingSystemTranslation)
    }

    @MainActor
    func testInstallingSystemTranslationIgnoresDuplicatePreparation()
        async throws
    {
        let context = try makeContext(
            selectedModelID:
                SystemTranslationModel.appleTranslationID
        )
        defer { context.cleanup() }
        context.model.updateSystemTranslationAvailability(.installing)
        var preparationCount = 0
        context.model.actions.translation.prepareSystemTranslation = {
            preparationCount += 1
            return .installing
        }

        await context.model.prepareSystemTranslationSupport()

        XCTAssertEqual(preparationCount, 0)
        XCTAssertEqual(
            context.model.systemTranslationAvailability,
            .installing
        )
        XCTAssertFalse(context.model.isPreparingSystemTranslation)
    }

    @MainActor
    func testOpenSystemTranslationSettingsForwardsAction() throws {
        let context = try makeContext()
        defer { context.cleanup() }
        var openCount = 0
        context.model.actions.translation.openSystemTranslationSettings = {
            openCount += 1
        }

        context.model.openSystemTranslationSettings()

        XCTAssertEqual(openCount, 1)
    }

    @MainActor
    func testInterruptedSystemInstallBecomesIncompleteState() throws {
        let context = try makeContext(
            selectedModelID:
                SystemTranslationModel.appleTranslationID
        )
        defer { context.cleanup() }
        context.model.updateSystemTranslationAvailability(.installing)

        context.model.updateSystemTranslationAvailability(.available)

        XCTAssertEqual(
            context.model.systemTranslationSetupState,
            .installationIncomplete
        )
    }

    @MainActor
    func testLanguageSwitchDiscardsOlderSystemTranslationPreparation()
        async throws
    {
        let context = try makeContext()
        defer { context.cleanup() }
        context.model.actions.translation.changeTarget = { target in
            .ready(target)
        }
        let probe = SystemTranslationPreparationProbe()
        context.model.actions.translation.prepareSystemTranslation = {
            await probe.prepare()
        }
        var presentationCount = 0
        context.model.actions.translation.presentSystemTranslation = {
            presentationCount += 1
        }
        var retryCount = 0
        context.model.actions.translation.selectModel = { _, _ in
            retryCount += 1
            return .ready(.english)
        }
        context.model.updateSystemTranslationAvailability(.available)

        let preparation = Task {
            await context.model.prepareSystemTranslationSupport()
        }
        await probe.waitUntilStarted()
        await context.model.setTranslationTarget(.japanese)
        context.model.updateSystemTranslationAvailability(.available)
        probe.release()
        await preparation.value

        XCTAssertEqual(context.model.translationTarget, .japanese)
        XCTAssertEqual(
            context.model.systemTranslationAvailability,
            .available
        )
        XCTAssertNil(context.model.systemTranslationError)
        XCTAssertEqual(presentationCount, 0)
        XCTAssertEqual(retryCount, 0)
        XCTAssertFalse(context.model.isPreparingSystemTranslation)
    }

    @MainActor
    func testSystemTranslationPreparationRefreshesRuntimeInSameTransaction()
        async throws
    {
        let context = try makeContext()
        defer { context.cleanup() }
        context.model.actions.translation.prepareSystemTranslation = {
            .installed
        }
        var retried: [(String, TranslationTarget)] = []
        context.model.actions.translation.selectModel = { modelID, target in
            retried.append((modelID, target))
            return .ready(target)
        }
        context.model.updateSystemTranslationAvailability(.available)

        await context.model.prepareSystemTranslationSupport()

        XCTAssertEqual(
            context.model.systemTranslationAvailability,
            .installed
        )
        XCTAssertEqual(retried.count, 1)
        XCTAssertEqual(
            retried.first?.0,
            SystemTranslationModel.appleTranslationID
        )
        XCTAssertEqual(retried.first?.1, .english)
        XCTAssertEqual(
            context.model.translationReadiness,
            .ready(.english)
        )
    }

    @MainActor
    func testLanguageSwitchDiscardsOlderSystemTranslationRefresh()
        async throws
    {
        let context = try makeContext()
        defer { context.cleanup() }
        context.model.actions.translation.changeTarget = { target in
            .ready(target)
        }
        let probe = SystemTranslationPreparationProbe()
        context.model.actions.translation.refreshSystemTranslation = {
            await probe.prepare()
        }
        context.model.updateSystemTranslationAvailability(.available)

        let refresh = Task {
            await context.model.refreshSystemTranslationSupport()
        }
        await probe.waitUntilStarted()
        await context.model.setTranslationTarget(.japanese)
        context.model.updateSystemTranslationAvailability(.available)
        probe.release()
        await refresh.value

        XCTAssertEqual(context.model.translationTarget, .japanese)
        XCTAssertEqual(
            context.model.systemTranslationAvailability,
            .available
        )
        XCTAssertFalse(context.model.isRefreshingSystemTranslation)
    }

    @MainActor
    func testSystemTranslationRefreshFinishesAfterModelSelection()
        async throws
    {
        let context = try makeContext()
        defer { context.cleanup() }
        context.model.actions.translation.changeTarget = { target in
            .ready(target)
        }
        context.model.actions.translation.selectModel = { _, target in
            .ready(target)
        }
        await context.model.setTranslationTarget(.japanese)
        await context.model.setTranslationModel(
            SystemTranslationModel.appleTranslationID,
            for: .japanese
        )
        context.model.actions.translation.refreshSystemTranslation = {
            .installed
        }

        await context.model.refreshSystemTranslationSupport()

        XCTAssertEqual(
            context.model.systemTranslationAvailability,
            .installed
        )
        XCTAssertFalse(context.model.isRefreshingSystemTranslation)
    }

    @MainActor
    func testActiveSystemTranslationRequiresInstalledResourcesForReadyState()
        async throws
    {
        let context = try makeContext()
        defer { context.cleanup() }
        context.model.updateSystemTranslationAvailability(.installed)

        XCTAssertTrue(context.model.isActiveSystemTranslationReady)

        context.model.updateSystemTranslationAvailability(.available)

        XCTAssertFalse(context.model.isActiveSystemTranslationReady)
    }

    @MainActor
    func testBuiltInDictionaryIsVisibleAndCannotBeUninstalled() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintBundledPluginTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName = "GlintBundledPluginTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manifest = dictionaryManifest()
        let manager = PluginManager(baseDirectory: root)
        let model = MainWindowModel(
            pluginManager: manager,
            builtInPlugins: [manifest],
            catalogURL: nil,
            defaults: defaults
        )
        await model.refreshInstalledPlugins()
        XCTAssertEqual(model.dictionaryPlugins.map(\.id), [manifest.id])

        var dictionaryRefreshCount = 0
        model.actions.plugins.dictionaryConfigurationChanged = {
            dictionaryRefreshCount += 1
        }
        await model.uninstallPlugin(manifest)
        XCTAssertEqual(dictionaryRefreshCount, 0)
        let managedPlugins = await manager.installedPlugins()
        XCTAssertTrue(managedPlugins.isEmpty)
    }

    @MainActor
    func testDownloadedOPUSCanBeActiveThenRemovedAfterSwitchingToSystem() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintDownloadedOPUSTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName = "GlintDownloadedOPUSTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = TranslationSelectionStore(defaults: defaults)
        store.migrateIfNeeded()
        store.selectModel(
            ManagedTranslationModelIDs.opusMT,
            for: .english
        )

        let manifest = translationManifest(
            id: ManagedTranslationModelIDs.opusMT,
            runtime: "ctranslate2-data",
            source: .catalog,
            summary: "在线测试模型"
        )
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(
            at: source,
            withIntermediateDirectories: true
        )
        try JSONEncoder().encode(manifest).write(
            to: source.appendingPathComponent(PluginManifest.fileName)
        )
        let manager = PluginManager(
            baseDirectory: root.appendingPathComponent("support")
        )
        _ = try await manager.installPreparedPlugin(at: source)
        let catalogURL = root.appendingPathComponent("catalog.json")
        try JSONEncoder().encode(
            ["plugins": [manifest]]
        ).write(to: catalogURL)
        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: catalogURL,
            defaults: defaults,
            translationSelectionStore: store
        )

        await model.refreshInstalledPlugins()
        await model.checkForCatalogUpdates(force: true)

        XCTAssertEqual(model.translationPlugins.map(\.id), [manifest.id])
        XCTAssertEqual(model.activeModelID, manifest.id)
        XCTAssertEqual(model.translationSummary, manifest.name)
        XCTAssertEqual(
            model.translationCharacterSummary,
            "在线测试模型"
        )
        XCTAssertNil(model.update(for: manifest))

        model.actions.translation.selectModel = { _, target in
            .ready(target)
        }
        await model.setTranslationModel(
            SystemTranslationModel.appleTranslationID,
            for: .english
        )
        XCTAssertEqual(
            model.activeModelID,
            SystemTranslationModel.appleTranslationID
        )
        await model.uninstallPlugin(manifest)
        let managedPlugins = await manager.installedPlugins()
        XCTAssertTrue(managedPlugins.isEmpty)
    }

    @MainActor
    func testMissingSelectedTranslationDoesNotActivateBundledModel()
        async throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintMissingTranslationTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName =
            "GlintMissingTranslationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let selectedModelID = "missing-selected-model"
        selectTranslationModelForTests(selectedModelID, in: defaults)
        let bundled = translationManifest(
            id: TranslationSelectionStore.defaultModelID,
            source: .bundled
        )
        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            builtInPlugins: [bundled],
            catalogURL: nil,
            defaults: defaults
        )

        await model.refreshInstalledPlugins()

        XCTAssertEqual(model.activeModelID, selectedModelID)
        XCTAssertEqual(
            translationSelectionForTests(in: defaults),
            selectedModelID
        )
        XCTAssertFalse(model.isActiveTranslationModel(bundled))
    }

    @MainActor
    func testTranslationModelsSeparateLocalAndRecommendedCards() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintTranslationGroupingTests-\(UUID().uuidString)"
            )
        let suiteName =
            "GlintTranslationGroupingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }
        let local = translationManifest(
            id: "local-model",
            source: .local
        )
        let catalog = translationManifest(
            id: "catalog-model",
            source: .catalog
        )
        let bundled = translationManifest(
            id: TranslationSelectionStore.defaultModelID,
            source: .bundled
        )
        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            builtInPlugins: [local, catalog, bundled],
            catalogURL: nil,
            defaults: defaults
        )

        XCTAssertEqual(
            model.localTranslationPlugins.map(\.id),
            [local.id]
        )
        XCTAssertEqual(
            Set(model.recommendedTranslationPlugins.map(\.id)),
            Set([catalog.id, bundled.id])
        )
    }

    @MainActor
    func testInstalledCoreDictionaryOverlayReplacesBundledVersion()
        async throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintCoreDictionaryOverlayTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let bundled = dictionaryManifest(
            id: "dict-cedict",
            version: "2026.10.3"
        )
        let overlay = dictionaryManifest(
            id: "dict-cedict",
            version: "2026.10.28",
            sourceDate: "2026-10-28T00:15:09Z"
        )
        let manager = PluginManager(baseDirectory: root)
        try await install(overlay, using: manager, root: root)
        let model = MainWindowModel(
            pluginManager: manager,
            builtInPlugins: [bundled],
            catalogURL: nil
        )

        await model.refreshInstalledPlugins()

        XCTAssertEqual(model.dictionaryPlugins.count, 1)
        XCTAssertEqual(
            model.dictionaryPlugins.first?.version,
            "2026.10.28"
        )
        XCTAssertEqual(
            model.dictionaryPlugins.first?.sourceDate,
            "2026-10-28T00:15:09Z"
        )
    }

    @MainActor
    func testManualCoreDictionaryUpdateShowsStatus() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintCoreDictionaryUpdateTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let manager = PluginManager(baseDirectory: root)
        let model = MainWindowModel(
            pluginManager: manager,
            builtInPlugins: [
                dictionaryManifest(id: "dict-cedict")
            ],
            catalogURL: nil
        )
        var refreshCount = 0
        model.actions.plugins.dictionaryConfigurationChanged = {
            refreshCount += 1
        }
        var checkedUpdateKind: CoreDictionaryUpdateKind?
        model.actions.plugins.checkCoreDictionaryUpdate = { updateKind in
            checkedUpdateKind = updateKind
            return "CC-CEDICT 已是最新"
        }

        model.checkCoreDictionaryUpdate(
            "dict-cedict",
            kind: .cedict
        )
        for _ in 0..<200
        where model.coreDictionaryUpdateState(
            for: "dict-cedict"
        )?.isChecking == true {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(
            model.coreDictionaryUpdateState(
                for: "dict-cedict"
            )?.statusText,
            "CC-CEDICT 已是最新"
        )
        XCTAssertEqual(checkedUpdateKind, .cedict)
        XCTAssertEqual(
            model.coreDictionaryUpdateState(
                for: "dict-cedict"
            )?.isError,
            false
        )
        XCTAssertEqual(refreshCount, 1)
    }

    @MainActor
    func testCoreDictionaryUpdateCanBeCancelled() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintCoreDictionaryCancelTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            builtInPlugins: [
                dictionaryManifest(id: "dict-cedict")
            ],
            catalogURL: nil
        )
        model.actions.plugins.checkCoreDictionaryUpdate = { _ in
            try await Task.sleep(for: .seconds(10))
            return "unexpected"
        }

        model.checkCoreDictionaryUpdate(
            "dict-cedict",
            kind: .cedict
        )
        try await Task.sleep(for: .milliseconds(20))
        model.cancelCoreDictionaryUpdate("dict-cedict")
        for _ in 0..<200
        where model.coreDictionaryUpdateState(
            for: "dict-cedict"
        )?.isChecking == true {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertNil(
            model.coreDictionaryUpdateState(for: "dict-cedict")
        )
    }

    @MainActor
    func testCoreDictionaryUpdatesTrackEachDictionarySeparately()
        async throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintCoreDictionaryIndependentTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            builtInPlugins: [
                dictionaryManifest(id: "dict-cedict"),
                dictionaryManifest(id: "dict-ecdict"),
            ],
            catalogURL: nil
        )
        model.actions.plugins.checkCoreDictionaryUpdate = { updateKind in
            if updateKind == .ecdict {
                return "ECDICT 已是最新"
            }
            return "CC-CEDICT 已是最新"
        }

        model.checkCoreDictionaryUpdate(
            "dict-cedict",
            kind: .cedict
        )
        for _ in 0..<200
        where model.coreDictionaryUpdateState(
            for: "dict-cedict"
        )?.isChecking == true {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(
            model.coreDictionaryUpdateState(
                for: "dict-cedict"
            )?.statusText,
            "CC-CEDICT 已是最新"
        )

        model.checkCoreDictionaryUpdate(
            "dict-ecdict",
            kind: .ecdict
        )
        for _ in 0..<200
        where model.coreDictionaryUpdateState(
            for: "dict-ecdict"
        )?.isChecking == true {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(
            model.coreDictionaryUpdateState(
                for: "dict-ecdict"
            )?.statusText,
            "ECDICT 已是最新"
        )
    }

    @MainActor
    func testCoreDictionaryUpdatesAreGloballySerialized() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintCoreDictionarySerializationTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            builtInPlugins: [
                dictionaryManifest(id: "dict-cedict"),
                dictionaryManifest(id: "dict-ecdict"),
            ],
            catalogURL: nil
        )
        var checkedKinds: [CoreDictionaryUpdateKind] = []
        model.actions.plugins.checkCoreDictionaryUpdate = { updateKind in
            checkedKinds.append(updateKind)
            try await Task.sleep(for: .seconds(10))
            return "unexpected"
        }

        model.checkCoreDictionaryUpdate(
            "dict-cedict",
            kind: .cedict
        )
        try await Task.sleep(for: .milliseconds(20))
        model.checkCoreDictionaryUpdate(
            "dict-ecdict",
            kind: .ecdict
        )
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(checkedKinds, [.cedict])
        XCTAssertNil(
            model.coreDictionaryUpdateState(for: "dict-ecdict")
        )

        model.cancelCoreDictionaryUpdate("dict-cedict")
        for _ in 0..<200 where model.hasActiveCoreDictionaryUpdate {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor
    func testFailedLocalImportRestoresPreviousModelAndCleanup() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintLocalImportTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent(
            "ImportedModel",
            isDirectory: true
        )
        try makeLocalModelDirectory(source)

        let suiteName = "GlintLocalImportTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bundled = translationManifest(
            id: TranslationSelectionStore.defaultModelID,
            source: .bundled
        )
        selectTranslationModelForTests(bundled.id, in: defaults)
        let manager = PluginManager(baseDirectory: root)
        let model = MainWindowModel(
            pluginManager: manager,
            builtInPlugins: [bundled],
            catalogURL: nil,
            defaults: defaults
        )
        await model.refreshInstalledPlugins()

        var validationCalls: [String] = []
        var activationCalls: [String] = []
        model.actions.translation.validateModel = { modelID in
            validationCalls.append(modelID)
            return "新模型加载失败"
        }
        model.actions.translation.activateModel = { modelID in
            activationCalls.append(modelID)
            return nil
        }

        model.importLocalTranslationModel(from: source)
        for _ in 0..<200 where model.isImportingLocalModel {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(model.activeModelID, bundled.id)
        XCTAssertEqual(validationCalls.count, 1)
        XCTAssertEqual(activationCalls, [bundled.id])
        XCTAssertTrue(
            model.localImportError?.contains("已恢复原模型") == true
        )
        XCTAssertNil(model.translationModelStatusText)
        XCTAssertFalse(model.translationModelStatusIsError)
        XCTAssertNil(model.translationModelStatusModelID)
        let managedPlugins = await manager.installedPlugins()
        XCTAssertTrue(managedPlugins.isEmpty)
    }

    @MainActor
    func testFailedLocalImportMarksPreviousModelUnavailableWhenRestoreFails()
        async throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintLocalImportRestoreFailure-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent(
            "ImportedModel",
            isDirectory: true
        )
        try makeLocalModelDirectory(source)

        let suiteName =
            "GlintLocalImportRestoreFailure.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bundled = translationManifest(
            id: TranslationSelectionStore.defaultModelID,
            source: .bundled
        )
        selectTranslationModelForTests(bundled.id, in: defaults)
        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            builtInPlugins: [bundled],
            catalogURL: nil,
            defaults: defaults
        )
        await model.refreshInstalledPlugins()

        model.actions.translation.validateModel = { _ in "模型加载失败" }
        model.actions.translation.activateModel = { _ in "模型加载失败" }

        model.importLocalTranslationModel(from: source)
        for _ in 0..<200 where model.isImportingLocalModel {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(model.activeModelID, bundled.id)
        XCTAssertTrue(
            model.localImportError?.contains("恢复原模型失败") == true
        )
        XCTAssertTrue(model.translationModelStatusIsError)
        XCTAssertEqual(model.translationModelStatusModelID, bundled.id)
        XCTAssertEqual(
            model.translationModelStatusText,
            model.localImportError
        )
    }

    @MainActor
    func testSuccessfulLocalImportDoesNotChangeActiveModel() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintLocalImportSuccess-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try makeLocalModelDirectory(source)

        let suiteName = "GlintLocalImportSuccess.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = MainWindowModel(
            pluginManager: PluginManager(
                baseDirectory: root.appendingPathComponent("support")
            ),
            catalogURL: nil,
            defaults: defaults
        )
        var activationCalls: [String] = []
        var validationCalls: [String] = []
        model.actions.translation.validateModel = { modelID in
            validationCalls.append(modelID)
            return nil
        }
        model.actions.translation.activateModel = { modelID in
            activationCalls.append(modelID)
            return nil
        }

        model.importLocalTranslationModel(from: source)
        for _ in 0..<300 where model.isImportingLocalModel {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertFalse(model.isImportingLocalModel)
        XCTAssertNil(model.localImportError)
        XCTAssertEqual(
            model.activeModelID,
            SystemTranslationModel.appleTranslationID
        )
        XCTAssertTrue(activationCalls.isEmpty)
        XCTAssertEqual(validationCalls.count, 1)
        XCTAssertEqual(model.localTranslationPlugins.count, 1)
        XCTAssertEqual(
            validationCalls.first,
            model.localTranslationPlugins.first?.id
        )
    }

    @MainActor
    func testOptionalDictionaryUninstallRefreshesRoutes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintOptionalDictionaryTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName = "GlintOptionalDictionaryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manifest = dictionaryManifest(
            id: "dict-optional-test",
            source: .catalog
        )
        try await install(
            manifest,
            using: PluginManager(
                baseDirectory: root
            ), root: root)
        let manager = PluginManager(baseDirectory: root)
        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: nil,
            defaults: defaults
        )
        await model.refreshInstalledPlugins()

        var dictionaryRefreshCount = 0
        model.actions.plugins.dictionaryConfigurationChanged = {
            dictionaryRefreshCount += 1
        }
        await model.uninstallPlugin(manifest)

        XCTAssertEqual(dictionaryRefreshCount, 1)
        let managedPlugins = await manager.installedPlugins()
        XCTAssertTrue(managedPlugins.isEmpty)
    }

    @MainActor
    func testRequestPermissionsForwardsToAction() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintMainWindowModelTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName = "GlintMainWindowModelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil,
            defaults: defaults
        )
        XCTAssertEqual(model.candidateSummary, "输入候选词")
        var requestCount = 0
        model.actions.permissions.requestPermissions = {
            requestCount += 1
        }

        model.requestPermissions()

        XCTAssertEqual(requestCount, 1)
    }

    @MainActor
    func testOpenAccessibilitySettingsForwardsToAction() throws {
        let suiteName = "GlintMainWindowModelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = MainWindowModel(
            catalogURL: nil,
            defaults: defaults
        )
        var openSettingsCount = 0
        model.actions.permissions.openAccessibilitySettings = {
            openSettingsCount += 1
        }

        model.openAccessibilitySettings()

        XCTAssertEqual(openSettingsCount, 1)
    }

    @MainActor
    func testLaunchAtLoginUsesSystemStatusAndForwardsActions() throws {
        let suiteName = "GlintLaunchAtLoginTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = MainWindowModel(
            catalogURL: nil,
            defaults: defaults
        )
        var requestedValues: [Bool] = []
        var refreshCount = 0
        var openSettingsCount = 0
        model.actions.permissions.setLaunchAtLogin = {
            requestedValues.append($0)
        }
        model.actions.permissions.refreshLaunchAtLogin = {
            refreshCount += 1
        }
        model.actions.permissions.openLoginItemsSettings = {
            openSettingsCount += 1
        }

        model.updateLaunchAtLogin(status: .enabled)
        XCTAssertTrue(model.isLaunchAtLoginEnabled)

        model.setLaunchAtLoginEnabled(false)
        model.refreshLaunchAtLogin()
        model.openLoginItemsSettings()
        XCTAssertEqual(requestedValues, [false])
        XCTAssertEqual(refreshCount, 1)
        XCTAssertEqual(openSettingsCount, 1)

        model.updateLaunchAtLogin(
            status: .requiresApproval,
            error: "需要允许登录项"
        )
        XCTAssertFalse(model.isLaunchAtLoginEnabled)
        XCTAssertTrue(model.launchAtLoginRequiresApproval)
        XCTAssertEqual(model.launchAtLoginError, "需要允许登录项")

        model.updateLaunchAtLogin(
            status: .unavailable,
            error: "不可用"
        )
        model.setLaunchAtLoginEnabled(true)
        XCTAssertEqual(requestedValues, [false, true])
    }

    @MainActor
    func testActiveInputMethodUsesSystemDisplayName() throws {
        let suiteName =
            "GlintInputMethodDisplayTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(
            UserDefaults(suiteName: suiteName)
        )
        defer {
            defaults.removePersistentDomain(
                forName: suiteName
            )
        }
        let model = MainWindowModel(
            catalogURL: nil,
            defaults: defaults
        )
        let identity = InputMethodIdentity(
            bundleIdentifier:
                InputMethodIdentifier.weTypeBundle,
            inputSourceIdentifier:
                InputMethodIdentifier.weTypePinyinMode,
            sourceType: "TISTypeKeyboardInputMode",
            localizedName: "微信输入法"
        )

        model.updateActiveInputMethod(identity)

        XCTAssertEqual(
            model.activeInputMethodName,
            "微信输入法"
        )
    }

    @MainActor
    func testActionGroupsAreAppliedAtInitialization() async {
        var actions = MainWindowActions.stub
        var invoked: [String] = []
        actions.monitoring.startMonitoring = {
            invoked.append("monitoring")
        }
        actions.permissions.refreshInputMethodSupport = {
            invoked.append("permissions")
            return [.applePinyin]
        }
        actions.translation.changeTarget = { target in
            invoked.append("translation")
            return .ready(target)
        }
        actions.plugins.availableInstallationSpace = { 42 }

        let model = MainWindowModel(actions: actions)

        model.startMonitoring()
        await model.refreshInputMethodSupport()
        await model.setTranslationTarget(.japanese)

        XCTAssertEqual(
            invoked,
            ["monitoring", "permissions", "translation"]
        )
        XCTAssertEqual(model.actions.plugins.availableInstallationSpace(), 42)
    }

    func testRemoteUpdatePoliciesHonorSuccessAndFailureCooldowns() {
        let now = Date(timeIntervalSince1970: 1_000_000)

        for policy in [
            MainWindowUpdatePolicies.catalog,
            MainWindowUpdatePolicies.translationModel,
        ] {
            XCTAssertFalse(
                policy.shouldCheck(
                    force: false,
                    now: now,
                    lastSuccess: now.addingTimeInterval(6 * 60 * 60 - 1),
                    lastFailure: nil
                )
            )
            XCTAssertTrue(
                policy.shouldCheck(
                    force: false,
                    now: now,
                    lastSuccess: now.addingTimeInterval(-6 * 60 * 60),
                    lastFailure: nil
                )
            )
            XCTAssertFalse(
                policy.shouldCheck(
                    force: false,
                    now: now,
                    lastSuccess: now.addingTimeInterval(-24 * 60 * 60),
                    lastFailure: now.addingTimeInterval(-15 * 60 + 1)
                )
            )
            XCTAssertTrue(
                policy.shouldCheck(
                    force: true,
                    now: now,
                    lastSuccess: now,
                    lastFailure: now
                )
            )
        }
    }

    @MainActor
    func testFailedTranslationActivationRollsBackAndCanBeUninstalled() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintTranslationActivationTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName = "GlintTranslationActivationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = PluginManager(baseDirectory: root)
        let previous = translationManifest(id: "mt-previous")
        let broken = translationManifest(id: "mt-broken")
        try await install(previous, using: manager, root: root)
        try await install(broken, using: manager, root: root)
        selectTranslationModelForTests(previous.id, in: defaults)

        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: nil,
            defaults: defaults
        )
        await model.refreshInstalledPlugins()
        await model.checkForCatalogUpdates(force: true)

        var activationCalls: [String] = []
        var releasedModels: [String] = []
        model.actions.translation.activateModel = { modelID in
            activationCalls.append(modelID)
            return modelID == broken.id ? "模型加载失败" : nil
        }
        model.actions.translation.releaseModel = { modelID in
            releasedModels.append(modelID)
        }
        model.activateTranslationModel(broken)

        for _ in 0..<100 where model.translationModelStatusText == "正在加载…" {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        XCTAssertEqual(model.activeModelID, previous.id)
        XCTAssertEqual(
            translationSelectionForTests(in: defaults),
            previous.id
        )
        XCTAssertEqual(model.translationModelStatusModelID, broken.id)
        XCTAssertEqual(model.translationModelStatusText, "模型加载失败")
        XCTAssertTrue(model.translationModelStatusIsError)
        XCTAssertEqual(
            model.translationAttentionMessage,
            "翻译模型需要检查，请在插件与模型中查看。"
        )
        XCTAssertEqual(model.translationAttentionDetail, "模型加载失败")
        XCTAssertEqual(activationCalls, [broken.id, previous.id])

        await model.uninstallPlugin(broken)
        let installed = await manager.installedPlugins()
        XCTAssertFalse(installed.contains { $0.id == broken.id })
        XCTAssertEqual(releasedModels, [broken.id])
    }

    @MainActor
    func testCatalogUpdateIsOnlyOfferedWhenCatalogVersionIsNewer() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintPluginUpdateTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName = "GlintPluginUpdateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = PluginManager(baseDirectory: root)
        let installed = translationManifest(
            id: "mt-opus-zh-en",
            version: "1.0.0"
        )
        let update = translationManifest(
            id: "mt-opus-zh-en",
            version: "1.2.0"
        )
        try await install(installed, using: manager, root: root)
        selectTranslationModelForTests(installed.id, in: defaults)

        let catalogURL = root.appendingPathComponent("catalog.json")
        try JSONEncoder().encode(
            ["plugins": [update]]
        ).write(to: catalogURL)
        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: catalogURL,
            defaults: defaults
        )

        await model.refreshInstalledPlugins()
        await model.checkForCatalogUpdates(force: true)

        XCTAssertEqual(
            model.update(for: update),
            PluginUpdateInfo(
                currentVersion: "1.0.0",
                availableVersion: "1.2.0"
            )
        )
        XCTAssertEqual(model.availablePlugins.map(\.version), ["1.2.0"])
    }

    @MainActor
    func testDownloadedCTranslateUpdateIsRejectedWithoutReplacingVersion() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintActivePluginUpdateTests-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName = "GlintActivePluginUpdateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = PluginManager(baseDirectory: root)
        let first = translationManifest(
            id: "mt-update-test",
            version: "1.0.0",
            runtime: "ctranslate2"
        )
        try await install(first, using: manager, root: root)
        selectTranslationModelForTests(first.id, in: defaults)

        let secondSource = root.appendingPathComponent(
            "second-source",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: secondSource,
            withIntermediateDirectories: true
        )
        let embeddedSecond = translationManifest(
            id: first.id,
            version: "2.0.0",
            runtime: "ctranslate2"
        )
        try JSONEncoder().encode(embeddedSecond).write(
            to: secondSource.appendingPathComponent("manifest.json")
        )
        let archive = root.appendingPathComponent("update.zip")
        try createArchive(from: secondSource, at: archive)
        let archiveData = try Data(contentsOf: archive)
        let digest = SHA256.hash(data: archiveData)
            .map { String(format: "%02x", $0) }
            .joined()
        let second = PluginManifest(
            id: first.id,
            type: .translation,
            name: first.name,
            version: "2.0.0",
            runtime: "ctranslate2",
            sizeBytes: Int64(archiveData.count),
            sha256: digest,
            url: archive,
            license: first.license,
            minRAMBytes: first.minRAMBytes
        )
        let catalogURL = root.appendingPathComponent("catalog.json")
        try JSONEncoder().encode(
            ["plugins": [second]]
        ).write(to: catalogURL)

        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: catalogURL,
            defaults: defaults
        )
        await model.refreshInstalledPlugins()
        await model.checkForCatalogUpdates(force: true)
        var activationCount = 0
        model.actions.translation.activateModel = { _ in
            activationCount += 1
            return activationCount == 1 ? "新版本加载失败" : nil
        }

        model.installPlugin(second)
        for _ in 0..<200 where model.isInstalling != nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let installedVersion = await manager.installedPlugin(
            id: first.id
        )?.version
        XCTAssertEqual(installedVersion, first.version)
        XCTAssertEqual(model.catalogError, "插件使用了不支持的运行环境")
        XCTAssertEqual(activationCount, 0)
    }

    @MainActor
    func testTranslationModelUpdateValidationFailureRollsBack()
        async throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelValidationFailure-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName =
            "GlintModelValidationFailure.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = PluginManager(baseDirectory: root)
        let previous = translationManifest(
            id: ManagedTranslationModelIDs.opusMT,
            version: "1.0",
            runtime: "ctranslate2-data",
            source: .catalog
        )
        try await install(previous, using: manager, root: root)
        selectTranslationModelForTests(previous.id, in: defaults)
        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: nil,
            defaults: defaults
        )
        await model.refreshInstalledPlugins()

        let update = try makeCTranslatePluginArchive(
            version: "2.0",
            root: root
        )
        var validationCalls: [String] = []
        var activationCalls: [String] = []
        model.actions.translation.validateModel = { modelID in
            validationCalls.append(modelID)
            return "新版本权重无法加载"
        }
        model.actions.translation.activateModel = { modelID in
            activationCalls.append(modelID)
            return nil
        }

        model.installPlugin(update)
        for _ in 0..<200 where model.isInstalling != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        let installedVersion = await manager.installedPlugin(
            id: update.id
        )?.version
        XCTAssertEqual(installedVersion, previous.version)
        XCTAssertEqual(validationCalls, [update.id])
        XCTAssertEqual(activationCalls, [update.id])
        XCTAssertEqual(
            model.translationModelStatusText,
            "更新失败，已恢复旧版本：新版本权重无法加载"
        )
        XCTAssertTrue(model.translationModelStatusIsError)
        XCTAssertEqual(model.catalogError, "新版本权重无法加载")
    }

    @MainActor
    func testTranslationModelUpdateValidationSuccessReloadsActiveModel()
        async throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelValidationSuccess-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName =
            "GlintModelValidationSuccess.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = PluginManager(baseDirectory: root)
        let previous = translationManifest(
            id: ManagedTranslationModelIDs.opusMT,
            version: "1.0",
            runtime: "ctranslate2-data",
            source: .catalog
        )
        try await install(previous, using: manager, root: root)
        selectTranslationModelForTests(previous.id, in: defaults)
        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: nil,
            defaults: defaults
        )
        await model.refreshInstalledPlugins()

        let update = try makeCTranslatePluginArchive(
            version: "2.0",
            root: root
        )
        var validationCalls: [String] = []
        var activationCalls: [String] = []
        model.actions.translation.validateModel = { modelID in
            validationCalls.append(modelID)
            return nil
        }
        model.actions.translation.activateModel = { modelID in
            activationCalls.append(modelID)
            return nil
        }

        model.installPlugin(update)
        for _ in 0..<200 where model.isInstalling != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        let installedVersion = await manager.installedPlugin(
            id: update.id
        )?.version
        XCTAssertEqual(
            installedVersion,
            update.version,
            "error=\(String(describing: model.catalogError)) status=\(String(describing: model.translationModelStatusText)) validation=\(validationCalls) activation=\(activationCalls) installing=\(String(describing: model.isInstalling))"
        )
        XCTAssertEqual(validationCalls, [update.id])
        XCTAssertEqual(activationCalls, [update.id])
        XCTAssertEqual(model.activeModelID, update.id)
        XCTAssertNil(model.translationModelStatusText)
        XCTAssertFalse(model.translationModelStatusIsError)
    }

    @MainActor
    func testMarketTranslationInstallValidatesWithoutReplacingActiveModel()
        async throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintMarketValidation-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let manager = PluginManager(baseDirectory: root)
        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: nil
        )
        let install = try makeCTranslatePluginArchive(
            version: "1.0",
            root: root
        )
        model.modelMarketInstallRepository = "example/market-model"
        model.modelMarketInstallPluginID = install.id
        var validationCalls: [String] = []
        var activationCalls: [String] = []
        model.actions.translation.validateModel = { modelID in
            validationCalls.append(modelID)
            return nil
        }
        model.actions.translation.activateModel = { modelID in
            activationCalls.append(modelID)
            return nil
        }

        model.installPlugin(install)
        for _ in 0..<200 where model.isInstalling != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        let installedVersion = await manager.installedPlugin(
            id: install.id
        )?.version
        XCTAssertEqual(installedVersion, install.version)
        XCTAssertEqual(validationCalls, [install.id])
        XCTAssertTrue(activationCalls.isEmpty)
        XCTAssertEqual(
            model.activeModelID,
            SystemTranslationModel.appleTranslationID
        )
        XCTAssertNil(model.translationModelStatusText)
        XCTAssertNil(model.modelMarketInstallPluginID)
    }

    @MainActor
    func testMarketTranslationInstallValidationFailureRemovesPlugin()
        async throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintMarketValidationFailure-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let manager = PluginManager(baseDirectory: root)
        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: nil
        )
        let install = try makeCTranslatePluginArchive(
            version: "1.0",
            root: root
        )
        model.modelMarketInstallRepository = "example/market-model"
        model.modelMarketInstallPluginID = install.id
        var validationCalls: [String] = []
        var activationCalls: [String] = []
        model.actions.translation.validateModel = { modelID in
            validationCalls.append(modelID)
            return "模型权重损坏"
        }
        model.actions.translation.activateModel = { modelID in
            activationCalls.append(modelID)
            return nil
        }

        model.installPlugin(install)
        for _ in 0..<200 where model.isInstalling != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        let installed = await manager.installedPlugin(id: install.id)
        XCTAssertNil(installed)
        XCTAssertEqual(validationCalls, [install.id])
        XCTAssertTrue(activationCalls.isEmpty)
        XCTAssertEqual(
            model.activeModelID,
            SystemTranslationModel.appleTranslationID
        )
        XCTAssertNil(model.translationModelStatusText)
        XCTAssertFalse(model.translationModelStatusIsError)
        XCTAssertNil(model.translationModelStatusModelID)
        XCTAssertEqual(model.catalogError, "模型权重损坏")
        XCTAssertNil(model.translationAttentionMessage)
        XCTAssertNil(model.modelMarketInstallPluginID)
    }

    @MainActor
    func testInactiveMarketTranslationUpdateValidationFailureKeepsAttentionClear()
        async throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintInactiveModelValidationFailure-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let manager = PluginManager(baseDirectory: root)
        let previous = translationManifest(
            id: ManagedTranslationModelIDs.opusMT,
            version: "1.0",
            runtime: "ctranslate2-data",
            source: .catalog
        )
        try await install(previous, using: manager, root: root)
        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: nil
        )
        await model.refreshInstalledPlugins()

        let update = try makeCTranslatePluginArchive(
            version: "2.0",
            root: root
        )
        model.modelMarketInstallRepository = "example/market-model"
        model.modelMarketInstallPluginID = update.id
        var validationCalls: [String] = []
        var activationCalls: [String] = []
        model.actions.translation.validateModel = { modelID in
            validationCalls.append(modelID)
            return "新版本权重无法加载"
        }
        model.actions.translation.activateModel = { modelID in
            activationCalls.append(modelID)
            return nil
        }

        model.installPlugin(update)
        for _ in 0..<200 where model.isInstalling != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        let installedVersion = await manager.installedPlugin(
            id: update.id
        )?.version
        XCTAssertEqual(installedVersion, previous.version)
        XCTAssertEqual(validationCalls, [update.id])
        XCTAssertTrue(activationCalls.isEmpty)
        XCTAssertEqual(
            model.activeModelID,
            SystemTranslationModel.appleTranslationID
        )
        XCTAssertNil(model.translationModelStatusText)
        XCTAssertFalse(model.translationModelStatusIsError)
        XCTAssertNil(model.translationModelStatusModelID)
        XCTAssertEqual(model.catalogError, "新版本权重无法加载")
        XCTAssertNil(model.translationAttentionMessage)
    }

    @MainActor
    func testTranslationModelUpdateCheckHonorsCooldown() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelUpdateCooldown-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let suiteName = "GlintModelUpdateCooldown.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let manager = PluginManager(baseDirectory: root)
        let installed = PluginManifest(
            id: "cooldown-test-model",
            type: .translation,
            name: "Cooldown Test Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: 10,
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/cooldown"
            )!,
            license: "MIT",
            minRAMBytes: 0,
            revision: "current-revision"
        )
        try await install(installed, using: manager, root: root)
        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: nil,
            defaults: defaults
        )
        await model.refreshInstalledPlugins()
        var checkCount = 0
        model.actions.plugins.checkTranslationModelUpdate = { _ in
            checkCount += 1
            return nil
        }

        model.checkTranslationModelUpdate(installed)
        try await waitForTranslationModelUpdate(
            installed.id,
            in: model
        )
        model.checkTranslationModelUpdate(installed)
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(checkCount, 1)
    }

    @MainActor
    func testManualTranslationModelUpdateCheckBypassesCooldown()
        async throws
    {
        let fixture = try await makeCatalogTranslationFixture(
            prefix: "GlintModelManualUpdate"
        )
        defer {
            fixture.defaults.removePersistentDomain(
                forName: fixture.suiteName
            )
            try? FileManager.default.removeItem(at: fixture.root)
        }
        var checkCount = 0
        fixture.model.actions.plugins.checkTranslationModelUpdate = { _ in
            checkCount += 1
            return nil
        }

        fixture.model.checkTranslationModelUpdate(fixture.manifest)
        try await waitForTranslationModelUpdate(
            fixture.manifest.id,
            in: fixture.model
        )
        fixture.model.checkTranslationModelUpdate(
            fixture.manifest,
            force: true
        )
        try await waitForTranslationModelUpdate(
            fixture.manifest.id,
            in: fixture.model
        )

        XCTAssertEqual(checkCount, 2)
    }

    @MainActor
    func testTranslationModelUpdateStateRestoresFromCache() async throws {
        let fixture = try await makeCatalogTranslationFixture(
            prefix: "GlintModelUpdateCache"
        )
        defer {
            fixture.defaults.removePersistentDomain(
                forName: fixture.suiteName
            )
            try? FileManager.default.removeItem(at: fixture.root)
        }
        fixture.model.actions.plugins.checkTranslationModelUpdate = { _ in nil }

        fixture.model.checkTranslationModelUpdate(fixture.manifest)
        try await waitForTranslationModelUpdate(
            fixture.manifest.id,
            in: fixture.model
        )
        let reloaded = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: fixture.root),
            catalogURL: nil,
            defaults: fixture.defaults
        )
        await reloaded.refreshInstalledPlugins()

        XCTAssertEqual(
            reloaded.translationModelUpdateState(
                for: fixture.manifest.id
            )?.statusText,
            "已是最新"
        )
    }

    @MainActor
    func testLaunchUpdateCheckOnlyChecksActiveTranslationModel()
        async throws
    {
        let fixture = try await makeCatalogTranslationFixture(
            prefix: "GlintModelActiveUpdate"
        )
        defer {
            fixture.defaults.removePersistentDomain(
                forName: fixture.suiteName
            )
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let other = PluginManifest(
            id: "other-update-model",
            type: .translation,
            name: "Other Update Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: 10,
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/other-update"
            )!,
            license: "MIT",
            minRAMBytes: 0,
            revision: "other-revision"
        )
        try await install(
            other,
            using: PluginManager(baseDirectory: fixture.root),
            root: fixture.root
        )
        let store = TranslationSelectionStore(
            defaults: fixture.defaults
        )
        store.migrateIfNeeded()
        store.selectModel(fixture.manifest.id, for: .english)
        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: fixture.root),
            catalogURL: nil,
            defaults: fixture.defaults,
            translationSelectionStore: store
        )
        await model.refreshInstalledPlugins()
        var checkedModelIDs: [String] = []
        model.actions.plugins.checkTranslationModelUpdate = { plugin in
            checkedModelIDs.append(plugin.id)
            return nil
        }

        model.checkActiveTranslationModelUpdateAfterLaunch()
        try await waitForTranslationModelUpdate(
            fixture.manifest.id,
            in: model
        )
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(checkedModelIDs, [fixture.manifest.id])
    }

    @MainActor
    func testTranslationModelUpdateShowsLatestUpstreamRevision() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelUpdateState-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let manager = PluginManager(baseDirectory: root)
        let installed = PluginManifest(
            id: "upstream-test-model",
            type: .translation,
            name: "Upstream Test Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: 10,
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/model"
            )!,
            license: "MIT",
            minRAMBytes: 0,
            revision: "old-revision"
        )
        try await install(installed, using: manager, root: root)
        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: nil
        )
        await model.refreshInstalledPlugins()
        let updatedManifest = PluginManifest(
            id: installed.id,
            type: installed.type,
            name: installed.name,
            version: installed.version,
            runtime: installed.runtime,
            sizeBytes: 20,
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: installed.url,
            license: installed.license,
            minRAMBytes: installed.minRAMBytes,
            revision: "new-revision"
        )
        model.actions.plugins.checkTranslationModelUpdate = { plugin in
            XCTAssertEqual(plugin.id, installed.id)
            return UpstreamModelUpdate(
                currentRevision: "old-revision",
                latestRevision: "new-revision",
                lastModified: "2026-10-20T10:00:00Z",
                manifest: updatedManifest
            )
        }

        model.checkTranslationModelUpdate(installed)
        for _ in 0..<200
        where model.translationModelUpdateState(
            for: installed.id
        )?.isChecking == true {
            try await Task.sleep(for: .milliseconds(5))
        }

        let state = try XCTUnwrap(
            model.translationModelUpdateState(for: installed.id)
        )
        XCTAssertFalse(state.isChecking)
        XCTAssertFalse(state.isError)
        XCTAssertEqual(state.statusText, "上游有新版本")
        XCTAssertEqual(state.update?.latestRevision, "new-revision")
    }

    @MainActor
    func testTranslationModelUpdateReportsUpToDate() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelUpToDate-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let manager = PluginManager(baseDirectory: root)
        let installed = PluginManifest(
            id: "upstream-current-model",
            type: .translation,
            name: "Current Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: 10,
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/current"
            )!,
            license: "MIT",
            minRAMBytes: 0,
            revision: "current-revision"
        )
        try await install(installed, using: manager, root: root)
        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: nil
        )
        await model.refreshInstalledPlugins()
        model.actions.plugins.checkTranslationModelUpdate = { _ in nil }

        model.checkTranslationModelUpdate(installed)
        for _ in 0..<200
        where model.translationModelUpdateState(
            for: installed.id
        )?.isChecking == true {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(
            model.translationModelUpdateState(
                for: installed.id
            )?.statusText,
            "已是最新"
        )
    }

    @MainActor
    func testModelMarketSearchUsesLiveUpstreamResults() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelMarketSearch-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil
        )
        let result = UpstreamModelSummary(
            repository: "mlx-community/Hy-MT2-1.8B-4bit",
            name: "Hy-MT2-1.8B-4bit",
            downloads: 1200,
            likes: 5,
            pipelineTag: "translation",
            tags: ["mlx", "translation"],
            license: "apache-2.0"
        )
        var receivedQuery: String?
        model.actions.plugins.searchModelMarket = { query in
            receivedQuery = query
            return [result]
        }

        await model.searchModelMarket(query: "Hy-MT2")

        XCTAssertEqual(receivedQuery, "Hy-MT2")
        XCTAssertEqual(model.modelMarketResults, [result])
        XCTAssertFalse(model.isLoadingModelMarket)
        XCTAssertNil(model.modelMarketError)
    }

    @MainActor
    func testModelMarketSearchFailureLeavesUsableState() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelMarketOffline-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil
        )
        model.actions.plugins.searchModelMarket = { _ in
            throw URLError(.notConnectedToInternet)
        }

        await model.searchModelMarket(query: "Qwen3")

        XCTAssertFalse(model.isLoadingModelMarket)
        XCTAssertTrue(model.modelMarketResults.isEmpty)
        XCTAssertTrue(model.modelMarketError?.isEmpty == false)
        XCTAssertNil(model.isInstalling)
    }

    @MainActor
    func testCancellingMarketPreflightClearsBusyState() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelMarketCancellation-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil
        )
        model.actions.plugins.prepareModelMarketInstall = { _, _ in
            try await Task.sleep(for: .seconds(10))
            throw ModelHubError.unavailable
        }

        model.installModelFromMarket(
            marketResult(repository: "example/cancel")
        )
        XCTAssertEqual(
            model.isPreparingModelMarketInstallID,
            "example/cancel"
        )

        model.cancelModelMarketInstall()
        for _ in 0..<200
        where model.isPreparingModelMarketInstallID != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertNil(model.isPreparingModelMarketInstallID)
        XCTAssertNil(model.modelMarketInstallPreview)
        XCTAssertNil(model.isInstalling)
        XCTAssertNil(model.modelMarketError)
    }

    @MainActor
    func testModelMarketPreparesInstallWithoutStartingDownload() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelMarketPreview-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil
        )
        let result = marketResult(repository: "example/preview")
        let preparation = marketPreparation(
            for: result,
            sizeBytes: 2_000
        )
        model.actions.plugins.availableInstallationSpace = { 100_000 }
        model.actions.plugins.prepareModelMarketInstall = { _, _ in preparation }

        model.installModelFromMarket(result)
        for _ in 0..<200
        where model.isPreparingModelMarketInstallID != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(model.modelMarketInstallPreview, preparation)
        XCTAssertNil(model.isInstalling)
        XCTAssertNil(model.modelMarketError)

        model.cancelModelMarketInstallPreview()
        XCTAssertNil(model.modelMarketInstallPreview)
    }

    @MainActor
    func testConfirmModelMarketInstallTracksRepositoryAndPlugin()
        async throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelMarketConfirm-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil
        )
        let result = marketResult(repository: "example/confirm")
        let preparation = marketPreparation(
            for: result,
            sizeBytes: 2_000
        )
        model.actions.plugins.availableInstallationSpace = { 100_000 }
        model.actions.plugins.prepareModelMarketInstall = { _, _ in preparation }

        model.installModelFromMarket(result)
        for _ in 0..<200
        where model.isPreparingModelMarketInstallID != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        model.confirmModelMarketInstall()

        XCTAssertEqual(
            model.modelMarketInstallRepository,
            result.repository
        )
        XCTAssertEqual(
            model.modelMarketInstallPluginID,
            preparation.manifest.id
        )
        model.cancelInstallation()
    }

    @MainActor
    func testCancelInstallationDiscardsDownloadArtifacts() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintCancelInstallation-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil
        )
        let manifest = PluginManifest(
            id: "cancel-model",
            type: .translation,
            name: "Cancel Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: 1,
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/cancel"
            )!,
            license: "MIT",
            minRAMBytes: 0,
            revision: "cancel-revision"
        )
        var discardedIDs: [String] = []
        model.discardDownloadAction = { id in
            discardedIDs.append(id)
        }

        model.installPlugin(manifest)
        model.cancelInstallation()
        for _ in 0..<200 where model.isInstalling != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(discardedIDs, [manifest.id])
        XCTAssertNil(model.isInstalling)
        XCTAssertFalse(model.isCancellingInstallation)
    }

    @MainActor
    func testModelMarketRejectsInsufficientInstallationSpace() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelMarketDisk-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil
        )
        let result = marketResult(repository: "example/disk")
        model.actions.plugins.availableInstallationSpace = { 1_000 }
        XCTAssertEqual(model.actions.plugins.availableInstallationSpace(), 1_000)
        model.actions.plugins.prepareModelMarketInstall = { _, _ in
            self.marketPreparation(for: result, sizeBytes: 2_000)
        }

        model.installModelFromMarket(result)
        for _ in 0..<200
        where model.isPreparingModelMarketInstallID != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertTrue(
            model.modelMarketError?.contains("磁盘空间") == true,
            "error=\(String(describing: model.modelMarketError))"
        )
        XCTAssertNil(model.modelMarketInstallPreview)
        XCTAssertNil(model.isInstalling)
    }

    @MainActor
    func testModelMarketShowsPreparationFailure() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelMarketFailure-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil
        )
        let result = UpstreamModelSummary(
            repository: "example/unsupported",
            name: "unsupported",
            downloads: 0,
            likes: 0,
            pipelineTag: "translation",
            tags: ["mlx"],
            license: nil
        )
        model.actions.plugins.prepareModelMarketInstall = { _, _ in
            throw ModelHubError.unsupportedModel
        }

        model.installModelFromMarket(result)
        for _ in 0..<200
        where model.isPreparingModelMarketInstallID != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(
            model.modelMarketError,
            "模型与当前 Glint 运行时不兼容"
        )
        XCTAssertNil(model.isInstalling)
    }

    @MainActor
    func testModelMarketRejectsModelBeyondAvailableMemory() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelMarketMemory-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let model = MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil
        )
        let result = UpstreamModelSummary(
            repository: "example/too-large",
            name: "too-large",
            downloads: 0,
            likes: 0,
            pipelineTag: "translation",
            tags: ["mlx"],
            license: nil
        )
        let manifest = PluginManifest(
            id: "upstream-mlx-too-large",
            type: .translation,
            name: "Too Large",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: 10,
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/too-large"
            )!,
            license: "MIT",
            minRAMBytes: .max,
            revision: "revision"
        )
        model.actions.plugins.availableInstallationSpace = { 100_000 }
        model.actions.plugins.prepareModelMarketInstall = { _, _ in
            ModelInstallPreparation(
                manifest: manifest,
                snapshot: self.marketSnapshot(
                    repository: result.repository,
                    sizeBytes: 2_000
                )
            )
        }

        model.installModelFromMarket(result)
        for _ in 0..<200
        where model.isPreparingModelMarketInstallID != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertTrue(model.modelMarketError?.contains("内存") == true)
        XCTAssertNil(model.modelMarketInstallPreview)
        XCTAssertNil(model.isInstalling)
    }

    @MainActor
    private func marketResult(
        repository: String
    ) -> UpstreamModelSummary {
        UpstreamModelSummary(
            repository: repository,
            name: repository.split(separator: "/").last.map(String.init)
                ?? repository,
            downloads: 0,
            likes: 0,
            pipelineTag: "translation",
            tags: ["mlx", "translation"],
            license: "MIT"
        )
    }

    private func marketPreparation(
        for model: UpstreamModelSummary,
        sizeBytes: Int64
    ) -> ModelInstallPreparation {
        ModelInstallPreparation(
            manifest: PluginManifest(
                id: "upstream-mlx-test",
                type: .translation,
                name: model.name,
                version: "1.0",
                runtime: "mlx",
                sizeBytes: sizeBytes,
                sha256: "HUGGINGFACE_SNAPSHOT",
                url: URL(
                    string: "https://huggingface.co/\(model.repository)"
                )!,
                license: "MIT",
                minRAMBytes: 4_294_967_296,
                revision: "revision"
            ),
            snapshot: marketSnapshot(
                repository: model.repository,
                sizeBytes: sizeBytes
            )
        )
    }

    private func marketSnapshot(
        repository: String,
        sizeBytes: Int64
    ) -> UpstreamModelSnapshot {
        UpstreamModelSnapshot(
            repository: repository,
            revision: "revision",
            lastModified: nil,
            modelType: "qwen3",
            sizeBytes: sizeBytes,
            license: "MIT",
            hasChatTemplate: true,
            parameterCount: 1_000_000_000,
            quantizationBits: 4,
            pipelineTag: "translation"
        )
    }

    @MainActor
    private func translationManifest(
        id: String,
        version: String = "1.0",
        runtime: String = "mlx",
        source: PluginSource = .catalog,
        summary: String? = nil,
        targets: [TranslationTarget]? = [.english]
    ) -> PluginManifest {
        PluginManifest(
            id: id,
            type: .translation,
            name: id,
            version: version,
            runtime: runtime,
            sizeBytes: 1,
            sha256: "test",
            url: URL(string: "https://example.invalid/\(id).zip")!,
            license: "MIT",
            minRAMBytes: 0,
            summary: summary,
            source: source,
            translationTargets: targets
        )
    }

    @MainActor
    private func dictionaryManifest(
        id: String = "dict-bundled-test",
        version: String = "1.0",
        source: PluginSource = .bundled,
        sourceDate: String? = nil
    ) -> PluginManifest {
        PluginManifest(
            id: id,
            type: .dictionary,
            name: "Bundled Test Dictionary",
            version: version,
            runtime: "sqlite-v1",
            sizeBytes: 10,
            sha256: "test",
            url: URL(string: "https://example.invalid/dictionary.zip")!,
            license: "MIT",
            minRAMBytes: 0,
            source: source,
            sourceDate: sourceDate
        )
    }

    private func makeLocalModelDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try Data(
            #"{"model_type":"qwen3","architectures":["Qwen3"]}"#.utf8
        ).write(to: directory.appendingPathComponent("config.json"))
        try Data("{}".utf8).write(
            to: directory.appendingPathComponent("tokenizer.json")
        )
        try Data(
            "{{ messages }}".utf8
        ).write(
            to: directory.appendingPathComponent("chat_template.jinja")
        )
        try Data(repeating: 1, count: 64).write(
            to: directory.appendingPathComponent("model.safetensors")
        )
    }

    @MainActor
    private func makeCatalogTranslationFixture(
        prefix: String
    ) async throws -> (
        root: URL,
        suiteName: String,
        defaults: UserDefaults,
        manifest: PluginManifest,
        model: MainWindowModel
    ) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "\(prefix)-\(UUID().uuidString)"
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        let suiteName = "\(prefix).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let manager = PluginManager(baseDirectory: root)
        let installed = PluginManifest(
            id: "\(prefix.lowercased())-model",
            type: .translation,
            name: "\(prefix) Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: 10,
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/\(prefix)"
            )!,
            license: "MIT",
            minRAMBytes: 0,
            revision: "current-revision"
        )
        try await install(installed, using: manager, root: root)
        let model = MainWindowModel(
            pluginManager: manager,
            catalogURL: nil,
            defaults: defaults
        )
        await model.refreshInstalledPlugins()
        return (
            root,
            suiteName,
            defaults,
            installed,
            model
        )
    }

    @MainActor
    private func waitForTranslationModelUpdate(
        _ modelID: String,
        in model: MainWindowModel
    ) async throws {
        for _ in 0..<200 {
            if model.translationModelUpdateState(for: modelID)?.isChecking
                == false
            {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Translation model update check did not finish")
    }

    @MainActor
    private func install(
        _ manifest: PluginManifest,
        using manager: PluginManager,
        root: URL
    ) async throws {
        let source = root.appendingPathComponent(
            "source-\(manifest.id)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: source,
            withIntermediateDirectories: true
        )
        try JSONEncoder().encode(manifest).write(
            to: source.appendingPathComponent("manifest.json")
        )
        _ = try await manager.installPreparedPlugin(at: source)
    }

    @MainActor
    private func createArchive(from source: URL, at archive: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = [
            "-c",
            "-k",
            "--keepParent",
            source.path,
            archive.path,
        ]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    @MainActor
    private func makeCTranslatePluginArchive(
        version: String,
        root: URL
    ) throws -> PluginManifest {
        let source = root.appendingPathComponent(
            "ctranslate-source-\(version)",
            isDirectory: true
        )
        let modelDirectory = source.appendingPathComponent(
            "model",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: modelDirectory,
            withIntermediateDirectories: true
        )
        for file in [
            "model.bin",
            "config.json",
            "shared_vocabulary.json",
            "source.spm",
            "target.spm",
        ] {
            try Data().write(
                to: modelDirectory.appendingPathComponent(file)
            )
        }

        let archive = root.appendingPathComponent(
            "ctranslate-\(version).zip"
        )
        let placeholder = PluginManifest(
            id: ManagedTranslationModelIDs.opusMT,
            type: .translation,
            name: "OPUS-MT Test",
            version: version,
            runtime: "ctranslate2-data",
            sizeBytes: 0,
            sha256: "PLACEHOLDER",
            url: archive,
            license: "MIT",
            minRAMBytes: 0,
            revision: "test",
            source: .catalog
        )
        try JSONEncoder().encode(placeholder).write(
            to: source.appendingPathComponent(PluginManifest.fileName)
        )
        try createArchive(from: source, at: archive)
        let data = try Data(contentsOf: archive)
        let digest = SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
        return PluginManifest(
            id: placeholder.id,
            type: placeholder.type,
            name: placeholder.name,
            version: placeholder.version,
            runtime: placeholder.runtime,
            sizeBytes: Int64(data.count),
            sha256: digest,
            url: archive,
            license: placeholder.license,
            minRAMBytes: placeholder.minRAMBytes,
            revision: placeholder.revision,
            source: placeholder.source
        )
    }
}

@MainActor
private struct SystemTranslationModelTestContext {
    let model: MainWindowModel
    let suiteName: String
    let defaults: UserDefaults
    let root: URL

    func cleanup() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
private func makeContext(
    selectedModelID: String =
        TranslationSelectionStore.defaultModelID
) throws -> SystemTranslationModelTestContext {
    let suiteName =
        "SystemTranslationModelTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    selectTranslationModelForTests(selectedModelID, in: defaults)
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(
            "SystemTranslationModelTests-\(UUID().uuidString)",
            isDirectory: true
        )
    return SystemTranslationModelTestContext(
        model: MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil,
            defaults: defaults
        ),
        suiteName: suiteName,
        defaults: defaults,
        root: root
    )
}

@MainActor
private struct MultilingualContext {
    let model: MainWindowModel
    let store: TranslationSelectionStore
    let defaults: UserDefaults
    let suiteName: String
    let root: URL

    func cleanup() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
private final class TranslationTargetSwitchProbe {
    private var japaneseSwitchCount = 0
    private var firstJapaneseSwitchStarted: CheckedContinuation<Void, Never>?
    private var firstJapaneseSwitchRelease: CheckedContinuation<Void, Never>?

    func respond(
        to target: TranslationTarget
    ) async -> TranslationReadiness {
        guard target == .japanese else {
            return .ready(target)
        }
        japaneseSwitchCount += 1
        guard japaneseSwitchCount == 1 else {
            return .ready(target)
        }
        firstJapaneseSwitchStarted?.resume()
        firstJapaneseSwitchStarted = nil
        await withCheckedContinuation {
            firstJapaneseSwitchRelease = $0
        }
        return .superseded
    }

    func waitUntilFirstJapaneseSwitchStarts() async {
        guard japaneseSwitchCount == 0 else { return }
        await withCheckedContinuation {
            firstJapaneseSwitchStarted = $0
        }
    }

    func releaseFirstJapaneseSwitch() {
        firstJapaneseSwitchRelease?.resume()
        firstJapaneseSwitchRelease = nil
    }
}

@MainActor
private final class TranslationModelSelectionProbe {
    private var modelASelectionCount = 0
    private var firstModelASelectionStarted: CheckedContinuation<Void, Never>?
    private var firstModelASelectionRelease: CheckedContinuation<Void, Never>?

    func respond(
        modelID: String,
        target: TranslationTarget
    ) async -> TranslationReadiness {
        guard modelID == "model-a" else {
            return .ready(target)
        }
        modelASelectionCount += 1
        guard modelASelectionCount == 1 else {
            return .ready(target)
        }
        firstModelASelectionStarted?.resume()
        firstModelASelectionStarted = nil
        await withCheckedContinuation {
            firstModelASelectionRelease = $0
        }
        return .superseded
    }

    func waitUntilFirstModelSelectionStarts() async {
        guard modelASelectionCount == 0 else { return }
        await withCheckedContinuation {
            firstModelASelectionStarted = $0
        }
    }

    func releaseFirstModelSelection() {
        firstModelASelectionRelease?.resume()
        firstModelASelectionRelease = nil
    }
}

@MainActor
private final class SystemTranslationPreparationProbe {
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var isStarted = false
    private var isReleased = false

    func prepare() async -> SystemTranslationAvailability {
        isStarted = true
        startedContinuation?.resume()
        startedContinuation = nil
        if !isReleased {
            await withCheckedContinuation {
                releaseContinuation = $0
            }
        }
        return .installed
    }

    func waitUntilStarted() async {
        guard !isStarted else { return }
        await withCheckedContinuation {
            startedContinuation = $0
        }
    }

    func release() {
        isReleased = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

@MainActor
private func selectTranslationModelForTests(
    _ modelID: String,
    in defaults: UserDefaults
) {
    let store = TranslationSelectionStore(defaults: defaults)
    store.migrateIfNeeded()
    store.selectModel(modelID, for: .english)
}

@MainActor
private func translationSelectionForTests(
    in defaults: UserDefaults
) -> String {
    TranslationSelectionStore(defaults: defaults)
        .selectedModelID(for: .english)
}

@MainActor
private func makeMultilingualContext() throws -> MultilingualContext {
    let suiteName = "GlintMultilingualUI.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    let store = TranslationSelectionStore(defaults: defaults)
    store.migrateIfNeeded()
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(suiteName, isDirectory: true)
    return MultilingualContext(
        model: MainWindowModel(
            pluginManager: PluginManager(baseDirectory: root),
            catalogURL: nil,
            defaults: defaults,
            translationSelectionStore: store
        ),
        store: store,
        defaults: defaults,
        suiteName: suiteName,
        root: root
    )
}
