import CryptoKit
import Foundation

/// Where catalogue models live on disk and whether they are installed. Models that Hippo already used before the
/// catalogue keep their folders (EmbeddingGemma 2 in `Models/llama`, the GGUF rerankers in `Models/rerankers`), so
/// nothing is downloaded twice; every other model gets `Models/catalog/<model id>/`.
public enum ModelStore {
    public static var catalogDir: URL {
        HippoPaths.appSupport.appendingPathComponent("Models/catalog", isDirectory: true)
    }

    static let legacyLlama: Set<String> = ["embeddinggemma-2"]
    static let legacyRerankers: Set<String> = ["bge-reranker-v2-m3", "qwen3-reranker-0.6b"]
    static let legacyCoreML: Set<String> = ["embeddinggemma-2-coreml"]

    public static func directory(for model: ModelDescriptor) -> URL {
        if legacyLlama.contains(model.id) { return HippoPaths.llamaModelsDir }
        if legacyRerankers.contains(model.id) { return HippoPaths.rerankerModelsDir }
        if legacyCoreML.contains(model.id) {
            return HippoPaths.coreMLModelsDir.appendingPathComponent("embeddinggemma-2-coreml", isDirectory: true)
        }
        return catalogDir.appendingPathComponent(model.id, isDirectory: true)
    }

    public static func url(for file: ModelFile, of model: ModelDescriptor) -> URL {
        directory(for: model).appendingPathComponent(file.fileName)
    }

    /// First file of the model (the GGUF weights for llama.cpp models).
    public static func primaryURL(of model: ModelDescriptor) -> URL? {
        model.files.first.map { url(for: $0, of: model) }
    }

    /// A file counts as present when it exists and is no smaller than 90 % of the catalogue size (an interrupted
    /// download keeps its bytes in `<name>.part`, never under the final name).
    public static func isPresent(_ file: ModelFile, of model: ModelDescriptor) -> Bool {
        // Follow links: a model folder may point at files elsewhere.
        let path = url(for: file, of: model).resolvingSymlinksInPath().path
        if let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) {
            // Small files: catalogue sizes are rounded to whole MB, so any non-empty file counts (a truncated
            // download never gets its final name, and large files are also pinned by checksum).
            if file.sizeMB <= 3 { return size > 0 }
            return size >= Int64(Double(file.sizeMB) * 0.9 * 1_048_576)
        }
        // Core ML models compiled locally into `.mlmodelc` satisfy `.mlpackage/...` presence checks.
        if model.runtime == .coreML, let pkgRange = file.fileName.range(of: ".mlpackage/") {
            let base = String(file.fileName[..<pkgRange.lowerBound])
            let compiled = directory(for: model).appendingPathComponent("\(base).mlmodelc").resolvingSymlinksInPath()
            return FileManager.default.fileExists(atPath: compiled.path)
        }
        // Unpacked Core AI `.zip` archive (e.g. Parakeet Ultra) leaves an extracted bundle directory with `metadata.json`.
        if file.fileName.hasSuffix(".zip") {
            let dir = directory(for: model).resolvingSymlinksInPath()
            if let children = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for child in children where FileManager.default.fileExists(atPath: child.appendingPathComponent("metadata.json").path) {
                    return true
                }
            }
        }
        return false
    }

    public static func isInstalled(_ model: ModelDescriptor) -> Bool {
        if model.isBuiltIn { return true }
        if model.externalInstaller != nil {
            return ExternalModelStorageRegistry.shared.isInstalled(model)
        }
        return !model.files.isEmpty && model.files.allSatisfy { isPresent($0, of: model) }
    }

    /// Standard marker file written inside `ModelStore.directory(for:)` by external Core ML installers (e.g. FluidAudio).
    public static func externalInstallMarkerURL(for model: ModelDescriptor) -> URL {
        directory(for: model).appendingPathComponent(".external-installed.json")
    }

    /// Optional vision projector (`mmproj`) of a GGUF model, if present on disk.
    public static func mmprojURL(of model: ModelDescriptor) -> URL? {
        guard let file = model.files.first(where: { $0.fileName.lowercased().contains("mmproj") }) else { return nil }
        let path = url(for: file, of: model)
        return FileManager.default.fileExists(atPath: path.resolvingSymlinksInPath().path) ? path : nil
    }

    /// Bytes on disk, including unpacked archives (e.g. Core AI `.zip` bundles), compiled `.mlmodelc` packages,
    /// and partial downloads.
    public static func bytesOnDisk(_ model: ModelDescriptor) -> Int64 {
        let dir = directory(for: model)
        if dir.deletingLastPathComponent() == catalogDir || legacyCoreML.contains(model.id) {
            let resolvedDir = dir.resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: resolvedDir.path),
                  let enumerator = FileManager.default.enumerator(
                    at: resolvedDir,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
                  ) else { return 0 }
            var total: Int64 = 0
            while let item = enumerator.nextObject() as? URL {
                let resolved = item.resolvingSymlinksInPath()
                if let vals = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                   vals.isRegularFile == true, let sz = vals.fileSize {
                    total += Int64(sz)
                }
            }
            return total
        }
        return model.files.reduce(Int64(0)) { sum, file in
            let final = url(for: file, of: model)
            let part = final.appendingPathExtension("part")
            let a = (try? FileManager.default.attributesOfItem(atPath: final.resolvingSymlinksInPath().path)[.size] as? Int64) ?? 0
            let b = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0
            return sum + a + b
        }
    }

    /// Removes the model's files and partial downloads (the shared legacy folders themselves stay).
    public static func delete(_ model: ModelDescriptor) throws {
        let dir = directory(for: model)
        if dir.deletingLastPathComponent() == catalogDir || legacyCoreML.contains(model.id) {
            if FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.removeItem(at: dir)
            }
            return
        }
        for file in model.files {
            let final = url(for: file, of: model)
            try? FileManager.default.removeItem(at: final.appendingPathExtension("part"))
            if FileManager.default.fileExists(atPath: final.path) { try FileManager.default.removeItem(at: final) }
        }
    }

    /// Streams the file through SHA-256 (8 MB blocks, constant memory).
    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let block = try autoreleasepool { try handle.read(upToCount: 8 << 20) }
            guard let block, !block.isEmpty else { break }
            hasher.update(data: block)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Download

public enum ModelDownloadError: LocalizedError {
    case http(Int, String)
    case checksumMismatch(String)
    case pending(String)
    case alreadyRunning(String)
    case unsupportedOS(Int)
    case externalInstallerUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .http(let code, let file): return "Download von %@ fehlgeschlagen (HTTP %@).".localizedText(file, "\(code)")
        case .checksumMismatch(let file): return "%@ ist beschädigt (Prüfsumme stimmt nicht) und wurde gelöscht.".localizedText(file)
        case .pending(let reason): return reason
        case .alreadyRunning(let name): return "%@ wird bereits geladen.".localizedText(name)
        case .unsupportedOS(let major): return "Dieses Modell erfordert macOS %@ oder neuer.".localizedText("\(major)")
        case .externalInstallerUnavailable(let key): return "Modell-Installer „%@“ ist nicht registriert.".localizedText(key)
        }
    }
}

/// Decoupled registry so specialized runtime modules (e.g. `HippoAudio` with `FluidAudio`) can manage
/// multi-bundle Core ML downloads strictly inside `ModelStore.directory(for:)` without adding dependencies to `HippoCore`.
public final class ExternalModelStorageRegistry: @unchecked Sendable {
    public typealias InstallChecker = @Sendable (ModelDescriptor) -> Bool
    public typealias Downloader = @Sendable (ModelDescriptor, @escaping @Sendable (ModelDownloadProgress) -> Void) async throws -> Void

    public static let shared = ExternalModelStorageRegistry()

    private let lock = NSLock()
    private var checkers: [String: InstallChecker] = [:]
    private var downloaders: [String: Downloader] = [:]

    private init() {}

    public func register(
        installerKey: String,
        isInstalled: @escaping InstallChecker,
        download: @escaping Downloader
    ) {
        lock.withLock {
            checkers[installerKey] = isInstalled
            downloaders[installerKey] = download
        }
    }

    public func isInstalled(_ model: ModelDescriptor) -> Bool {
        guard let key = model.externalInstaller else { return false }
        let checker = lock.withLock { checkers[key] }
        if let checker {
            return checker(model)
        }
        return FileManager.default.fileExists(atPath: ModelStore.externalInstallMarkerURL(for: model).path)
    }

    public func download(
        _ model: ModelDescriptor,
        progress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        guard let key = model.externalInstaller else {
            throw ModelDownloadError.externalInstallerUnavailable("none")
        }
        guard let downloader = lock.withLock({ downloaders[key] }) else {
            throw ModelDownloadError.externalInstallerUnavailable(key)
        }
        try await downloader(model, progress)
    }
}

/// Progress of one model download.
public struct ModelDownloadProgress: Sendable, Equatable {
    public var receivedBytes: Int64
    public var totalBytes: Int64
    public var phase: Phase
    public enum Phase: Sendable, Equatable { case downloading, verifying }
    public var fraction: Double { totalBytes > 0 ? min(1, Double(receivedBytes) / Double(totalBytes)) : 0 }

    public init(receivedBytes: Int64, totalBytes: Int64, phase: Phase) {
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
        self.phase = phase
    }
}

/// Resumable downloads of catalogue models. Each file is written to `<name>.part`; a restart continues with an HTTP
/// range request. Completed files are checked against the catalogue SHA-256 before they get their final name.
public enum ModelDownloader {
    /// Models being downloaded right now: two callers (Models page, setup, search settings) must not append to the
    /// same `.part` file.
    nonisolated(unsafe) private static var running: Set<String> = []
    private static let runningLock = NSLock()

    public static func download(
        _ model: ModelDescriptor,
        session: URLSession = .shared,
        progress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        if case .pending(let reason) = model.availability { throw ModelDownloadError.pending(reason) }
        if !model.isSupportedOnCurrentOS, let req = model.minimumMacOSMajor { throw ModelDownloadError.unsupportedOS(req) }
        guard runningLock.withLock({ running.insert(model.id).inserted }) else { throw ModelDownloadError.alreadyRunning(model.name) }
        defer { runningLock.withLock { _ = running.remove(model.id) } }
        let dir = ModelStore.directory(for: model)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if model.externalInstaller != nil {
            try await ExternalModelStorageRegistry.shared.download(model, progress: progress)
            return
        }
        let total = Int64(model.downloadSizeMB) * 1_048_576
        var doneBefore: Int64 = 0
        for file in model.files {
            try Task.checkCancellation()
            let target = ModelStore.url(for: file, of: model)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if ModelStore.isPresent(file, of: model) {
                doneBefore += Int64(file.sizeMB) * 1_048_576
                continue
            }
            let base = doneBefore
            try await fetch(file.url, to: target, session: session) { received in
                progress(ModelDownloadProgress(receivedBytes: base + received, totalBytes: total, phase: .downloading))
            }
            if let expected = file.sha256 {
                progress(ModelDownloadProgress(receivedBytes: base + Int64(file.sizeMB) * 1_048_576, totalBytes: total, phase: .verifying))
                let part = target.appendingPathExtension("part")
                let actual = try await Task.detached(priority: .utility) { try ModelStore.sha256(of: part) }.value
                guard actual == expected else {
                    try? FileManager.default.removeItem(at: part)
                    throw ModelDownloadError.checksumMismatch(file.fileName)
                }
            }
            try finish(target)
            if target.pathExtension.lowercased() == "zip" {
                try unpackZipArchive(target, into: dir)
            }
            doneBefore += Int64(file.sizeMB) * 1_048_576
        }
        progress(ModelDownloadProgress(receivedBytes: total, totalBytes: total, phase: .verifying))
    }

    static func finish(_ target: URL) throws {
        let part = target.appendingPathExtension("part")
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.moveItem(at: part, to: target)
    }

    static func unpackZipArchive(_ archive: URL, into directory: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-x", "-k", archive.path, directory.path]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw ModelDownloadError.http(Int(proc.terminationStatus), "Entpacken von \(archive.lastPathComponent)")
        }
        try? FileManager.default.removeItem(at: archive)
    }

    /// Streams `url` into `<target>.part`, continuing where an earlier attempt stopped.
    static func fetch(_ url: URL, to target: URL, session: URLSession,
                      progress: @escaping @Sendable (Int64) -> Void) async throws {
        let part = target.appendingPathExtension("part")
        if !FileManager.default.fileExists(atPath: part.path) {
            FileManager.default.createFile(atPath: part.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        let offset = try handle.seekToEnd()
        var request = URLRequest(url: url)
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let writer = PartFileWriter(handle: handle, offset: Int64(offset), name: url.lastPathComponent, progress: progress)
        let task = session.dataTask(with: request)
        task.delegate = writer
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                writer.start(cont)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// Receives a data task's blocks and appends them to the `.part` file (blocks, not bytes: fast for 8 GB files).
final class PartFileWriter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let handle: FileHandle
    private var offset: Int64
    private let name: String
    private let progress: @Sendable (Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?
    private var lastReport = Date.distantPast
    private let lock = NSLock()

    init(handle: FileHandle, offset: Int64, name: String, progress: @escaping @Sendable (Int64) -> Void) {
        self.handle = handle
        self.offset = offset
        self.name = name
        self.progress = progress
    }

    func start(_ cont: CheckedContinuation<Void, Error>) {
        lock.withLock { continuation = cont }
        progress(offset)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { completionHandler(.allow); return }
        if http.statusCode == 416 {                         // range beyond the end: the part file is complete
            completionHandler(.cancel)
            return
        }
        guard (200...299).contains(http.statusCode) else {
            lock.withLock { failure = ModelDownloadError.http(http.statusCode, name) }
            completionHandler(.cancel)
            return
        }
        if http.statusCode == 200, offset > 0 {             // server ignored the range: start over
            try? handle.truncate(atOffset: 0)
            offset = 0
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle.write(contentsOf: data)
            offset += Int64(data.count)
            if Date().timeIntervalSince(lastReport) > 0.25 {
                lastReport = Date()
                progress(offset)
            }
        } catch {
            lock.withLock { failure = error }
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        progress(offset)
        let cont = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            defer { continuation = nil }
            return continuation
        }
        let stored = lock.withLock { failure }
        if let stored {
            cont?.resume(throwing: stored)
        } else if let error, (error as? URLError)?.code != .cancelled || task.response.map({ ($0 as? HTTPURLResponse)?.statusCode != 416 }) ?? true {
            cont?.resume(throwing: error)
        } else {
            cont?.resume()
        }
    }
}
