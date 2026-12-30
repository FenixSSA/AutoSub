import Foundation
import Translation
import AutoSubMT
import Combine

struct TranslationLanguage: Identifiable, Hashable {
    let id: String
    var name: String {
        let locale = AppStrings.shared.locale
        return locale.localizedString(forIdentifier: id) ?? id
    }
}

struct RemotePack: Decodable {
    let repo: String
    let revision: String
    let languages: [String]
    let assets: [ModelAsset]

    static var translation: RemotePack? {
        guard let url = Bundle.main.url(forResource: "TranslationModels", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    var bytes: Int64 { assets.reduce(0) { $0 + $1.bytes } }

    func ready(in directory: URL) -> Bool {
        assets.allSatisfy {
            let values = try? directory.appendingPathComponent($0.id).resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            return values?.isRegularFile == true && Int64(values?.fileSize ?? 0) == $0.bytes
        }
    }

    func install(in directory: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fs = FileManager.default
        let parent = directory.deletingLastPathComponent()
        try fs.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appendingPathComponent(".download-\(UUID().uuidString)", isDirectory: true)
        try fs.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fs.removeItem(at: stage) }
        var completed: Int64 = 0
        for asset in assets {
            try Task.checkCancellation()
            let source = URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(asset.file)")!
            let finished = completed
            try await AssetDownload(destination: stage.appendingPathComponent(asset.id), asset: asset) { received in
                progress(Double(finished + received) / Double(bytes))
            }.fetch(source, configuration: .ephemeral)
            completed += asset.bytes
        }
        try Task.checkCancellation()
        if fs.fileExists(atPath: directory.path) {
            _ = try fs.replaceItemAt(directory, withItemAt: stage, backupItemName: nil)
        } else {
            try fs.moveItem(at: stage, to: directory)
        }
    }
}

enum TranslationFailure: LocalizedError {
    case model, result
    var errorDescription: String? {
        tr(self == .model ? "translation.modelError" : "translation.inferenceError")
    }
}

protocol TextTranslationProvider {
    func translate(_ text: String) async throws -> String
}

struct NativePair: TextTranslationProvider {
    let worker: NativeMTWorker
    let directory: URL
    let source: String
    let target: String

    func translate(_ text: String) async throws -> String {
        try await worker.translate(text, in: directory, source: source, target: target)
    }
}

final class NativeMTWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "pro.autosub.translation", qos: .userInitiated)
    private var model: OpaquePointer?
    private var loaded: URL?

    deinit { ASMTFree(model) }

    func translate(_ text: String, in directory: URL, source: String, target: String) async throws -> String {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    if self.loaded != directory || self.model == nil {
                        ASMTFree(self.model)
                        self.model = ASMTLoad(directory.path)
                        self.loaded = directory
                    }
                    guard let model = self.model else { throw TranslationFailure.model }
                    var output = [CChar](repeating: 0, count: 8192)
                    guard ASMTTranslate(model, source, target, text, &output, output.count) == 1 else {
                        throw TranslationFailure.result
                    }
                    continuation.resume(returning: String(cString: output))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func unload() {
        queue.async {
            ASMTFree(self.model)
            self.model = nil
            self.loaded = nil
        }
    }
}

@available(macOS 26.0, *)
struct ApplePair: TextTranslationProvider {
    let session: TranslationSession

    func translate(_ text: String) async throws -> String {
        try await session.translate(text).targetText
    }
}

struct ApplePreparation: Equatable, Identifiable {
    let id = UUID()
    let source: String
    let target: String
    let lowLatency: Bool
}

enum TranslationAvailability: String {
    case off, awaitingSpeech, checking, unsupported, missing, ready, sameLanguage, error
    var title: String { tr("translation." + rawValue) }
}

@MainActor final class TranslationController: ObservableObject {
    @Published private(set) var targets: [TranslationLanguage] = []
    @Published private(set) var availability = TranslationAvailability.off
    @Published private(set) var applePreparation: ApplePreparation?
    @Published private(set) var downloading = false
    @Published private(set) var progress = 0.0
    @Published private(set) var warning: String?
    let appleAvailable: Bool = if #available(macOS 26.0, *) { true } else { false }
    private(set) var settings = TranslationPreferences()
    private var source: String?
    private var appleSource = "ru"
    private var useLowLatency = false
    private let native = NativeMTWorker()
    private let pack = RemotePack.translation
    private let directory: URL
    private var availabilityTask: Task<Void, Never>?
    #if SETTINGS_TEST
    var testAppleStatus: TranslationAvailability?
    #endif
    private var downloadTask: Task<Void, Never>?
    private var translationTask: Task<Void, Never>?
    private var provider: (any TextTranslationProvider)?
    private var jobs: [TranslationJob] = []
    private var generation = UUID()
    var didTranslate: ((TranslationMatch) -> Void)?

    init(root: URL) {
        let parent = root.appendingPathComponent("Translation", isDirectory: true)
        directory = parent.appendingPathComponent("m2m100-418M-int8-71ff2515", isDirectory: true)
        for url in (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
            where url.lastPathComponent.hasPrefix(".download-") {
            try? FileManager.default.removeItem(at: url)
        }
    }

    var packSize: Int64 { pack?.bytes ?? 0 }
    var openInstalled: Bool { pack?.ready(in: directory) == true }
    var canPrepare: Bool {
        availability == .missing || (availability == .awaitingSpeech && settings.engine == .m2m && !openInstalled)
    }

    func update(_ settings: TranslationPreferences, source: String?) {
        self.settings = settings
        self.source = source
        warning = nil
        cancelSession()
        availabilityTask?.cancel()
        applePreparation = nil
        // A saved manual choice is a fallback, never evidence of the current language.
        let idle: TranslationAvailability?
        if settings.mode == .off { idle = .off }
        else if let source { idle = settings.matchesSpeech(source) ? .sameLanguage : nil }
        else { idle = .awaitingSpeech }
        switch settings.engine {
        case .apple:
            if #available(macOS 26.0, *) {
                targets = appleTargets
                availability = idle ?? .checking
                loadAppleTargets(idle: idle)
            } else {
                targets = []
                availability = idle ?? .unsupported
            }
        case .m2m:
            if nativeTargets.isEmpty, let pack { nativeTargets = sorted(pack.languages) }
            targets = nativeTargets
            if let idle { availability = idle; return }
            guard let source, let pack, pack.languages.contains(Self.base(source)), pack.languages.contains(settings.target)
            else { availability = .unsupported; return }
            availability = openInstalled ? .ready : .missing
        }
    }

    private var nativeTargets: [TranslationLanguage] = []
    private var appleTargets: [TranslationLanguage] = []

    func relocalize() {
        nativeTargets = sorted(nativeTargets.map(\.id))
        appleTargets = sorted(appleTargets.map(\.id))
        targets = settings.engine == .apple ? appleTargets : nativeTargets
    }

    func enqueue(_ incoming: [TranslationJob]) {
        guard availability == .ready || availability == .checking, settings.mode != .off else { return }
        for job in incoming where !job.text.isEmpty {
            if jobs.count >= 5 {
                jobs.removeFirst()
                warning = tr(settings.mode == .translated ? "translation.waitForTranslation" : "translation.backlog")
            }
            jobs.append(job)
        }
        pump()
    }

    func beginSession() {
        if availability == .error { update(settings, source: source) }
        else { cancelSession() }
    }

    func cancelSession() {
        generation = UUID()
        jobs = []
        translationTask?.cancel()
        translationTask = nil
        if #available(macOS 26.0, *), let pair = provider as? ApplePair { pair.session.cancel() }
        provider = nil
        native.unload()
    }

    func downloadOrPrepare() {
        guard canPrepare, settings.mode != .off else { return }
        if settings.engine == .apple {
            guard #available(macOS 26.0, *) else { return }
            warning = nil
            applePreparation = nil
            loadAppleTargets(idle: nil, prepare: true)
            return
        }

        guard let pack, downloadTask == nil else { return }
        downloading = true
        progress = 0
        warning = nil
        downloadTask = Task { [self] in
            defer { downloading = false; downloadTask = nil }
            do {
                try await pack.install(in: directory) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.downloading else { return }
                        let next = floor(fraction * 100) / 100
                        if next > self.progress { self.progress = next }
                    }
                }
                update(settings, source: source)
            } catch {
                if !Task.isCancelled { warning = error.localizedDescription }
            }
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
        applePreparation = nil
    }

    func finishDownload() async {
        availabilityTask?.cancel()
        let pending = downloadTask
        cancelDownload()
        await pending?.value
    }

    func removeOpenModel() {
        guard openInstalled && !downloading else { return }
        cancelSession()
        do {
            try FileManager.default.removeItem(at: directory)
            update(settings, source: source)
        } catch {
            warning = error.localizedDescription
        }
    }

    @available(macOS 26.0, *)
    func prepare(_ session: TranslationSession, request: ApplePreparation) async {
        guard applePreparation == request else { return }
        do {
            try await session.prepareTranslation()
        } catch {
            guard applePreparation == request else { return }
            if !Task.isCancelled { warning = tr("translation.prepareError") }
        }
        guard applePreparation == request else { return }
        applePreparation = nil
        refreshAppleIfMissing()
    }

    func refreshAppleIfMissing() {
        guard #available(macOS 26.0, *), settings.engine == .apple, availability == .missing else { return }
        loadAppleTargets(idle: nil)
    }

    @available(macOS 26.0, *)
    private func loadAppleTargets(idle: TranslationAvailability?, prepare: Bool = false) {
        availabilityTask?.cancel()
        if let idle { availability = idle }
        else if availability != .missing || prepare { availability = .checking }
        let selected = settings.target
        let asr = source.map(Self.appleLanguage)
        availabilityTask = Task {
            let standard = LanguageAvailability()
            if appleTargets.isEmpty {
                let advertised = await standard.supportedLanguages
                guard !Task.isCancelled else { return }
                appleTargets = sorted(Array(Set(advertised.map(\.minimalIdentifier))))
                targets = appleTargets
            }
            guard let asr, idle == nil, !Task.isCancelled else { return }
            // The catalogue is independent of the input. Check only the actual pair.
            let input = Locale.Language(identifier: asr)
            let output = Locale.Language(identifier: selected)
            // System downloads can outlive the sheet. Query a fresh availability
            // object, without repeatedly cancelling the active ASR/MT session.
            for attempt in 0...32 {
                if attempt > 0 {
                    do { try await Task.sleep(for: .seconds(attempt < 6 ? 2 : 10)) }
                    catch { return }
                }
                let normal = await LanguageAvailability().status(from: input, to: output)
                var fast = LanguageAvailability.Status.unsupported
                if #available(macOS 26.4, *) {
                    fast = await LanguageAvailability(preferredStrategy: .lowLatency).status(from: input, to: output)
                }
                guard !Task.isCancelled else { return }
                appleSource = asr
                useLowLatency = fast == .installed || (fast == .supported && normal != .installed)
                var state: TranslationAvailability = switch useLowLatency ? fast : normal {
                case .installed: .ready
                case .supported: .missing
                case .unsupported: .unsupported
                @unknown default: .unsupported
                }
                #if SETTINGS_TEST
                state = testAppleStatus ?? state
                #endif
                if availability != state { availability = state }
                if state == .ready {
                    applePreparation = nil
                    warning = nil
                    pump()
                    return
                }
                jobs.removeAll()
                guard state == .missing else { applePreparation = nil; return }
                if prepare && attempt == 0 {
                    applePreparation = ApplePreparation(source: asr, target: selected, lowLatency: useLowLatency)
                }
            }
        }
    }

    private func pump() {
        guard availability == .ready, let source, translationTask == nil, !jobs.isEmpty else { return }
        if provider == nil {
            switch settings.engine {
            case .m2m:
                provider = NativePair(worker: native, directory: directory, source: Self.base(source), target: settings.target)
            case .apple:
                guard #available(macOS 26.0, *) else { return }
                let input = Locale.Language(identifier: appleSource)
                let output = Locale.Language(identifier: settings.target)
                if #available(macOS 26.4, *), useLowLatency {
                    provider = ApplePair(session: TranslationSession(installedSource: input, target: output,
                                                                    preferredStrategy: .lowLatency))
                } else {
                    provider = ApplePair(session: TranslationSession(installedSource: input, target: output))
                }
            }
        }
        guard let provider else { return }
        let id = generation
        translationTask = Task { [self] in
            defer { if generation == id { translationTask = nil } }
            while generation == id, !jobs.isEmpty, !Task.isCancelled {
                let job = jobs.removeFirst()
                let start = ProcessInfo.processInfo.systemUptime
                do {
                    let result = try await provider.translate(job.text).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard generation == id, !Task.isCancelled else { return }
                    if !result.isEmpty {
                        if jobs.isEmpty { warning = nil }
                        didTranslate?(TranslationMatch(job: job, text: result,
                                                        duration: ProcessInfo.processInfo.systemUptime - start))
                    }
                } catch {
                    guard generation == id, !Task.isCancelled else { return }
                    warning = tr(settings.mode == .translated ? "translation.waitForTranslation" : "translation.inferenceError")
                    if (error as? TranslationFailure) == .model || settings.engine == .apple {
                        availability = .error
                        jobs.removeAll()
                    }
                }
            }
        }
    }

    private func sorted(_ codes: [String]) -> [TranslationLanguage] {
        let prominent = ["ru", "en", "ja", "zh", "zh-Hans", "zh-Hant", "ko", "de", "fr", "es", "it", "pt", "uk"]
        return codes.map(TranslationLanguage.init(id:)).sorted { a, b in
            let first = prominent.firstIndex(of: a.id) ?? 100
            let second = prominent.firstIndex(of: b.id) ?? 100
            if first != second { return first < second }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private static func base(_ value: String) -> String {
        value.replacingOccurrences(of: "_", with: "-").split(separator: "-").first.map(String.init)?.lowercased() ?? value
    }

    private static func appleLanguage(_ value: String) -> String {
        if value == "zh-Hans" || value == "zh-Hant" { return value }
        if value == "pt" { return "pt-BR" }
        return base(value)
    }
}
