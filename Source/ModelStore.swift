import Foundation
import CryptoKit
import Combine
import AutoSubNative

enum InterfaceLanguage: String, CaseIterable, Codable {
    case system, ru, en
    var title: String {
        switch self {
        case .system: tr("interface.system")
        case .ru: "Русский"
        case .en: "English"
        }
    }
}

// Some error descriptions are localized off the main actor. Swap the locale
// and the bundle together, independently of the ASR and translation settings.
final class AppStrings: @unchecked Sendable {
    static let shared = AppStrings()
    private let lock = NSLock()
    private var bundle = Bundle.main
    private var language = Bundle.main.preferredLocalizations.first ?? "ru"
    var locale: Locale { lock.withLock { Locale(identifier:language) } }
    func select(_ option: InterfaceLanguage) {
        let code = option == .system ? (Bundle.main.preferredLocalizations.first ?? "ru") : option.rawValue
        let selected = Bundle.main.path(forResource:code, ofType:"lproj").flatMap(Bundle.init(path:)) ?? .main
        lock.withLock { language = code; bundle = selected }
    }
    func text(_ key: String) -> String {
        let current = lock.withLock { bundle }
        return current.localizedString(forKey:key, value:nil, table:nil)
    }
}

func tr(_ key: String) -> String { AppStrings.shared.text(key) }

struct ModelAsset: Decodable, Hashable, Identifiable, Sendable {
    let id: String
    let file: String
    let bytes: Int64
    let sha256: String
    let languages: [String]
    var storageName: String { "\(sha256.prefix(16))-\(id)" }
}

struct LanguageChoice: Identifiable, Hashable {
    let id: String
    let pack: ModelAsset
    var code: String { String(id.prefix { $0 != "@" }) }
    var title: String {
        let key = "language.\(id)"
        let localized = tr(key)
        if localized != key { return localized }
        let locale = AppStrings.shared.locale
        return locale.localizedString(forIdentifier: code) ?? code
    }
}

struct ModelCatalog: Decodable {
    let revision: String
    let engineRevision: String
    let api: UInt32
    let vad: ModelAsset
    let lid: ModelAsset?
    let packs: [ModelAsset]

    static func bundled() throws -> Self {
        guard let url = Bundle.main.url(forResource: "Models", withExtension: "json") else {
            throw ModelError.catalog
        }
        let catalog = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard catalog.api == tinyasr_version(), !catalog.packs.isEmpty else { throw ModelError.catalog }
        return catalog
    }

    var languages: [LanguageChoice] {
        packs.flatMap { pack in
            pack.languages.map { code in
                let id = code == "bn" && pack.id != "bn.tzf" ? "bn@shared" : code
                return LanguageChoice(id: id, pack: pack)
            }
        }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func url(for asset: ModelAsset) -> URL {
        URL(string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/\(revision)/\(asset.file)")!
    }
}

enum ModelError: LocalizedError, Equatable {
    case catalog, checksum, unpack, http(Int), inUse, storage, corrupt

    var errorDescription: String? {
        switch self {
        case .catalog: tr("model.catalogError")
        case .checksum: tr("model.checksumError")
        case .unpack: tr("model.unpackError")
        case .http(let code): "\(tr("model.networkError")) (HTTP \(code))"
        case .inUse: tr("model.inUse")
        case .storage: tr("model.storageError")
        case .corrupt: tr("model.corrupt")
        }
    }
}

// The URLSession delegate queue serializes writes, digest updates and completion.
final class AssetDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let file: FileHandle
    private let asset: ModelAsset
    private let progress: @Sendable (Int64) -> Void
    private var checksum = SHA256()
    private var count: Int64 = 0
    private var writeError: Error?
    private let completionLock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var pendingResult: Result<Void, Error>?

    init(destination: URL, asset: ModelAsset, progress: @escaping @Sendable (Int64) -> Void) throws {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw ModelError.storage
        }
        file = try FileHandle(forWritingTo: destination)
        self.asset = asset
        self.progress = progress
    }

    func fetch(_ url: URL, configuration: URLSessionConfiguration) async throws {
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 240
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let pending: Result<Void, Error>? = completionLock.withLock {
                    if let pendingResult { return pendingResult }
                    self.continuation = continuation
                    return nil as Result<Void, Error>?
                }
                if let pending { continuation.resume(with: pending) }
                else { task.resume() }
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            writeError = ModelError.http(status)
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard writeError == nil else { return }
        do {
            count += Int64(data.count)
            guard count <= asset.bytes else { throw ModelError.checksum }
            try file.write(contentsOf: data)
            checksum.update(data: data)
            progress(count)
        } catch {
            writeError = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result = Result {
            try file.close()
            if let failure = writeError ?? error { throw failure }
            let digest = checksum.finalize().map { String(format: "%02x", $0) }.joined()
            guard count == asset.bytes, digest == asset.sha256 else { throw ModelError.checksum }
        }
        let waiting = completionLock.withLock {
            let waiting = continuation
            continuation = nil
            if waiting == nil { pendingResult = result }
            return waiting
        }
        waiting?.resume(with: result)
    }
}

enum ModelFiles {
    static func available(_ asset: ModelAsset, in root: URL) -> Bool {
        let values = try? root.appendingPathComponent(asset.storageName)
            .resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
    }

    static func delete(_ asset: ModelAsset, in root: URL, protecting active: ModelAsset?) throws {
        guard active != asset else { throw ModelError.inUse }
        let url = root.appendingPathComponent(asset.storageName)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    static func install(_ asset: ModelAsset, from url: URL, in root: URL,
                        configuration: URLSessionConfiguration = .ephemeral,
                        progress: @escaping @Sendable (Int64) -> Void) async throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let stage = root.appendingPathComponent(".download-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: stage) }

        let archive = stage.appendingPathComponent("model.gz")
        try await AssetDownload(destination: archive, asset: asset, progress: progress).fetch(url, configuration: configuration)
        try Task.checkCancellation()
        let unpacked = stage.appendingPathComponent("verified")
        guard ASInflate(archive.path, unpacked.path, 128 * 1024 * 1024) != 0 else { throw ModelError.unpack }
        try Task.checkCancellation()
        let destination = root.appendingPathComponent(asset.storageName)
        guard rename(unpacked.path, destination.path) == 0 else { throw ModelError.storage }
    }
}

@MainActor final class ModelStore: ObservableObject {
    let catalog: ModelCatalog?
    let root: URL
    @Published private(set) var languages: [LanguageChoice]
    @Published private(set) var installed: Set<ModelAsset> = []
    @Published private(set) var downloading: ModelAsset?
    @Published private(set) var progress: Double = 0
    @Published private(set) var cancelling = false
    @Published private(set) var error: String?
    private var transfer: Task<Void, Never>?
    private var transferID: UUID?

    init(root: URL) {
        self.root = root
        catalog = try? .bundled()
        languages = catalog?.languages ?? []
        if catalog == nil { error = ModelError.catalog.localizedDescription }
        for url in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            where url.lastPathComponent.hasPrefix(".download-") {
            try? FileManager.default.removeItem(at: url)
        }
        scan()
    }

    func relocalize() { languages = catalog?.languages ?? [] }

    func scan() {
        guard let catalog else { return }
        installed = Set((catalog.packs + [catalog.vad] + (catalog.lid.map { [$0] } ?? [])).filter { ModelFiles.available($0, in: root) })
    }

    func ready(_ pack: ModelAsset) -> Bool {
        guard let catalog else { return false }
        return installed.contains(pack) && installed.contains(catalog.vad)
    }

    func localFiles(_ pack: ModelAsset) -> (model: URL, vad: URL)? {
        scan()
        guard let catalog, ready(pack) else { return nil }
        return (root.appendingPathComponent(pack.storageName), root.appendingPathComponent(catalog.vad.storageName))
    }

    func bytesNeeded(_ pack: ModelAsset) -> Int64 {
        let assets = [pack] + (catalog.map { [$0.vad] } ?? [])
        return assets.filter { !installed.contains($0) }.reduce(0) { $0 + $1.bytes }
    }

    func download(_ pack: ModelAsset, repair: Bool = false) {
        guard let catalog, transfer == nil else { return }
        scan()
        let needed = [catalog.vad, pack].filter { repair || !installed.contains($0) }
        let total = needed.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > 0 else { return }
        error = nil
        progress = 0
        cancelling = false
        downloading = pack
        let id = UUID()
        transferID = id
        transfer = Task { [self] in
            defer {
                scan()
                transfer = nil
                transferID = nil
                downloading = nil
                cancelling = false
            }
            do {
                var finished: Int64 = 0
                for asset in needed {
                    let base = finished
                    try await ModelFiles.install(asset, from: catalog.url(for: asset), in: root) { [weak self] received in
                        Task { @MainActor in
                            guard let self, self.transferID == id else { return }
                            // Update at percent granularity to avoid redrawing for each network packet.
                            let fraction = floor(100 * Double(base + received) / Double(total)) / 100
                            if fraction > self.progress { self.progress = fraction }
                        }
                    }
                    finished += asset.bytes
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() {
        guard let transfer else { return }
        cancelling = true
        transfer.cancel()
    }

    func cancelAndWait() async {
        let pending = transfer
        cancel()
        await pending?.value
    }

    func remove(_ pack: ModelAsset, protected: ModelAsset?) {
        guard downloading == nil else { return }
        do {
            try ModelFiles.delete(pack, in: root, protecting: protected)
            scan()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
