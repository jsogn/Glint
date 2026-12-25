import CryptoKit
import Foundation
import GlintCore
import GlintDictionary
import XCTest
@testable import GlintPlugins

final class PluginCatalogServiceTests: XCTestCase {
    func testModelDownloadsPreferMirrorThenFallbackInternationally() {
        let manifestURL = URL(
            string: "https://huggingface.co/mlx-community/Hy-MT2-1.8B-4bit"
        )!
        let endpoints = PluginCatalogService.huggingFaceEndpoints(
            for: manifestURL,
            environment: [:]
        )
        XCTAssertEqual(
            endpoints.compactMap(\.host),
            ["hf-mirror.com", "huggingface.co"]
        )

        let overridden = PluginCatalogService.huggingFaceEndpoints(
            for: manifestURL,
            environment: [
                "GLINT_HF_ENDPOINT": "https://preferred.example",
                "GLINT_HF_MIRROR": "https://cn.example",
            ]
        )
        XCTAssertEqual(
            overridden.compactMap(\.host),
            ["preferred.example", "cn.example", "huggingface.co"]
        )
    }

    func testMLXDownloadProgressUsesBytesWhenOneFileDominates() {
        let totalBytes: Int64 = 1_017_375_718
        let smallFilesBytes: Int64 = 14_567
        let modelBytes: Int64 = 1_007_776_125

        let afterSmallFiles = MLXDownloadProgress.fraction(
            completedBytes: smallFilesBytes,
            currentFileBytes: 0,
            totalBytes: totalBytes,
            completedFiles: 5,
            totalFiles: 9
        )
        let halfwayThroughModel = MLXDownloadProgress.fraction(
            completedBytes: smallFilesBytes,
            currentFileBytes: modelBytes / 2,
            totalBytes: totalBytes,
            completedFiles: 5,
            totalFiles: 9
        )

        XCTAssertLessThan(afterSmallFiles, 0.03)
        XCTAssertGreaterThan(halfwayThroughModel, afterSmallFiles)
        XCTAssertLessThan(halfwayThroughModel, 0.5)
    }

    func testMLXDownloadProgressIsContinuousAtFileBoundary() {
        let totalBytes: Int64 = 1_017_375_718
        let smallFilesBytes: Int64 = 14_567
        let modelBytes: Int64 = 1_007_776_125

        let beforeBoundary = MLXDownloadProgress.fraction(
            completedBytes: smallFilesBytes,
            currentFileBytes: modelBytes,
            totalBytes: totalBytes,
            completedFiles: 5,
            totalFiles: 9
        )
        let afterBoundary = MLXDownloadProgress.fraction(
            completedBytes: smallFilesBytes + modelBytes,
            currentFileBytes: 0,
            totalBytes: totalBytes,
            completedFiles: 6,
            totalFiles: 9
        )

        XCTAssertEqual(
            beforeBoundary,
            afterBoundary,
            accuracy: 0.000_001
        )
    }

    func testMLXDownloadProgressFallsBackToFileCountWithoutSizes() {
        XCTAssertEqual(
            MLXDownloadProgress.fraction(
                completedBytes: 0,
                currentFileBytes: 0,
                totalBytes: 0,
                completedFiles: 5,
                totalFiles: 9
            ),
            0.02 + 0.88 * 5 / 9,
            accuracy: 0.000_001
        )
    }

    private func dictionaryArchive(in root: URL) throws -> URL {
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("dictionary".utf8).write(to: source.appendingPathComponent("dictionary.sqlite3"))
        let archive = root.appendingPathComponent("plugin.zip")
        let embedded = PluginManifest(
            id: "test-dictionary", type: .dictionary, name: "Test Dictionary",
            version: "1.0", runtime: "sqlite-v1", sizeBytes: 0, sha256: "placeholder",
            url: archive, license: "MIT", minRAMBytes: 0,
            translationTargets: [.french, .german], role: .authoritative, priority: 0
        )
        try JSONEncoder().encode(embedded).write(to: source.appendingPathComponent(PluginManifest.fileName))
        try createArchive(from: source, at: archive)
        return archive
    }

    private func catalogEntry(
        for archive: URL,
        targets: [TranslationTarget]? = nil,
        role: DictionaryRouteRole? = nil,
        priority: Int? = nil
    ) throws -> PluginManifest {
        let data = try Data(contentsOf: archive)
        return PluginManifest(
            id: "test-dictionary", type: .dictionary, name: "Test Dictionary",
            version: "1.0", runtime: "sqlite-v1", sizeBytes: Int64(data.count), sha256: sha256(data),
            url: archive, license: "MIT", minRAMBytes: 0,
            translationTargets: targets, role: role, priority: priority
        )
    }

    func testFetchInstallAndUninstallLocalCatalogPlugin() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try dictionaryArchive(in: root)
        let finalManifest = try catalogEntry(for: archive)
        let catalogURL = root.appendingPathComponent("catalog.json")
        try JSONEncoder().encode(
            ["plugins": [finalManifest]]
        ).write(to: catalogURL)
        let manager = PluginManager(baseDirectory: root)
        let service = PluginCatalogService(manager: manager)

        let catalog = try await service.fetchCatalog(from: catalogURL)
        XCTAssertEqual(catalog.map(\.id), ["test-dictionary"])
        let progressCollector = InstallProgressCollector()
        let resolved = try await service.install(finalManifest) {
            progressCollector.append($0)
        }
        let progress = progressCollector.values
        XCTAssertEqual(progress.first?.phase, .preparing)
        XCTAssertEqual(progress.last?.fraction, 1)
        XCTAssertEqual(
            progress.map(\.fraction),
            progress.map(\.fraction).sorted()
        )
        let installed = await manager.installedPlugins()
        XCTAssertEqual(installed, [resolved])
        XCTAssertEqual(resolved.id, finalManifest.id)
        XCTAssertEqual(resolved.sha256, finalManifest.sha256)
        XCTAssertEqual(resolved.sizeBytes, finalManifest.sizeBytes)
        XCTAssertEqual(resolved.translationTargets, [.french, .german])
        XCTAssertEqual(resolved.role, .authoritative)
        XCTAssertEqual(resolved.priority, 0)
        try await service.uninstall(id: finalManifest.id)
        let remaining = await manager.installedPlugins()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testDictionaryRoutingConflictsLeaveInstalledCopyUntouched() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = try dictionaryArchive(in: root)
        let manager = PluginManager(baseDirectory: root)
        let service = PluginCatalogService(manager: manager)
        let entry = try catalogEntry(for: archive, targets: [.german, .french])
        let installed = try await service.install(entry)
        XCTAssertEqual(installed.translationTargets, entry.translationTargets)
        XCTAssertEqual(installed.role, .authoritative)
        XCTAssertEqual(installed.priority, 0)

        for conflict in [
            try catalogEntry(for: archive, targets: [.english]),
            try catalogEntry(for: archive, role: .fallback),
            try catalogEntry(for: archive, priority: 2),
        ] {
            do {
                _ = try await service.install(conflict)
                XCTFail("Conflicting dictionary routing must be rejected")
            } catch PluginCatalogError.manifestMismatch {}
            let current = await manager.installedPlugins()
            XCTAssertEqual(current, [installed])
        }
    }

    func testCatalogFetchUsesConditionalRequest() async throws {
        let body = Data(#"{"plugins":[]}"#.utf8)
        StubURLProtocol.handler = { request in
            guard let url = request.url else { return nil }
            if request.value(forHTTPHeaderField: "If-None-Match")
                == "\"catalog-v1\""
            {
                return (
                    HTTPURLResponse(
                        url: url,
                        statusCode: 304,
                        httpVersion: nil,
                        headerFields: [
                            "ETag": "\"catalog-v1\""
                        ]
                    )!,
                    Data()
                )
            }
            return (
                HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: [
                        "ETag": "\"catalog-v1\"",
                        "Last-Modified": "Wed, 21 Oct 2026 10:00:00 GMT",
                    ]
                )!,
                body
            )
        }
        defer { StubURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let service = PluginCatalogService(
            manager: PluginManager(
                baseDirectory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(
                        "GlintCatalogETag-\(UUID().uuidString)"
                    )
            ),
            session: URLSession(configuration: configuration)
        )
        let url = URL(string: "https://example.com/catalog.json")!

        let first = try await service.fetchCatalogResult(from: url)
        XCTAssertFalse(first.isNotModified)
        XCTAssertEqual(first.etag, "\"catalog-v1\"")
        XCTAssertEqual(
            first.lastModified,
            "Wed, 21 Oct 2026 10:00:00 GMT"
        )

        let second = try await service.fetchCatalogResult(
            from: url,
            etag: first.etag,
            lastModified: first.lastModified
        )
        XCTAssertTrue(second.isNotModified)
        XCTAssertTrue(second.plugins.isEmpty)
    }

    func testRemovingMissingPluginThrows() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlintMissingPlugin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = PluginManager(baseDirectory: root)

        do {
            try await manager.remove(id: "missing-plugin")
            XCTFail("Removing a missing plugin should fail")
        } catch let error as PluginManagerError {
            guard case .pluginNotFound = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testRejectsDownloadedCTranslatePlugin() async {
        let manifest = PluginManifest(
            id: "unsafe-ct2",
            type: .translation,
            name: "Unsafe CT2",
            version: "1.0",
            runtime: "ctranslate2",
            sizeBytes: 1,
            sha256: "unused",
            url: URL(string: "https://example.com/plugin.zip")!,
            license: "MIT",
            minRAMBytes: 0
        )
        let service = PluginCatalogService()

        do {
            _ = try await service.install(manifest)
            XCTFail("Downloaded CTranslate2 plugins must be rejected")
        } catch let error as PluginCatalogError {
            XCTAssertEqual(error, .unsupportedRuntime)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testModelScopeSnapshotInstallsBeforeHuggingFaceFallback() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelScopeCatalog-\(UUID().uuidString)"
            )
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )

        let payloads: [String: Data] = [
            "config.json": Data("{}".utf8),
            "tokenizer.json": Data("{\"tokenizer\":true}".utf8),
            "model.safetensors": Data([0x01, 0x02, 0x03, 0x04]),
        ]
        let snapshotFiles = payloads.map { path, data in
            [
                "Path": path,
                "Size": data.count,
                "Sha256": sha256(data),
                "Revision": "modelscope-revision",
                "Type": "blob",
            ] as [String: Any]
        }
        let snapshotData = try JSONSerialization.data(
            withJSONObject: [
                "Data": ["Files": snapshotFiles]
            ]
        )
        let requestCollector = RequestHostCollector()
        StubURLProtocol.handler = { request in
            guard let url = request.url else { return nil }
            requestCollector.append(url.host)
            guard url.host == "modelscope.cn" else { return nil }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            if url.path
                == "/api/v1/models/example/model/repo/files"
            {
                return (response, snapshotData)
            }
            if url.path.contains(
                "/models/example/model/resolve/modelscope-revision/"
            ),
                let data = payloads[url.lastPathComponent]
            {
                return (response, data)
            }
            return nil
        }
        defer { StubURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let manager = PluginManager(baseDirectory: root)
        let service = PluginCatalogService(
            manager: manager,
            session: URLSession(configuration: configuration)
        )
        let modelscopeURL = URL(
            string: "https://modelscope.cn/models/example/model"
        )!
        let manifest = PluginManifest(
            id: "modelscope-test-model",
            type: .translation,
            name: "ModelScope Test Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: Int64(payloads.values.map(\.count).reduce(0, +)),
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/model"
            )!,
            license: "APACHE-2.0",
            minRAMBytes: 0,
            modelscopeURL: modelscopeURL
        )
        let progressCollector = InstallProgressCollector()

        let installed = try await service.install(manifest) {
            progressCollector.append($0)
        }

        XCTAssertEqual(installed.modelscopeURL, modelscopeURL)
        XCTAssertFalse(requestCollector.values.isEmpty)
        XCTAssertTrue(
            requestCollector.values.allSatisfy {
                $0 == "modelscope.cn"
            }
        )
        XCTAssertEqual(
            progressCollector.values.first?.sourceHost,
            "modelscope.cn"
        )
    }

    func testPinnedMLXSnapshotDoesNotUseMutableModelScopeMaster()
        async throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintPinnedModelCatalog-\(UUID().uuidString)"
            )
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )

        let payloads: [String: Data] = [
            "config.json": Data(#"{"model_type":"qwen3"}"#.utf8),
            "tokenizer.json": Data("{\"tokenizer\":true}".utf8),
            "model.safetensors": Data([0x01, 0x02, 0x03, 0x04]),
        ]
        let snapshotFiles = payloads.map { path, data in
            [
                "rfilename": path,
                "size": data.count,
                "lfs": path == "model.safetensors"
                    ? ["sha256": sha256(data)]
                    : nil,
            ].compactMapValues { $0 }
        }
        let snapshotData = try JSONSerialization.data(
            withJSONObject: ["siblings": snapshotFiles]
        )
        let requestCollector = RequestHostCollector()
        StubURLProtocol.handler = { request in
            guard let url = request.url else { return nil }
            requestCollector.append(url.host)
            guard url.host == "hf-mirror.com" else { return nil }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            if url.path
                == "/api/models/example/model/revision/pinned-revision"
            {
                return (response, snapshotData)
            }
            if url.path.contains(
                "/example/model/resolve/pinned-revision/"
            ),
                let data = payloads[url.lastPathComponent]
            {
                return (response, data)
            }
            return nil
        }
        defer { StubURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let manager = PluginManager(baseDirectory: root)
        let service = PluginCatalogService(
            manager: manager,
            session: URLSession(configuration: configuration)
        )
        let manifest = PluginManifest(
            id: "pinned-model",
            type: .translation,
            name: "Pinned Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: Int64(payloads.values.map(\.count).reduce(0, +)),
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/model"
            )!,
            license: "MIT",
            minRAMBytes: 0,
            revision: "pinned-revision",
            modelscopeURL: URL(
                string: "https://modelscope.cn/models/example/model"
            )!
        )

        _ = try await service.install(manifest)

        XCTAssertEqual(
            Set(requestCollector.values.compactMap { $0 }),
            ["hf-mirror.com"]
        )
    }

    func testMLXSnapshotRejectsOverflowingFileSize() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintOverflowingModelCatalog-\(UUID().uuidString)"
            )
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )

        let snapshotData = try JSONSerialization.data(
            withJSONObject: [
                "siblings": [
                    [
                        "rfilename": "config.json",
                        "size": 1,
                    ],
                    [
                        "rfilename": "model-a.safetensors",
                        "size": Int64.max,
                    ],
                    [
                        "rfilename": "model-b.safetensors",
                        "size": 1,
                    ],
                    [
                        "rfilename": "tokenizer.json",
                        "size": 1,
                    ],
                ]
            ]
        )
        StubURLProtocol.handler = { request in
            guard let url = request.url,
                ["hf-mirror.com", "huggingface.co"].contains(url.host),
                url.path
                    == "/api/models/example/overflow/revision/overflow-revision"
            else {
                return nil
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, snapshotData)
        }
        defer { StubURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let service = PluginCatalogService(
            manager: PluginManager(baseDirectory: root),
            session: URLSession(configuration: configuration)
        )
        let manifest = PluginManifest(
            id: "overflow-model",
            type: .translation,
            name: "Overflow Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: 0,
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/overflow"
            )!,
            license: "MIT",
            minRAMBytes: 0,
            revision: "overflow-revision"
        )

        do {
            _ = try await service.install(manifest)
            XCTFail("Expected overflowing file size to be rejected")
        } catch let error as PluginCatalogError {
            XCTAssertEqual(error, .invalidModelSnapshot)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testMLXSnapshotUpgradeRetainsPreviousRevisionForRollback()
        async throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintMLXUpgradeRollback-\(UUID().uuidString)"
            )
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )

        let payloads: [String: Data] = [
            "config.json": Data(#"{"model_type":"qwen3"}"#.utf8),
            "tokenizer.json": Data("{\"tokenizer\":true}".utf8),
            "model.safetensors": Data([0x11, 0x22, 0x33]),
        ]
        let snapshotFiles = payloads.map { path, data in
            [
                "rfilename": path,
                "size": data.count,
                "lfs": path == "model.safetensors"
                    ? ["sha256": sha256(data)]
                    : nil,
            ].compactMapValues { $0 }
        }
        let snapshotData = try JSONSerialization.data(
            withJSONObject: ["siblings": snapshotFiles]
        )
        StubURLProtocol.handler = { request in
            guard let url = request.url,
                url.host == "hf-mirror.com"
            else {
                return nil
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            if url.path.hasPrefix("/api/models/example/model/revision/") {
                return (response, snapshotData)
            }
            if url.path.contains("/example/model/resolve/"),
                let data = payloads[url.lastPathComponent]
            {
                return (response, data)
            }
            return nil
        }
        defer { StubURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let manager = PluginManager(baseDirectory: root)
        let service = PluginCatalogService(
            manager: manager,
            session: URLSession(configuration: configuration)
        )
        let first = PluginManifest(
            id: "rollback-model",
            type: .translation,
            name: "Rollback Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: Int64(payloads.values.map(\.count).reduce(0, +)),
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/model"
            )!,
            license: "MIT",
            minRAMBytes: 0,
            revision: "revision-one"
        )
        let second = PluginManifest(
            id: first.id,
            type: first.type,
            name: first.name,
            version: first.version,
            runtime: first.runtime,
            sizeBytes: first.sizeBytes,
            sha256: first.sha256,
            url: first.url,
            license: first.license,
            minRAMBytes: first.minRAMBytes,
            revision: "revision-two"
        )

        _ = try await service.install(first)
        _ = try await service.install(second)

        let hasPendingUpgrade = await manager.hasPendingUpgrade()
        let updatedRevision = await manager.installedPlugin(
            id: first.id
        )?.revision
        XCTAssertTrue(hasPendingUpgrade)
        XCTAssertEqual(updatedRevision, "revision-two")

        try await manager.rollbackPendingUpgrade()

        let restoredRevision = await manager.installedPlugin(
            id: first.id
        )?.revision
        XCTAssertEqual(restoredRevision, "revision-one")
    }

    func testMLXInstallFailurePreservesDownloadedSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintMLXInstallFailure-\(UUID().uuidString)"
            )
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )

        let modelData = Data([0x11, 0x22, 0x33, 0x44])
        let payloads: [String: Data] = [
            "config.json": Data(#"{"model_type":"qwen3"}"#.utf8),
            "model.safetensors": modelData,
            "tokenizer.json": Data("{\"tokenizer\":true}".utf8),
        ]
        let snapshotData = try JSONSerialization.data(
            withJSONObject: [
                "siblings": payloads.map { path, data in
                    [
                        "rfilename": path,
                        "size": data.count,
                        "lfs": path == "model.safetensors"
                            ? ["sha256": sha256(data)]
                            : nil,
                    ].compactMapValues { $0 }
                }
            ]
        )
        StubURLProtocol.handler = { request in
            guard let url = request.url else { return nil }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            if url.path.hasPrefix(
                "/api/models/example/model/revision/"
            ) {
                return (response, snapshotData)
            }
            guard let data = payloads[url.lastPathComponent] else {
                return nil
            }
            return (response, data)
        }
        defer { StubURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let service = PluginCatalogService(
            manager: PluginManager(baseDirectory: root),
            session: URLSession(configuration: configuration)
        )
        let manifest = PluginManifest(
            id: "../invalid-model",
            type: .translation,
            name: "Invalid Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: Int64(
                payloads.values.map(\.count).reduce(0, +)
            ),
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/model"
            )!,
            license: "MIT",
            minRAMBytes: 0,
            revision: "install-failure-revision"
        )

        do {
            _ = try await service.install(manifest)
            XCTFail("Invalid plugin identifier must fail installation")
        } catch PluginManagerError.invalidPluginID {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: []
        )
        var preservedModelData: Data?
        while let url = enumerator?.nextObject() as? URL {
            if url.lastPathComponent == "model.safetensors" {
                preservedModelData = try Data(contentsOf: url)
                break
            }
        }
        XCTAssertEqual(preservedModelData, modelData)
    }

    func testModelScopeFailureFallsBackToHuggingFaceMirror() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintModelScopeFallback-\(UUID().uuidString)"
            )
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )

        let payloads: [String: Data] = [
            "config.json": Data("{}".utf8),
            "tokenizer.json": Data("{\"tokenizer\":true}".utf8),
            "model.safetensors": Data([0x05, 0x06, 0x07]),
        ]
        let snapshotFiles = payloads.map { path, data in
            [
                "rfilename": path,
                "size": data.count,
                "lfs": ["sha256": sha256(data)],
            ] as [String: Any]
        }
        let snapshotData = try JSONSerialization.data(
            withJSONObject: ["siblings": snapshotFiles]
        )
        let requestCollector = RequestHostCollector()
        StubURLProtocol.handler = { request in
            guard let url = request.url else { return nil }
            requestCollector.append(url.host)
            let response = HTTPURLResponse(
                url: url,
                statusCode: url.host == "modelscope.cn" ? 404 : 200,
                httpVersion: nil,
                headerFields: nil
            )!
            if url.host == "modelscope.cn",
                url.path
                    == "/api/v1/models/example/model/repo/files"
            {
                return (response, Data())
            }
            guard url.host == "hf-mirror.com" else { return nil }
            if url.path.contains("/api/models/") {
                return (response, snapshotData)
            }
            if let data = payloads[url.lastPathComponent] {
                return (response, data)
            }
            return nil
        }
        defer { StubURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let manager = PluginManager(baseDirectory: root)
        let service = PluginCatalogService(
            manager: manager,
            session: URLSession(configuration: configuration)
        )
        let manifest = PluginManifest(
            id: "modelscope-fallback-test",
            type: .translation,
            name: "ModelScope Fallback Test",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: Int64(payloads.values.map(\.count).reduce(0, +)),
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/model"
            )!,
            license: "APACHE-2.0",
            minRAMBytes: 0,
            modelscopeURL: URL(
                string: "https://modelscope.cn/models/example/model"
            )!
        )
        let progressCollector = InstallProgressCollector()

        _ = try await service.install(manifest) {
            progressCollector.append($0)
        }

        let hosts = requestCollector.values
        XCTAssertTrue(hosts.contains("modelscope.cn"))
        XCTAssertTrue(hosts.contains("hf-mirror.com"))
        let progressHosts = Set(
            progressCollector.values.compactMap(\.sourceHost)
        )
        XCTAssertTrue(progressHosts.contains("modelscope.cn"))
        XCTAssertTrue(progressHosts.contains("hf-mirror.com"))
    }

    func testLargeDownloadReportsProgressBeforeFileCompletes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintChunkedProgress-\(UUID().uuidString)"
            )
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )

        let modelData = Data(
            repeating: 0x5A,
            count: 3_000_000
        )
        let payloads: [String: Data] = [
            "config.json": Data("{}".utf8),
            "tokenizer.json": Data("{\"tokenizer\":true}".utf8),
            "zz-model.safetensors": modelData,
        ]
        let snapshotFiles = payloads.map { path, data in
            [
                "Path": path,
                "Size": data.count,
                "Sha256": sha256(data),
                "Revision": "modelscope-revision",
                "Type": "blob",
            ] as [String: Any]
        }
        let snapshotData = try JSONSerialization.data(
            withJSONObject: [
                "Data": ["Files": snapshotFiles]
            ]
        )
        ChunkedURLProtocol.handler = { request in
            guard let url = request.url else { return nil }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            if url.path.hasSuffix("/repo/files") {
                return (response, snapshotData)
            }
            if let data = payloads[url.lastPathComponent] {
                return (response, data)
            }
            return nil
        }
        defer { ChunkedURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedURLProtocol.self]
        let manager = PluginManager(baseDirectory: root)
        let service = PluginCatalogService(
            manager: manager,
            session: URLSession(configuration: configuration)
        )
        let manifest = PluginManifest(
            id: "chunked-progress-test",
            type: .translation,
            name: "Chunked Progress Test",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: Int64(payloads.values.map(\.count).reduce(0, +)),
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/model"
            )!,
            license: "APACHE-2.0",
            minRAMBytes: 0,
            modelscopeURL: URL(
                string: "https://modelscope.cn/models/example/model"
            )!
        )
        let progressCollector = InstallProgressCollector()

        _ = try await service.install(manifest) {
            progressCollector.append($0)
        }

        XCTAssertTrue(
            progressCollector.values.contains {
                $0.phase == .downloading
                    && $0.fraction > 0.1
                    && $0.fraction < 0.85
            }
        )
    }

    func testDictionaryArchiveRequiresRuntimeFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintRuntimeFiles-\(UUID().uuidString)",
                isDirectory: true
            )
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let manifest = PluginManifest(
            id: "test-dictionary",
            type: .dictionary,
            name: "Test Dictionary",
            version: "1.0",
            runtime: "sqlite-v1",
            sizeBytes: 1,
            sha256: "test",
            url: URL(string: "https://example.com/plugin.zip")!,
            license: "MIT",
            minRAMBytes: 0
        )

        XCTAssertFalse(
            PluginCatalogService.hasRequiredRuntimeFiles(
                for: manifest,
                in: directory
            )
        )
        XCTAssertTrue(
            FileManager.default.createFile(
                atPath: directory.appendingPathComponent(
                    "dictionary.sqlite3"
                ).path,
                contents: Data()
            )
        )
        XCTAssertTrue(
            PluginCatalogService.hasRequiredRuntimeFiles(
                for: manifest,
                in: directory
            )
        )
    }

    func testOnlyManagedOPUSModelCanUseDownloadedCTranslateData() {
        let managed = PluginManifest(
            id: "mt-opus-zh-en",
            type: .translation,
            name: "OPUS-MT Chinese-English",
            version: "0.1.0",
            runtime: "ctranslate2-data",
            sizeBytes: 1,
            sha256: "test",
            url: URL(string: "https://example.com/opus.zip")!,
            license: "CC-BY-4.0",
            minRAMBytes: 0
        )
        let unmanaged = PluginManifest(
            id: "arbitrary-ct2",
            type: .translation,
            name: "Arbitrary",
            version: "1.0",
            runtime: "ctranslate2-data",
            sizeBytes: 1,
            sha256: "test",
            url: URL(string: "https://example.com/arbitrary.zip")!,
            license: "MIT",
            minRAMBytes: 0
        )

        XCTAssertTrue(
            PluginRuntimePolicy.supportsDownloadedRuntime(managed)
        )
        XCTAssertFalse(
            PluginRuntimePolicy.supportsDownloadedRuntime(unmanaged)
        )
    }

    func testOPUSArchiveRequiresAllModelDataFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintOPUSRuntimeFiles-\(UUID().uuidString)",
                isDirectory: true
            )
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("model"),
            withIntermediateDirectories: true
        )
        let manifest = PluginManifest(
            id: "mt-opus-zh-en",
            type: .translation,
            name: "OPUS-MT Chinese-English",
            version: "0.1.0",
            runtime: "ctranslate2-data",
            sizeBytes: 1,
            sha256: "test",
            url: URL(string: "https://example.com/opus.zip")!,
            license: "CC-BY-4.0",
            minRAMBytes: 0
        )

        XCTAssertFalse(
            PluginCatalogService.hasRequiredRuntimeFiles(
                for: manifest,
                in: directory
            )
        )
        for name in [
            "model.bin",
            "config.json",
            "shared_vocabulary.json",
            "source.spm",
            "target.spm",
        ] {
            XCTAssertTrue(
                FileManager.default.createFile(
                    atPath: directory.appendingPathComponent(
                        "model/\(name)"
                    ).path,
                    contents: Data()
                )
            )
        }
        XCTAssertTrue(
            PluginCatalogService.hasRequiredRuntimeFiles(
                for: manifest,
                in: directory
            )
        )
    }

    func testManagedOPUSDataPackageInstallsAndUninstalls() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintOPUSPackage-\(UUID().uuidString)",
                isDirectory: true
            )
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent(
            "mt-opus-zh-en",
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
        let embedded = PluginManifest(
            id: "mt-opus-zh-en",
            type: .translation,
            name: "OPUS-MT Chinese-English",
            version: "0.1.0",
            runtime: "ctranslate2-data",
            sizeBytes: 1,
            sha256: "embedded",
            url: URL(string: "https://example.com/opus.zip")!,
            license: "CC-BY-4.0",
            minRAMBytes: 0
        )
        try JSONEncoder().encode(embedded).write(
            to: source.appendingPathComponent(
                PluginManifest.fileName
            )
        )
        for name in [
            "model.bin",
            "config.json",
            "shared_vocabulary.json",
            "source.spm",
            "target.spm",
        ] {
            try Data([0x00]).write(
                to: modelDirectory.appendingPathComponent(name)
            )
        }
        let archive = root.appendingPathComponent("opus.zip")
        try createArchive(from: source, at: archive)
        let archiveData = try Data(contentsOf: archive)
        let digest = SHA256.hash(data: archiveData)
            .map { String(format: "%02x", $0) }
            .joined()
        let manifest = PluginManifest(
            id: embedded.id,
            type: embedded.type,
            name: embedded.name,
            version: embedded.version,
            runtime: embedded.runtime,
            sizeBytes: Int64(archiveData.count),
            sha256: digest,
            url: archive,
            license: embedded.license,
            minRAMBytes: embedded.minRAMBytes
        )
        let manager = PluginManager(
            baseDirectory: root.appendingPathComponent(
                "support",
                isDirectory: true
            )
        )
        let service = PluginCatalogService(manager: manager)

        let installed = try await service.install(manifest)

        XCTAssertEqual(installed.id, "mt-opus-zh-en")
        XCTAssertEqual(installed.runtime, "ctranslate2-data")
        XCTAssertEqual(installed.source, .catalog)
        let installedDirectory = await manager.pluginDirectory(
            for: installed.id
        )
        let modelFile = installedDirectory.appendingPathComponent(
            "model/model.bin"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: modelFile.path
            )
        )

        try await service.uninstall(id: installed.id)

        let remaining = await manager.installedPlugin(id: installed.id)
        XCTAssertNil(remaining)
    }

    func testOptionalSpanishArchiveInstallsQueriesAndUninstalls() async throws {
        var repo = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repo.deleteLastPathComponent() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        var catalog = repo.appendingPathComponent("build/cedict-es/catalog.json")
        if !FileManager.default.fileExists(atPath: catalog.path) {
            // A clean checkout (including CI) uses the same packager with an offline sample.
            let fixture = root.appendingPathComponent("fixture")
            let generator = Process()
            generator.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            generator.currentDirectoryURL = repo
            generator.arguments = [
                "python3", "-B", "Tools/DictionaryLab/test_build_spanish_dictionary.py", "--fixture", fixture.path,
            ]
            try generator.run()
            generator.waitUntilExit()
            XCTAssertEqual(generator.terminationStatus, 0)
            catalog = fixture.appendingPathComponent("catalog.json")
        }
        let manager = PluginManager(baseDirectory: root)
        let service = PluginCatalogService(manager: manager)
        let plugins = try await service.fetchCatalog(from: catalog)
        let entry = try XCTUnwrap(plugins.first { $0.id == "dict-cedict-es" && $0.url.isFileURL })
        let installed = try await service.install(entry)
        XCTAssertEqual(installed.source, .catalog)
        XCTAssertEqual(installed.translationTargets, [.spanish])
        XCTAssertEqual(installed.role, .authoritative)
        XCTAssertEqual(installed.priority, 2)

        let directory = await manager.pluginDirectory(for: installed.id)
        let dictionary = try XCTUnwrap(
            GenericSQLiteDictionary(
                databaseURL: directory.appendingPathComponent(GenericSQLiteDictionary.databaseName),
                sourceLanguage: "zh-Hans",
                targetLanguage: "es"
            )
        )
        let router = DictionaryRouter(routes: [
            DictionaryRoute(
                id: installed.id, priority: 2, directions: [.simplifiedChineseToSpanish], engine: dictionary
            )
        ])
        for (term, expected) in [
            ("学校", "escuela"), ("學校", "escuela"), ("早上好", "¡Buenos días!"),
            ("主机名", "nombre de host"), ("设计", "planear"), ("办", "oficina"),
            ("打开天窗说亮话", "no andarse con rodeos"), ("结合律", "ley asociativa （xy）z = x（yz）"),
        ] {
            let request = TranslationRequest(candidate: Candidate(text: term), direction: .simplifiedChineseToSpanish)
            let result = await router.lookup(request)
            XCTAssertTrue(result?.options.contains { $0.text == expected } == true, term)
        }
        let english = try await dictionary.lookup(
            TranslationRequest(candidate: Candidate(text: "学校"), direction: .simplifiedChineseToEnglish)
        )
        XCTAssertNil(english)
        try await service.uninstall(id: installed.id)
        let remaining = await manager.installedPlugin(id: installed.id)
        XCTAssertNil(remaining)
    }

    func testPublishedOPUSArchiveContainsOnlyInstallableModelData() async throws {
        var repositoryRoot = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 {
            repositoryRoot.deleteLastPathComponent()
        }
        let archive = repositoryRoot.appendingPathComponent(
            "build/dist/mt-opus-zh-en-0.1.0.zip"
        )
        guard FileManager.default.fileExists(atPath: archive.path) else {
            throw XCTSkip(
                "Run scripts/package_opus_model_data.sh before package tests."
            )
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintPublishedOPUS-\(UUID().uuidString)",
                isDirectory: true
            )
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = PluginManager(baseDirectory: root)
        let service = PluginCatalogService(manager: manager)
        let catalog = try await service.fetchCatalog(
            from: repositoryRoot.appendingPathComponent(
                "Resources/catalog.json"
            )
        )
        let published = try XCTUnwrap(
            catalog.first {
                $0.id == "mt-opus-zh-en"
            }
        )
        let localManifest = PluginManifest(
            id: published.id,
            type: published.type,
            name: published.name,
            version: published.version,
            runtime: published.runtime,
            sizeBytes: published.sizeBytes,
            sha256: published.sha256,
            url: archive,
            license: published.license,
            minRAMBytes: published.minRAMBytes,
            summary: published.summary,
            source: .catalog
        )

        let installed = try await service.install(localManifest)
        let installedDirectory = await manager.pluginDirectory(
            for: installed.id
        )

        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: installedDirectory.appendingPathComponent(
                    "model/model.bin"
                ).path
            )
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: installedDirectory.appendingPathComponent(
                    "bin"
                ).path
            )
        )

        try await service.uninstall(id: installed.id)
        let remaining = await manager.installedPlugin(id: installed.id)
        XCTAssertNil(remaining)
    }

    func testRejectsExecutablePluginContent() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlintUnsafePlugin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(
            at: source,
            withIntermediateDirectories: true
        )
        try Data([0xCF, 0xFA, 0xED, 0xFE]).write(
            to: source.appendingPathComponent("payload.dylib")
        )
        let archive = root.appendingPathComponent("unsafe.zip")
        try createArchive(from: source, at: archive)
        let data = try Data(contentsOf: archive)
        let digest = SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
        let manifest = PluginManifest(
            id: "unsafe-content",
            type: .dictionary,
            name: "Unsafe Content",
            version: "1.0",
            runtime: "sqlite-v1",
            sizeBytes: Int64(data.count),
            sha256: digest,
            url: archive,
            license: "MIT",
            minRAMBytes: 0
        )
        let service = PluginCatalogService(
            manager: PluginManager(baseDirectory: root)
        )

        do {
            _ = try await service.install(manifest)
            XCTFail("Executable plugin content must be rejected")
        } catch let error as PluginCatalogError {
            XCTAssertEqual(error, .unsafeContent)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testMLXDownloadResumesPartialFileAfterServiceRestart() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintMLXResume-\(UUID().uuidString)"
            )
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )

        let configData = Data(#"{"model_type":"qwen3"}"#.utf8)
        let tokenizerData = Data("{\"tokenizer\":true}".utf8)
        let modelData = Data(
            (0..<512_000).map { UInt8(truncatingIfNeeded: $0) }
        )
        let payloads: [String: Data] = [
            "config.json": configData,
            "model.safetensors": modelData,
            "tokenizer.json": tokenizerData,
        ]
        let snapshotData = try JSONSerialization.data(
            withJSONObject: [
                "siblings": payloads.map { path, data in
                    [
                        "rfilename": path,
                        "size": data.count,
                        "lfs": path == "model.safetensors"
                            ? ["sha256": sha256(data)]
                            : nil,
                    ].compactMapValues { $0 }
                }
            ]
        )
        let requestLog = RangeRequestLog()

        ResumableStubURLProtocol.handler = { request in
            guard let url = request.url else { return nil }
            requestLog.record(
                path: url.path,
                range: request.value(forHTTPHeaderField: "Range")
            )
            if url.path.hasPrefix("/api/models/example/model/revision/") {
                return .success(
                    response: HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!,
                    data: snapshotData
                )
            }
            guard let payload = payloads[url.lastPathComponent] else {
                return nil
            }
            if url.lastPathComponent == "model.safetensors" {
                return .interrupted(
                    response: self.rangedResponse(
                        for: request,
                        data: payload
                    ),
                    data: self.rangedData(for: request, data: payload),
                    after: 64 * 1024
                )
            }
            return .success(
                response: HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!,
                data: payload
            )
        }
        defer { ResumableStubURLProtocol.handler = nil }

        let manifest = PluginManifest(
            id: "resume-model",
            type: .translation,
            name: "Resume Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: Int64(
                payloads.values.map(\.count).reduce(0, +)
            ),
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/model"
            )!,
            license: "MIT",
            minRAMBytes: 0,
            revision: "resume-revision"
        )
        let manager = PluginManager(baseDirectory: root)
        let firstService = PluginCatalogService(
            manager: manager,
            session: resumableTestSession()
        )

        do {
            _ = try await firstService.install(manifest)
            XCTFail("The interrupted initial download must fail")
        } catch {}

        ResumableStubURLProtocol.handler = { request in
            guard let url = request.url else { return nil }
            requestLog.record(
                path: url.path,
                range: request.value(forHTTPHeaderField: "Range")
            )
            if url.path.hasPrefix("/api/models/example/model/revision/") {
                return .success(
                    response: HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!,
                    data: snapshotData
                )
            }
            guard let payload = payloads[url.lastPathComponent] else {
                return nil
            }
            return .success(
                response: self.rangedResponse(for: request, data: payload),
                data: self.rangedData(for: request, data: payload)
            )
        }

        let secondService = PluginCatalogService(
            manager: manager,
            session: resumableTestSession()
        )
        _ = try await secondService.install(manifest)

        let modelRequests = requestLog.values.filter {
            $0.path.hasSuffix("/model.safetensors")
        }
        XCTAssertGreaterThanOrEqual(modelRequests.count, 3)
        XCTAssertNil(modelRequests[0].range)
        XCTAssertTrue(
            modelRequests.dropFirst().contains {
                $0.range?.hasPrefix("bytes=") == true
                    && $0.range != "bytes=0-"
            }
        )
        let configRequests = requestLog.values.filter {
            $0.path.hasSuffix("/config.json")
        }
        XCTAssertEqual(configRequests.count, 1)
        let installed = await manager.installedPlugin(id: manifest.id)
        XCTAssertNotNil(installed)
    }

    func testMLXDownloadOverwritesPartialWhenServerIgnoresRange()
        async throws
    {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintMLXIgnoredRange-\(UUID().uuidString)"
            )
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )

        let configData = Data(#"{"model_type":"qwen3"}"#.utf8)
        let tokenizerData = Data("{\"tokenizer\":true}".utf8)
        let modelData = Data(
            (0..<256_000).map { UInt8(truncatingIfNeeded: $0) }
        )
        let payloads: [String: Data] = [
            "config.json": configData,
            "model.safetensors": modelData,
            "tokenizer.json": tokenizerData,
        ]
        let snapshotData = try JSONSerialization.data(
            withJSONObject: [
                "siblings": payloads.map { path, data in
                    [
                        "rfilename": path,
                        "size": data.count,
                        "lfs": path == "model.safetensors"
                            ? ["sha256": sha256(data)]
                            : nil,
                    ].compactMapValues { $0 }
                }
            ]
        )
        let requestLog = RangeRequestLog()
        let manifest = PluginManifest(
            id: "ignored-range-model",
            type: .translation,
            name: "Ignored Range Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: Int64(
                payloads.values.map(\.count).reduce(0, +)
            ),
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/model"
            )!,
            license: "MIT",
            minRAMBytes: 0,
            revision: "ignored-range-revision"
        )

        ResumableStubURLProtocol.handler = { request in
            guard let url = request.url else { return nil }
            requestLog.record(
                path: url.path,
                range: request.value(forHTTPHeaderField: "Range")
            )
            if url.path.hasPrefix("/api/models/example/model/revision/") {
                return .success(
                    response: HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!,
                    data: snapshotData
                )
            }
            guard let payload = payloads[url.lastPathComponent] else {
                return nil
            }
            if url.lastPathComponent == "model.safetensors" {
                return .interrupted(
                    response: self.rangedResponse(
                        for: request,
                        data: payload
                    ),
                    data: self.rangedData(for: request, data: payload),
                    after: 32 * 1024
                )
            }
            return .success(
                response: HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!,
                data: payload
            )
        }
        defer { ResumableStubURLProtocol.handler = nil }

        let manager = PluginManager(baseDirectory: root)
        let firstService = PluginCatalogService(
            manager: manager,
            session: resumableTestSession()
        )
        do {
            _ = try await firstService.install(manifest)
            XCTFail("The interrupted initial download must fail")
        } catch {}

        ResumableStubURLProtocol.handler = { request in
            guard let url = request.url else { return nil }
            requestLog.record(
                path: url.path,
                range: request.value(forHTTPHeaderField: "Range")
            )
            if url.path.hasPrefix("/api/models/example/model/revision/") {
                return .success(
                    response: HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!,
                    data: snapshotData
                )
            }
            guard let payload = payloads[url.lastPathComponent] else {
                return nil
            }
            return .success(
                response: HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!,
                data: payload
            )
        }

        let secondService = PluginCatalogService(
            manager: manager,
            session: resumableTestSession()
        )
        _ = try await secondService.install(manifest)

        let modelRequests = requestLog.values.filter {
            $0.path.hasSuffix("/model.safetensors")
        }
        XCTAssertTrue(
            modelRequests.contains {
                $0.range?.hasPrefix("bytes=") == true
                    && $0.range != "bytes=0-"
            }
        )
        let installed = await manager.installedPlugin(id: manifest.id)
        XCTAssertNotNil(installed)
    }

    func testArchiveDownloadResumesAfterInterruption() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintArchiveResume-\(UUID().uuidString)"
            )
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )

        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(
            at: source,
            withIntermediateDirectories: true
        )
        let dictionaryData = Data(
            (0..<200_000).map { _ in
                UInt8.random(in: UInt8.min...UInt8.max)
            }
        )
        try dictionaryData.write(
            to: source.appendingPathComponent("dictionary.sqlite3")
        )
        let archive = root.appendingPathComponent("plugin.zip")
        try createArchive(from: source, at: archive)
        let initialArchiveData = try Data(contentsOf: archive)

        let remoteURL = URL(
            string: "https://hf-mirror.com/example/plugin.zip"
        )!
        let draftManifest = PluginManifest(
            id: "resumable-dictionary",
            type: .dictionary,
            name: "Resumable Dictionary",
            version: "1.0",
            runtime: "sqlite-v1",
            sizeBytes: Int64(initialArchiveData.count),
            sha256: sha256(initialArchiveData),
            url: remoteURL,
            license: "MIT",
            minRAMBytes: 0
        )
        try JSONEncoder().encode(draftManifest).write(
            to: source.appendingPathComponent("manifest.json")
        )
        try FileManager.default.removeItem(at: archive)
        try createArchive(from: source, at: archive)
        let archiveData = try Data(contentsOf: archive)
        let finalManifest = PluginManifest(
            id: draftManifest.id,
            type: draftManifest.type,
            name: draftManifest.name,
            version: draftManifest.version,
            runtime: draftManifest.runtime,
            sizeBytes: Int64(archiveData.count),
            sha256: sha256(archiveData),
            url: remoteURL,
            license: draftManifest.license,
            minRAMBytes: draftManifest.minRAMBytes,
            translationTargets: [.french], role: .authoritative, priority: 2
        )
        let requestLog = RangeRequestLog()
        ResumableStubURLProtocol.handler = { request in
            guard let url = request.url else { return nil }
            requestLog.record(
                path: url.path,
                range: request.value(forHTTPHeaderField: "Range")
            )
            return .interrupted(
                response: self.rangedResponse(
                    for: request,
                    data: archiveData
                ),
                data: self.rangedData(for: request, data: archiveData),
                after: 32 * 1024
            )
        }
        defer { ResumableStubURLProtocol.handler = nil }

        let manager = PluginManager(baseDirectory: root)
        let firstService = PluginCatalogService(
            manager: manager,
            session: resumableTestSession()
        )
        do {
            _ = try await firstService.install(finalManifest)
            XCTFail("The interrupted archive download must fail")
        } catch {}
        try await waitForPartialFile(
            under: root,
            suffix: "plugin.archive.glint-part"
        )

        ResumableStubURLProtocol.handler = { request in
            guard let url = request.url else { return nil }
            requestLog.record(
                path: url.path,
                range: request.value(forHTTPHeaderField: "Range")
            )
            return .success(
                response: self.rangedResponse(
                    for: request,
                    data: archiveData
                ),
                data: self.rangedData(for: request, data: archiveData)
            )
        }

        let secondService = PluginCatalogService(
            manager: manager,
            session: resumableTestSession()
        )
        _ = try await secondService.install(finalManifest)

        XCTAssertTrue(
            requestLog.values.contains {
                $0.range?.hasPrefix("bytes=") == true
                    && $0.range != "bytes=0-"
            },
            "\(requestLog.values)"
        )
        let installed = await manager.installedPlugin(
            id: finalManifest.id
        )
        XCTAssertEqual(installed, finalManifest)
    }

    func testDiscardDownloadRemovesCancelledPartialDownload() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "GlintMLXCancellation-\(UUID().uuidString)"
            )
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )

        let configData = Data(#"{"model_type":"qwen3"}"#.utf8)
        let tokenizerData = Data("{\"tokenizer\":true}".utf8)
        let modelData = Data(
            (0..<512_000).map { UInt8(truncatingIfNeeded: $0) }
        )
        let payloads: [String: Data] = [
            "config.json": configData,
            "model.safetensors": modelData,
            "tokenizer.json": tokenizerData,
        ]
        let snapshotData = try JSONSerialization.data(
            withJSONObject: [
                "siblings": payloads.map { path, data in
                    [
                        "rfilename": path,
                        "size": data.count,
                        "lfs": path == "model.safetensors"
                            ? ["sha256": sha256(data)]
                            : nil,
                    ].compactMapValues { $0 }
                }
            ]
        )
        ResumableStubURLProtocol.handler = { request in
            guard let url = request.url else { return nil }
            if url.path.hasPrefix("/api/models/example/model/revision/") {
                return .success(
                    response: HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!,
                    data: snapshotData
                )
            }
            guard let payload = payloads[url.lastPathComponent] else {
                return nil
            }
            if url.lastPathComponent == "model.safetensors",
                request.value(forHTTPHeaderField: "Range") == nil
            {
                return .streaming(
                    response: HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: nil,
                        headerFields: nil
                    )!,
                    data: payload,
                    firstChunk: 64 * 1024
                )
            }
            return .success(
                response: self.rangedResponse(for: request, data: payload),
                data: self.rangedData(for: request, data: payload)
            )
        }
        defer { ResumableStubURLProtocol.handler = nil }

        let manifest = PluginManifest(
            id: "cancelled-model",
            type: .translation,
            name: "Cancelled Model",
            version: "1.0",
            runtime: "mlx",
            sizeBytes: Int64(
                payloads.values.map(\.count).reduce(0, +)
            ),
            sha256: "HUGGINGFACE_SNAPSHOT",
            url: URL(
                string: "https://huggingface.co/example/model"
            )!,
            license: "MIT",
            minRAMBytes: 0,
            revision: "cancellation-revision"
        )
        let manager = PluginManager(baseDirectory: root)
        let service = PluginCatalogService(
            manager: manager,
            session: resumableTestSession()
        )
        let installTask = Task {
            try await service.install(manifest)
        }
        try await waitForPartialFile(
            under: root,
            suffix: "model.safetensors.glint-part"
        )
        installTask.cancel()
        do {
            _ = try await installTask.value
            XCTFail("Cancelled installation must fail")
        } catch {}

        XCTAssertTrue(
            try containsPartialDownload(under: root)
        )
        await service.discardDownload(for: manifest.id)
        XCTAssertFalse(
            try containsPartialDownload(under: root)
        )
        let installed = await manager.installedPlugin(id: manifest.id)
        XCTAssertNil(installed)
    }

    private func resumableTestSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResumableStubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func rangedResponse(
        for request: URLRequest,
        data: Data
    ) -> HTTPURLResponse {
        let offset = rangeOffset(from: request) ?? 0
        let status = offset > 0 ? 206 : 200
        var headers = ["Content-Length": String(data.count - offset)]
        if offset > 0 {
            headers["Content-Range"] =
                "bytes \(offset)-\(data.count - 1)/\(data.count)"
        }
        return HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: headers
        )!
    }

    private func rangedData(
        for request: URLRequest,
        data: Data
    ) -> Data {
        data.subdata(in: (rangeOffset(from: request) ?? 0)..<data.count)
    }

    private func rangeOffset(from request: URLRequest) -> Int? {
        guard
            let value = request.value(forHTTPHeaderField: "Range"),
            value.hasPrefix("bytes="),
            let end = value.firstIndex(of: "-")
        else {
            return nil
        }
        return Int(value[value.index(value.startIndex, offsetBy: 6)..<end])
    }

    private func waitForPartialFile(
        under root: URL,
        suffix: String
    ) async throws {
        let fileManager = FileManager.default
        for _ in 0..<100 {
            let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.fileSizeKey],
                options: []
            )
            while let url = enumerator?.nextObject() as? URL {
                guard url.lastPathComponent.hasSuffix(suffix) else {
                    continue
                }
                let size =
                    try? url.resourceValues(
                        forKeys: [.fileSizeKey]
                    ).fileSize
                if let size, size > 0 {
                    return
                }
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Timed out waiting for partial download")
    }

    private func containsPartialDownload(under root: URL) throws -> Bool {
        let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: []
        )
        while let url = enumerator?.nextObject() as? URL {
            if url.lastPathComponent.hasSuffix(".glint-part") {
                return true
            }
        }
        return false
    }

    private func createArchive(from source: URL, at archive: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", source.path, archive.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

private final class ResumableStubURLProtocol: URLProtocol {
    enum StubResponse {
        case success(response: HTTPURLResponse, data: Data)
        case interrupted(
            response: HTTPURLResponse,
            data: Data,
            after: Int
        )
        case streaming(
            response: HTTPURLResponse,
            data: Data,
            firstChunk: Int
        )
    }

    nonisolated(unsafe) static var handler: ((URLRequest) -> StubResponse?)?
    private var sender: ResumableStubSender?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler,
            let result = handler(request)
        else {
            client?.urlProtocol(
                self,
                didFailWithError: URLError(.cannotConnectToHost)
            )
            return
        }
        switch result {
        case let .success(response, data):
            client?.urlProtocol(
                self,
                didReceive: response,
                cacheStoragePolicy: .notAllowed
            )
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case let .interrupted(response, data, after):
            client?.urlProtocol(
                self,
                didReceive: response,
                cacheStoragePolicy: .notAllowed
            )
            let sender = ResumableStubSender(
                urlProtocol: self,
                data: data,
                mode: .interrupt(after: after)
            )
            self.sender = sender
            DispatchQueue.global(qos: .userInitiated).async {
                sender.send()
            }
        case let .streaming(response, data, firstChunk):
            client?.urlProtocol(
                self,
                didReceive: response,
                cacheStoragePolicy: .notAllowed
            )
            let sender = ResumableStubSender(
                urlProtocol: self,
                data: data,
                mode: .stream(firstChunk: firstChunk)
            )
            self.sender = sender
            DispatchQueue.global(qos: .userInitiated).async {
                sender.send()
            }
        }
    }

    override func stopLoading() {
        sender?.stop()
    }
}

private final class ResumableStubSender: @unchecked Sendable {
    enum Mode {
        case interrupt(after: Int)
        case stream(firstChunk: Int)
    }

    private let urlProtocol: URLProtocol
    private let data: Data
    private let mode: Mode
    private let lock = NSLock()
    private var stopped = false

    init(
        urlProtocol: URLProtocol,
        data: Data,
        mode: Mode
    ) {
        self.urlProtocol = urlProtocol
        self.data = data
        self.mode = mode
    }

    func send() {
        switch mode {
        case let .interrupt(after):
            let received = min(after, data.count)
            if received > 0 {
                urlProtocol.client?.urlProtocol(
                    urlProtocol,
                    didLoad: data.prefix(received)
                )
            }
            lock.lock()
            let shouldStop = stopped
            lock.unlock()
            guard !shouldStop else { return }
            Thread.sleep(forTimeInterval: 0.02)
            urlProtocol.client?.urlProtocol(
                urlProtocol,
                didFailWithError: URLError(.networkConnectionLost)
            )
        case let .stream(firstChunk):
            let received = min(firstChunk, data.count)
            if received > 0 {
                urlProtocol.client?.urlProtocol(
                    urlProtocol,
                    didLoad: data.prefix(received)
                )
            }
            while true {
                lock.lock()
                let shouldStop = stopped
                lock.unlock()
                guard !shouldStop else { return }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }
}

private struct RangeRequest {
    let path: String
    let range: String?
}

private final class RangeRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [RangeRequest] = []

    var values: [RangeRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func record(path: String, range: String?) {
        lock.lock()
        storage.append(RangeRequest(path: path, range: range))
        lock.unlock()
    }
}

private final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (HTTPURLResponse, Data)?)?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler,
            let (response, data) = handler(request)
        else {
            client?.urlProtocol(
                self,
                didFailWithError: URLError(.cannotConnectToHost)
            )
            return
        }
        client?.urlProtocol(
            self,
            didReceive: response,
            cacheStoragePolicy: .notAllowed
        )
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class ChunkedURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (HTTPURLResponse, Data)?)?
    private var sender: ChunkedURLProtocolSender?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler,
            let (response, data) = handler(request)
        else {
            client?.urlProtocol(
                self,
                didFailWithError: URLError(.cannotConnectToHost)
            )
            return
        }
        client?.urlProtocol(
            self,
            didReceive: response,
            cacheStoragePolicy: .notAllowed
        )
        let sender = ChunkedURLProtocolSender(
            urlProtocol: self,
            data: data
        )
        self.sender = sender
        DispatchQueue.global(qos: .userInitiated).async {
            sender.send()
        }
    }

    override func stopLoading() {
        sender?.stop()
    }
}

private final class ChunkedURLProtocolSender: @unchecked Sendable {
    private let urlProtocol: URLProtocol
    private let data: Data
    private let lock = NSLock()
    private var stopped = false

    init(urlProtocol: URLProtocol, data: Data) {
        self.urlProtocol = urlProtocol
        self.data = data
    }

    func send() {
        let chunkSize = max(64 * 1024, data.count / 30)
        var offset = 0
        while offset < data.count {
            lock.lock()
            let stopped = stopped
            lock.unlock()
            if stopped { return }
            let end = min(offset + chunkSize, data.count)
            urlProtocol.client?.urlProtocol(
                urlProtocol,
                didLoad: data.subdata(in: offset..<end)
            )
            offset = end
            Thread.sleep(forTimeInterval: 0.01)
        }
        urlProtocol.client?.urlProtocolDidFinishLoading(urlProtocol)
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }
}

private final class InstallProgressCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [PluginInstallProgress] = []

    var values: [PluginInstallProgress] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ progress: PluginInstallProgress) {
        lock.lock()
        storage.append(progress)
        lock.unlock()
    }
}

private final class RequestHostCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String?] = []

    var values: [String?] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ host: String?) {
        lock.lock()
        storage.append(host)
        lock.unlock()
    }
}
