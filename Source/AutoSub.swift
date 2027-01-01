import AppKit
import SwiftUI

enum RunStatus: String {
    case stopped, loading, connecting, listening, waitingAudio, waitingApps, sleeping, stopping, failed
    var title: String { tr("status." + rawValue) }
    var active: Bool { self == .listening || self == .waitingAudio }
    var symbol: String {
        switch self {
        case .listening: "waveform"
        case .loading, .connecting, .stopping: "ellipsis.circle"
        case .waitingAudio, .waitingApps, .sleeping: "pause.circle"
        case .failed: "exclamationmark.circle"
        case .stopped: "stop.circle"
        }
    }
}

@MainActor final class AutoSubController: ObservableObject {
    let root: URL
    let models: ModelStore
    let translations: TranslationController
    let speakers: SpeakerSettings
    let speech: SpeechOutput
    @Published private(set) var settings: Preferences
    @Published private(set) var status = RunStatus.stopped
    @Published private(set) var apps: [AppSource] = []
    @Published private(set) var message: String?
    @Published private(set) var shortcutError: String?
    @Published private(set) var modelRepair = false
    @Published private(set) var languageNote: String?
    @Published private(set) var detectedChoiceID: String?
    @Published private(set) var showPrivacy = false
    @Published private(set) var editing = false
    @Published private(set) var previewing = false
    @Published private(set) var demo: CaptionDemo?
    private var demoTask: Task<Void, Never>?
    @Published private(set) var recordingShortcut = false
    @Published private(set) var speechObserved = false
    @Published private(set) var droppedFrames: UInt64 = 0
    @Published private(set) var captionBacklog = false
    private let overlay = OverlayController()
    #if SETTINGS_TEST
    var testCaptionsVisible: Bool { overlay.captionsVisible }
    var didShowTranslation: ((TranslationMatch) -> Void)?
    #endif
    private let metrics = CaptureMetrics.forProjectRun()
    private let worker = CaptureWorker()
    private let hotKey = GlobalHotKey()
    private var monitor: Timer?
    private var observations: [NSObjectProtocol] = []
    private var shortcutMonitor: Any?
    private var captions = CaptionPlayback()
    private var translated = TranslatedCaptionPlayback()
    private var translationSegments = TranslationSegments()
    private var pacing = SpeechPacing()
    private var widthDensity = CaptionDensity.normal
    private var lastWidthCard: UInt64?
    private var voiceTurns: [VoiceTurn] = []
    @Published private(set) var speakerFailed = false
    private var captionTick: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var idleRelease: Task<Void, Never>?
    private var session: UUID?
    private var connection = UUID()
    private var route: AudioRoute?
    private var prepared = false
    private var sleepy = false
    private var sawAudio = false
    private var announced = false
    private var outputActive = false
    var showWindow: (() -> Void)?
    var menuChanged: (() -> Void)?
    var interfaceChanged: (() -> Void)?

    var requested: Bool { session != nil || status == .stopping }
    var choice: LanguageChoice? {
        let saved = models.languages.first { $0.id == settings.language }
        if settings.automaticLanguage == true, saved.map({ models.ready($0.pack) }) != true {
            return models.languages.filter { models.ready($0.pack) }.min { $0.id < $1.id } ?? saved
        }
        return saved
    }
    var effectiveChoice: LanguageChoice? {
        models.languages.first { $0.id == detectedChoiceID } ?? choice
    }
    var translationSource: String? {
        if settings.automaticLanguage == true && detectedChoiceID == nil { return nil }
        return effectiveChoice?.code ?? settings.language
    }
    var canChangeSpeech: Bool {
        models.downloading == nil && status != .stopping && !sleepy
    }

    func chooseSpeech(_ next: String, automatic: Bool) {
        guard canChangeSpeech else { return }
        if automatic {
            guard let lid = models.catalog?.lid, models.ready(lid) else { return }
        }
        guard let selected = models.languages.first(where: { $0.id == next }),
              session == nil || models.ready(selected.pack) || (automatic && models.languages.contains { models.ready($0.pack) }),
              settings.language != next || (settings.automaticLanguage == true) != automatic else { return }
        let restart = session != nil
        detectedChoiceID = nil
        languageNote = nil
        editSettings(redraw: !restart) { $0.language = next; $0.automaticLanguage = automatic }
        if restart {
            // Stop even if the next source fails preflight. Both operations use the same serial queue.
            connection = UUID()
            session = nil
            prepared = false
            route = nil
            worker.stop()
            captionTick?.cancel()
            captionTick = nil
            resetCaptions()
            draw()
            start(reconfiguring: true)
        }
    }

    var protect: ModelAsset? { requested ? effectiveChoice?.pack : nil }

    init(root: URL, contents: URL = Bundle.main.bundleURL.appendingPathComponent("Contents")) {
        self.root = root
        let initial = Preferences.read(from: root)
        settings = initial
        AppStrings.shared.select(initial.interfaceLanguage ?? .system)
        models = ModelStore(root: root.appendingPathComponent("Models", isDirectory: true))
        translations = TranslationController(root: root)
        speakers = SpeakerSettings(root: root)
        speech = SpeechOutput(root: root, contents: contents)
        speech.configure(settings, allowed: true)
        NSApp.appearance = (settings.theme ?? .system).appearance
        translations.update(settings.mt, source: translationSource)
        translations.didTranslate = { [weak self] match in
            guard let self, self.session != nil else { return }
            self.translated.append(match)
            self.speech.speak(match, source: self.translationSource)
            self.draw()
            self.runCaptionClock()
        }
        hotKey.action = { [weak self] in Task { @MainActor in self?.toggle() } }
        applyHotKey()
        if settings.sound { overlay.prepareSounds() }
        overlay.moved = { [weak self] x, y, screen in
            self?.editSettings(redraw: false) {
                $0.anchor = .custom
                var positions = $0.placements ?? [:]
                positions[screen] = CaptionPlacement(x: x, y: y)
                $0.placements = positions
                if $0.screen != nil { $0.screen = screen }
            }
        }

        overlay.resized = { [weak self] width, screenWidth in
            self?.editSettings {
                var style = $0.style
                if style.lanes { style.laneFraction = min(0.98, max(0.55, width / screenWidth)) }
                else { style.widthFraction = min(0.98, max(0.22, width / screenWidth)) }
                style.fit = false
                $0.appearance = style
                $0.width = width
            }
        }
        overlay.dragFinished = { [weak self] in self?.draw() }

        let workspace = NSWorkspace.shared.notificationCenter
        observations = [
            workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.sleep() }
            },
            workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.wake() }
            },
            workspace.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                  object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.draw() }
            },
            workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.draw() }
            },
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                    object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.draw() }
            }
        ]
        monitor = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.requested || self.settings.source == .selected else { return }
                self.refreshSources()
            }
        }
        refreshSources()
    }

    func editSettings(redraw: Bool = true, _ change: (inout Preferences) -> Void) {
        let previous = settings
        change(&settings)
        if previous.interfaceLanguage != settings.interfaceLanguage {
            AppStrings.shared.select(settings.interfaceLanguage ?? .system)
            models.relocalize()
            translations.relocalize()
            interfaceChanged?()
        }
        if previous.language != settings.language || previous.automaticLanguage != settings.automaticLanguage ||
            previous.source != settings.source || previous.applications != settings.applications { speech.stop() }
        if previous.speech != settings.speech || previous.mt != settings.mt {
            speech.configure(settings, allowed: canPlayVoice)
        }
        if previous.theme != settings.theme { NSApp.appearance = (settings.theme ?? .system).appearance }
        if previous.shortcut != settings.shortcut || previous.shortcutEnabled != settings.shortcutEnabled { applyHotKey() }
        if settings.sound && !previous.sound { overlay.prepareSounds() }
        if previous.source != settings.source || previous.applications != settings.applications { refreshSources() }
        if previous.useSpeakerColors != settings.useSpeakerColors { refreshSources(force: true) }
        if previous.language != settings.language { modelRepair = false; message = nil }
        if previous.mt != settings.mt || previous.language != settings.language || previous.automaticLanguage != settings.automaticLanguage {
            translated = TranslatedCaptionPlayback()
            translationSegments = TranslationSegments()
            translations.update(settings.mt, source: translationSource)
        }
        if redraw || previous.speech != settings.speech { draw() }
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            if !Task.isCancelled { self?.save() }
        }
        menuChanged?()
    }

    func save() {
        do { try settings.write(to: root) }
        catch { message = ModelError.storage.localizedDescription }
    }

    func setEditing(_ value: Bool) {
        editing = value
        draw()
    }

    func setPreview(_ value: Bool) {
        previewing = value
        draw()
    }

    func setDemo(_ playing: Bool) {
        guard playing != (demo != nil) else { return }
        demoTask?.cancel()
        demoTask = nil
        demo = playing ? CaptionDemo(beat: 0) : nil
        if previewing && !editing { draw() }
        guard playing else { return }
        demoTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                guard let self, let frame = self.demo else { return }
                self.demo = CaptionDemo(beat: frame.beat + 1)
                if self.previewing && !self.editing { self.drawDemo() }
            }
        }
    }

    private func drawDemo() {
        guard let demo else { return }
        let screen = overlay.target(settings.screen)
        let width = overlay.panelWidth(settings, screen: screen)
        let sample = demo.cards(settings, width: width, mode: settings.mt.mode)
        overlay.update(sample, settings, editing: false, previewing: false, screen: screen)
    }

    func captureShortcut() {
        guard !recordingShortcut else { endShortcutRecording(); return }
        recordingShortcut = true
        shortcutError = nil
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { self.endShortcutRecording(); return nil }
            guard let shortcut = Shortcut(event: event) else {
                self.shortcutError = tr("shortcut.invalid")
                return nil
            }
            self.endShortcutRecording()
            self.editSettings { $0.shortcut = shortcut; $0.shortcutEnabled = true }
            self.applyHotKey()
            return nil
        }
        // The existing chord can be typed into the recorder as well.
        _ = hotKey.register(nil)
    }

    func endShortcutRecording() {
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor); self.shortcutMonitor = nil }
        recordingShortcut = false
        applyHotKey()
    }

    private func applyHotKey() {
        let code = hotKey.register(settings.shortcutEnabled ? settings.shortcut : nil)
        shortcutError = code == noErr ? nil : "\(tr("shortcut.conflict")) (\(code))"
    }

    func toggle() {
        if status == .stopping { return }
        if session != nil { stop() }
        else { start() }
    }

    func start(reconfiguring: Bool = false) {
        guard !requested else { return }
        speech.stop()
        showPrivacy = false
        message = nil
        modelRepair = false
        guard settings.source != .selected || !settings.applications.isEmpty else {
            explain("source.chooseOne")
            return
        }
        guard let choice, let paths = models.localFiles(choice.pack), models.downloading == nil else {
            explain("model.required")
            return
        }

        detectedChoiceID = nil
        languageNote = nil
        let detection: LanguageConfiguration?
        if settings.automaticLanguage == true {
            guard let lid = models.catalog?.lid, let detectorFiles = models.localFiles(lid) else {
                explain("language.detectorRequired")
                return
            }
            let installed = [choice] + models.languages.filter { $0.id != choice.id && models.ready($0.pack) }
            let candidates = installed.map {
                LanguageCandidate(choiceID: $0.id, code: $0.code,
                                  model: models.root.appendingPathComponent($0.pack.storageName))
            }
            detection = LanguageConfiguration(model: detectorFiles.model, vad: detectorFiles.vad, candidates: candidates)
            languageNote = tr("language.detecting")
        } else { detection = nil }
        translations.update(settings.mt, source: translationSource)
        idleRelease?.cancel()
        editing = false
        setDemo(false)
        setPreview(false)
        let id = UUID()
        session = id
        connection = UUID()
        prepared = false
        route = nil
        if !reconfiguring { announced = false }
        sawAudio = false
        speechObserved = false
        droppedFrames = 0
        captionBacklog = false
        speakerFailed = false
        if !reconfiguring { metrics?.start() }
        translations.beginSession()
        setStatus(.loading)
        worker.prepare(id: id, files: paths, language: choice.code, detection: detection) { [weak self] event in
            Task { @MainActor in
                guard let self, self.session == id else { return }
                switch event {
                case .prepared:
                    self.prepared = true
                    self.refreshSources(force: true)
                case .failed(let error):
                    self.fail(error)
                case .language:
                    self.receive(event)
                default: break
                }
            }
        }
    }

    func stop(feedback: Bool = true) {
        let shouldSignal = feedback && announced
        if session != nil { metrics?.finish(dropped: droppedFrames) }
        session = nil
        prepared = false
        announced = false
        sawAudio = false
        route = nil
        message = nil
        languageNote = nil
        detectedChoiceID = nil
        translations.update(settings.mt, source: translationSource)
        captionTick?.cancel()
        captionTick = nil
        resetCaptions()
        draw()
        setStatus(.stopping)
        worker.stop { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.setStatus(.stopped)
                if shouldSignal { self.overlay.signal(active: false, preferences: self.settings, allowSound: true) }
                self.scheduleRelease()
            }
        }
    }

    private func scheduleRelease() {
        idleRelease?.cancel()
        idleRelease = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, !self.requested else { return }
            self.worker.stop(releaseModel: true)
        }
    }

    func quit(_ complete: @escaping () -> Void) {
        setDemo(false)
        speech.stop()
        saveTask?.cancel()
        save()
        endShortcutRecording()
        captionTick?.cancel()
        captionTick = nil
        idleRelease?.cancel()
        models.cancel()
        translations.cancelSession()
        session = nil
        monitor?.invalidate()
        for observation in observations {
            NSWorkspace.shared.notificationCenter.removeObserver(observation)
            NotificationCenter.default.removeObserver(observation)
        }
        worker.stop(releaseModel: true) { [models, translations, speakers, speech] in
            Task { @MainActor in
                await speech.shutdown()
                await models.cancelAndWait()
                await translations.finishDownload()
                await speakers.cancelAndWait()
                complete()
            }
        }
    }

    func privacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private var canPlayVoice: Bool {
        guard let route, route.mode == .all else { return true }
        if #available(macOS 26.0, *) { return !route.selectedBundles.isEmpty }
        return !route.processes.isEmpty
    }

    func refreshSources(force: Bool = false) {
        let inventory = AudioInventory(mode: settings.source, selections: settings.applications)
        if apps != inventory.apps { apps = inventory.apps }
        outputActive = inventory.outputActive
        guard let session, prepared, !sleepy else { return }
        if !force && route == inventory.route {
            if status == .waitingAudio {
                showPrivacy = outputActive
                message = outputActive ? tr("capture.noInput") : nil
            }
            return
        }

        route = inventory.route
        let id = UUID()
        connection = id
        captionTick?.cancel()
        captionTick = nil
        resetCaptions()
        draw()
        setStatus(route == nil ? .waitingApps : .connecting)
        let speakerConfig = settings.useSpeakerColors ? speakers.config : nil
        worker.connect(id: session, route: route, speaker: speakerConfig) { [weak self] event in
            Task { @MainActor in
                guard let self, self.session == session, self.connection == id else { return }
                self.receive(event)
            }
        }
    }

    private func receive(_ event: CaptureEvent) {
        switch event {
        case .prepared:
            break
        case .connected(let origin):
            metrics?.synchronize(to: origin)
            sawAudio = true
            showPrivacy = false
            message = nil
            setStatus(.listening)
            if !announced {
                announced = true
                let excluded = if #available(macOS 26.0, *) { true }
                    else { route?.mode == .selected || route?.processes.isEmpty == false }
                overlay.signal(active: true, preferences: settings, allowSound: excluded)
            }
        case .language(let resolution):
            if detectedChoiceID != nil {
                resetCaptions()
                draw()
            }
            detectedChoiceID = resolution.choiceID ?? choice?.id
            if let resolved = resolution.choiceID.flatMap({ id in models.languages.first { $0.id == id } }) {
                languageNote = "\(tr("language.detected")) \(resolved.title)"
            } else if let code = resolution.code {
                languageNote = "\(tr("language.uninstalled")) \(TranslationLanguage(id: code).name). \(tr("language.manualFallback"))"
            } else {
                languageNote = tr("language.manualFallback")
            }
            translations.update(settings.mt, source: translationSource)
            metrics?.skipAtStart(resolution.skippedSeconds)
            menuChanged?()
        case .captions(let events):
            pacing.accept(events, now: ProcessInfo.processInfo.systemUptime)
            if settings.mt.mode != .off && translations.availability != .sameLanguage {
                let jobs = translationSegments.collect(events, source: translationSource)
                translations.enqueue(jobs)
            }
            captions.accept(events, now: ProcessInfo.processInfo.systemUptime)
            if captions.hasText { speechObserved = true }
            if captions.skippedPages > 0 { captionBacklog = true }
            draw()
            runCaptionClock()
        case .speaker(let turn):
            guard let turn else { speakerFailed = true; return }
            voiceTurns.append(turn)
            metrics?.observeVoice(turn.label)
            if voiceTurns.count > 24 { voiceTurns.removeFirst() }
            draw()
        case .gaps(let frames):
            droppedFrames += frames
            metrics?.synchronize(to: 0)
            resetCaptions()
            draw()
        case .inputStalled:
            setStatus(.waitingAudio)
            if outputActive {
                showPrivacy = true
                message = tr("capture.noInput")
                if !sawAudio {
                    overlay.presentHUD("capture.check", icon: "exclamationmark.circle", preferences: settings)
                }
            }
        case .formatChanged:
            refreshSources(force: true)
        case .failed(let error):
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        session = nil
        prepared = false
        route = nil
        worker.stop(releaseModel: error is ModelError)
        resetCaptions()
        draw()
        modelRepair = (error as? ModelError) == .corrupt
        showPrivacy = (error as? CaptureFailure)?.permission == true || error is CaptureFailure
        message = error.localizedDescription
        setStatus(.failed)
        overlay.presentHUD(modelRepair ? "model.corruptShort" : "capture.check",
                           icon: "exclamationmark.circle", preferences: settings)
        scheduleRelease()
    }

    private func sleep() {
        setDemo(false)
        sleepy = true
        connection = UUID()
        route = nil
        if let session, prepared {
            worker.connect(id: session, route: nil) { _ in }
            captionTick?.cancel()
            captionTick = nil
            resetCaptions()
            draw()
            setStatus(.sleeping)
        }
    }

    private func wake() {
        sleepy = false
        refreshSources(force: true)
    }

    private func explain(_ key: String) {
        message = tr(key)
        setStatus(.failed)
        overlay.presentHUD(key, icon: "exclamationmark.circle", preferences: settings)
        if NSApp.isActive { showWindow?() }
    }

    private func setStatus(_ value: RunStatus) {
        status = value
        menuChanged?()
    }

    private func resetCaptions() {
        speech.stop()
        speech.configure(settings, allowed: canPlayVoice)
        captions = CaptionPlayback()
        translated = TranslatedCaptionPlayback()
        translationSegments = TranslationSegments()
        pacing = SpeechPacing()
        widthDensity = .normal
        lastWidthCard = nil
        voiceTurns = []
        translations.cancelSession()
    }

    private func runCaptionClock() {
        guard captionTick == nil, captions.needsClock || translated.needsClock else { return }
        captionTick = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(125))
                guard !Task.isCancelled, let self else { return }
                self.draw()
                if !self.captions.needsClock && !self.translated.needsClock { self.captionTick = nil; return }
            }
        }
    }

    private func voice(at timestamp: Double) -> Int? {
        voiceTurns.last { $0.start - 0.18 <= timestamp && $0.end + 0.08 >= timestamp }?.label
    }

    private func draw() {
        let now = ProcessInfo.processInfo.systemUptime
        var formatted = settings
        let density = (settings.adaptivePacing ?? true) ? pacing.density(at: now) : .normal
        if lastWidthCard != captions.pageID || captions.page.empty || density == .rapid {
            widthDensity = density
            lastWidthCard = captions.pageID
        }
        if widthDensity == .rapid && !editing && !previewing {
            var style = formatted.style
            style.widthFraction = min(0.96, style.widthFraction * 1.24)
            if style.lanes { style.laneFraction = min(0.98, style.lanesWidth * 1.05) }
            formatted.appearance = style
        }
        let screen = overlay.target(formatted.screen)
        let same = translations.availability == .sameLanguage
        var layout = overlay.layout(formatted, screen: screen, translated: same && settings.mt.mode == .translated)
        layout.density = density
        captions.update(layout: layout, now: now, clear: formatted.clearAfterSilence,
                        previousCards: formatted.previousCards, hold: formatted.hold, silenceHold: formatted.holdForSilence)
        var targetLayout = overlay.layout(formatted, screen: screen, translated: true)
        targetLayout.density = density
        let match = translated.update(now: now, preferences: settings, layout: layout,
                                      targetLayout: targetLayout, speakerAt: voice(at:))
        var cards = settings.mt.mode == .off ? captions.cards
            : translated.cards(original: captions, preferences: settings, layout: layout,
                               targetLayout: targetLayout, sameLanguage: same)
        if settings.useSpeakerColors {
            for index in cards.indices {
                guard let timestamp = cards[index].voiceTime else { continue }
                cards[index].speaker = VoicePresentation.label(at: timestamp, range: cards[index].voiceRange, turns: voiceTurns)
            }
        }
        if same && !editing {
            if formatted.mt.mode == .translated { formatted.fontSize = formatted.translationSize }
            formatted.translation?.mode = .off
        }
        let voiceOnly = !editing && !previewing && translations.warning == nil &&
            speech.hidesCaptions(availability: translations.availability, source: translationSource)
        if previewing && !editing && demo != nil { drawDemo() }
        else { overlay.update(voiceOnly ? [] : cards, formatted, editing: editing, previewing: previewing, screen: screen) }
        if let match, overlay.captionsVisible && !editing && !previewing {
            #if SETTINGS_TEST
            if cards.contains(where: { !$0.translation.isEmpty || $0.translationOnly }) { didShowTranslation?(match) }
            #endif
            metrics?.observeTranslation(end: match.job.end, inference: match.duration)
        }
        if session != nil {
            if overlay.captionsVisible && !previewing && !editing {
                metrics?.observeVisibleSpeakers(cards.compactMap(\.speaker))
            }
            metrics?.observe(captions.page, id: captions.pageID,
                             visible: overlay.captionsVisible && !editing && !previewing)
        }
    }

}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var controller: AutoSubController!
    private var statusItem: NSStatusItem!
    private let navigation = SettingsNavigation()
    private var window: NSWindow?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AutoSub", isDirectory: true)
        let root = ProcessInfo.processInfo.environment["AUTOSUB_DATA_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultRoot
        controller = AutoSubController(root: root)
        controller.showWindow = { [weak self] in self?.showSettings() }
        controller.menuChanged = { [weak self] in self?.rebuildMenu() }
        controller.interfaceChanged = { [weak self] in self?.installApplicationMenu() }
        installApplicationMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        rebuildMenu()
        showSettings()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard controller != nil, !quitting else { return .terminateNow }
        quitting = true
        controller.quit { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func windowWillClose(_ notification: Notification) {
        controller.setDemo(false)
        controller.setEditing(false)
        controller.setPreview(false)
        controller.endShortcutRecording()
    }

    @objc private func toggle() { controller.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func showSettings() {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(controller: controller, models: controller.models, translations: controller.translations, speakers: controller.speakers, navigation: navigation))
            host.sizingOptions = []
            let preferences = NSWindow(contentViewController: host)
            preferences.title = "AutoSub"
            preferences.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            preferences.titlebarAppearsTransparent = true
            preferences.titleVisibility = .hidden
            preferences.setContentSize(NSSize(width: 810, height: 634))
            preferences.minSize = NSSize(width: 748, height: 530)
            preferences.isReleasedWhenClosed = false
            preferences.delegate = self
            preferences.center()
            window = preferences
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(nil)
    }

    private func installApplicationMenu() {
        let menuBar = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "AutoSub")
        appMenu.addItem(withTitle: tr("action.settings"), action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: tr("action.quit"), action: #selector(quit), keyEquivalent: "q").target = self
        appItem.submenu = appMenu
        menuBar.addItem(appItem)
        NSApp.mainMenu = menuBar
    }

    private func rebuildMenu() {
        guard let button = statusItem?.button else { return }
        statusItem.menu?.appearance = NSApp.appearance
        button.image = NSImage(systemSymbolName: controller.status == .listening ? "captions.bubble.fill" : "captions.bubble",
                               accessibilityDescription: "AutoSub")
        button.image?.isTemplate = true
        button.toolTip = "AutoSub · \(controller.status.title)"
        guard statusItem.menu == nil else { return }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        menuNeedsUpdate(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        menu.appearance = NSApp.appearance
        menu.removeAllItems()
        menu.autoenablesItems = false
        let title = "AutoSub · \(controller.status.title)"
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(.separator())
        let action = tr(controller.requested ? "action.stop" : "action.start")
        let shortcut = controller.settings.shortcutEnabled && controller.shortcutError == nil
            ? "    \(controller.settings.shortcut.label)" : ""
        let start = menu.addItem(withTitle: action + shortcut, action: #selector(toggle), keyEquivalent: "")
        start.target = self
        start.isEnabled = controller.status != .stopping
        start.image = NSImage(systemSymbolName: controller.requested ? "stop.fill" : "play.fill", accessibilityDescription: nil)
        menu.addItem(.separator())
        QuickSettingsMenu.populate(menu, controller: controller) { [weak self] page in
            self?.navigation.select(page)
            self?.showSettings()
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: tr("action.settings"), action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: tr("action.quit"), action: #selector(quit), keyEquivalent: "q").target = self
    }
}

#if !SETTINGS_TEST
@main struct AutoSubApp {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { application.run() }
    }
}
#endif
