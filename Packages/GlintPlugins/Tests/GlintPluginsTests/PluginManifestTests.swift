import GlintCore
import XCTest
@testable import GlintPlugins

final class PluginManifestTests: XCTestCase {
    func testMissingTranslationTargetsAllowsEveryTarget() throws {
        let manifest = try decodeTranslationManifest(
            translationTargetsJSON: nil
        )

        XCTAssertEqual(
            manifest.availableTranslationTargets,
            TranslationTarget.allCases
        )
    }

    func testExplicitEnglishTargetRemainsRestricted() throws {
        let manifest = try decodeTranslationManifest(
            translationTargetsJSON: #"["en"]"#
        )

        XCTAssertEqual(manifest.translationTargets, [.english])
        XCTAssertEqual(manifest.availableTranslationTargets, [.english])
    }

    func testTranslationTargetsRoundTrip() throws {
        let manifest = try decodeTranslationManifest(
            translationTargetsJSON:
                #"["en", "ja", "es", "fr", "de", "ru"]"#
        )

        XCTAssertEqual(
            manifest.availableTranslationTargets,
            [
                .english,
                .japanese,
                .spanish,
                .french,
                .german,
                .russian,
            ]
        )
    }

    func testManifestDecoding() throws {
        let json = """
            {
              "id": "dict-cedict",
              "type": "dictionary",
              "name": "CC-CEDICT",
              "version": "2026.10",
              "runtime": "sqlite",
              "sizeBytes": 20000000,
              "sha256": "abc",
              "url": "https://example.invalid/dict-cedict.zip",
              "license": "CC-BY-SA-4.0",
              "minRAMBytes": 0,
              "source": "bundled",
              "sourceChecksum": "file-blob",
              "coreUpdateKind": "cedict",
              "revision": "abc123",
              "modelscopeURL": "https://modelscope.cn/models/example/dictionary"
            }
            """
        let manifest = try JSONDecoder().decode(
            PluginManifest.self,
            from: Data(json.utf8)
        )
        XCTAssertEqual(manifest.availableTranslationTargets, [.english])
        XCTAssertNil(manifest.role)
        XCTAssertNil(manifest.priority)
        XCTAssertEqual(manifest.id, "dict-cedict")
        XCTAssertEqual(manifest.type, .dictionary)
        XCTAssertEqual(manifest.source, .bundled)
        XCTAssertEqual(manifest.sourceChecksum, "file-blob")
        XCTAssertEqual(manifest.coreUpdateKind, .cedict)
        XCTAssertEqual(manifest.revision, "abc123")
        XCTAssertEqual(
            manifest.modelscopeURL,
            URL(string: "https://modelscope.cn/models/example/dictionary")
        )
    }

    func testDictionaryRoutingFieldsRoundTrip() throws {
        let json = """
            {
              "id": "travel", "type": "dictionary", "name": "Travel", "version": "1",
              "runtime": "sqlite-v1", "sizeBytes": 1, "sha256": "abc",
              "url": "https://example.invalid/travel.zip", "license": "MIT",
              "minRAMBytes": 0, "source": "local", "translationTargets": ["fr", "de"],
              "role": "authoritative", "priority": 3
            }
            """
        let decoder = JSONDecoder()
        let manifest = try decoder.decode(PluginManifest.self, from: Data(json.utf8))
        XCTAssertEqual(manifest.availableTranslationTargets, [.french, .german])
        XCTAssertEqual(manifest.supportedDirections, [.simplifiedChineseToFrench, .simplifiedChineseToGerman])
        XCTAssertEqual(manifest.role, .authoritative)
        XCTAssertEqual(manifest.priority, 3)
        let encoded = try JSONEncoder().encode(manifest)
        XCTAssertEqual(try decoder.decode(PluginManifest.self, from: encoded), manifest)
        let invalid = json.replacingOccurrences(of: "authoritative", with: "unknown")
        XCTAssertThrowsError(try decoder.decode(PluginManifest.self, from: Data(invalid.utf8)))
    }

    func testPluginVersionComparison() {
        XCTAssertTrue(PluginVersion.isNewer("1.10.0", than: "1.9.9"))
        XCTAssertFalse(PluginVersion.isNewer("1.0.0", than: "1.0"))
        XCTAssertTrue(PluginVersion.isNewer("1.0.0", than: "1.0.0-beta.2"))
        XCTAssertTrue(
            PluginVersion.isNewer(
                "2.0.0-beta.10",
                than: "2.0.0-beta.2"
            )
        )
        XCTAssertFalse(PluginVersion.isNewer("2.0.0-beta.2", than: "2.0.0"))
        XCTAssertTrue(PluginVersion.isNewer("2026.10", than: "2026.9"))
    }

    private func decodeTranslationManifest(
        translationTargetsJSON: String?
    ) throws -> PluginManifest {
        let targets =
            translationTargetsJSON.map {
                #","translationTargets":\#($0)"#
            } ?? ""
        let json = """
            {
              "id": "llm-test",
              "type": "translation",
              "name": "Test Model",
              "version": "1.0",
              "runtime": "mlx",
              "sizeBytes": 1,
              "sha256": "test",
              "url": "https://example.invalid/model",
              "license": "MIT",
              "minRAMBytes": 0,
              "source": "catalog"\(targets)
            }
            """
        return try JSONDecoder().decode(
            PluginManifest.self,
            from: Data(json.utf8)
        )
    }
}
