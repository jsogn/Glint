import Foundation
import GlintCore
import GlintDictionary
import GlintPlugins

actor PluginDictionaryRouter: DictionaryEngine, PartOfSpeechProviding {
    private let baseDirectory: URL?
    private var router: DictionaryRouter
    private var ecdictRanker: ECDICTRanker?
    private var configurationGeneration: UInt64 = 0

    init(baseDirectory: URL? = nil) {
        self.baseDirectory = baseDirectory
        let configuration = DictionaryPluginLoader.resolve(
            baseDirectory: baseDirectory
        )
        router = DictionaryRouter(routes: configuration.routes)
        ecdictRanker = configuration.ecdictRanker
    }

    @discardableResult
    func reload() -> (
        targets: Set<TranslationTarget>,
        generation: UInt64
    ) {
        let configuration = DictionaryPluginLoader.resolve(
            baseDirectory: baseDirectory
        )
        router = DictionaryRouter(routes: configuration.routes)
        ecdictRanker = configuration.ecdictRanker
        configurationGeneration &+= 1
        return (
            targets: router.supportedTargets,
            generation: configurationGeneration
        )
    }

    func supports(_ direction: TranslationDirection) async -> Bool {
        await router.supports(direction)
    }

    func lookup(
        _ request: TranslationRequest
    ) async -> TranslationResult? {
        await router.lookup(request)
    }

    func partsOfSpeech(forEnglish word: String) async -> [PartOfSpeech] {
        guard let ecdictRanker else { return [] }
        return await ecdictRanker.partsOfSpeech(forEnglish: word)
    }
}

enum DictionaryPluginLoader {
    struct Configuration {
        let routes: [DictionaryRoute]
        let ecdictRanker: ECDICTRanker?
    }

    static func resolvedRoutes(baseDirectory: URL? = nil) -> [DictionaryRoute] {
        resolve(baseDirectory: baseDirectory).routes
    }

    static func resolve(
        baseDirectory: URL? = nil
    ) -> Configuration {
        let fileManager = FileManager.default
        let bundledDirectories = BundledPluginResources.directories
        let installedDirectories = pluginDirectories(
            baseDirectory: baseDirectory,
            fileManager: fileManager
        )
        let ranker =
            ecdictRanker(in: installedDirectories)
            ?? ecdictRanker(in: bundledDirectories)
        let bundledRoutes = routes(
            in: bundledDirectories,
            firstPriority: 0,
            ecdictRanker: ranker
        )
        let bundledIDs = Set(bundledRoutes.map(\.id))
        guard !installedDirectories.isEmpty else {
            return Configuration(
                routes: bundledRoutes,
                ecdictRanker: ranker
            )
        }
        let installedRoutes = routes(
            in: installedDirectories,
            firstPriority: 10,
            ecdictRanker: ranker
        )
        var installedByID: [String: DictionaryRoute] = [:]
        for route in installedRoutes where installedByID[route.id] == nil {
            installedByID[route.id] = route
        }
        let effectiveBundledRoutes = bundledRoutes.map { bundled in
            guard let installed = installedByID[bundled.id],
                installed.directions == bundled.directions
            else {
                return bundled
            }
            // A core update replaces data, not the bundled routing policy.
            return DictionaryRoute(
                id: bundled.id,
                priority: bundled.priority,
                role: bundled.role,
                directions: bundled.directions,
                engine: installed.engine
            )
        }
        let additionalRoutes = installedRoutes.filter {
            !bundledIDs.contains($0.id)
        }
        return Configuration(
            routes: effectiveBundledRoutes + additionalRoutes,
            ecdictRanker: ranker
        )
    }

    private static func pluginDirectories(
        baseDirectory: URL?,
        fileManager: FileManager
    ) -> [URL] {
        let pluginsDirectory: URL
        if let baseDirectory {
            pluginsDirectory = baseDirectory
        } else {
            guard
                let support = fileManager.urls(
                    for: .applicationSupportDirectory,
                    in: .userDomainMask
                ).first
            else {
                return []
            }
            pluginsDirectory = support.appendingPathComponent(
                "Glint/plugins",
                isDirectory: true
            )
        }
        return
            (try? fileManager.contentsOfDirectory(
                at: pluginsDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ))?.sorted {
                $0.lastPathComponent < $1.lastPathComponent
            } ?? []
    }

    private static func ecdictRanker(
        in directories: [URL]
    ) -> ECDICTRanker? {
        for directory in directories {
            guard
                let manifest = try? PluginManifest.load(from: directory),
                manifest.id == "dict-ecdict",
                manifest.type == .dictionary,
                manifest.availableTranslationTargets == [.english],
                manifest.runtime == "ecdict-rank"
            else {
                continue
            }
            let database = directory.appendingPathComponent(
                "ecdict_rank.sqlite3"
            )
            guard ECDICTRankBuilder.isCompatible(databaseURL: database) else {
                continue
            }
            return ECDICTRanker(databaseURL: database)
        }
        return nil
    }

    private static func routes(
        in directories: [URL],
        firstPriority: Int,
        ecdictRanker: ECDICTRanker?
    ) -> [DictionaryRoute] {
        directories
            .enumerated()
            .compactMap { index, directory in
                guard
                    let manifest = try? PluginManifest.load(
                        from: directory
                    ),
                    manifest.type == .dictionary,
                    let engine = engine(
                        for: manifest,
                        in: directory,
                        ecdictRanker: ecdictRanker
                    )
                else {
                    return nil
                }
                return DictionaryRoute(
                    id: manifest.id,
                    priority: manifest.priority ?? (firstPriority + index),
                    role: manifest.role ?? .fallback,
                    directions: manifest.supportedDirections,
                    engine: engine
                )
            }
    }

    private static func engine(
        for manifest: PluginManifest,
        in directory: URL,
        ecdictRanker: ECDICTRanker?
    ) -> (any DictionaryEngine)? {
        switch manifest.runtime {
        case "cedict-sqlite":
            guard manifest.availableTranslationTargets == [.english] else {
                return nil
            }
            let database = directory.appendingPathComponent(
                "cedict.sqlite3"
            )
            guard
                FileManager.default.fileExists(atPath: database.path),
                CedictDatabaseBuilder.isCompatible(databaseURL: database)
            else {
                return nil
            }
            return CedictDictionary(
                databaseURL: database,
                ranker: ecdictRanker
            )
        case "ecdict-rank":
            guard manifest.availableTranslationTargets == [.english] else {
                return nil
            }
            let database = directory.appendingPathComponent(
                "ecdict_rank.sqlite3"
            )
            guard ECDICTRankBuilder.isCompatible(databaseURL: database) else {
                return nil
            }
            return ECDICTDictionary(ranker: ecdictRanker)
        case GenericSQLiteDictionary.runtime:
            let database = directory.appendingPathComponent(
                GenericSQLiteDictionary.databaseName
            )
            return GenericSQLiteDictionary(
                databaseURL: database,
                sourceLanguage: "zh-Hans",
                targetLanguages: Set(manifest.availableTranslationTargets.map(\.rawValue))
            )
        default:
            return nil
        }
    }
}
