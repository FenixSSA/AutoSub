import SwiftUI
import AppKit
import ScreenCaptureKit
import AVFoundation

@main @MainActor struct SettingsProof {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            do {
                try await check()
                exit(0)
            } catch {
                print("FAIL \(error)")
                exit(1)
            }
        }
        app.run()
    }

    static func expect(_ flag: Bool, _ text: String) {
        print("\(flag ? "PASS" : "FAIL") \(text)")
        if !flag { exit(1) }
    }

    static func check() async throws {
        let out = URL(fileURLWithPath: CommandLine.arguments[1])
        let root = out.appendingPathComponent("preferences")
        if CommandLine.arguments.contains("--restore") {
            let reopened = AutoSubController(root:root)
            expect(reopened.settings.theme == .light && NSApp.appearance?.name == .aqua, "manual appearance restored on process relaunch")
            expect(reopened.settings.interfaceLanguage == .en && tr("page.voice") == "Speech", "manual interface language restored after relaunch")
            expect(reopened.settings.speech.voiceOnly == true && !reopened.settings.speech.enabled,
                   "voice-only preference persists while speech remains disabled")
            expect(reopened.settings.manualLanguage == nil && reopened.settings.mt.target == "ru", "automatic source and Russian target restored after relaunch")
            return
        }
        var prefs = Preferences()
        prefs.language = "en"
        prefs.automaticLanguage = true
        prefs.translation = TranslationPreferences(mode: .translated, engine: .m2m, target: "ru")
        prefs.shortcutEnabled = false
        prefs.sound = false
        try prefs.write(to: root)
        let catalog = try ModelCatalog.bundled()
        let folder = root.appendingPathComponent("Models")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = catalog.packs.filter { $0.languages.contains("ru") || $0.languages.contains("ja") } + [catalog.vad, catalog.lid!]
        for file in files {
            let source = URL(fileURLWithPath: "build/fixtures/" + file.id)
            let dest = folder.appendingPathComponent(file.storageName)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.linkItem(at: source, to: dest)
            }
        }
        NSApp.applicationIconImage = NSImage(contentsOfFile: "Resources/AutoSub.icns")
        let contents = URL(fileURLWithPath: "build/AutoSub.app/Contents")
        let controller = AutoSubController(root: root, contents: contents)
        if #available(macOS 26.0, *) {
            let mt = TranslationController(root: root)
            let pair = TranslationPreferences(mode: .both, engine: .apple, target: "ru")
            mt.testAppleStatus = .missing
            mt.update(pair, source: "ja")
            for _ in 0..<100 where mt.availability == .checking { try await Task.sleep(for: .milliseconds(25)) }
            expect(mt.canPrepare, "Apple missing pair can be prepared")
            mt.downloadOrPrepare()
            for _ in 0..<50 where mt.applePreparation == nil { try await Task.sleep(for: .milliseconds(20)) }
            let previous = mt.applePreparation
            mt.downloadOrPrepare()
            for _ in 0..<50 where mt.applePreparation?.id == previous?.id || mt.applePreparation == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            expect(previous != nil && mt.applePreparation != nil && previous?.id != mt.applePreparation?.id,
                   "preparing the same pair again starts a separate request")
            mt.testAppleStatus = .ready
            for _ in 0..<150 where mt.availability != .ready { try await Task.sleep(for: .milliseconds(25)) }
            expect(mt.applePreparation == nil && mt.availability == .ready, "background Apple installation observed without changing engine")
            mt.update(pair, source: "ru")
            expect(mt.availability == .sameLanguage, "Apple monitor releases the previous pair on switch")
        }
        expect(controller.speech.options("ru").count == 2 && controller.speech.options("ja").isEmpty,
               "voice catalogue exposes only supported packs")
        print("UI", tr("page.voice"), tr("theme.app"), tr("language.auto"))
        expect(NSApp.appearance == nil, "system appearance by default")
        let nav = SettingsNavigation()
        func menu() -> [NSMenu] {
            let top = NSMenu()
            QuickSettingsMenu.populate(top, controller: controller, open: nav.select)
            return top.items.compactMap(\.submenu)
        }
        func select(_ m: NSMenu, _ label: String) {
            let idx = m.indexOfItem(withTitle: label)
            expect(idx >= 0 && m.items[idx].isEnabled, "quick action available — " + label)
            m.performActionForItem(at: idx)
        }
        let menus = menu()
        let voiceMenu = controller.speech.current(prefs).map { controller.speech.installed.contains($0.id) } == true
        expect(menus.count == (voiceMenu ? 4 : 3) && menus[0].items.filter { $0.state == .on }.count == 1 && menus[0].items[0].state == .on,
               "only Automatic checked in speech submenu")
        let russian = TranslationLanguage(id: "ru").name
        let name = russian.prefix(1).uppercased() + russian.dropFirst()
        select(menus[0], name)
        expect(controller.settings.manualLanguage == "ru" && controller.translations.availability == .sameLanguage, "menu selects manual Russian and bypasses matching target")
        select(menu()[1], tr("translation.mode.off"))
        select(menu()[2], name)
        expect(controller.settings.mt.mode == .off && controller.settings.mt.target == "ru", "selecting a target does not force translation on")
        select(menu()[1], tr("translation.mode.both"))
        expect(controller.settings.mt.mode == .both && controller.translations.availability == .sameLanguage, "both uses a single caption for same language")
        select(menu()[0], tr("language.automatic"))
        expect(controller.settings.manualLanguage == nil, "menu switches to automatic")
        expect(controller.translationSource == nil && controller.translations.availability == .awaitingSpeech,
               "saved Russian fallback does not skip translation before speech is detected")
        controller.save()
        let restored = Preferences.read(from: root)
        expect(restored.manualLanguage == nil && restored.language == "ru" && restored.mt.target == "ru",
               "restored automatic mode has no manual checkmark and keeps target")
        controller.chooseSpeech(restored.language, automatic: false)
        let manualItems = menu()[0].items.filter { $0.state == .on }
        expect(manualItems.count == 1 && manualItems.first?.title == name, "turning off Auto restores just the last manual language")
        controller.chooseSpeech(restored.language, automatic: true)
        nav.search = tr("style.glassVariant")
        nav.select(.overlay)
        expect(nav.tab == .background, "search reaches the correct subpage")
        nav.move(-1)
        expect(nav.page == .capture && nav.canGoForward, "navigation back and forward")
        nav.select(.translation)
        expect(!nav.canGoForward, "new navigation drops forward history")
        if #available(macOS 14.4, *) { try await snapshots(controller, nav, out) }
        expect(!controller.requested, "no capture started by navigation or menu")
        // An absent, unique process keeps the worker in waitingApps. No Core Audio tap is created.
        let missing = ["pro.autosub.test." + UUID().uuidString: "Absent"]
        expect(AudioInventory(mode: .selected, selections: missing).route == nil, "isolated source has no audio route")
        controller.editSettings {
            $0.source = .selected
            $0.applications = missing
            $0.hud = false
            $0.translation?.mode = .translated
        }
        func waitFor(_ expected: RunStatus) async throws {
            for _ in 0..<150 where controller.status != expected {
                try await Task.sleep(for: .milliseconds(30))
            }
            expect(controller.status == expected, "session reached " + expected.rawValue)
        }
        controller.start()
        try await waitFor(.waitingApps)
        select(menu()[0], name)
        try await waitFor(.waitingApps)
        expect(controller.translations.availability == .sameLanguage, "waiting session switches from Auto to RU")
        controller.chooseSpeech("en", automatic: false)
        try await waitFor(.waitingApps)
        expect(controller.translationSource == "en" && controller.settings.mt.target == "ru", "switching input preserves target")
        if CommandLine.arguments.contains("--voice") { try await VoiceProof.run(controller) }
        select(menu()[0], tr("language.automatic"))
        try await waitFor(.waitingApps)
        expect(controller.translationSource == nil && controller.settings.manualLanguage == nil, "new Auto session clears manual choice")
        controller.stop(feedback: false)
        try await waitFor(.stopped)
        controller.editSettings {
            $0.theme = .light
            $0.interfaceLanguage = .en
            var speech = $0.speech
            speech.voiceOnly = true
            speech.enabled = false
            $0.speechOutput = speech
        }
        await withCheckedContinuation { done in controller.quit { done.resume() } }
        expect(!controller.speech.busy, "quit clears voice activity")
    }

    @available(macOS 14.4, *)
    static func movie(_ filter: SCContentFilter, _ out: URL) async throws {
        let target = out.appendingPathComponent("Demo.mp4")
        if FileManager.default.fileExists(atPath:target.path) { try FileManager.default.removeItem(at:target) }
        let config = SCStreamConfiguration()
        config.width = 1216
        config.height = 952
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let writer = try AVAssetWriter(outputURL:target,fileType:.mp4)
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264, AVVideoWidthKey:config.width, AVVideoHeightKey:config.height
        ])
        input.expectsMediaDataInRealTime = true
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:nil)
        writer.add(input)
        guard writer.startWriting() else { throw CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime:.zero)
        let clock = { ProcessInfo.processInfo.systemUptime }
        let start = clock()
        var frames = 0
        while clock() - start < 7.5 {
            let next = clock() + 1.0 / 20
            let sample = try await SCScreenshotManager.captureSampleBuffer(contentFilter:filter,configuration:config)
            if let image = sample.imageBuffer, input.isReadyForMoreMediaData {
                let time = CMTime(seconds:frames == 0 ? 0 : clock() - start,preferredTimescale:600)
                guard adapter.append(image,withPresentationTime:time) else { throw CocoaError(.fileWriteUnknown) }
                frames += 1
            }
            if clock() < next { try await Task.sleep(for:.seconds(max(0,next - clock()))) }
        }
        input.markAsFinished()
        await writer.finishWriting()
        expect(writer.status == .completed && frames > 40, "saved \(frames) frames of the test window only")
    }

    @available(macOS 14.4, *)
    static func snapshots(_ controller: AutoSubController, _ nav: SettingsNavigation, _ out: URL) async throws {
        let host = NSHostingController(rootView: SettingsView(controller: controller, models: controller.models,
                                    translations: controller.translations, speakers: controller.speakers, navigation: nav))
        host.sizingOptions = []
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.setContentSize(NSSize(width: 810, height: 634))
        controller.editSettings { $0.theme = .dark }
        window.center()
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        window.makeKey()
        window.makeFirstResponder(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(280))
        let list = try await SCShareableContent.currentProcess
        guard let own = list.windows.first(where: { Int($0.windowID) == window.windowNumber }) else { throw CocoaError(.fileReadNoPermission) }
        let filter = SCContentFilter(desktopIndependentWindow: own)
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let frame = window.frame
        func save(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(210))
            config.width = Int(window.frame.width * 2)
            config.height = Int(window.frame.height * 2)
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let bitmap = NSBitmapImageRep(cgImage: image)
            let prefix = tr("page.voice") == "Speech" ? "en-" : ""
            try bitmap.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(prefix + name + ".png"))
        }
        func pressDemo() async throws {
            // Deliver both events only to this test window. The first button stays
            // in the same place across window sizes and languages.
            let point = NSPoint(x: 258, y: window.frame.height - 217)
            let time = ProcessInfo.processInfo.systemUptime
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                    timestamp: time, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1)!
                NSApp.postEvent(event,atStart:false)
            }
            try await Task.sleep(for:.milliseconds(140))
        }
        try await save("translation")
        controller.editSettings { $0.translation?.mode = .off }
        try await save("off")
        expect(window.frame == frame, "translation modes preserve the window frame")
        for page in [SettingsPage.models, .capture, .overlay, .voice, .controls] {
            nav.select(page)
            if page == .overlay {
                for tab in AppearanceTab.allCases {
                    nav.tab = tab
                    try await save(tab.rawValue)
                    if tab == .position {
                        let prior = controller.settings
                        controller.editSettings {
                            $0.fontSize = 26
                            var style = $0.style
                            style.weight = .bold
                            style.widthFraction = 0.98
                            style.verticalOffset = 0
                            style.glassStrength = 0.8
                            $0.appearance = style
                        }
                        try await save("rim")
                        controller.editSettings { $0 = prior }
                    }
                }
                let prior = controller.settings
                let items = CaptionDemo(beat: 10).cards(prior, width: 900, mode: .both)
                let next = CaptionDemo(beat: 11).cards(prior, width: 900, mode: .both)
                expect(items.count == 3 && items.map(\.id) == next.map(\.id) && items.last?.lines != next.last?.lines,
                       "demo keeps card IDs across word updates")
                expect(CaptionDemo(beat: 44).cards(prior, width: 900, mode: .both).last?.id !=
                       CaptionDemo(beat: 0).cards(prior, width: 900, mode: .both).last?.id, "demo loops with fresh identities")
                try await pressDemo()
                try await Task.sleep(for: .milliseconds(530))
                expect((controller.demo?.beat ?? 0) >= 1 && !controller.requested && !controller.testCaptionsVisible,
                       "animated preview starts without a tap or desktop panel")
                controller.setPreview(true)
                for tab in AppearanceTab.allCases {
                    nav.tab = tab
                    try await Task.sleep(for: .milliseconds(920))
                    expect(controller.demo != nil && !controller.requested && controller.testCaptionsVisible,
                           "loop continues with external panel on " + tab.rawValue)
                }
                try await save("demo")
                if CommandLine.arguments.contains("--movie") { try await movie(filter, out) }
                controller.editSettings {
                    $0.translation?.mode = .both
                    $0.rolling = false
                    $0.fontSize = 26
                    $0.anchor = .top
                    var style = $0.style
                    style.preset = .cinema
                    style.widthFraction = 0.82
                    $0.appearance = style
                }
                window.setContentSize(NSSize(width: 748, height: 530))
                try await save("demoCompact")
                let demo = controller.demo?.cards(controller.settings, width: 680, mode: .translated)
                expect(demo?.count == 1 && demo?.first?.translationOnly == true, "demo adopts compact and translated modes")
                try await pressDemo()
                try await Task.sleep(for: .milliseconds(480))
                expect(controller.demo == nil && controller.previewing && controller.testCaptionsVisible,
                       "stopping playback restores the still desktop example")
                controller.setPreview(false)
                try await save("demoStopped")
                controller.editSettings { $0 = prior }
                window.setFrame(frame, display:true)
                controller.setDemo(true)
            } else { try await save(page.rawValue) }
            if page == .voice { expect(controller.demo == nil && !controller.testCaptionsVisible, "leaving appearance ends demo") }
            if page == .models {
                controller.chooseSpeech("ru", automatic: false)
                try await save("manual")
                controller.chooseSpeech("ru", automatic: true)
            }
        }
        expect(frame == window.frame, "all six pages keep the same frame")
        expect(window.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua, "dark theme applied")
        let systemTitle = tr("page.voice")
        let speechLanguage = controller.settings.language
        let translation = controller.settings.mt
        let voice = controller.settings.speech
        controller.editSettings { $0.interfaceLanguage = .en }
        expect(tr("page.voice") == "Speech" && TranslationLanguage(id:"ru").name == "Russian", "English interface and language list")
        try await save("interface")
        controller.editSettings { $0.interfaceLanguage = .ru }
        expect(tr("page.voice") == "Озвучка" && controller.models.languages.first(where: { $0.id == "ru" })?.title == "русский",
               "Russian interface and model titles")
        try await save("interface")
        controller.editSettings { $0.interfaceLanguage = .system }
        expect(tr("page.voice") == systemTitle && controller.settings.language == speechLanguage &&
               controller.settings.mt == translation && controller.settings.speech == voice, "system language restores independently of caption languages and voice")
        controller.editSettings { $0.theme = .light }
        try await save("controlsLight")
        expect(window.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .aqua, "light theme applied")
        controller.save()
        expect(Preferences.read(from:controller.root).theme == .light, "manual theme persisted")
        nav.select(.voice)
        try await save("voiceLight")
        let current = controller.settings
        controller.editSettings {
            var v = $0.speech
            v.enabled = true
            v.voiceOnly = true
            $0.speechOutput = v
            $0.translation?.mode = .translated
        }
        try await save("voiceOnly")
        controller.editSettings { $0 = current }
        window.setContentSize(NSSize(width: 748, height: 530))
        nav.select(.translation)
        try await save("compact")
        controller.editSettings { $0.theme = .system }
        expect(NSApp.appearance == nil && window.appearance == nil, "system appearance inherits automatically")
        window.appearance = NSAppearance(named:.darkAqua)
        let first = host.view.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua])
        window.appearance = NSAppearance(named:.aqua)
        let second = host.view.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua])
        expect(first == .darkAqua && second == .aqua, "system mode follows a simulated host change without changing macOS")
        window.appearance = nil
    }
}
