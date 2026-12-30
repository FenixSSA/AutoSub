import SwiftUI

struct VoiceSettings: View {
    @ObservedObject var controller: AutoSubController
    @ObservedObject var output: SpeechOutput
    @ObservedObject var translations: TranslationController
    @Binding var deleting: VoicePack?
    var showTranslation: () -> Void
    private var prefs: Preferences { controller.settings }
    private func binding<T>(_ path: WritableKeyPath<VoicePreferences,T>) -> Binding<T> {
        Binding(get: { controller.settings.speech[keyPath: path] }, set: { value in
            controller.editSettings(redraw:false) {
                var pref = $0.speech
                pref[keyPath:path] = value
                $0.speechOutput = pref
            }
        })
    }
    private func size(_ pack: VoicePack) -> String {
        (Double(pack.download.bytes)/1048576).formatted(.number.precision(.fractionLength(1)).locale(AppStrings.shared.locale)) + " " + tr("voice.mib")
    }
    private var state: String {
        if output.playing { return tr("voice.playing") }
        if output.preparing { return tr("voice.preparing") }
        if !prefs.speech.enabled { return tr("translation.off") }
        if prefs.mt.mode == .off { return tr("voice.requireMT") }
        if translations.availability == .sameLanguage { return translations.availability.title }
        if prefs.speech.level == 0 { return tr("voice.muted") }
        guard let pack = output.current(prefs), output.installed.contains(pack.id) else { return tr("voice.missing") }
        if translations.availability != .ready { return translations.availability.title }
        return tr("voice.ready")
    }
    var body: some View {
        let selected = output.current(prefs)
        SettingsGroup("voice.mode") {
            SettingsSwitch("voice.enabled", binding(\.enabled), detail: tr("voice.explanation"))
                .disabled(selected == nil && !prefs.speech.enabled)
            SettingsRule()
            Picker(tr("voice.output"), selection: Binding(
                get: { prefs.speech.voiceOnly ?? false },
                set: { binding(\.voiceOnly).wrappedValue = $0 }
            )) {
                Text(tr("voice.withCaptions")).tag(false)
                Text(tr("voice.only")).tag(true)
            }
            .settingsSegments().padding(.vertical, 10)
            .accessibilityLabel(tr("voice.output"))
            .disabled(!prefs.speech.enabled)
            if prefs.speech.enabled && prefs.speech.voiceOnly == true {
                Text(tr("voice.fallback")).settingsNote().padding(.bottom, 10)
            }
            SettingsRule()
            SettingsRow("translation.target") {
                Button(action: showTranslation) {
                    HStack(spacing: 8) {
                        Text(TranslationLanguage(id: prefs.mt.target).name.capitalized)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
            }
            SettingsRule()
            SettingsRow("settings.status") {
                if output.busy {
                    Button(tr("voice.stop"), systemImage:"stop.fill") { output.interrupt() }
                }
                Label(state, systemImage: output.playing ? "waveform" : "speaker.wave.2")
                    .foregroundStyle(output.playing ? Color.green : .secondary)
            }
        }
        if let selected {
            let options = output.options(prefs.mt.target)
            SettingsGroup("voice.synthesis") {
                SettingsMenu("voice.model", Binding(get:{ selected.model },set:{ binding(\.model).wrappedValue = $0 }),
                             options.map(\.model)) { model in
                    options.first { $0.model == model }?.title ?? model
                }.disabled(options.count == 1)
                SettingsRule()
                SettingsMenu("voice.preset", Binding(get: { prefs.speech.key(selected) }, set: { key in
                    var chosen = prefs.speech.choices
                    chosen[selected.id] = key
                    binding(\.choices).wrappedValue = chosen
                }), selected.voices.map(\.key)) { key in
                    selected.voices.first { $0.key == key }?.name ?? key
                }
                SettingsRule()
                SettingsSlider("voice.rate", Binding(get: { prefs.speech.rate }, set: { binding(\.rate).wrappedValue = $0 }),
                               0.8...1.4, step: 0.05, unit: "%", scale:100)
                SettingsRule()
                SettingsSwitch("voice.adaptiveRate", Binding(get: { prefs.speech.adaptiveRate != false },
                    set: { binding(\.adaptiveRate).wrappedValue = $0 }), detail: tr("voice.adaptiveHelp"))
                SettingsRule()
                SettingsSlider("voice.level", binding(\.level), 0...1, step:0.05, unit:"%",scale:100)
                SettingsRule()
                SettingsRow(output.installed.contains(selected.id) ? "voice.preview" : "voice.pack") {
                    if output.installed.contains(selected.id) {
                        Button(tr("voice.listen"), systemImage: "play.fill") { output.preview() }
                            .disabled(output.busy || prefs.speech.level == 0)
                    } else {
                        Text(size(selected)).foregroundStyle(.secondary)
                        Button(tr("model.download"),systemImage:"arrow.down.circle") { output.download(selected) }
                            .disabled(output.downloading != nil)
                    }
                }
            }
        } else {
            Label(tr("voice.unsupported"),systemImage:"info.circle").settingsNote()
        }
        if let id = output.downloading, let pack = output.catalog?.packs.first(where:{ $0.id == id }) {
            HStack {
                Text(pack.title)
                ProgressView(value:output.progress)
                Text(output.progress.formatted(.percent)).monospacedDigit()
                Button(tr("action.cancel"), action:output.cancelDownload)
            }
        }
        if let error = output.problem { Label(error,systemImage:"exclamationmark.circle").settingsNote() }
        if output.skipped > 0 { Text(tr("voice.backlog") + " \(output.skipped)").settingsNote() }
        if !output.installed.isEmpty {
            SettingsGroup("model.installedSection") {
                let installed = (output.catalog?.packs ?? []).filter { output.installed.contains($0.id) }
                ForEach(installed) { pack in
                    if installed.first?.id != pack.id { SettingsRule() }
                    SettingsRow(pack.title + " · " + TranslationLanguage(id: pack.language).name) {
                        Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)
                        Text(size(pack)).foregroundStyle(.secondary)
                        Button(tr("model.remove"),systemImage:"trash") { deleting = pack }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                            .disabled(output.busy || output.downloading != nil ||
                                      (controller.requested && prefs.speech.enabled && selected?.id == pack.id))
                    }
                }
            }.confirmationDialog(tr("voice.remove"), isPresented: Binding(get: { deleting != nil },set:{ if !$0 { deleting = nil } }),
                                  titleVisibility:.visible, presenting:deleting) { pack in
                Button(tr("model.remove"),role:.destructive) { output.remove(pack) }
                Button(tr("action.cancel"),role:.cancel) {}
            }
        }
    }
}
