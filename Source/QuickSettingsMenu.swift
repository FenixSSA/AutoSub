import AppKit

@MainActor private final class QuickItem: NSMenuItem {
    private var handler: (() -> Void)?

    init(_ title: String, checked: Bool = false, enabled: Bool = true, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(runItem), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
        isEnabled = enabled
    }

    required init(coder: NSCoder) { super.init(coder: coder) }
    @objc private func runItem() { handler?() }
}

@MainActor enum QuickSettingsMenu {
    static func populate(_ menu: NSMenu, controller: AutoSubController,
                         open: @escaping (SettingsPage) -> Void) {
        let prefs = controller.settings
        let models = controller.models
        let automatic = prefs.automaticLanguage == true
        let detected = controller.detectedChoiceID != nil
        let input = automatic && !detected ? tr("language.automatic")
            : controller.effectiveChoice?.title ?? prefs.language
        let source = submenu("model.current", value: input, symbol: "waveform", in: menu)
        let ready = controller.canChangeSpeech
        let canDetect = models.catalog?.lid.map { models.ready($0) } == true
        source.addItem(QuickItem(tr("language.automatic"), checked: automatic, enabled: ready && canDetect) {
            controller.chooseSpeech(prefs.language, automatic: true)
        })
        let installed = models.languages.filter { models.ready($0.pack) }
        if !installed.isEmpty {
            source.addItem(.separator())
            for language in installed {
                source.addItem(QuickItem(display(language.title), checked: language.id == prefs.manualLanguage, enabled: ready) {
                    controller.chooseSpeech(language.id, automatic: false)
                })
            }
        }
        source.addItem(.separator())
        source.addItem(QuickItem(tr("page.models") + "…") { open(.models) })

        let modeMenu = submenu("translation.mode", value: tr("translation.mode." + prefs.mt.mode.rawValue),
                               symbol: "captions.bubble", in: menu)
        for mode in TranslationMode.allCases {
            modeMenu.addItem(QuickItem(tr("translation.mode." + mode.rawValue), checked: prefs.mt.mode == mode) {
                controller.editSettings { settings in
                    var config = settings.mt
                    config.mode = mode
                    settings.translation = config
                }
            })
        }

        let target = submenu("translation.target", value: TranslationLanguage(id: prefs.mt.target).name,
                             symbol: "globe", in: menu)
        let all = controller.translations.targets
        let top = Set(["ru","en","zh","zh-Hans","zh-Hant","ja","ko","de","fr","es","it","pt","uk",prefs.mt.target])
        let frequent = all.filter { top.contains($0.id) }
        let rest = all.filter { !top.contains($0.id) }
        func addLanguage(_ language: TranslationLanguage, to container: NSMenu) {
            container.addItem(QuickItem(display(language.name), checked: prefs.mt.target == language.id) {
                controller.editSettings { settings in
                    var config = settings.mt
                    config.target = language.id
                    settings.translation = config
                }
            })
        }
        for language in frequent { addLanguage(language, to: target) }
        if !rest.isEmpty {
            let other = submenu("menu.more", value: "", symbol: nil, in: target)
            for language in rest { addLanguage(language, to: other) }
        }
        if !all.isEmpty { target.addItem(.separator()) }
        target.addItem(QuickItem(tr("menu.translationSettings")) { open(.translation) })
        if prefs.mt.mode != .off, let pack = controller.speech.current(prefs),
           controller.speech.installed.contains(pack.id) {
            let options = ["voice.captionsOnly", "voice.withCaptions", "voice.only"]
            let current = !prefs.speech.enabled ? 0 : prefs.speech.voiceOnly == true ? 2 : 1
            let output = submenu("voice.output", value: tr(options[current]), symbol: "speaker.wave.2", in: menu)
            for (index, key) in options.enumerated() {
                output.addItem(QuickItem(tr(key), checked: current == index) {
                    controller.editSettings { settings in
                        var voice = settings.speech
                        voice.enabled = index != 0
                        if voice.enabled { voice.voiceOnly = index == 2 }
                        settings.speechOutput = voice
                    }
                })
            }
            output.addItem(.separator())
            output.addItem(QuickItem(tr("page.voice") + "…") { open(.voice) })
        }
        if prefs.mt.mode != .off, [.missing, .unsupported, .error].contains(controller.translations.availability) {
            menu.addItem(QuickItem(controller.translations.availability.title + "…") { open(.translation) })
        }
    }

    private static func display(_ name: String) -> String { name.prefix(1).uppercased() + name.dropFirst() }

    private static func submenu(_ title: String, value: String, symbol: String?, in menu: NSMenu) -> NSMenu {
        let label = value.isEmpty ? tr(title) : tr(title) + "  ·  " + display(value)
        let item = menu.addItem(withTitle: label, action: nil, keyEquivalent: "")
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        let contents = NSMenu(title: tr(title))
        contents.appearance = NSApp.appearance
        contents.autoenablesItems = false
        item.submenu = contents
        return contents
    }
}
