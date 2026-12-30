import Combine
import Foundation

@MainActor final class SpeakerSettings: ObservableObject {
    private static let asset = ModelAsset(
        id: "campplus-357a834f.onnx",
        file: "3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx",
        bytes: 29_596_978,
        sha256: "357a834f702b80161e5b981182c038e18553c1f2ca752ed6cec2052365d4129b",
        languages: []
    )
    private static let url = URL(string: "https://huggingface.co/csukuangfj/speaker-embedding-models/resolve/0743f301363dec56491a490f6d6cbc9d67f9a3bf/"
                                 + asset.file)!
    private let root: URL
    @Published private(set) var installed = false
    @Published private(set) var downloading = false
    @Published private(set) var progress = 0.0
    @Published private(set) var error: String?
    private var task: Task<Void, Never>?

    init(root: URL) {
        self.root = root.appendingPathComponent("Speakers", isDirectory: true)
        for file in (try? FileManager.default.contentsOfDirectory(at: self.root, includingPropertiesForKeys: nil)) ?? []
            where file.lastPathComponent.hasPrefix(".download-") {
            try? FileManager.default.removeItem(at: file)
        }
        scan()
    }

    private var model: URL { root.appendingPathComponent(Self.asset.id) }

    var config: VoiceConfig? {
        guard installed, let frameworks = Bundle.main.privateFrameworksURL else { return nil }
        return VoiceConfig(library: frameworks.appendingPathComponent("libsherpa-onnx-c-api.dylib"), model: model)
    }

    func download() {
        guard task == nil, !installed else { return }
        downloading = true
        progress = 0
        error = nil
        task = Task { [self] in
            let temporary = root.appendingPathComponent(".download-\(UUID().uuidString)")
            defer {
                try? FileManager.default.removeItem(at: temporary)
                downloading = false
                task = nil
                scan()
            }
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try await AssetDownload(destination: temporary, asset: Self.asset) { [weak self] count in
                    let fraction = floor(Double(count) * 100 / 29_596_978) / 100
                    Task { @MainActor in
                        if let self, self.downloading, fraction > self.progress { self.progress = fraction }
                    }
                }.fetch(Self.url, configuration: .ephemeral)
                try Task.checkCancellation()
                guard rename(temporary.path, model.path) == 0 else { throw ModelError.storage }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() { task?.cancel() }

    func remove() {
        do {
            try FileManager.default.removeItem(at: model)
            scan()
        } catch { self.error = error.localizedDescription }
    }

    func cancelAndWait() async {
        let pending = task
        cancel()
        await pending?.value
    }

    private func scan() {
        let values = try? model.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        installed = values?.isRegularFile == true && Int64(values?.fileSize ?? 0) == Self.asset.bytes
    }
}
