import CryptoKit
import Foundation
import SayItCore
import Testing
@testable import SayItBackend

@Suite("Model manager", .serialized)
struct ModelManagerTests {
    @Test("An existing model reveals new voices only after their files are installed")
    func updatesInstalledVoices() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItVoiceUpdateTests")
        defer { fixture.remove() }
        let config = Data(#"{"model_type":"qwen3_tts"}"#.utf8)
        let weights = Data([1, 2, 3])
        let oldVoice = Data([4, 5])
        let newVoice = Data([6, 7])
        let files = [
            ("config.json", config),
            ("model.safetensors", weights),
            ("voices/test-voice.safetensors", oldVoice),
            ("voices/new-voice.safetensors", newVoice)
        ].map { path, data in
            ModelFileDescriptor(
                path: path, byteCount: Int64(data.count), sha256: sha256(data)
            )
        }
        let oldModel = makeModel(
            id: "voice-update", files: Array(files.dropLast())
        )
        let oldManager = ModelManager(
            catalog: makeCatalog(models: [oldModel]),
            directories: fixture.directories,
            activeModelID: ModelID("voice-update")
        )
        let installStaging = fixture.directories.downloads.appending(
            path: "voice-update-revision.partial"
        )
        for (path, data) in [
            ("config.json", config),
            ("model.safetensors", weights),
            ("voices/test-voice.safetensors", oldVoice)
        ] {
            let url = installStaging.appending(path: path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url)
        }
        try await oldManager.install(oldModel.id)

        let updatedModel = makeModel(
            id: "voice-update", files: files,
            voices: ["test-voice", "new-voice"]
        )
        let manager = ModelManager(
            catalog: makeCatalog(models: [updatedModel]),
            directories: fixture.directories,
            activeModelID: updatedModel.id
        )
        #expect(await manager.installedModelIDs().contains(updatedModel.id))
        #expect(await manager.availableVoices(for: updatedModel.id) == ["test-voice"])

        let updateStaging = fixture.directories.downloads.appending(
            path: "voice-update-revision.voices.partial"
        )
        let stagedVoice = updateStaging.appending(
            path: "voices/new-voice.safetensors"
        )
        try FileManager.default.createDirectory(
            at: stagedVoice.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data([8, 9]).write(to: stagedVoice)
        await #expect(throws: ModelManagerError.self) {
            try await manager.install(updatedModel.id)
        }
        #expect(await manager.availableVoices(for: updatedModel.id) == ["test-voice"])

        try newVoice.write(to: stagedVoice)
        try await manager.install(updatedModel.id)

        #expect(await manager.availableVoices(for: updatedModel.id)
            == ["test-voice", "new-voice"])
        let installed = try #require(await manager.installedURL(for: updatedModel.id))
        #expect(try Data(contentsOf: installed.appending(path: "model.safetensors"))
            == weights)
        try await manager.install(updatedModel.id)
    }

    @Test("Upstream architecture aliases match their Say It model family")
    func compatibleUpstreamArchitectureAliases() {
        #expect(SupportedModelTypes.areCompatible("orpheus", "llama"))
        #expect(SupportedModelTypes.areCompatible("moss_tts", "moss_tts_delay"))
        #expect(SupportedModelTypes.areCompatible("phonon", "gradium_phonon_tts"))
        #expect(SupportedModelTypes.areCompatible("zonos3", "zonos3_mini"))
        #expect(SupportedModelTypes.areCompatible("voxcpm2", "vox_cpm2"))
        #expect(SupportedModelTypes.areCompatible("ming_dense", "dense"))
        #expect(SupportedModelTypes.areCompatible("ming_tiny", "lingv3_tts"))
        #expect(SupportedModelTypes.areCompatible("supertonic", "supertonic_tts"))
        #expect(SupportedModelTypes.areCompatible("higgs_audio_v3", "higgs_multimodal_qwen3"))
        #expect(SupportedModelTypes.loaderType(for: "gradium_phonon_tts") == "phonon")
        #expect(SupportedModelTypes.loaderType(for: "dense") == "ming_dense")
        #expect(SupportedModelTypes.loaderType(for: "lingv3_tts") == "ming_tiny")
        #expect(SupportedModelTypes.loaderType(for: "higgs_multimodal_qwen3") == "higgs_audio_v3")
        #expect(SupportedModelTypes.loaderType(for: "qwen3_tts") == "qwen3_tts")
        #expect(!SupportedModelTypes.areCompatible("phonon", "pocket_tts"))
        #expect(!SupportedModelTypes.areCompatible("orpheus", "qwen3"))
        #expect(SupportedModelTypes.areCompatible("underdog_woof", "underdog_woof"))
        #expect(!SupportedModelTypes.areCompatible("underdog_woof", "phonon"))
    }

    @Test("Phonon installs its declared architecture and verifies the root preset")
    func installsPhononSnapshot() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItPhononTests")
        defer { fixture.remove() }
        let config = Data(#"{"model_type":"gradium_phonon_tts"}"#.utf8)
        let weights = Data([1, 2, 3])
        let voice = Data([4, 5, 6])
        let contents = [
            ("config.json", config),
            ("model.safetensors", weights),
            ("default-voice.safetensors", voice)
        ]
        let model = makeModel(
            id: "phonon-test",
            revision: "revision",
            modelType: "phonon",
            files: contents.map { path, data in
                ModelFileDescriptor(
                    path: path, byteCount: Int64(data.count), sha256: sha256(data)
                )
            },
            voices: ["default"]
        )
        let manager = ModelManager(
            catalog: makeCatalog(models: [model]),
            directories: fixture.directories,
            activeModelID: ModelID("other")
        )
        let staging = fixture.directories.downloads.appending(
            path: "phonon-test-revision.partial"
        )
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        for (path, data) in contents {
            try data.write(to: staging.appending(path: path))
        }
        try Data([9, 9, 9]).write(to: staging.appending(path: "default-voice.safetensors"))
        await #expect(throws: ModelManagerError.self) {
            try await manager.install(model.id)
        }
        #expect(await manager.installedURL(for: model.id) == nil)
        try voice.write(to: staging.appending(path: "default-voice.safetensors"))
        try await manager.install(model.id)
        #expect(await manager.availableVoices(for: model.id) == ["default"])
        let installed = try #require(await manager.installedURL(for: model.id))
        try Data([9]).write(to: installed.appending(path: "default-voice.safetensors"))
        #expect(await manager.availableVoices(for: model.id) == [])
    }

    @Test("Supertonic validates ONNX graphs and voice style JSON files")
    func installsSupertonicSnapshot() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItSupertonicTests")
        defer { fixture.remove() }
        let ttsJSON = Data(#"{"ae":{"sample_rate":44100}}"#.utf8)
        let indexer = Data("[0,1,2]".utf8)
        let onnxBytes = Data([1, 2, 3, 4])
        let voiceStyle = Data(#"{"style_ttl":{"data":[[[0]]],"dims":[1,1,1]}}"#.utf8)
        let contents: [(String, Data)] = [
            ("onnx/tts.json", ttsJSON),
            ("onnx/unicode_indexer.json", indexer),
            ("onnx/duration_predictor.onnx", onnxBytes),
            ("onnx/text_encoder.onnx", onnxBytes),
            ("onnx/vector_estimator.onnx", onnxBytes),
            ("onnx/vocoder.onnx", onnxBytes),
            ("voice_styles/F1.json", voiceStyle)
        ]
        let model = makeModel(
            id: "supertonic-test",
            revision: "revision",
            modelType: "supertonic",
            files: contents.map { path, data in
                ModelFileDescriptor(
                    path: path, byteCount: Int64(data.count), sha256: sha256(data)
                )
            },
            voices: ["F1"]
        )
        let manager = ModelManager(
            catalog: makeCatalog(models: [model]),
            directories: fixture.directories,
            activeModelID: ModelID("other")
        )
        let staging = fixture.directories.downloads.appending(
            path: "supertonic-test-revision.partial"
        )
        for (path, data) in contents {
            let url = staging.appending(path: path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url)
        }
        try await manager.install(model.id)
        #expect(await manager.availableVoices(for: model.id) == ["F1"])
        #expect(await manager.installedURL(for: model.id) != nil)
    }

    @Test("Underdog Woof installs NumPy weights without an MLX config")
    func installsWoofSnapshot() async throws {
        let fixture = try TemporaryBackendFixture(prefix: "SayItWoofTests")
        defer { fixture.remove() }
        let contents = [
            (WoofModel.weightsFileName, Data([1, 2, 3])),
            ("LICENSE", Data("license".utf8))
        ]
        func model(_ id: String, files: [(String, Data)]) -> ModelDescriptor {
            makeModel(
                id: id,
                modelType: "underdog_woof",
                files: files.map { path, data in
                    ModelFileDescriptor(
                        path: path, byteCount: Int64(data.count), sha256: sha256(data)
                    )
                },
                voices: ["Juno", "Mira"]
            )
        }
        let complete = model("woof-test", files: contents)
        let withoutWeights = model("woof-license-only", files: [contents[1]])
        let manager = ModelManager(
            catalog: makeCatalog(models: [complete, withoutWeights]),
            directories: fixture.directories,
            activeModelID: ModelID("other")
        )
        for model in [complete, withoutWeights] {
            let staging = fixture.directories.downloads.appending(
                path: "\(model.id.rawValue)-revision.partial"
            )
            try FileManager.default.createDirectory(
                at: staging, withIntermediateDirectories: true
            )
            for file in model.files {
                try contents.first { $0.0 == file.path }?.1
                    .write(to: staging.appending(path: file.path))
            }
        }

        await #expect(throws: ModelManagerError.self) {
            try await manager.install(withoutWeights.id)
        }
        #expect(await manager.installedURL(for: withoutWeights.id) == nil)
        try await manager.install(complete.id)
        let installed = try #require(await manager.installedURL(for: complete.id))
        #expect(FileManager.default.fileExists(
            atPath: installed.appending(path: WoofModel.weightsFileName).path
        ))
        #expect(await manager.availableVoices(for: complete.id) == ["Juno", "Mira"])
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
    requiresReference: Bool = false,
    voices: [String] = ["test-voice"]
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
        voices: voices,
        defaultVoice: voices.first,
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
