import CryptoKit

import Foundation
import SayItCore

actor ModelManager: ModelManaging {
    typealias ProgressHandler = @Sendable (ModelDownloadProgress) async -> Void
    typealias TokenProvider = @Sendable () async throws -> String?

    private var modelList: [ModelDescriptor]
    private let dependencyList: [ModelDependencyDescriptor]
    private let directories: AppDirectories
    private let session: URLSession
    private let tokenProvider: TokenProvider
    private var activeModelID: ModelID
    private var activeInstallID: ModelID?
    private var activeInstallTask: Task<Void, Error>?

    init(
        catalog: ModelCatalog,
        directories: AppDirectories,
        activeModelID: ModelID,
        session: URLSession = .shared,
        tokenProvider: @escaping TokenProvider = { nil }
    ) {
        modelList = catalog.models
        dependencyList = catalog.dependencies
        self.directories = directories
        self.activeModelID = activeModelID
        self.session = session
        self.tokenProvider = tokenProvider
        let customURL = directories.applicationSupport.appending(
            path: "CustomModels.json"
        )
        if let data = try? Data(contentsOf: customURL),
           let customModels = try? JSONDecoder().decode(
               [ModelDescriptor].self,
               from: data
           ) {
            modelList.append(contentsOf: customModels)
        }
    }

    func models() -> [ModelDescriptor] {
        modelList
    }

    func install(_ id: ModelID) async throws {
        try await install(id) { _ in }
    }

    func install(
        _ id: ModelID,
        progress: @escaping ProgressHandler
    ) async throws {
        try Task.checkCancellation()
        guard activeInstallID == nil else {
            throw ModelManagerError.anotherDownloadIsActive
        }
        guard let model = modelList.first(where: { $0.id == id }) else {
            throw ModelManagerError.modelNotFound
        }
        guard model.isSelectable else {
            throw ModelManagerError.modelUnavailable
        }
        let hasInstalledSnapshot = rawInstallation(for: model) != nil
        if hasInstalledSnapshot, installation(for: model) != nil,
           missingVoiceFiles(for: model).isEmpty {
            let staleStaging = directories.downloads.appending(
                path: "\(model.id.rawValue)-\(model.revision).partial",
                directoryHint: .isDirectory
            )
            try? FileManager.default.removeItem(at: staleStaging)
            return
        }

        activeInstallID = id
        let task = Task {
            if hasInstalledSnapshot,
               installation(for: model) != nil {
                try await self.performVoiceUpdate(model, progress: progress)
            } else if hasInstalledSnapshot {
                try await self.performDependencyRepair(
                    model,
                    progress: progress
                )
            } else {
                try await self.performInstall(model, progress: progress)
            }
        }
        activeInstallTask = task
        defer {
            activeInstallID = nil
            activeInstallTask = nil
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func cancelInstall(_ id: ModelID) {
        guard activeInstallID == id else { return }
        activeInstallTask?.cancel()
    }

    func remove(_ id: ModelID) throws {
        guard id != activeModelID else {
            throw ModelManagerError.activeModelCannotBeRemoved
        }
        guard let model = modelList.first(where: { $0.id == id }),
              let installation = rawInstallation(for: model) else {
            return
        }
        let url = directories.models.appending(path: installation.relativePath)
        try FileManager.default.removeItem(at: url)
        try MLXAudioLocalModelBridge.removeAliasIfPresent(
            modelType: model.modelType,
            repository: model.repository,
            hubCache: directories.hubCache
        )
        for dependency in dependencies(for: model) {
            let isStillNeeded = modelList.contains { candidate in
                candidate.id != model.id
                    && rawInstallation(for: candidate) != nil
                    && dependencies(for: candidate).contains {
                        $0.id == dependency.id
                    }
            }
            if !isStillNeeded {
                let dependencyURL = dependencyDestination(dependency)
                if FileManager.default.fileExists(
                    atPath: dependencyURL.path
                ) {
                    try FileManager.default.removeItem(at: dependencyURL)
                }
            }
        }
        if model.repository == "local-import" {
            modelList.removeAll { $0.id == id }
            try persistCustomModels()
        }
    }

    func select(_ id: ModelID) throws {
        guard let model = modelList.first(where: { $0.id == id }) else {
            throw ModelManagerError.modelNotFound
        }
        guard model.isSelectable else {
            throw ModelManagerError.modelUnavailable
        }
        guard installation(for: model) != nil else {
            throw ModelManagerError.incompleteSnapshot
        }
        activeModelID = id
    }

    func installedModelIDs() -> Set<ModelID> {
        Set(modelList.compactMap { installation(for: $0)?.modelID })
    }

    func availableVoices(for id: ModelID) -> [String]? {
        guard let model = modelList.first(where: { $0.id == id }),
              let installation = installation(for: model) else {
            return nil
        }
        let directory = directories.models.appending(path: installation.relativePath)
        let record = directory.appending(path: "available-voices.json")
        let recorded: Set<String>? = if FileManager.default.fileExists(
            atPath: record.path
        ) {
            Set((try? Data(contentsOf: record)).flatMap {
                try? JSONDecoder().decode([String].self, from: $0)
            } ?? [])
        } else {
            nil
        }
        return model.voices.filter { voice in
            if let recorded, !recorded.contains(voice) { return false }
            guard let file = voiceFile(for: voice, in: model) else {
                return true
            }
            return isValidExistingFile(
                directory.appending(path: file.path),
                descriptor: file
            )
        }
    }

    private func voiceFile(
        for voice: String,
        in model: ModelDescriptor
    ) -> ModelFileDescriptor? {
        if SupportedModelTypes.areCompatible(model.modelType, "phonon"),
           voice == "default" {
            return model.files.first { $0.path == "default-voice.safetensors" }
        }
        if SupportedModelTypes.areCompatible(model.modelType, "supertonic") {
            return model.files.first { $0.path == "voice_styles/\(voice).json" }
        }
        return model.files.first { $0.path == "voices/\(voice).safetensors" }
    }

    private func missingVoiceFiles(
        for model: ModelDescriptor
    ) -> [ModelFileDescriptor] {
        guard installation(for: model) != nil else { return [] }
        let available = Set(availableVoices(for: model.id) ?? [])
        return model.voices.compactMap { voice in
            guard let file = voiceFile(for: voice, in: model),
                  !available.contains(voice) else { return nil }
            return file
        }
    }

    private func performVoiceUpdate(
        _ model: ModelDescriptor,
        progress: @escaping ProgressHandler
    ) async throws {
        let files = missingVoiceFiles(for: model)
        guard !files.isEmpty,
              let installation = installation(for: model) else { return }
        let totalBytes = files.reduce(Int64(0)) { $0 + $1.byteCount }
        try preflight(requiredBytes: totalBytes)
        let directory = directories.models.appending(path: installation.relativePath)
        let record = directory.appending(path: "available-voices.json")
        if !FileManager.default.fileExists(atPath: record.path) {
            let current = availableVoices(for: model.id) ?? []
            try JSONEncoder().encode(current).write(to: record, options: .atomic)
        }
        let staging = directories.downloads.appending(
            path: "\(model.id.rawValue)-\(model.revision).voices.partial",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(
            at: staging,
            withIntermediateDirectories: true
        )
        var completedBytes: Int64 = 0
        await progress(ModelDownloadProgress(
            modelID: model.id, state: .downloading,
            completedBytes: 0, totalBytes: totalBytes, bytesPerSecond: 0
        ))
        for file in files {
            try Task.checkCancellation()
            if isValidExistingFile(
                directory.appending(path: file.path), descriptor: file
            ) {
                completedBytes += file.byteCount
                continue
            }
            let staged = staging.appending(path: file.path)
            if !isValidExistingFile(staged, descriptor: file) {
                try FileManager.default.createDirectory(
                    at: staged.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let downloaded = staged.appendingPathExtension("download")
                let response = try await downloadFile(
                    for: model.id,
                    from: downloadURL(
                        repository: file.source?.repository ?? model.repository,
                        revision: file.source?.revision ?? model.revision,
                        path: file.source?.path ?? file.path
                    ),
                    to: downloaded,
                    resumeDataURL: staged.appendingPathExtension("resume"),
                    completedBytes: completedBytes,
                    totalBytes: totalBytes,
                    progress: progress
                )
                guard isSuccessful(response) else {
                    throw ModelManagerError.invalidResponse
                }
                if FileManager.default.fileExists(atPath: staged.path) {
                    try FileManager.default.removeItem(at: staged)
                }
                try FileManager.default.moveItem(at: downloaded, to: staged)
            }
            do {
                try verify(staged, descriptor: file)
            } catch {
                try? FileManager.default.removeItem(at: staged)
                throw error
            }
            completedBytes += file.byteCount
            await progress(ModelDownloadProgress(
                modelID: model.id, state: .downloading,
                completedBytes: completedBytes, totalBytes: totalBytes,
                bytesPerSecond: 0
            ))
        }
        try Task.checkCancellation()
        for file in files {
            let destination = directory.appending(path: file.path)
            if isValidExistingFile(destination, descriptor: file) {
                continue
            }
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(
                at: staging.appending(path: file.path), to: destination
            )
        }
        try JSONEncoder().encode(model.voices).write(to: record, options: .atomic)
        try? FileManager.default.removeItem(at: staging)
        await progress(ModelDownloadProgress(
            modelID: model.id, state: .installed,
            completedBytes: totalBytes, totalBytes: totalBytes,
            bytesPerSecond: 0
        ))
    }

    func installedURL(for id: ModelID) -> URL? {
        guard let model = modelList.first(where: { $0.id == id }),
              let installation = installation(for: model) else {
            return nil
        }
        return directories.models.appending(path: installation.relativePath)
    }

    func addCommunityModel(_ model: ModelDescriptor) throws {
        if let index = modelList.firstIndex(where: { $0.id == model.id }) {
            modelList[index] = model
        } else {
            modelList.append(model)
        }
        try persistCustomModels()
    }

    func importLocalModel(
        _ model: ModelDescriptor,
        from source: URL
    ) throws {
        try preflight(requiredBytes: model.estimatedDiskBytes)
        let staging = directories.downloads.appending(
            path: "\(model.id.rawValue)-\(model.revision).importing",
            directoryHint: .isDirectory
        )
        if FileManager.default.fileExists(atPath: staging.path) {
            try FileManager.default.removeItem(at: staging)
        }
        try FileManager.default.copyItem(at: source, to: staging)
        do {
            let relativePath = "\(model.id.rawValue)/\(model.revision)"
            let installation = ModelInstallation(
                modelID: model.id,
                revision: model.revision,
                installedBytes: model.estimatedDiskBytes,
                verifiedAt: .now,
                dependenciesVerifiedAt: requiresManagedDependencies(model)
                    ? nil
                    : .now,
                relativePath: relativePath
            )
            let metadata = try JSONEncoder.sayIt.encode(installation)
            try metadata.write(
                to: staging.appending(path: "installation.json"),
                options: .atomic
            )
            let finalURL = directories.models.appending(
                path: relativePath,
                directoryHint: .isDirectory
            )
            try FileManager.default.createDirectory(
                at: finalURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: finalURL.path) {
                try FileManager.default.removeItem(at: finalURL)
            }
            try FileManager.default.moveItem(at: staging, to: finalURL)
            try addCommunityModel(model)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    private func performInstall(
        _ model: ModelDescriptor,
        progress: @escaping ProgressHandler
    ) async throws {
        var files = model.files
        if files.isEmpty {
            files = try await resolveManifest(for: model)
        }
        guard !files.isEmpty else {
            throw ModelManagerError.incompleteSnapshot
        }

        let dependencies = dependencies(for: model)
        let dependencyBytes = dependencies.reduce(Int64(0)) {
            $0 + $1.files.reduce(Int64(0)) { $0 + $1.byteCount }
        }
        let totalBytes = files.reduce(Int64(0)) { $0 + $1.byteCount }
            + dependencyBytes
        try preflight(requiredBytes: max(totalBytes, model.estimatedDiskBytes))

        let stagingName = "\(model.id.rawValue)-\(model.revision).partial"
        let staging = directories.downloads.appending(
            path: stagingName,
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(
            at: staging,
            withIntermediateDirectories: true
        )

        var completedBytes = existingVerifiedBytes(in: staging, files: files)
        for dependency in dependencies {
            let installed = dependencyDestination(dependency)
            if dependencyIsValid(dependency, at: installed) {
                completedBytes += dependency.files.reduce(Int64(0)) {
                    $0 + $1.byteCount
                }
            } else {
                let dependencyStaging = staging
                    .appending(path: "__dependencies")
                    .appending(path: dependency.id)
                completedBytes += existingVerifiedBytes(
                    in: dependencyStaging,
                    files: dependency.files
                )
            }
        }
        var speedMeter = DownloadSpeedMeter()
        await progress(
            ModelDownloadProgress(
                modelID: model.id,
                state: .downloading,
                completedBytes: completedBytes,
                totalBytes: totalBytes,
                bytesPerSecond: 0
            )
        )

        do {
            for file in files {
                try Task.checkCancellation()
                let destination = staging.appending(path: file.path)
                if isValidExistingFile(destination, descriptor: file) {
                    continue
                }

                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let remoteURL = try downloadURL(
                    repository: file.source?.repository ?? model.repository,
                    revision: file.source?.revision ?? model.revision,
                    path: file.source?.path ?? file.path
                )
                let resumeURL = destination.appendingPathExtension("resume")
                let downloadedFile = destination.appendingPathExtension(
                    "download"
                )
                let response = try await downloadFile(
                    for: model.id,
                    from: remoteURL,
                    to: downloadedFile,
                    resumeDataURL: resumeURL,
                    completedBytes: completedBytes,
                    totalBytes: totalBytes,
                    progress: progress
                )
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode) else {
                    throw ModelManagerError.invalidResponse
                }

                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(
                    at: downloadedFile,
                    to: destination
                )
                try? FileManager.default.removeItem(at: resumeURL)
                try verify(destination, descriptor: file)
                completedBytes += file.byteCount
                _ = speedMeter.record(totalBytes: completedBytes)
                await progress(
                    ModelDownloadProgress(
                        modelID: model.id,
                        state: .downloading,
                        completedBytes: completedBytes,
                        totalBytes: totalBytes,
                        bytesPerSecond: speedMeter.bytesPerSecond
                    )
                )
            }

            for dependency in dependencies {
                let installed = dependencyDestination(dependency)
                if dependencyIsValid(dependency, at: installed) {
                    continue
                }
                let dependencyStaging = staging
                    .appending(path: "__dependencies")
                    .appending(path: dependency.id)
                try FileManager.default.createDirectory(
                    at: dependencyStaging,
                    withIntermediateDirectories: true
                )

                for file in dependency.files {
                    try Task.checkCancellation()
                    let destination = dependencyStaging.appending(
                        path: file.path
                    )
                    if isValidExistingFile(destination, descriptor: file) {
                        continue
                    }
                    try FileManager.default.createDirectory(
                        at: destination.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    let remoteURL = try downloadURL(
                        repository: dependency.repository,
                        revision: dependency.revision,
                        path: file.path
                    )
                    let resumeURL = destination.appendingPathExtension(
                        "resume"
                    )
                    let downloadedFile = destination.appendingPathExtension(
                        "download"
                    )
                    let response = try await downloadFile(
                        for: model.id,
                        from: remoteURL,
                        to: downloadedFile,
                        resumeDataURL: resumeURL,
                        completedBytes: completedBytes,
                        totalBytes: totalBytes,
                        progress: progress
                    )
                    guard let http = response as? HTTPURLResponse,
                          (200..<300).contains(http.statusCode) else {
                        throw ModelManagerError.invalidResponse
                    }
                    if FileManager.default.fileExists(
                        atPath: destination.path
                    ) {
                        try FileManager.default.removeItem(at: destination)
                    }
                    try FileManager.default.moveItem(
                        at: downloadedFile,
                        to: destination
                    )
                    try? FileManager.default.removeItem(at: resumeURL)
                    try verify(destination, descriptor: file)
                    completedBytes += file.byteCount
                }
                guard dependencyIsValid(
                    dependency,
                    at: dependencyStaging
                ) else {
                    throw ModelManagerError.incompleteSnapshot
                }
            }

            await progress(
                ModelDownloadProgress(
                    modelID: model.id,
                    state: .verifying,
                    completedBytes: completedBytes,
                    totalBytes: totalBytes,
                    bytesPerSecond: 0
                )
            )
            try validateSnapshot(at: staging, model: model, files: files)

            for dependency in dependencies {
                let destination = dependencyDestination(dependency)
                guard !dependencyIsValid(dependency, at: destination) else {
                    continue
                }
                let dependencyStaging = staging
                    .appending(path: "__dependencies")
                    .appending(path: dependency.id)
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(
                    at: dependencyStaging,
                    to: destination
                )
                if dependency.id == "kitten-tts-g2p" {
                    let source = destination.appending(
                        path: "us_bart_config.json"
                    )
                    let compatibilityConfig = destination.appending(
                        path: "config.json"
                    )
                    if !FileManager.default.fileExists(
                        atPath: compatibilityConfig.path
                    ) {
                        try FileManager.default.copyItem(
                            at: source,
                            to: compatibilityConfig
                        )
                    }
                }
            }
            for dependency in dependencies {
                try materializeCompatibilityFiles(
                    for: dependency,
                    modelDirectory: staging
                )
            }
            try? FileManager.default.removeItem(
                at: staging.appending(path: "__dependencies")
            )

            let relativePath = "\(model.id.rawValue)/\(model.revision)"
            let installation = ModelInstallation(
                modelID: model.id,
                revision: model.revision,
                installedBytes: completedBytes,
                verifiedAt: .now,
                dependenciesVerifiedAt: requiresManagedDependencies(model)
                    ? nil
                    : .now,
                relativePath: relativePath
            )
            let metadata = try JSONEncoder.sayIt.encode(installation)
            try metadata.write(
                to: staging.appending(path: "installation.json"),
                options: .atomic
            )

            let finalURL = directories.models.appending(
                path: relativePath,
                directoryHint: .isDirectory
            )
            try FileManager.default.createDirectory(
                at: finalURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: finalURL.path) {
                try FileManager.default.removeItem(at: finalURL)
            }
            try FileManager.default.moveItem(at: staging, to: finalURL)
            await progress(
                ModelDownloadProgress(
                    modelID: model.id,
                    state: .installed,
                    completedBytes: completedBytes,
                    totalBytes: totalBytes,
                    bytesPerSecond: 0
                )
            )
        } catch is CancellationError {
            throw CancellationError()
        }
    }

    private func performDependencyRepair(
        _ model: ModelDescriptor,
        progress: @escaping ProgressHandler
    ) async throws {
        let dependencies = dependencies(for: model)
        guard !dependencies.isEmpty else {
            throw ModelManagerError.incompleteSnapshot
        }
        let totalBytes = dependencies.reduce(Int64(0)) {
            $0 + $1.files.reduce(Int64(0)) { $0 + $1.byteCount }
        }
        try preflight(requiredBytes: totalBytes)
        let staging = directories.downloads.appending(
            path: "\(model.id.rawValue)-\(model.revision).dependencies.partial",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(
            at: staging,
            withIntermediateDirectories: true
        )

        var completedBytes = dependencies.reduce(Int64(0)) { total, dependency in
            let installed = dependencyDestination(dependency)
            if dependencyIsValid(dependency, at: installed) {
                return total + dependency.files.reduce(Int64(0)) {
                    $0 + $1.byteCount
                }
            }
            return total + existingVerifiedBytes(
                in: staging.appending(path: dependency.id),
                files: dependency.files
            )
        }
        await progress(
            ModelDownloadProgress(
                modelID: model.id,
                state: .downloading,
                completedBytes: completedBytes,
                totalBytes: totalBytes,
                bytesPerSecond: 0
            )
        )

        for dependency in dependencies {
            try Task.checkCancellation()
            let installed = dependencyDestination(dependency)
            if dependencyIsValid(dependency, at: installed) {
                continue
            }
            let dependencyStaging = staging.appending(path: dependency.id)
            try FileManager.default.createDirectory(
                at: dependencyStaging,
                withIntermediateDirectories: true
            )
            for file in dependency.files {
                let destination = dependencyStaging.appending(path: file.path)
                if isValidExistingFile(destination, descriptor: file) {
                    continue
                }
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let remoteURL = try downloadURL(
                    repository: dependency.repository,
                    revision: dependency.revision,
                    path: file.path
                )
                let resumeURL = destination.appendingPathExtension("resume")
                let downloadedFile = destination.appendingPathExtension(
                    "download"
                )
                let response = try await downloadFile(
                    for: model.id,
                    from: remoteURL,
                    to: downloadedFile,
                    resumeDataURL: resumeURL,
                    completedBytes: completedBytes,
                    totalBytes: totalBytes,
                    progress: progress
                )
                guard isSuccessful(response) else {
                    throw ModelManagerError.invalidResponse
                }
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(
                    at: downloadedFile,
                    to: destination
                )
                try? FileManager.default.removeItem(at: resumeURL)
                try verify(destination, descriptor: file)
                completedBytes += file.byteCount
            }
            guard dependencyIsValid(dependency, at: dependencyStaging) else {
                throw ModelManagerError.incompleteSnapshot
            }
            try FileManager.default.createDirectory(
                at: installed.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: installed.path) {
                try FileManager.default.removeItem(at: installed)
            }
            try FileManager.default.moveItem(
                at: dependencyStaging,
                to: installed
            )
            if dependency.id == "kitten-tts-g2p" {
                let source = installed.appending(path: "us_bart_config.json")
                let compatibilityConfig = installed.appending(path: "config.json")
                if !FileManager.default.fileExists(
                    atPath: compatibilityConfig.path
                ) {
                    try FileManager.default.copyItem(
                        at: source,
                        to: compatibilityConfig
                    )
                }
            }
        }

        guard let installation = rawInstallation(for: model) else {
            throw ModelManagerError.incompleteSnapshot
        }
        let modelDirectory = directories.models.appending(
            path: installation.relativePath
        )
        for dependency in dependencies {
            try materializeCompatibilityFiles(
                for: dependency,
                modelDirectory: modelDirectory
            )
        }

        try? FileManager.default.removeItem(at: staging)
        await progress(
            ModelDownloadProgress(
                modelID: model.id,
                state: .installed,
                completedBytes: totalBytes,
                totalBytes: totalBytes,
                bytesPerSecond: 0
            )
        )
    }

    private func persistCustomModels() throws {
        let customModels = modelList.filter {
            $0.id.rawValue.hasPrefix("community-")
        }
        let data = try JSONEncoder.sayIt.encode(customModels)
        try data.write(
            to: directories.applicationSupport.appending(path: "CustomModels.json"),
            options: .atomic
        )
    }

    private func resolveManifest(
        for model: ModelDescriptor
    ) async throws -> [ModelFileDescriptor] {
        guard let url = URL(
            string: "https://huggingface.co/api/models/\(model.repository)/revision/\(model.revision)?blobs=true"
        ) else {
            throw ModelManagerError.invalidDownloadURL
        }
        let (data, response) = try await session.data(
            for: try await authorizedRequest(url: url)
        )
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            throw ModelManagerError.invalidResponse
        }
        let remote = try JSONDecoder().decode(HuggingFaceModelResponse.self, from: data)
        guard remote.sha == model.revision else {
            throw ModelManagerError.invalidResponse
        }

        return remote.siblings.compactMap { sibling in
            guard shouldInstall(sibling.rfilename) else { return nil }
            let byteCount = sibling.lfs?.size ?? sibling.size ?? 0
            guard byteCount > 0 else { return nil }
            return ModelFileDescriptor(
                path: sibling.rfilename,
                byteCount: byteCount,
                sha256: sibling.lfs?.sha256
            )
        }
    }

    private func shouldInstall(_ path: String) -> Bool {
        if path.hasPrefix("samples/") || path.hasPrefix(".") {
            return false
        }
        let lower = path.lowercased()
        return lower.hasSuffix(".json")
            || lower.hasSuffix(".safetensors")
            || lower.hasSuffix(".onnx")
            || lower.hasSuffix(".jinja")
            || lower.hasSuffix(".npz")
            || lower.hasSuffix(".model")
            || lower.hasSuffix(".txt")
            || lower.hasSuffix(".tiktoken")
            || lower.hasSuffix(".py")
            || lower.hasSuffix(".wav")
    }

    private func downloadURL(
        repository: String,
        revision: String,
        path: String
    ) throws -> URL {
        let allowed = CharacterSet.urlPathAllowed.subtracting(
            CharacterSet(charactersIn: "#?")
        )
        guard let encodedPath = path.addingPercentEncoding(
            withAllowedCharacters: allowed
        ),
        let url = URL(
            string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(encodedPath)"
        ) else {
            throw ModelManagerError.invalidDownloadURL
        }
        return url
    }

    private func downloadFile(
        for modelID: ModelID,
        from remoteURL: URL,
        to downloadedFile: URL,
        resumeDataURL: URL,
        completedBytes: Int64,
        totalBytes: Int64,
        progress: @escaping ProgressHandler
    ) async throws -> URLResponse {
        let request = try await authorizedRequest(url: remoteURL)
        let resumeData = try? Data(contentsOf: resumeDataURL)
        if let resumeData {
            let delegate = ModelFileDownloadDelegate(
                modelID: modelID,
                baseCompletedBytes: completedBytes,
                totalModelBytes: totalBytes,
                progress: progress
            )
            do {
                let response = try await delegate.download(
                    using: session,
                    request: request,
                    resumeData: resumeData,
                    to: downloadedFile,
                    resumeDataURL: resumeDataURL
                )
                if isSuccessful(response) {
                    return response
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A failed resume gets one clean attempt below. If that also
                // fails, its new resume data remains available to the user.
            }

            // URLSession resume data captures the redirected, short-lived Hub
            // download URL. Once that URL expires, retry from the stable model
            // URL instead of replaying the same rejected resume data forever.
            try? FileManager.default.removeItem(at: resumeDataURL)
            try? FileManager.default.removeItem(at: downloadedFile)
        }

        let delegate = ModelFileDownloadDelegate(
            modelID: modelID,
            baseCompletedBytes: completedBytes,
            totalModelBytes: totalBytes,
            progress: progress
        )
        return try await delegate.download(
            using: session,
            request: request,
            resumeData: nil,
            to: downloadedFile,
            resumeDataURL: resumeDataURL
        )
    }

    private func isSuccessful(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode)
    }

    private func dependencies(
        for model: ModelDescriptor
    ) -> [ModelDependencyDescriptor] {
        let modelType = model.modelType.lowercased()
        return dependencyList.filter {
            $0.modelTypes.contains(modelType)
        }
    }

    private func dependencyDestination(
        _ dependency: ModelDependencyDescriptor
    ) -> URL {
        directories.hubCache
            .appending(path: "mlx-audio")
            .appending(path: dependency.targetSubdirectory)
    }

    private func dependencyIsValid(
        _ dependency: ModelDependencyDescriptor,
        at directory: URL
    ) -> Bool {
        dependency.files.allSatisfy {
            isValidExistingFile(
                directory.appending(path: $0.path),
                descriptor: $0
            )
        }
    }

    private func authorizedRequest(url: URL) async throws -> URLRequest {
        var request = URLRequest(url: url)
        if let token = try await tokenProvider(), !token.isEmpty {
            request.setValue(
                "Bearer \(token)",
                forHTTPHeaderField: "Authorization"
            )
        }
        return request
    }

    private func preflight(requiredBytes: Int64) throws {
        let values = try directories.models.resourceValues(
            forKeys: [
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey
            ]
        )
        let fileSystemAttributes = try? FileManager.default
            .attributesOfFileSystem(forPath: directories.models.path)
        let fileSystemCapacity = (
            fileSystemAttributes?[.systemFreeSize] as? NSNumber
        )?.int64Value
        let available = [
            values.volumeAvailableCapacityForImportantUsage,
            values.volumeAvailableCapacity.map(Int64.init),
            fileSystemCapacity
        ].compactMap(\.self).max()
        guard let available,
              available >= requiredBytes + requiredBytes / 5 else {
            throw ModelManagerError.insufficientDiskSpace(
                required: requiredBytes + requiredBytes / 5
            )
        }
    }

    private func validateSnapshot(
        at url: URL,
        model: ModelDescriptor,
        files: [ModelFileDescriptor]
    ) throws {
        if SupportedModelTypes.areCompatible(model.modelType, "supertonic") {
            let requiredPaths = [
                "onnx/tts.json",
                "onnx/unicode_indexer.json",
                "onnx/duration_predictor.onnx",
                "onnx/text_encoder.onnx",
                "onnx/vector_estimator.onnx",
                "onnx/vocoder.onnx"
            ]
            guard requiredPaths.allSatisfy({ required in
                files.contains { $0.path == required && $0.byteCount > 0 }
            }),
            files.contains(where: {
                $0.path.hasPrefix("voice_styles/")
                    && $0.path.hasSuffix(".json")
                    && $0.byteCount > 0
            }) else {
                throw ModelManagerError.incompleteSnapshot
            }
            let ttsConfig = url.appending(path: "onnx/tts.json")
            guard let configData = try? Data(contentsOf: ttsConfig),
                  (try? JSONSerialization.jsonObject(with: configData)) is [String: Any] else {
                throw ModelManagerError.incompleteSnapshot
            }
            for file in files {
                try verify(url.appending(path: file.path), descriptor: file)
            }
            return
        }

        // Woof ships NumPy weights without an MLX config.
        if SupportedModelTypes.areCompatible(model.modelType, "underdog_woof") {
            guard files.contains(where: {
                $0.path == WoofModel.weightsFileName && $0.byteCount > 0
            }) else {
                throw ModelManagerError.incompleteSnapshot
            }
            for file in files {
                try verify(url.appending(path: file.path), descriptor: file)
            }
            return
        }

        let config = url.appending(path: "config.json")
        guard let configData = try? Data(contentsOf: config),
              let configJSON = try? JSONSerialization.jsonObject(
                  with: configData
              ) as? [String: Any],
              SupportedModelTypes.all.contains(model.modelType.lowercased()),
              files.contains(where: {
                  $0.path.hasSuffix(".safetensors") && $0.byteCount > 0
              }) else {
            throw ModelManagerError.incompleteSnapshot
        }
        if model.modelType.lowercased() == "fish_drama3" {
            guard configJSON["quantization"] != nil,
                  files.contains(where: { $0.path == "codec.safetensors" && $0.byteCount > 0 }) else {
                throw ModelManagerError.incompleteSnapshot
            }
        }
        for file in files {
            try verify(url.appending(path: file.path), descriptor: file)
        }

        let declaredType = (
            configJSON["model_type"] as? String
                ?? configJSON["architecture"] as? String
                ?? configJSON["model_version"] as? String
        )?.lowercased()
        guard let declaredType else {
            return
        }
        guard SupportedModelTypes.all.contains(declaredType),
              SupportedModelTypes.areCompatible(
                  model.modelType,
                  declaredType
              ) else {
            throw ModelManagerError.modelUnavailable
        }
    }

    private func installation(for model: ModelDescriptor) -> ModelInstallation? {
        guard let installation = rawInstallation(for: model) else {
            return nil
        }
        if requiresManagedDependencies(model) {
            guard installation.dependenciesVerifiedAt != nil,
                  installation.dependenciesFingerprint
                    == dependencyFingerprint(for: model) else {
                return nil
            }
        }
        return installation
    }

    private func rawInstallation(
        for model: ModelDescriptor
    ) -> ModelInstallation? {
        let relativePath = "\(model.id.rawValue)/\(model.revision)"
        let url = directories.models
            .appending(path: relativePath)
            .appending(path: "installation.json")
        guard let data = try? Data(contentsOf: url),
              let installation = try? JSONDecoder.sayIt.decode(
                  ModelInstallation.self,
                  from: data
              ),
              installation.revision == model.revision else {
            return nil
        }
        return installation
    }

    func markDependenciesVerified(_ id: ModelID) throws {
        guard let model = modelList.first(where: { $0.id == id }),
              let installation = rawInstallation(for: model) else {
            throw ModelManagerError.incompleteSnapshot
        }
        let updated = ModelInstallation(
            modelID: installation.modelID,
            revision: installation.revision,
            installedBytes: installation.installedBytes,
            verifiedAt: installation.verifiedAt,
            dependenciesVerifiedAt: .now,
            dependenciesFingerprint: dependencyFingerprint(for: model),
            relativePath: installation.relativePath
        )
        let metadata = try JSONEncoder.sayIt.encode(updated)
        try metadata.write(
            to: directories.models
                .appending(path: installation.relativePath)
                .appending(path: "installation.json"),
            options: .atomic
        )
    }

    private func requiresManagedDependencies(
        _ model: ModelDescriptor
    ) -> Bool {
        !dependencies(for: model).isEmpty
    }

    private func dependencyFingerprint(for model: ModelDescriptor) -> String? {
        ModelCatalog.dependencyFingerprint(
            modelType: model.modelType,
            dependencies: dependencyList
        )
    }

    private func materializeCompatibilityFiles(
        for dependency: ModelDependencyDescriptor,
        modelDirectory: URL
    ) throws {
        guard dependency.id == "chatterbox-default-conditioning",
              let descriptor = dependency.files.first else {
            return
        }
        let source = dependencyDestination(dependency).appending(
            path: descriptor.path
        )
        let destination = modelDirectory.appending(path: descriptor.path)
        if isValidExistingFile(destination, descriptor: descriptor) {
            return
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source, to: destination)
        try verify(destination, descriptor: descriptor)
    }

    private func existingVerifiedBytes(
        in directory: URL,
        files: [ModelFileDescriptor]
    ) -> Int64 {
        files.reduce(Int64(0)) { result, file in
            result + (
                isValidExistingFile(
                    directory.appending(path: file.path),
                    descriptor: file
                ) ? file.byteCount : 0
            )
        }
    }

    private func isValidExistingFile(
        _ url: URL,
        descriptor: ModelFileDescriptor
    ) -> Bool {
        guard let size = try? url.resourceValues(
            forKeys: [.fileSizeKey]
        ).fileSize else {
            return false
        }
        return Int64(size) == descriptor.byteCount
    }

    private func verify(
        _ url: URL,
        descriptor: ModelFileDescriptor
    ) throws {
        guard isValidExistingFile(url, descriptor: descriptor) else {
            throw ModelManagerError.incompleteSnapshot
        }
        guard let expected = descriptor.sha256 else { return }

        var hasher = SHA256()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        while let data = try handle.read(upToCount: 1_024 * 1_024), !data.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: data)
        }
        let actual = hasher.finalize().map { byte in
            String(byte, radix: 16).leftPadding(toLength: 2, withPad: "0")
        }.joined()
        guard actual == expected else {
            try? FileManager.default.removeItem(at: url)
            throw ModelManagerError.checksumMismatch(path: descriptor.path)
        }
    }
}
