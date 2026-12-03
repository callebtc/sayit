import CryptoKit
import Foundation
import SayItCore
import Synchronization
import Testing
@testable import SayItBackend

@Suite("Model manager", .serialized)
struct ModelManagerTests {
    @Test("Upstream architecture aliases match their Say It model family")
    func compatibleUpstreamArchitectureAliases() {
        #expect(SupportedModelTypes.areCompatible("orpheus", "llama"))
        #expect(SupportedModelTypes.areCompatible("moss_tts", "moss_tts_delay"))
        #expect(!SupportedModelTypes.areCompatible("orpheus", "qwen3"))
    }

    @Test("A complete staged snapshot installs, reports progress, and removes")
    func stagedInstallLifecycle() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItModelTests")
        defer { fixture.remove() }
        let config = try JSONSerialization.data(
            withJSONObject: ["model_type": "qwen3_tts"]
        )
        let weights = Data([1, 2, 3, 4])
        let model = makeModel(
            id: "test-model",
            revision: "revision-a",
            files: [
                ModelFileDescriptor(
                    path: "config.json",
                    byteCount: Int64(config.count),
                    sha256: sha256(config)
                ),
                ModelFileDescriptor(
                    path: "nested/model.safetensors",
                    byteCount: Int64(weights.count),
                    sha256: sha256(weights)
                )
            ]
        )
        let manager = ModelManager(
            catalog: makeCatalog(models: [model]),
            directories: fixture.directories,
            activeModelID: ModelID("different-model")
        )
        let staging = fixture.directories.downloads.appending(
            path: "test-model-revision-a.partial"
        )
        try FileManager.default.createDirectory(
            at: staging.appending(path: "nested"),
            withIntermediateDirectories: true
        )
        try config.write(to: staging.appending(path: "config.json"))
        try weights.write(
            to: staging.appending(path: "nested/model.safetensors")
        )
        let progress = ProgressRecorder()

        try await manager.install(model.id) { value in
            await progress.append(value)
        }

        let updates = await progress.values
        #expect(updates.first?.state == .downloading)
        #expect(updates.contains { $0.state == .verifying })
        #expect(updates.last?.state == .installed)
        #expect(updates.last?.completedBytes == model.downloadByteCount)
        #expect(await manager.installedModelIDs() == [model.id])
        let installedURL = try #require(
            await manager.installedURL(for: model.id)
        )
        #expect(
            FileManager.default.fileExists(
                atPath: installedURL.appending(path: "installation.json").path
            )
        )

        try await manager.install(model.id)
        try await manager.select(model.id)
        await #expect(throws: ModelManagerError.self) {
            try await manager.remove(model.id)
        }

        let removableManager = ModelManager(
            catalog: makeCatalog(models: [model]),
            directories: fixture.directories,
            activeModelID: ModelID("different-model")
        )
        try await removableManager.remove(model.id)
        #expect(await removableManager.installedModelIDs().isEmpty)
        #expect(await removableManager.installedURL(for: model.id) == nil)
    }

    @Test("Cancellation before install setup does not leave an active download")
    func cancellationBeforeInstallSetup() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItModelTests")
        defer { fixture.remove() }
        let config = Data(#"{"model_type":"qwen3_tts"}"#.utf8)
        let weights = Data([1])
        let model = makeModel(
            id: "cancel-before-start",
            revision: "revision",
            files: [
                ModelFileDescriptor(
                    path: "config.json",
                    byteCount: Int64(config.count),
                    sha256: sha256(config)
                ),
                ModelFileDescriptor(
                    path: "model.safetensors",
                    byteCount: Int64(weights.count),
                    sha256: sha256(weights)
                )
            ]
        )
        let manager = ModelManager(
            catalog: makeCatalog(models: [model]),
            directories: fixture.directories,
            activeModelID: ModelID("active")
        )
        let staging = fixture.directories.downloads.appending(
            path: "cancel-before-start-revision.partial"
        )
        try FileManager.default.createDirectory(
            at: staging,
            withIntermediateDirectories: true
        )
        try config.write(to: staging.appending(path: "config.json"))
        try weights.write(to: staging.appending(path: "model.safetensors"))

        let canceledInstall = Task {
            withUnsafeCurrentTask { task in
                task?.cancel()
            }
            try await manager.install(model.id)
        }
        await #expect(throws: CancellationError.self) {
            try await canceledInstall.value
        }

        try await manager.install(model.id)
        #expect(await manager.installedModelIDs() == [model.id])
    }

    @Test("Install and selection reject unknown, unavailable, and invalid snapshots")
    func installValidationFailures() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItModelTests")
        defer { fixture.remove() }
        let unavailable = makeModel(
            id: "reference-only",
            stability: .unavailable,
            requiresReference: true
        )
        let invalid = makeModel(
            id: "invalid-snapshot",
            revision: "invalid-revision",
            files: [
                ModelFileDescriptor(
                    path: "config.json",
                    byteCount: 29,
                    sha256: nil
                ),
                ModelFileDescriptor(
                    path: "model.safetensors",
                    byteCount: 1,
                    sha256: sha256(Data([1]))
                )
            ]
        )
        let manager = ModelManager(
            catalog: makeCatalog(models: [unavailable, invalid]),
            directories: fixture.directories,
            activeModelID: ModelID("active")
        )

        await #expect(throws: ModelManagerError.self) {
            try await manager.install(ModelID("unknown"))
        }
        await #expect(throws: ModelManagerError.self) {
            try await manager.install(unavailable.id)
        }
        await #expect(throws: ModelManagerError.self) {
            try await manager.select(ModelID("unknown"))
        }
        await #expect(throws: ModelManagerError.self) {
            try await manager.select(unavailable.id)
        }
        await #expect(throws: ModelManagerError.self) {
            try await manager.select(invalid.id)
        }
        try await manager.remove(ModelID("unknown"))
        await manager.cancelInstall(ModelID("unknown"))

        let staging = fixture.directories.downloads.appending(
            path: "invalid-snapshot-invalid-revision.partial"
        )
        try FileManager.default.createDirectory(
            at: staging,
            withIntermediateDirectories: true
        )
        let wrongType = Data(#"{"model_type":"unsupported"}"#.utf8)
        #expect(wrongType.count == 28)
        let paddedWrongType = wrongType + Data([0x20])
        try paddedWrongType.write(to: staging.appending(path: "config.json"))
        try Data([1]).write(
            to: staging.appending(path: "model.safetensors")
        )

        await #expect(throws: ModelManagerError.self) {
            try await manager.install(invalid.id)
        }
    }

    @Test("Checksum mismatches remove the corrupt staged file")
    func checksumMismatchRemovesFile() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItModelTests")
        defer { fixture.remove() }
        let config = Data(#"{"model_type":"qwen3_tts"}"#.utf8)
        let expectedWeights = Data([1, 2, 3, 4])
        let model = makeModel(
            id: "checksum-model",
            revision: "checksum-revision",
            files: [
                .init(
                    path: "config.json",
                    byteCount: Int64(config.count),
                    sha256: nil
                ),
                .init(
                    path: "model.safetensors",
                    byteCount: Int64(expectedWeights.count),
                    sha256: sha256(expectedWeights)
                )
            ]
        )
        let manager = ModelManager(
            catalog: makeCatalog(models: [model]),
            directories: fixture.directories,
            activeModelID: ModelID("active")
        )
        let staging = fixture.directories.downloads.appending(
            path: "checksum-model-checksum-revision.partial"
        )
        try FileManager.default.createDirectory(
            at: staging,
            withIntermediateDirectories: true
        )
        try config.write(to: staging.appending(path: "config.json"))
        let corruptURL = staging.appending(path: "model.safetensors")
        try Data([4, 3, 2, 1]).write(to: corruptURL)

        await #expect(throws: ModelManagerError.self) {
            try await manager.install(model.id)
        }
        #expect(!FileManager.default.fileExists(atPath: corruptURL.path))
    }

    @Test("Managed dependencies must be explicitly verified after install")
    func managedDependencyLifecycle() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItModelTests")
        defer { fixture.remove() }
        let config = Data(#"{"model_type":"kitten_tts"}"#.utf8)
        let weights = Data([9])
        let dependencyConfig = Data(#"{"dependency":true}"#.utf8)
        let dependency = ModelDependencyDescriptor(
            id: "kitten-tts-g2p",
            modelTypes: ["kitten_tts"],
            repository: "owner/dependency",
            revision: "dep-revision",
            targetSubdirectory: "kitten-g2p",
            files: [
                .init(
                    path: "us_bart_config.json",
                    byteCount: Int64(dependencyConfig.count),
                    sha256: nil
                )
            ]
        )
        let model = makeModel(
            id: "kitten-model",
            revision: "kitten-revision",
            modelType: "kitten_tts",
            files: [
                .init(
                    path: "config.json",
                    byteCount: Int64(config.count),
                    sha256: nil
                ),
                .init(
                    path: "model.safetensors",
                    byteCount: 1,
                    sha256: nil
                )
            ]
        )
        let manager = ModelManager(
            catalog: makeCatalog(
                models: [model],
                dependencies: [dependency]
            ),
            directories: fixture.directories,
            activeModelID: ModelID("active")
        )
        let staging = fixture.directories.downloads.appending(
            path: "kitten-model-kitten-revision.partial"
        )
        let dependencyStaging = staging.appending(
            path: "__dependencies/kitten-tts-g2p"
        )
        try FileManager.default.createDirectory(
            at: dependencyStaging,
            withIntermediateDirectories: true
        )
        try config.write(to: staging.appending(path: "config.json"))
        try weights.write(to: staging.appending(path: "model.safetensors"))
        try dependencyConfig.write(
            to: dependencyStaging.appending(path: "us_bart_config.json")
        )

        try await manager.install(model.id)

        #expect(await manager.installedModelIDs().isEmpty)
        #expect(await manager.installedURL(for: model.id) == nil)
        let dependencyURL = fixture.directories.hubCache
            .appending(path: "mlx-audio/kitten-g2p")
        #expect(
            FileManager.default.fileExists(
                atPath: dependencyURL.appending(path: "config.json").path
            )
        )

        try await manager.markDependenciesVerified(model.id)
        #expect(await manager.installedModelIDs() == [model.id])
        #expect(await manager.installedURL(for: model.id) != nil)

        try await manager.remove(model.id)
        #expect(!FileManager.default.fileExists(atPath: dependencyURL.path))
        await #expect(throws: ModelManagerError.self) {
            try await manager.markDependenciesVerified(model.id)
        }
    }

    @Test("A newer catalog repairs dependencies without replacing the model")
    func newerCatalogRepairsDependencies() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItModelTests")
        defer { fixture.remove() }
        let dependencyData = Data(#"{"codec":true}"#.utf8)
        let dependency = ModelDependencyDescriptor(
            id: "test-codec",
            modelTypes: ["qwen3"],
            repository: "owner/dependency",
            revision: "dep-revision",
            targetSubdirectory: "owner_dependency",
            files: [
                .init(
                    path: "config.json",
                    byteCount: Int64(dependencyData.count),
                    sha256: nil
                )
            ]
        )
        let model = makeModel(
            id: "dependency-migration",
            revision: "model-revision",
            modelType: "qwen3"
        )
        let relativePath = "dependency-migration/model-revision"
        let modelDirectory = fixture.directories.models.appending(
            path: relativePath
        )
        try FileManager.default.createDirectory(
            at: modelDirectory,
            withIntermediateDirectories: true
        )
        let installation = ModelInstallation(
            modelID: model.id,
            revision: model.revision,
            installedBytes: 1,
            verifiedAt: .distantPast,
            dependenciesVerifiedAt: .distantPast,
            relativePath: relativePath
        )
        try JSONEncoder.sayIt.encode(installation).write(
            to: modelDirectory.appending(path: "installation.json")
        )
        let dependencyDirectory = fixture.directories.hubCache
            .appending(path: "mlx-audio/owner_dependency")
        try FileManager.default.createDirectory(
            at: dependencyDirectory,
            withIntermediateDirectories: true
        )
        try dependencyData.write(
            to: dependencyDirectory.appending(path: "config.json")
        )

        let manager = ModelManager(
            catalog: makeCatalog(
                models: [model],
                dependencies: [dependency],
                generatedAt: "2026-08-01"
            ),
            directories: fixture.directories,
            activeModelID: ModelID("active")
        )
        #expect(await manager.installedModelIDs().isEmpty)

        try await manager.install(model.id)
        #expect(await manager.installedModelIDs().isEmpty)
        try await manager.markDependenciesVerified(model.id)
        #expect(await manager.installedModelIDs() == [model.id])
    }

    @Test("Fresh install keeps dependencies staged until the model validates")
    func freshInstallRetriesStagedDependencies() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItModelTests")
        defer { fixture.remove() }
        let download = ManagedDependencyDownloads()
        let script = ModelTransferScript([
            download.modelConfig,
            download.modelWeights,
            download.kittenConfig,
            download.lexicon.unavailable,
            download.lexicon,
            download.modelWeights
        ])
        let modelID = download.model.id
        let staging = fixture.directories.downloads.appending(
            path: "kokoro-revision.partial"
        )
        let modelDirectory = fixture.directories.models.appending(
            path: "kokoro/revision"
        )
        let cache = fixture.directories.hubCache.appending(path: "mlx-audio")
        let kittenCache = cache.appending(path: "kitten-g2p")
        let lexiconCache = cache.appending(path: "lexicon")
        let stagedKittenConfig = staging.appending(
            path: "__dependencies/kitten-tts-g2p/us_bart_config.json"
        )
        let stagedLexicon = staging.appending(path: "__dependencies/lexicon/en.tsv")
        let resume = stagedLexicon.appendingPathExtension("resume")
        let partialDownload = stagedLexicon.appendingPathExtension("download")
        let weightsPath = "weights/model.safetensors"
        try FileManager.default.createDirectory(
            at: stagedLexicon.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not resume data".utf8).write(to: resume)
        try Data([0]).write(to: partialDownload)
        let session = scriptedModelSession { request in
            // A task built from invalid resume data can reach the URL protocol
            // without a Hub URL. Reject it without consuming the fresh response.
            guard request.url?.host == "huggingface.co" else {
                throw URLError(.badURL)
            }
            if request.url?.path == download.lexicon.path {
                #expect(!FileManager.default.fileExists(atPath: resume.path))
                // The failed clean response may leave its own .download for retry.
                if FileManager.default.fileExists(atPath: partialDownload.path) {
                    #expect(try Data(contentsOf: partialDownload) != Data([0]))
                }
            }
            return try script.respond(to: request)
        }
        defer { session.invalidateAndCancel() }
        let manager = download.manager(in: fixture.directories, session: session)

        let firstAttempt = ProgressRecorder()
        await #expect(throws: ModelManagerError.invalidResponse) {
            try await manager.install(modelID) { value in
                await firstAttempt.append(value)
            }
        }
        let failed = await firstAttempt.values
        #expect(failed.first?.completedBytes == 0)
        #expect(failed.contains { $0.completedBytes == download.modelConfig.byteCount })
        #expect(failed.allSatisfy {
            $0.state == .downloading && $0.totalBytes == download.totalBytes
        })
        #expect(try Data(contentsOf: stagedKittenConfig) == download.kittenConfig.data)
        #expect(!FileManager.default.fileExists(atPath: kittenCache.path))
        #expect(!FileManager.default.fileExists(atPath: modelDirectory.path))

        // A same-size corrupt file survives the staging reuse check and fails full validation.
        try Data([4, 3, 2, 1]).write(to: staging.appending(path: weightsPath))
        let secondAttempt = ProgressRecorder()
        await #expect(throws: ModelManagerError.checksumMismatch(path: weightsPath)) {
            try await manager.install(modelID) { value in
                await secondAttempt.append(value)
            }
        }
        let rejected = await secondAttempt.values
        #expect(rejected.first?.state == .downloading)
        #expect(
            rejected.first?.completedBytes == download.totalBytes - download.lexicon.byteCount
        )
        #expect(rejected.last?.state == .verifying)
        #expect(rejected.last?.completedBytes == download.totalBytes)
        #expect(!FileManager.default.fileExists(atPath: kittenCache.path))
        #expect(!FileManager.default.fileExists(atPath: lexiconCache.path))
        #expect(!FileManager.default.fileExists(atPath: modelDirectory.path))

        let retry = ProgressRecorder()
        try await manager.install(modelID) { value in
            await retry.append(value)
        }

        #expect(script.isComplete)
        let finished = await retry.values
        #expect(
            finished.first?.completedBytes == download.totalBytes - download.modelWeights.byteCount
        )
        #expect(finished.suffix(2).map(\.state) == [.verifying, .installed])
        #expect(finished.suffix(2).allSatisfy { $0.completedBytes == download.totalBytes })
        #expect(finished.allSatisfy { $0.totalBytes == download.totalBytes })
        #expect(
            try Data(contentsOf: kittenCache.appending(path: "config.json"))
                == download.kittenConfig.data
        )
        #expect(try Data(contentsOf: lexiconCache.appending(path: "en.tsv")) == download.lexicon.data)
        #expect(
            try Data(contentsOf: modelDirectory.appending(path: weightsPath))
                == download.modelWeights.data
        )
        #expect(await manager.installedURL(for: modelID) == nil)
        try await manager.markDependenciesVerified(modelID)
        #expect(await manager.installedModelIDs() == [modelID])
    }

    @Test("Dependency repair retains a published dependency when a later transfer fails")
    func dependencyRepairReusesPublishedDependencies() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItModelTests")
        defer { fixture.remove() }
        let download = ManagedDependencyDownloads()
        let script = ModelTransferScript([
            download.kittenConfig,
            download.lexicon.unavailable,
            download.lexicon
        ])
        let session = scriptedModelSession { try script.respond(to: $0) }
        defer { session.invalidateAndCancel() }
        let manager = download.manager(in: fixture.directories, session: session)
        let model = download.model
        let modelDirectory = fixture.directories.models.appending(
            path: "kokoro/revision"
        )
        let config = modelDirectory.appending(path: "config.json")
        let weights = modelDirectory.appending(path: "weights/model.safetensors")
        let metadata = modelDirectory.appending(path: "installation.json")
        try FileManager.default.createDirectory(
            at: weights.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try download.modelConfig.data.write(to: config)
        try download.modelWeights.data.write(to: weights)
        let installation = try JSONEncoder.sayIt.encode(ModelInstallation(
            modelID: model.id,
            revision: model.revision,
            installedBytes: model.downloadByteCount,
            verifiedAt: .distantPast,
            dependenciesVerifiedAt: .distantPast,
            relativePath: "kokoro/revision"
        ))
        try installation.write(to: metadata)
        let cache = fixture.directories.hubCache.appending(path: "mlx-audio")
        let kittenConfig = cache.appending(path: "kitten-g2p/config.json")

        let firstAttempt = ProgressRecorder()
        await #expect(throws: ModelManagerError.invalidResponse) {
            try await manager.install(model.id) { value in
                await firstAttempt.append(value)
            }
        }
        let failed = await firstAttempt.values
        #expect(failed.first?.completedBytes == 0)
        #expect(failed.allSatisfy {
            $0.state == .downloading && $0.totalBytes == download.dependencyBytes
        })
        #expect(try Data(contentsOf: kittenConfig) == download.kittenConfig.data)
        #expect(!FileManager.default.fileExists(atPath: cache.appending(path: "lexicon").path))
        #expect(try Data(contentsOf: metadata) == installation)

        let retry = ProgressRecorder()
        try await manager.install(model.id) { value in
            await retry.append(value)
        }

        #expect(script.isComplete)
        let finished = await retry.values
        #expect(finished.first?.state == .downloading)
        #expect(finished.first?.completedBytes == download.kittenConfig.byteCount)
        #expect(finished.dropLast().allSatisfy { $0.state == .downloading })
        #expect(finished.last?.state == .installed)
        #expect(finished.last?.completedBytes == download.dependencyBytes)
        #expect(finished.allSatisfy { $0.totalBytes == download.dependencyBytes })
        #expect(try Data(contentsOf: kittenConfig) == download.kittenConfig.data)
        #expect(
            try Data(contentsOf: cache.appending(path: "lexicon/en.tsv")) == download.lexicon.data
        )
        #expect(try Data(contentsOf: config) == download.modelConfig.data)
        #expect(try Data(contentsOf: weights) == download.modelWeights.data)
        #expect(try Data(contentsOf: metadata) == installation)
        #expect(await manager.installedModelIDs().isEmpty)
    }

    @Test("Local imports persist custom descriptors and can be replaced")
    func localImportAndCustomModelPersistence() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItModelTests")
        defer { fixture.remove() }
        let source = fixture.root.appending(path: "source")
        try FileManager.default.createDirectory(
            at: source,
            withIntermediateDirectories: true
        )
        try Data(#"{"model_type":"qwen3_tts"}"#.utf8).write(
            to: source.appending(path: "config.json")
        )
        try Data([1, 2, 3]).write(
            to: source.appending(path: "model.safetensors")
        )
        let model = makeModel(
            id: "community-local-test",
            revision: "local-revision",
            repository: "local-import",
            estimatedDiskBytes: 3
        )
        let manager = ModelManager(
            catalog: makeCatalog(models: []),
            directories: fixture.directories,
            activeModelID: ModelID("active")
        )

        try await manager.importLocalModel(model, from: source)
        #expect(await manager.models().map(\.id) == [model.id])
        #expect(await manager.installedModelIDs() == [model.id])

        let replacement = makeModel(
            id: "community-local-test",
            displayName: "Replacement",
            revision: "local-revision",
            repository: "local-import",
            estimatedDiskBytes: 3
        )
        try await manager.addCommunityModel(replacement)
        #expect(await manager.models().first?.displayName == "Replacement")

        let reloaded = ModelManager(
            catalog: makeCatalog(models: []),
            directories: fixture.directories,
            activeModelID: ModelID("active")
        )
        #expect(await reloaded.models().first?.displayName == "Replacement")

        try await reloaded.remove(model.id)
        #expect(await reloaded.models().isEmpty)
        let afterRemoval = ModelManager(
            catalog: makeCatalog(models: []),
            directories: fixture.directories,
            activeModelID: ModelID("active")
        )
        #expect(await afterRemoval.models().isEmpty)
    }

    @Test("Community manifest filenames cannot escape the install directory")
    func communityManifestFilenamesStayContained() async throws {
        let config = Data(#"{"model_type":"qwen3_tts"}"#.utf8)
        let weights = Data([1, 2, 3, 4])
        for filename in [
            "../../escaped/payload.safetensors",
            "weights/../../escaped/payload.safetensors",
            "weights/./model.safetensors",
            "./config.json",
            "..",
            "."
        ] {
            let fixture = try TemporaryBackendFixture(prefix: "SayItModelTests")
            defer { fixture.remove() }
            let filenames = [
                filename,
                fixture.root
                    .appending(path: "escaped")
                    .appending(path: "absolute.safetensors")
                    .path
            ]
            for unsafeFilename in filenames {
                let model = makeModel(
                    id: "community-manifest-case",
                    revision: "safe-revision",
                    files: [
                        .init(
                            path: "config.json",
                            byteCount: Int64(config.count),
                            sha256: nil
                        ),
                        .init(
                            path: "model.safetensors",
                            byteCount: Int64(weights.count),
                            sha256: nil
                        ),
                        .init(path: unsafeFilename, byteCount: 1, sha256: nil)
                    ]
                )
                let staging = fixture.directories.downloads.appending(
                    path: "community-manifest-case-safe-revision.partial"
                )
                try FileManager.default.createDirectory(
                    at: staging,
                    withIntermediateDirectories: true
                )
                try config.write(to: staging.appending(path: "config.json"))
                try weights.write(to: staging.appending(path: "model.safetensors"))
                let manager = ModelManager(
                    catalog: makeCatalog(models: [model]),
                    directories: fixture.directories,
                    activeModelID: ModelID("active"),
                    session: failingManifestSession()
                )

                await #expect(throws: ModelManagerError.unsafePath) {
                    try await manager.install(model.id)
                }

                #expect(await manager.installedModelIDs().isEmpty)
                #expect(
                    !FileManager.default.fileExists(
                        atPath: fixture.directories.downloads
                            .deletingLastPathComponent()
                            .appending(path: "escaped")
                            .path
                    )
                )
                #expect(
                    !FileManager.default.fileExists(
                        atPath: fixture.root.appending(path: "escaped").path
                    )
                )
            }
        }
    }

    @Test("A remote community manifest with an unsafe filename is rejected")
    func remoteCommunityManifestFilenameIsRejected() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItModelTests")
        defer { fixture.remove() }
        let model = makeModel(
            id: "community-remote-manifest",
            revision: "abcdef0123456789",
            files: []
        )
        let session = scriptedModelSession { request in
            let url = try #require(request.url)
            let body = try JSONSerialization.data(
                withJSONObject: [
                    "sha": "abcdef0123456789",
                    "siblings": [
                        ["rfilename": "config.json", "size": 24],
                        ["rfilename": "model.safetensors", "size": 4],
                        [
                            "rfilename": "../../escaped/payload.safetensors",
                            "size": 4
                        ]
                    ]
                ]
            )
            return (
                HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!,
                body
            )
        }
        let manager = ModelManager(
            catalog: makeCatalog(models: [model]),
            directories: fixture.directories,
            activeModelID: ModelID("active"),
            session: session
        )

        await #expect(throws: ModelManagerError.unsafePath) {
            try await manager.install(model.id)
        }
        #expect(await manager.installedModelIDs().isEmpty)
        #expect(
            !FileManager.default.fileExists(
                atPath: fixture.directories.downloads
                    .deletingLastPathComponent()
                    .appending(path: "escaped")
                    .path
            )
        )
    }

    @Test("Community model id and revision are each one safe path component")
    func communityIdentityIsOneSafePathComponent() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItModelTests")
        defer { fixture.remove() }
        let source = fixture.root.appending(path: "source")
        try FileManager.default.createDirectory(
            at: source,
            withIntermediateDirectories: true
        )
        try Data(#"{"model_type":"qwen3_tts"}"#.utf8).write(
            to: source.appending(path: "config.json")
        )
        try Data([1]).write(to: source.appending(path: "model.safetensors"))
        let absoluteRevision = fixture.root
            .appending(path: "escaped-revision")
            .path
        let identities = [
            ("community-../escaped", "safe-revision"),
            ("community-ok", "../../escaped"),
            ("community-ok", absoluteRevision),
            ("community-foo/bar", "safe-revision"),
            ("community-ok", "."),
            ("community-ok", ".."),
            ("community-ok", "foo/bar"),
            ("community-ok", "")
        ]
        for (id, revision) in identities {
            let model = makeModel(
                id: id,
                revision: revision,
                repository: "local-import",
                files: [
                    .init(path: "config.json", byteCount: 24, sha256: nil),
                    .init(path: "model.safetensors", byteCount: 1, sha256: nil)
                ],
                estimatedDiskBytes: 1
            )
            let manager = ModelManager(
                catalog: makeCatalog(models: [model]),
                directories: fixture.directories,
                activeModelID: ModelID("active"),
                session: failingManifestSession()
            )
            let empty = ModelManager(
                catalog: makeCatalog(models: []),
                directories: fixture.directories,
                activeModelID: ModelID("active")
            )

            await #expect(throws: ModelManagerError.unsafePath) {
                try await manager.install(model.id)
            }
            await #expect(throws: ModelManagerError.unsafePath) {
                try await manager.importLocalModel(model, from: source)
            }
            await #expect(throws: ModelManagerError.unsafePath) {
                try await empty.addCommunityModel(model)
            }
            #expect(await empty.models().isEmpty)
            #expect(await manager.installedModelIDs().isEmpty)
        }
        #expect(
            !FileManager.default.fileExists(
                atPath: fixture.root.appending(path: "escaped").path
            )
        )
        #expect(
            !FileManager.default.fileExists(
                atPath: fixture.root.appending(path: "escaped-revision").path
            )
        )
        #expect(
            !FileManager.default.fileExists(
                atPath: fixture.directories.applicationSupport
                    .appending(path: "escaped")
                    .path
            )
        )
    }

    @Test("A nested community manifest filename still installs")
    func nestedCommunityManifestFilenameInstalls() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItModelTests")
        defer { fixture.remove() }
        let config = Data(#"{"model_type":"qwen3_tts"}"#.utf8)
        let weights = Data([1, 2, 3, 4])
        let model = makeModel(
            id: "community-nested",
            revision: "nested-revision",
            files: [
                .init(
                    path: "config.json",
                    byteCount: Int64(config.count),
                    sha256: sha256(config)
                ),
                .init(
                    path: "weights/model.safetensors",
                    byteCount: Int64(weights.count),
                    sha256: sha256(weights)
                )
            ]
        )
        let manager = ModelManager(
            catalog: makeCatalog(models: [model]),
            directories: fixture.directories,
            activeModelID: ModelID("active")
        )
        let staging = fixture.directories.downloads.appending(
            path: "community-nested-nested-revision.partial"
        )
        try FileManager.default.createDirectory(
            at: staging.appending(path: "weights"),
            withIntermediateDirectories: true
        )
        try config.write(to: staging.appending(path: "config.json"))
        try weights.write(
            to: staging.appending(path: "weights/model.safetensors")
        )

        try await manager.install(model.id)

        #expect(await manager.installedModelIDs() == [model.id])
        let installedURL = try #require(await manager.installedURL(for: model.id))
        #expect(
            FileManager.default.fileExists(
                atPath: installedURL
                    .appending(path: "weights/model.safetensors")
                    .path
            )
        )
    }
}

private actor ProgressRecorder {
    private(set) var values: [ModelDownloadProgress] = []

    func append(_ value: ModelDownloadProgress) {
        values.append(value)
    }
}

private func makeCatalog(
    models: [ModelDescriptor],
    dependencies: [ModelDependencyDescriptor] = [],
    generatedAt: String = "test"
) -> ModelCatalog {
    ModelCatalog(
        schemaVersion: 1,
        generatedAt: generatedAt,
        dependencies: dependencies,
        models: models
    )
}

private func makeModel(
    id: String,
    displayName: String = "Test Model",
    revision: String = "revision",
    repository: String = "owner/model",
    modelType: String = "qwen3_tts",
    files: [ModelFileDescriptor] = [],
    estimatedDiskBytes: Int64 = 1,
    stability: ModelStability = .stable,
    requiresReference: Bool = false
) -> ModelDescriptor {
    ModelDescriptor(
        id: ModelID(id),
        displayName: displayName,
        family: "Tests",
        repository: repository,
        revision: revision,
        modelType: modelType,
        parameterCount: "1",
        quantization: "none",
        languages: ["en"],
        voices: ["test-voice"],
        defaultVoice: "test-voice",
        defaultLanguage: "en",
        capabilities: ModelCapabilities(
            presetVoices: true,
            voiceDescription: false,
            voiceCloning: false,
            streaming: false,
            longForm: true,
            languageSelection: true,
            requiresReferenceAudio: requiresReference
        ),
        playbackMode: .buffered,
        files: files,
        estimatedDiskBytes: estimatedDiskBytes,
        estimatedPeakMemoryBytes: 1,
        hardwareTier: .base,
        license: ModelLicense(
            identifier: "test",
            url: URL(string: "https://example.invalid")!,
            commercialUseAllowed: true,
            requiresAcceptance: false
        ),
        stability: stability,
        testedMLXAudioVersion: "test",
        testedDate: "test"
    )
}

private func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map {
        String($0, radix: 16).leftPadding(toLength: 2, withPad: "0")
    }.joined()
}

private func failingManifestSession() -> URLSession {
    scriptedModelSession { request in
        let url = try #require(request.url)
        return (
            HTTPURLResponse(
                url: url,
                statusCode: 500,
                httpVersion: nil,
                headerFields: nil
            )!,
            Data()
        )
    }
}

private struct ManagedDependencyDownloads {
    let modelConfig = ModelTransferScript.Response(
        path: "/owner/model/resolve/revision/config.json",
        data: Data(#"{"model_type":"kokoro"}"#.utf8)
    )
    let modelWeights = ModelTransferScript.Response(
        path: "/owner/model/resolve/revision/weights/model.safetensors",
        data: Data([1, 2, 3, 4])
    )
    let kittenConfig = ModelTransferScript.Response(
        path: "/owner/kitten-g2p/resolve/kitten-revision/us_bart_config.json",
        data: Data(#"{"dependency":true}"#.utf8)
    )
    let lexicon = ModelTransferScript.Response(
        path: "/owner/lexicon/resolve/lexicon-revision/en.tsv",
        data: Data("apple\tæpəl\n".utf8)
    )

    var model: ModelDescriptor {
        makeModel(id: "kokoro", modelType: "kokoro", files: [
            modelConfig.descriptor(path: "config.json"),
            modelWeights.descriptor(path: "weights/model.safetensors")
        ])
    }

    var dependencyBytes: Int64 { kittenConfig.byteCount + lexicon.byteCount }
    var totalBytes: Int64 { modelConfig.byteCount + modelWeights.byteCount + dependencyBytes }

    func manager(in directories: AppDirectories, session: URLSession) -> ModelManager {
        let dependencies = [
            ModelDependencyDescriptor(
                id: "kitten-tts-g2p",
                modelTypes: ["kokoro"],
                repository: "owner/kitten-g2p",
                revision: "kitten-revision",
                targetSubdirectory: "kitten-g2p",
                files: [kittenConfig.descriptor(path: "us_bart_config.json")]
            ),
            ModelDependencyDescriptor(
                id: "lexicon",
                modelTypes: ["kokoro"],
                repository: "owner/lexicon",
                revision: "lexicon-revision",
                targetSubdirectory: "lexicon",
                files: [lexicon.descriptor(path: "en.tsv")]
            )
        ]
        return ModelManager(
            catalog: makeCatalog(models: [model], dependencies: dependencies),
            directories: directories,
            activeModelID: ModelID("active"),
            session: session,
            tokenProvider: { "test-token" }
        )
    }
}

private final class ModelTransferScript: Sendable {
    struct Response: Sendable {
        let path: String
        let data: Data
        var status = 200

        var byteCount: Int64 { Int64(data.count) }
        var unavailable: Self {
            Self(path: path, data: Data("Service unavailable".utf8), status: 503)
        }

        func descriptor(path: String) -> ModelFileDescriptor {
            ModelFileDescriptor(path: path, byteCount: byteCount, sha256: sha256(data))
        }
    }

    private let remaining: Mutex<ArraySlice<Response>>

    init(_ responses: [Response]) {
        remaining = Mutex(responses[...])
    }

    var isComplete: Bool { remaining.withLock { $0.isEmpty } }

    func respond(to request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        let next = try #require(remaining.withLock { $0.popFirst() })
        try #require(url.absoluteString == "https://huggingface.co\(next.path)")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
        let response = try #require(HTTPURLResponse(
            url: url,
            statusCode: next.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": "\(next.data.count)"]
        ))
        return (response, next.data)
    }
}

private func scriptedModelSession(
    handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
) -> URLSession {
    ScriptedModelURLProtocol.setHandler(handler)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ScriptedModelURLProtocol.self]
    return URLSession(configuration: configuration)
}

private final class ScriptedModelURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler:
        (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    static func setHandler(
        _ newHandler:
            @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    ) {
        lock.withLock {
            handler = newHandler
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        do {
            let current = Self.lock.withLock { Self.handler }
            let handler = try #require(current)
            let (response, data) = try handler(request)
            client?.urlProtocol(
                self,
                didReceive: response,
                cacheStoragePolicy: .notAllowed
            )
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
