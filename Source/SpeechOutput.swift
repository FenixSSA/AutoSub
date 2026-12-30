import Foundation
import AVFoundation
import CryptoKit
import Combine

extension VoicePreferences {
    func key(_ pack: VoicePack) -> String {
        pack.voices.first { $0.key == choices[pack.id] }?.key ?? pack.voices.first?.key ?? ""
    }
}

struct VoicePack: Decodable, Identifiable {
    struct Voice: Decodable { let key: String; let name: String }
    let model: String
    let language: String
    let voices: [Voice]
    let download: RemotePack
    var id: String { "kitten-" + model + "-" + language + "-" + download.revision.prefix(8) }
    var title: String { "Kitten " + model.capitalized + " · INT4" }
    var example: String {
        switch language {
        case "ru": "Следующий поезд прибудет через пять минут."
        case "de": "Der nächste Zug kommt in fünf Minuten."
        case "es": "El próximo tren llegará en cinco minutos."
        case "fr": "Le prochain train arrive dans cinq minutes."
        case "it": "Il prossimo treno arriverà tra cinque minuti."
        case "pt": "O próximo trem chega em cinco minutos."
        case "hi": "अगली ट्रेन पाँच मिनट में आएगी।"
        default: "The next train arrives in five minutes."
        }
    }
}

struct VoiceCatalog: Decodable {
    let packs: [VoicePack]
    let vocab: [String:Int]
    static func read(_ root: URL) -> VoiceCatalog? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("Voices.json")) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

// Only accepted translation spans enter the queue. Timestamps survive changes to
// punctuation between stable ASR text and the following final result.
struct SpeechQueue {
    struct Item {
        let text: String
        let queued: Double
        let seconds: Double
        let sourceSeconds: Double
        var deadline: Double { queued + 12 }

        // Render at the user's preferred speed. Only then do we know the
        // actual waveform length, including pauses and number expansions.
        func playbackRate(duration: Double, now: Double, remaining: Double, base: Double) -> Float {
            let waiting = max(0, now - queued - 0.55)
            let pressure = min(1, (waiting + remaining * 0.55) / 3)
            let ratio = duration / max(1.35, sourceSeconds)
            let adjustment = min(0.25, max(-0.06, (ratio - 1) * 0.65))
            let factor = 1 + adjustment * (1 - pressure) + pressure * 0.32
            return Float(min(1.6 / base, max(0.94, factor)))
        }
    }
    private(set) var items: [Item] = []
    private var end = -Double.infinity
    private(set) var skipped = 0
    var remaining: Double { items.reduce(0) { $0 + $1.seconds } }

    mutating func accept(_ match: TranslationMatch, now: Double, rate: Double) {
        let job = match.job
        let text = match.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !job.words.isEmpty, job.end > end + 0.015,
              job.text.caseInsensitiveCompare(text) != .orderedSame else { return }
        // The segmenter has already removed the translated prefix. Boundary
        // times can move in a later ASR pass, even for a new clause.
        let elapsed = job.end - end
        let speech = job.end - max(end, job.start)
        // Token timestamps can be clustered in a few frames. For successive
        // phrases let the voice use the short natural pause between them too.
        let span = max(speech, elapsed <= 4 ? elapsed - 0.12 : 0)
        end = job.end
        var lines = [String]()
        var line = ""
        for word in text.split(whereSeparator: \.isWhitespace) {
            if !line.isEmpty && (line.count + 1 + word.count > 90 || (line.count > 34 && ".!?;:…".contains(line.last ?? " "))) {
                lines.append(line)
                line = ""
            }
            var rest = word
            while rest.count > 90 {
                lines.append(String(rest.prefix(90)))
                rest = rest.dropFirst(90)
            }
            if !line.isEmpty { line += " " }
            line += rest
        }
        if !line.isEmpty { lines.append(line) }
        let length = max(1, lines.reduce(0) { $0 + $1.count })
        for part in lines {
            let time = max(0.5, Double(part.count) / (12 * rate))
            let item = Item(text: part, queued: now, seconds: time,
                            sourceSeconds: span * Double(part.count) / Double(length))
            // A burst of short answers should fit. Bound stale audio by time
            // and memory even if the input never pauses.
            while let first = items.first, items.count >= 16 || remaining + time > 15 || first.deadline < now {
                items.removeFirst()
                skipped += 1
            }
            items.append(item)
        }
    }
    mutating func pop(at now: Double) -> Item? {
        while !items.isEmpty {
            let item = items.removeFirst()
            if item.deadline >= now { return item }
            skipped += 1
        }
        return nil
    }
}

@MainActor final class SpeechOutput: ObservableObject {
    let catalog: VoiceCatalog?
    let folder: URL
    let contents: URL
    @Published private(set) var installed = Set<String>()
    @Published private(set) var downloading: String?
    @Published private(set) var progress = 0.0
    @Published private(set) var playing = false
    @Published private(set) var preparing = false
    @Published private(set) var problem: String?
    @Published private(set) var skipped = 0
    #if SETTINGS_TEST
    var didPlay: ((Double, Float) -> Void)?
    #endif
    private var task: Task<Void,Never>?
    private var transfer: Task<Void,Never>?
    private var renderer: VoiceRenderer?
    private var player: AVAudioPlayer?
    private var generation = UUID()
    private var verified = Set<String>()
    private var queue = SpeechQueue()
    private var prefs = Preferences()
    private var allowed = true
    private var interrupted = false
    private var showTextUntil = 0.0
    private func recordSkips(_ count: Int) {
        guard count > 0 else { return }
        skipped += count
        showTextUntil = now + 9
    }
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    var busy: Bool { playing || preparing || task != nil }
    func hidesCaptions(availability: TranslationAvailability, source: String?) -> Bool {
        guard prefs.speech.voiceOnly == true, prefs.speech.enabled, prefs.speech.level > 0,
              prefs.mt.mode != .off, availability == .ready, let source, !prefs.mt.matchesSpeech(source),
              allowed, problem == nil, !interrupted, now >= showTextUntil, let pack = current(prefs) else { return false }
        return installed.contains(pack.id)
    }
    func interrupt() {
        stop()
        interrupted = true
    }
    init(root: URL, contents: URL = Bundle.main.bundleURL.appendingPathComponent("Contents")) {
        self.contents = contents
        catalog = VoiceCatalog.read(contents.appendingPathComponent("Resources"))
        folder = root.appendingPathComponent("Voices")
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where url.lastPathComponent.hasPrefix(".download-") { try? FileManager.default.removeItem(at: url) }
        scan()
    }
    func options(_ target: String) -> [VoicePack] {
        let code = Locale.Language(identifier: target).languageCode?.identifier
        return catalog?.packs.filter { $0.language == code } ?? []
    }
    func current(_ settings: Preferences) -> VoicePack? {
        let choices = options(settings.mt.target)
        return choices.first { $0.model == settings.speech.model } ?? choices.first
    }
    func scan() {
        installed = Set((catalog?.packs ?? []).filter { $0.download.ready(in: folder.appendingPathComponent($0.id)) }.map(\.id))
    }
    func download(_ pack: VoicePack) {
        guard transfer == nil else { return }
        downloading = pack.id
        problem = nil
        progress = 0
        verified.remove(pack.id)
        transfer = Task { [self] in
            defer { scan(); downloading = nil; transfer = nil }
            do {
                try await pack.download.install(in: folder.appendingPathComponent(pack.id)) { [weak self] fraction in
                    Task { @MainActor in
                        if let self, self.downloading == pack.id, fraction - self.progress > 0.005 { self.progress = fraction }
                    }
                }
            } catch { if !Task.isCancelled { problem = tr("voice.transferError") } }
        }
    }
    func cancelDownload() { transfer?.cancel() }
    func shutdown() async {
        stop()
        transfer?.cancel()
        await transfer?.value
    }
    func remove(_ pack: VoicePack) {
        guard downloading == nil, !busy, installed.contains(pack.id) else { return }
        do {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(pack.id))
            verified.remove(pack.id)
            scan()
        } catch { problem = ModelError.storage.localizedDescription }
    }
    func configure(_ settings: Preferences, allowed: Bool) {
        if settings.speech.enabled != prefs.speech.enabled || settings.speech.model != prefs.speech.model ||
            settings.speech.choices != prefs.speech.choices || prefs.mt != settings.mt || allowed != self.allowed ||
            (settings.speech.level == 0 && prefs.speech.level > 0) {
            stop()
        }
        prefs = settings
        self.allowed = allowed
        #if !SETTINGS_TEST
        player?.volume = Float(settings.speech.level)
        #endif
    }
    func stop() {
        interrupted = false
        generation = UUID()
        task?.cancel()
        task = nil
        renderer?.cancel()
        renderer = nil
        player?.stop()
        player = nil
        playing = false
        preparing = false
        queue = SpeechQueue()
        skipped = 0
        showTextUntil = 0
        problem = nil
    }
    func speak(_ match: TranslationMatch, source: String?) {
        guard prefs.speech.enabled, prefs.speech.level > 0, prefs.mt.mode != .off, let source,
              !prefs.mt.matchesSpeech(source) else { return }
        guard allowed else { problem = tr("voice.unsafe"); return }
        guard let pack = current(prefs), installed.contains(pack.id) else { return }
        interrupted = match.job.text.caseInsensitiveCompare(match.text) == .orderedSame
        let before = queue.skipped
        queue.accept(match, now: now, rate: prefs.speech.rate)
        recordSkips(queue.skipped - before)
        if task == nil && !queue.items.isEmpty { run(pack, preview: false) }
    }
    func preview() {
        stop()
        guard allowed else { problem = tr("voice.unsafe"); return }
        guard let pack = current(prefs), installed.contains(pack.id) else { return }
        run(pack, preview: true)
    }
    func request(_ pack: VoicePack) -> VoiceRequest {
        let dir = folder.appendingPathComponent(pack.id)
        let key = prefs.speech.key(pack)
        return VoiceRequest(helper: contents.appendingPathComponent("Helpers/RenderVoice"),
                            phonetic: contents.appendingPathComponent("Helpers/espeak-ng"),
                            resources: contents.appendingPathComponent("Resources"),
                            model: dir.appendingPathComponent(pack.download.assets[0].id),
                            voices: dir.appendingPathComponent(pack.download.assets[1].id),
                            vocab: catalog?.vocab ?? [:], language: pack.language, key: key, speed: prefs.speech.rate)
    }
    private func run(_ pack: VoicePack, preview: Bool) {
        let id = generation
        problem = nil
        task = Task {
            defer {
                if generation == id {
                    renderer = nil; preparing = false; playing = false; player = nil; task = nil
                }
            }
            var demo = preview
            do {
                while generation == id {
                    let before = queue.skipped
                    let isDemo = demo
                    let item = demo ? SpeechQueue.Item(text: pack.example, queued: now, seconds: 3, sourceSeconds: 3) : queue.pop(at: now)
                    recordSkips(queue.skipped - before)
                    demo = false
                    guard let item else { break }
                    let render = VoiceRenderer()
                    renderer = render
                    preparing = true
                    let req = request(pack)
                    let adaptive = !isDemo && prefs.speech.adaptiveRate != false
                    let check = !verified.contains(pack.id)
                    let data = try await Task.detached(priority: .userInitiated) {
                        if check {
                            for (asset,file) in zip(pack.download.assets, [req.model,req.voices]) {
                                let bytes = try Data(contentsOf: file, options:.mappedIfSafe)
                                guard bytes.count == asset.bytes,
                                      SHA256.hash(data: bytes).map({ String(format:"%02x",$0) }).joined() == asset.sha256
                                else { throw ModelError.checksum }
                            }
                        }
                        let pcm = try render.render(item.text, request: req)
                        return VoiceRenderer.wav(adaptive ? VoiceRenderer.trimPadding(pcm) : pcm)
                    }.value
                    guard generation == id else { return }
                    verified.insert(pack.id)
                    preparing = false
                    while player?.isPlaying == true { try await Task.sleep(for: .milliseconds(24)) }
                    guard generation == id else { return }
                    if now > item.deadline { recordSkips(1); continue }
                    let output = try AVAudioPlayer(data: data)
                    if adaptive {
                        output.enableRate = true
                        output.rate = item.playbackRate(duration: output.duration, now: now,
                                                        remaining: queue.remaining, base: req.speed)
                    }
                    #if SETTINGS_TEST
                    output.volume = 0
                    #else
                    output.volume = Float(prefs.speech.level)
                    #endif
                    guard output.play() else { throw VoiceError.failed }
                    #if SETTINGS_TEST
                    didPlay?(output.duration, output.rate)
                    #endif
                    player = output
                    playing = true
                    if queue.items.isEmpty {
                        while output.isPlaying && queue.items.isEmpty { try await Task.sleep(for: .milliseconds(35)) }
                    }
                }
                while player?.isPlaying == true { try await Task.sleep(for: .milliseconds(35)) }
            } catch {
                if generation == id {
                    stop()
                    verified.remove(pack.id)
                    problem = tr("voice.error")
                }
            }
        }
    }
}
