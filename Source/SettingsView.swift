import AppKit
import SwiftUI

enum AppearanceTab: String, CaseIterable {
    case text, background, position, motion
    var title: String { tr("tab." + rawValue) }
    var keywords: [String] {
        switch self {
        case .text: ["overlay.font", "overlay.translationFont", "style.weight", "overlay.color", "style.alignment", "overlay.lines", "search.font"]
        case .background: ["style.contrast", "style.glass", "style.glassVariant", "style.glassStrength", "style.tint", "style.radius", "style.cinema", "style.economical", "overlay.opacity"]
        case .position: ["overlay.screen", "overlay.width", "style.edge", "overlay.move", "style.fit"]
        case .motion: ["style.enter", "style.leave", "style.duration", "overlay.hold", "overlay.rolling", "overlay.clear", "overlay.adapt", "overlay.transitions", "search.animation"]
        }
    }
}

enum SettingsPage: String, CaseIterable {
    case capture, models, translation, voice, overlay, controls
    var title: String { tr("page." + rawValue) }
    var symbol: String {
        switch self {
        case .capture: "waveform"
        case .voice: "speaker.wave.2.fill"
        case .models: "globe"
        case .translation: if #available(macOS 15.0, *) { "translate" } else { "character.bubble" }
        case .overlay: "captions.bubble.fill"
        case .controls: "keyboard.fill"
        }
    }
    var color: Color {
        switch self {
        case .capture: .pink
        case .voice: .orange
        case .models: .blue
        case .translation: .teal
        case .overlay: .purple
        case .controls: .gray
        }
    }
    var keywords: [String] {
        switch self {
        case .capture: ["source.title", "source.selected", "search.audio"]
        case .voice: ["voice.enabled", "voice.preset", "voice.rate", "voice.level", "voice.only", "voice.withCaptions", "Kitten"]
        case .models: ["model.current", "language.auto", "model.download", "TinyASR", "TinyLID", "search.languages"]
        case .translation: ["translation.mode", "translation.target", "translation.engine", "Apple Translation", "M2M100", "translation.mode.both"]
        case .overlay: ["overlay.preview", "style.preset"] + AppearanceTab.allCases.flatMap { [$0.title] + $0.keywords }
        case .controls: ["interface.language", "Русский", "English", "theme.app", "theme.light", "theme.dark", "theme.system", "shortcut.enabled", "shortcut.sound", "shortcut.hud", "search.keys"]
        }
    }
}

@MainActor final class SettingsNavigation: ObservableObject {
    @Published private(set) var page: SettingsPage = .capture
    @Published var tab = AppearanceTab.text
    @Published var search = ""
    @Published var query = ""
    @Published var pendingRemoval: ModelAsset?
    @Published var pendingVoiceRemoval: VoicePack?
    @Published var targetSearch = ""
    @Published var showTargets = false
    @Published var removeTranslation = false
    private var history: [SettingsPage] = [.capture]
    private var index = 0
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index+1 < history.count }
    var needle: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    var results: [SettingsPage] {
        SettingsPage.allCases.filter { item in
            needle.isEmpty || item.title.localizedStandardContains(needle)
                || item.keywords.contains { tr($0).localizedStandardContains(needle) }
        }
    }
    func select(_ next: SettingsPage) {
        if next == .overlay, !needle.isEmpty, let match = AppearanceTab.allCases.first(where: { section in
            section.title.localizedStandardContains(needle) || section.keywords.contains { tr($0).localizedStandardContains(needle) }
        }) { tab = match }
        search = ""
        guard next != page else { return }
        history.removeSubrange((index+1)...)
        history.append(next)
        if history.count > 40 { history.removeFirst() }
        index = history.count-1
        page = next
    }
    func move(_ step: Int) {
        guard history.indices.contains(index+step) else { return }
        search = ""
        index += step
        page = history[index]
    }
}

struct SettingsView: View {
    @ObservedObject var controller: AutoSubController
    @ObservedObject var models: ModelStore
    @ObservedObject var translations: TranslationController
    @ObservedObject var speakers: SpeakerSettings
    @ObservedObject var navigation: SettingsNavigation
    private var page: SettingsPage { navigation.page }
    private var prefs: Preferences { controller.settings }

    var body: some View {
        if #available(macOS 26.0, *) { contents.modifier(AppleTranslationSetup(controller: translations)) }
        else { contents }
    }
    private var contents: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 218)
            Divider()
            VStack(spacing: 0) {
                header
                if page == .models { modelPage }
                else {
                    if page == .overlay, controller.demo != nil {
                        appearancePreview
                            .frame(maxWidth: 760)
                            .padding(.horizontal, 20)
                            .padding(.top, 11)
                            .padding(.bottom, 11)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            switch page {
                            case .capture: capturePage
                            case .overlay: appearancePage
                            case .translation: translationPage
                            case .voice: VoiceSettings(controller: controller, output: controller.speech, translations: translations,
                                                       deleting: $navigation.pendingVoiceRemoval) {
                                navigation.select(.translation)
                            }
                            case .controls: controlsPage
                            case .models: EmptyView()
                            }
                        }
                        .frame(maxWidth: 760, alignment: .topLeading)
                        .padding(.horizontal, 20)
                        .padding(.top, 11)
                        .padding(.bottom, 24)
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                    .id(page)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .font(.system(size: 13))
        .environment(\.locale, AppStrings.shared.locale)
        .id(prefs.interfaceLanguage ?? .system)
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: page) { _, next in
            navigation.showTargets = false
            if next != .overlay {
                controller.setDemo(false)
                controller.setEditing(false)
                controller.setPreview(false)
            }
            if next != .controls && controller.recordingShortcut { controller.endShortcutRecording() }
        }
        .confirmationDialog(tr("model.removeConfirm"), isPresented: Binding(
            get: { navigation.pendingRemoval != nil },
            set: { if !$0 { navigation.pendingRemoval = nil } }
        ), titleVisibility: .visible) {
            if let removal = navigation.pendingRemoval {
                Button(tr("model.remove"), role: .destructive) { models.remove(removal, protected: controller.protect) }
            }
            Button(tr("action.cancel"), role: .cancel) { navigation.pendingRemoval = nil }
        } message: {
            Text(tr("model.removeMessage"))
        }
    }


    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSearch(title: "settings.search", query: $navigation.search) {
                if let first = navigation.results.first { navigation.select(first) }
            }
            HStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("AutoSub").font(.system(size: 14, weight: .semibold))
                    Text(controller.status.title).font(.system(size: 11))
                        .foregroundStyle(controller.status == .listening ? Color.green : .secondary)
                        .lineLimit(2)
                }
            }
            .padding(.leading, 3)
            .padding(.top, 12).padding(.bottom, 13)
            ForEach(navigation.results, id: \.self) { row in
                if row == .overlay && navigation.needle.isEmpty {
                    Divider().padding(.vertical, 9).padding(.horizontal, 8)
                }
                Button {
                    navigation.select(row)
                } label: {
                    HStack(spacing: 8) {
                        SettingsIcon(name: row.symbol, color: row.color)
                        Text(row.title).font(.system(size: 13, weight: page == row ? .semibold : .regular))
                            .foregroundStyle(page == row ? Color.white : .primary)
                    }
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity, minHeight: 33, alignment: .leading)
                    .background(page == row ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(page == row ? .isSelected : [])
            }
            if navigation.results.isEmpty { Text(tr("settings.noResults")).settingsNote() }
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                Text(tr("app.local"))
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.leading, 8)
        }
        .padding(.horizontal, 10)
        .padding(.top, 52)
        .padding(.bottom, 17)
        .background(.regularMaterial)
    }

    private func historyButton(_ step: Int) -> some View {
        Button { navigation.move(step) } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 32, height: 31).contentShape(Rectangle())
        }
        .accessibilityLabel(tr(step < 0 ? "settings.back" : "settings.forward"))
        .buttonStyle(.plain)
        .disabled(step < 0 ? !navigation.canGoBack : !navigation.canGoForward)
    }

    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                historyButton(-1)
                Divider().frame(height: 18)
                historyButton(1)
            }
            .padding(.horizontal, 2)
            .background {
                if #available(macOS 26.0, *) { Color.clear.glassEffect(.regular, in: Capsule()) }
                else { Capsule().fill(.primary.opacity(0.08)) }
            }
            Text(page.title).font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: controller.toggle) {
                Label(tr(controller.requested ? "action.stop" : "action.start"),
                      systemImage: controller.requested ? "stop.fill" : "play.fill")
                    .frame(minWidth: 77)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(controller.status == .stopping)
        }
        .padding(.leading, 12).padding(.trailing, 20)
        .frame(height: 54)
    }
    private func routeRow(_ key: String, value: String, to page: SettingsPage) -> some View {
        Button { navigation.select(page) } label: {
            SettingsRow(key) {
                Text(value).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func displayName(_ name: String) -> String {
        name.prefix(1).uppercased() + name.dropFirst()
    }

    @ViewBuilder private var capturePage: some View {
            if controller.choice.map({ !models.ready($0.pack) }) ?? true {
                VStack(alignment: .leading, spacing: 9) {
                    Text(tr("onboarding.title")).font(.headline)
                    Text(tr("onboarding.detail")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(tr("onboarding.choose")) { navigation.select(.models) }
                }
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 11))
            }
            if let message = controller.message {
                VStack(alignment: .leading, spacing: 8) {
                    Label(message, systemImage: "info.circle").fixedSize(horizontal: false, vertical: true)
                    if controller.showPrivacy {
                        Button(tr("capture.openPrivacy"), action: controller.privacySettings)
                    }
                    if controller.modelRepair, let choice = controller.choice {
                        Button(tr("model.repair")) { models.download(choice.pack, repair: true); navigation.select(.models) }
                    }
                }
                .foregroundStyle(.secondary)
            }

        VStack(alignment: .leading, spacing: 7) {
            SettingsGroup("source.title") {
                Picker(tr("source.title"), selection: binding(\.source)) {
                    Text(tr("source.all")).tag(SourceMode.all)
                    Text(tr("source.selected")).tag(SourceMode.selected)
                }.settingsSegments().padding(.vertical, 10)
                if prefs.source == .selected {
                    if controller.apps.isEmpty { Text(tr("source.none")).settingsNote().padding(.bottom, 10) }
                    ForEach(controller.apps) { app in
                        SettingsRule()
                        HStack(spacing: 9) {
                            Image(nsImage: app.icon).resizable().frame(width: 21, height: 21)
                            Text(app.name).lineLimit(1)
                            Spacer()
                            Text(tr(app.playing ? "source.playing" : (app.running ? "source.idle" : "source.closed")))
                                .font(.caption).foregroundStyle(app.playing ? Color.green : .secondary)
                            Toggle(app.name, isOn: Binding(
                                get: { prefs.applications[app.id] != nil },
                                set: { enabled in controller.editSettings { $0.applications[app.id] = enabled ? app.name : nil } }
                            )).toggleStyle(.switch).labelsHidden().accessibilityLabel(app.name)
                        }.frame(minHeight: 38)
                    }
                }
            }
            if controller.status == .listening && !controller.speechObserved {
                Label(tr("capture.waitingSpeech"), systemImage: "waveform.path").settingsNote()
            }
            if controller.status == .waitingAudio { Text(tr("capture.waitingAudio")).settingsNote() }
            if controller.status == .waitingApps { Text(tr("capture.waitingApps")).settingsNote() }
            if controller.captionBacklog { Text(tr("capture.captionBacklog")).settingsNote() }
            if controller.droppedFrames > 0 { Text("\(tr("capture.dropped")) \(controller.droppedFrames)").settingsNote() }
        }
        VStack(alignment: .leading, spacing: 7) {
            SettingsGroup("group.speech") {
                routeRow("model.current", value: speechName, to: .models)
                SettingsRule()
                routeRow("translation.mode", value: tr("translation.mode." + prefs.mt.mode.rawValue), to: .translation)
                if prefs.mt.mode != .off {
                    SettingsRule()
                    routeRow("translation.target", value: displayName(TranslationLanguage(id: prefs.mt.target).name), to: .translation)
                }
            }
            if let note = controller.languageNote { Text(note).settingsNote() }
            if prefs.mt.mode != .off && translations.availability != .ready {
                Label(translations.availability.title, systemImage: "info.circle").settingsNote()
            }
        }
        SettingsGroup("group.captions") {
            routeRow("page.overlay", value: tr("style." + prefs.style.preset.rawValue), to: .overlay)
            SettingsRule()
            routeRow("shortcut.enabled", value: prefs.shortcutEnabled ? prefs.shortcut.label : tr("settings.disabled"), to: .controls)
        }
        Label(tr("capture.limits"), systemImage: "info.circle").settingsNote()
    }

    private var speechName: String {
        let name = displayName(controller.effectiveChoice?.title ?? prefs.language)
        if prefs.automaticLanguage == true {
            return controller.detectedChoiceID == nil ? tr("language.automatic") : tr("language.automatic") + " · " + name
        }
        return name
    }
    private var modelPage: some View {
        VStack(alignment: .leading, spacing: 13) {
            SettingsGroup("group.recognition") {
                if let choice = controller.choice {
                    SettingsRow("model.current") {
                        Text(speechName).lineLimit(1)
                        if !models.ready(choice.pack) {
                            Button(tr("model.download"), systemImage: "arrow.down.circle") { models.download(choice.pack) }
                                .disabled(models.downloading != nil || controller.requested)
                        }
                    }
                }
                if let lid = models.catalog?.lid {
                    SettingsRule()
                    SettingsRow("language.auto", detail: tr("language.autoHelp")) {
                        if !models.ready(lid) {
                            Button(tr("language.downloadDetector")) { models.download(lid) }
                                .disabled(models.downloading != nil || controller.requested)
                        } else {
                            Toggle(tr("language.auto"), isOn: automaticBinding)
                                .labelsHidden().toggleStyle(.switch)
                                .disabled(!controller.canChangeSpeech)
                        }
                    }
                }
            }
            if let downloading = models.downloading {
                HStack {
                    Text(models.cancelling ? tr("model.cancelling") : tr("model.downloading"))
                    Text(downloading.id.replacingOccurrences(of: ".tzf", with: "")).foregroundStyle(.secondary)
                    ProgressView(value: models.progress)
                    Text(models.progress.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                    Button(tr("action.cancel"), action: models.cancel).disabled(models.cancelling)
                }
            }
            if let error = models.error { Label(error, systemImage: "exclamationmark.circle").settingsNote() }
            SettingsSearch(title: "model.search", query: $navigation.query)
            let available = filteredLanguages
            let installed = available.filter { models.ready($0.pack) }
            let remaining = available.filter { !models.ready($0.pack) }
            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    if available.isEmpty { Text(tr("model.empty")).foregroundStyle(.secondary) }
                    if !installed.isEmpty { languageGroup(installed, installed: true) }
                    if !remaining.isEmpty { languageGroup(remaining, installed: false) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 8)
            }
            .id(navigation.query)
            if let catalog = models.catalog {
                Text("TinyASR 0.1.0 · API \(catalog.api) · \(String(catalog.revision.prefix(8)))")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
            }
        }
        .padding(.top, 11).padding(.bottom, 15)
        .frame(maxWidth: 760).padding(.horizontal, 20)
    }

    private var automaticBinding: Binding<Bool> {
        Binding(get: { prefs.automaticLanguage == true }, set: { automatic in
            let manual = controller.requested ? controller.choice?.id ?? prefs.language : prefs.language
            controller.chooseSpeech(automatic ? prefs.language : manual, automatic: automatic)
        })
    }

    private func languageGroup(_ items: [LanguageChoice], installed: Bool) -> some View {
        SettingsGroup(installed ? "model.installedSection" : "model.availableSection") {
            ForEach(items) { choice in
                if items.first?.id != choice.id { SettingsRule() }
                modelRow(choice, installed: installed)
            }
        }
    }

    private func modelRow(_ language: LanguageChoice, installed: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                controller.chooseSpeech(language.id, automatic: false)
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: prefs.manualLanguage == language.id ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(prefs.manualLanguage == language.id ? Color.accentColor : .secondary)
                        .frame(width: 19)
                    Text(displayName(language.title)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(prefs.manualLanguage == language.id ? .isSelected : [])
            .disabled(!controller.canChangeSpeech || (controller.requested && !installed))
            if installed {
                Label(tr("model.installed"), systemImage: "arrow.down.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                Button(tr("model.remove"), systemImage: "trash") { navigation.pendingRemoval = language.pack }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help(tr("model.remove"))
                    .disabled(controller.protect == language.pack || models.downloading != nil
                              || (controller.requested && controller.settings.automaticLanguage == true))
            } else {
                Text(byteSize(models.bytesNeeded(language.pack))).font(.caption).foregroundStyle(.secondary)
                Button(tr("model.download"), systemImage: "arrow.down.circle") {
                    models.download(language.pack)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(tr("model.download"))
                .disabled(models.downloading != nil || controller.requested)
            }
        }
        .frame(minHeight: 37)
    }

    private var filteredLanguages: [LanguageChoice] {
        let key = navigation.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return models.languages.filter {
            key.isEmpty || $0.title.localizedStandardContains(key) || $0.id.localizedStandardContains(key)
        }
    }

    @ViewBuilder private var translationPage: some View {
        SettingsGroup("translation.mode") {
            Picker(tr("translation.mode"), selection: mtBinding(\.mode)) {
                ForEach(TranslationMode.allCases, id: \.self) { Text(tr("translation.mode." + $0.rawValue)).tag($0) }
            }.settingsSegments().padding(.vertical, 10)
        }

        SettingsGroup("group.languages") {
            routeRow("translation.source", value: speechName, to: .models)
            SettingsRule()
            SettingsRow("translation.target") {
                Button {
                    navigation.targetSearch = ""
                    navigation.showTargets.toggle()
                } label: {
                    SettingsChoice(value: displayName(TranslationLanguage(id: prefs.mt.target).name))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("translation.target"))
                .accessibilityValue(TranslationLanguage(id: prefs.mt.target).name)
                .disabled(translations.targets.isEmpty)
                .popover(isPresented: $navigation.showTargets, arrowEdge: .bottom) { translationTargets }
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            SettingsGroup("group.processing") {
                SettingsMenu("translation.engine", mtBinding(\.engine), TranslationEngine.allCases) {
                    $0 == .apple ? "Apple Translation" : "M2M100 · INT8"
                }
                SettingsRule()
                SettingsRow("settings.status") {
                    Label(translations.applePreparation != nil ? tr("translation.checkSystem") : translations.availability.title, systemImage: translations.availability == .ready
                          ? "checkmark.circle.fill" : "info.circle")
                        .foregroundStyle(translations.availability == .ready ? Color.green : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if prefs.mt.engine == .apple && translations.canPrepare && !translations.downloading {
                        Button(tr("translation.prepare")) {
                            translations.downloadOrPrepare()
                        }
                    }
                    if translations.availability == .error {
                        Button(tr("translation.retry")) {
                            translations.update(prefs.mt, source: controller.translationSource)
                        }
                    }
                }
                if translations.downloading {
                    SettingsRule()
                    HStack {
                        ProgressView(value: translations.progress)
                        Text(translations.progress.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                        Button(tr("action.cancel"), action: translations.cancelDownload)
                    }.frame(minHeight: 38)
                }
                if translations.openInstalled || prefs.mt.engine == .m2m {
                    SettingsRule()
                    SettingsRow("M2M100 · INT8", detail: tr("translation.m2mNote")) {
                        if translations.openInstalled {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        Text(byteSize(translations.packSize)).foregroundStyle(.secondary).fixedSize()
                        if prefs.mt.engine == .m2m && translations.canPrepare && !translations.downloading {
                            Button(tr("model.download")) { translations.downloadOrPrepare() }
                        }
                        if translations.openInstalled {
                            Button { navigation.removeTranslation = true } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary)
                                .help(tr("translation.removeModel"))
                                .accessibilityLabel(tr("translation.removeModel"))
                                .disabled(controller.requested || translations.downloading)
                                .confirmationDialog(tr("translation.removeConfirm"), isPresented: $navigation.removeTranslation,
                                                    titleVisibility: .visible) {
                                    Button(tr("model.remove"), role: .destructive, action: translations.removeOpenModel)
                                    Button(tr("action.cancel"), role: .cancel) { }
                                }
                        }
                    }
                }
            }
            if prefs.mt.engine == .apple {
                Text(tr(translations.appleAvailable ? "translation.appleNote" : "translation.appleOS")).settingsNote()
                    .onAppear { translations.refreshAppleIfMissing() }
            }
            if let warning = translations.warning {
                Label(warning, systemImage: "exclamationmark.circle").settingsNote()
            }
            if [.sameLanguage, .awaitingSpeech].contains(translations.availability) {
                Text(tr("translation.sameNote")).settingsNote()
            } else if prefs.mt.mode != .off && translations.availability != .ready {
                Text(tr(prefs.mt.mode == .translated ? "translation.waitForTranslation" : "translation.originalFallback")).settingsNote()
            }
        }
    }
    private var translationTargets: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(tr("model.search"), text: $navigation.targetSearch)
                .textFieldStyle(.roundedBorder)
                .padding([.horizontal, .top], 10)
            let needle = navigation.targetSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            let targets = translations.targets.filter {
                needle.isEmpty || $0.name.localizedStandardContains(needle) || $0.id.localizedCaseInsensitiveContains(needle)
            }.sorted { a, b in
                guard !needle.isEmpty else { return false }
                return a.name.lowercased().hasPrefix(needle.lowercased()) && !b.name.lowercased().hasPrefix(needle.lowercased())
            }
            if targets.isEmpty {
                Text(tr("model.empty")).foregroundStyle(.secondary).padding(.horizontal, 10)
                Spacer()
            } else {
                List(targets) { target in
                    Button {
                        controller.editSettings {
                            var preferences = $0.mt
                            preferences.target = target.id
                            $0.translation = preferences
                        }
                        navigation.showTargets = false
                    } label: {
                        HStack {
                            Text(displayName(target.name))
                            Spacer()
                            if controller.settings.mt.target == target.id { Image(systemName: "checkmark") }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 3)
                }
                .listStyle(.inset)
            }
        }
        .frame(width: 290, height: 340)
    }

    private func mtBinding<Value>(_ key: WritableKeyPath<TranslationPreferences, Value>) -> Binding<Value> {
        Binding(get: { controller.settings.mt[keyPath: key] }, set: { value in
            controller.editSettings { options in
                var translation = options.mt
                translation[keyPath: key] = value
                options.translation = translation
            }
        })
    }

    private var appearancePreview: some View {
        VStack(spacing: 12) {
            CaptionSample(preferences: prefs, demo: controller.demo)
            HStack(spacing: 7) {
                let playing = controller.demo != nil
                let title = tr(playing ? "sample.stop" : "sample.play")
                Button {
                    controller.setDemo(!playing)
                } label: {
                    Image(systemName: playing ? "stop.fill" : "play.fill")
                        .frame(width: 14)
                        .foregroundStyle(playing ? Color.accentColor : .primary)
                }
                .help(title)
                .accessibilityLabel(title)
                .accessibilityIdentifier("caption-demo")
                Button(tr(controller.previewing ? "overlay.closePreview" : "overlay.preview"), systemImage: "eye") {
                    controller.setPreview(!controller.previewing)
                }.disabled(controller.editing)
                let move = tr(controller.editing ? "overlay.done" : "overlay.move")
                Button { controller.setEditing(!controller.editing) } label: {
                    ViewThatFits(in: .horizontal) {
                        Label(move, systemImage: "arrow.up.and.down.and.arrow.left.and.right").fixedSize()
                        Text(move)
                    }
                }
                Spacer(minLength: 0)
                Button(tr("style.reset"), action: resetStyle)
            }
            Picker(tr("page.overlay"), selection: $navigation.tab) {
                ForEach(AppearanceTab.allCases, id: \.self) { tab in Text(tab.title).tag(tab) }
            }.settingsSegments().padding(.top, 4)
        }
    }

    @ViewBuilder private var appearancePage: some View {
        if controller.demo == nil { appearancePreview }
        switch navigation.tab {
        case .text: textOptions
        case .background: backgroundOptions
        case .position: positionOptions
        case .motion: motionOptions
        }
    }
    private func sizeSlider(_ key: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(tr(key))
                Spacer()
                Text("\(Int(value.wrappedValue)) \(tr("overlay.points"))")
                    .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(spacing: 6) {
                Image(systemName: "textformat.size.smaller").foregroundStyle(.secondary).font(.system(size: 10))
                Slider(value: value, in: range, step: 1).accessibilityLabel(tr(key))
                Image(systemName: "textformat.size.larger").foregroundStyle(.secondary).font(.system(size: 14))
            }
        }.frame(maxWidth: .infinity)
    }

    @ViewBuilder private var textOptions: some View {
        SettingsGroup("group.size") {
            HStack(spacing: 24) {
                sizeSlider("overlay.font", binding(\.fontSize), 18...64)
                sizeSlider("overlay.translationFont", defaultBinding(\.translatedFontSize, default: 42), 18...80)
            }.padding(.vertical, 11)
        }
        SettingsGroup {
            SettingsMenu("style.weight", styleBinding(\.weight), CaptionWeight.allCases) { tr("style.weight." + $0.rawValue) }
            SettingsRule()
            SettingsMenu("overlay.color", binding(\.tone), CaptionTone.allCases) { tr("tone." + $0.rawValue) }
            SettingsRule()
            SettingsMenu("style.alignment", styleBinding(\.alignment), CaptionAlignment.allCases) { tr("style.align." + $0.rawValue) }
            SettingsRule()
            SettingsRow("overlay.lines") {
                Picker(tr("overlay.lines"), selection: binding(\.lines)) {
                    ForEach(1...3, id: \.self) { Text("\($0)").tag($0) }
                }.settingsSegments().frame(width: 136)
            }
        }
    }

    @ViewBuilder private var backgroundOptions: some View {
        SettingsGroup("style.preset") {
            Picker(tr("style.preset"), selection: styleBinding(\.preset)) {
                ForEach(CaptionPreset.allCases, id: \.self) { Text(tr("style." + $0.rawValue)).tag($0) }
            }.settingsSegments().padding(.vertical, 10)
            SettingsRule()
            SettingsMenu("style.contrast", styleOptional(\.contrast, default: .auto), SubtitleContrast.allCases) {
                tr("contrast." + $0.rawValue)
            }
            if prefs.style.preset == .custom {
                SettingsRule()
                SettingsMenu("style.material", styleBinding(\.material), [CaptionPreset.glass, .cinema, .minimal]) {
                    tr("style." + $0.rawValue)
                }
            }
            if #available(macOS 26.0, *), prefs.style.background == .glass, !prefs.style.economical,
               !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
               !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                SettingsRule()
                SettingsMenu("style.glassVariant", styleOptional(\.glassVariant, default: .clear), GlassVariant.allCases) {
                    tr($0 == .clear ? "style.glassClear" : "style.glassRegular")
                }
                SettingsRule()
                SettingsSlider("style.glassStrength", styleOptional(\.glassStrength, default: prefs.style.glassOpacity),
                               0...1, step: 0.01, unit: "%", scale: 100)
                if prefs.style.preset == .custom {
                    SettingsRule()
                    SettingsMenu("style.tint", styleBinding(\.tint), CaptionTint.allCases) { tr("style.tint." + $0.rawValue) }
                }
            } else if prefs.style.background == .cinema {
                SettingsRule()
                SettingsSlider("overlay.opacity", binding(\.opacity), 0.15...1, step: 0.01, unit: "%", scale: 100)
            }
        }
        if prefs.style.preset == .custom {
            SettingsGroup {
                SettingsSlider("style.radius", styleBinding(\.radius), 4...32)
                SettingsRule()
                SettingsSlider("style.inset", styleBinding(\.inset), 6...40)
                SettingsRule()
                SettingsSlider("style.gap", styleBinding(\.gap), 2...26)
            }
        }
        SettingsGroup { SettingsSwitch("style.economical", styleBinding(\.economical)) }
    }

    @ViewBuilder private var positionOptions: some View {
        SettingsGroup("group.panel") {
            SettingsSlider("overlay.width", styleBinding(\.widthFraction), 0.22...0.98, step: 0.01, unit: "%", scale: 100)
            SettingsRule()
            SettingsSwitch("style.fit", styleBinding(\.fit))
        }
        SettingsGroup {
            SettingsMenu("overlay.position", binding(\.anchor), CaptionAnchor.allCases) { tr("anchor." + $0.rawValue) }
            SettingsRule()
            let screens = NSScreen.screens
            let disconnected = prefs.screen.flatMap { id in screens.contains { $0.displayID == id } ? nil : id }
            let options: [String?] = [nil] + screens.map { $0.displayID } + (disconnected.map { [$0] } ?? [])
            SettingsMenu("overlay.screen", binding(\.screen), options) { id in
                guard let id else { return tr("overlay.automatic") }
                return screens.first { $0.displayID == id }?.localizedName ?? tr("overlay.disconnected")
            }
            SettingsRule()
            SettingsSlider("style.edge", styleBinding(\.verticalOffset), 0...150, step: 2)
                .disabled(prefs.anchor == .custom)
        }
    }

    @ViewBuilder private var motionOptions: some View {
        SettingsGroup("overlay.presentation") {
            Picker(tr("overlay.presentation"), selection: defaultBinding(\.rolling, default: true)) {
                Text(tr("overlay.rolling")).tag(true)
                Text(tr("overlay.compact")).tag(false)
            }.settingsSegments().padding(.vertical, 10)
            if prefs.previousCards > 0 {
                SettingsRule()
                SettingsRow("overlay.previousCards") {
                    Picker(tr("overlay.previousCards"), selection: defaultBinding(\.retainedCards, default: 2)) {
                        Text("1").tag(1)
                        Text("2").tag(2)
                    }.settingsSegments().frame(width: 95)
                }
                SettingsRule()
                SettingsSlider("overlay.hold", defaultBinding(\.readingHold, default: 4), 2...9, unit: "overlay.seconds")
                SettingsRule()
                SettingsMenu("style.direction", styleBinding(\.direction), CaptionStackDirection.allCases) { tr("style.motion." + $0.rawValue) }
            }
        }
        SettingsGroup {
            SettingsSwitch("overlay.transitions", defaultBinding(\.transitions, default: true))
            if prefs.transitions ?? true {
                SettingsRule()
                SettingsMenu("style.enter", styleBinding(\.enter), CaptionMovement.allCases) { tr("style.motion." + $0.rawValue) }
                SettingsRule()
                SettingsMenu("style.leave", styleBinding(\.leave), CaptionMovement.allCases) { tr("style.motion." + $0.rawValue) }
                SettingsRule()
                SettingsSlider("style.duration", styleBinding(\.duration), 0.1...0.5, step: 0.025, unit: "style.ms", scale: 1000)
            }
        }
        SettingsGroup {
            SettingsSwitch("overlay.adapt", defaultBinding(\.adaptivePacing, default: true))
            SettingsRule()
            SettingsSwitch("overlay.clear", binding(\.clearAfterSilence))
            SettingsRule()
            SettingsSlider("overlay.silenceHold", defaultBinding(\.silenceHold, default: 7), 3...14, unit: "overlay.seconds")
                .disabled(!prefs.clearAfterSilence)
        }
    }

    @ViewBuilder private var controlsPage: some View {
        SettingsGroup("theme.app") {
            Picker(tr("theme.app"), selection: defaultBinding(\.theme, default: .system)) {
                ForEach(AppTheme.allCases, id: \.self) { Text(tr("theme." + $0.rawValue)).tag($0) }
            }.settingsSegments().padding(.vertical, 10)
            SettingsRule()
            SettingsMenu("interface.language", defaultBinding(\.interfaceLanguage, default: .system),
                         InterfaceLanguage.allCases) { $0.title }
        }
        VStack(alignment: .leading, spacing: 8) {
            SettingsGroup("group.shortcut") {
                SettingsSwitch("shortcut.enabled", binding(\.shortcutEnabled), detail: tr("shortcut.help"))
                    .disabled(controller.recordingShortcut)
                SettingsRule()
                SettingsRow("shortcut.keys") {
                    if controller.recordingShortcut { Text(tr("shortcut.record")).foregroundStyle(.secondary) }
                    else {
                        HStack(spacing: 3) {
                            ForEach(Array(prefs.shortcut.label.enumerated()), id: \.offset) { _, key in
                                Text(String(key)).font(.system(size: 13, weight: .medium))
                                    .frame(minWidth: 24, minHeight: 22)
                                    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.12)) }
                            }
                        }.accessibilityElement(children: .ignore).accessibilityLabel(prefs.shortcut.label)
                    }
                    Button(tr(controller.recordingShortcut ? "action.cancel" : "shortcut.change"), action: controller.captureShortcut)
                    if !controller.recordingShortcut && prefs.shortcut != .standard {
                        Button(tr("shortcut.reset")) { controller.editSettings { $0.shortcut = .standard } }
                    }
                }
            }
            if let error = controller.shortcutError {
                Label(error, systemImage: "exclamationmark.circle").settingsNote()
            }
        }
        SettingsGroup("group.feedback") {
            SettingsSwitch("shortcut.hud", binding(\.hud))
            SettingsRule()
            SettingsSwitch("shortcut.sound", binding(\.sound))
        }
        if speakers.installed {
            SettingsGroup("group.speakers") {
                SettingsRow("settings.disabled", detail: tr("speaker.paused")) {
                    Button(tr("speaker.remove"), role: .destructive, action: speakers.remove).disabled(controller.requested)
                }
                if let error = speakers.error { Text(error).settingsNote().padding(.bottom, 8) }
            }
        }
    }
    private func binding<Value>(_ key: WritableKeyPath<Preferences, Value>) -> Binding<Value> {
        Binding(get: { controller.settings[keyPath: key] },
                set: { value in controller.editSettings { $0[keyPath: key] = value } })
    }

    private func styleBinding<Value>(_ key: WritableKeyPath<CaptionStyle, Value>) -> Binding<Value> {
        Binding(get: { controller.settings.style[keyPath: key] }, set: { value in
            controller.editSettings {
                var style = $0.style
                style[keyPath: key] = value
                $0.appearance = style
            }
        })
    }

    private func styleOptional<Value>(_ key: WritableKeyPath<CaptionStyle, Value?>, default value: Value) -> Binding<Value> {
        Binding(get: { controller.settings.style[keyPath: key] ?? value },
                set: { newValue in
                    controller.editSettings {
                        var style = $0.style
                        style[keyPath: key] = newValue
                        $0.appearance = style
                    }
                })
    }

    private func resetStyle() {
        controller.editSettings {
            let defaults = Preferences()
            $0.appearance = nil
            $0.fontSize = defaults.fontSize
            $0.translatedFontSize = nil
            $0.width = defaults.width
            $0.lines = defaults.lines
            $0.rolling = nil
            $0.retainedCards = nil
            $0.readingHold = nil
            $0.transitions = nil
            $0.adaptivePacing = nil
            $0.silenceHold = nil
            $0.clearAfterSilence = defaults.clearAfterSilence
            $0.tone = defaults.tone
            $0.opacity = defaults.opacity
            $0.anchor = defaults.anchor
            $0.placements = nil
            $0.screen = nil
        }
    }

    private func defaultBinding<Value>(_ key: WritableKeyPath<Preferences, Value?>, default fallback: Value) -> Binding<Value> {
        Binding(get: { controller.settings[keyPath: key] ?? fallback },
                set: { value in controller.editSettings { $0[keyPath: key] = value } })
    }

    private func byteSize(_ bytes: Int64) -> String {
        let formatted = (Double(bytes) / 1_048_576).formatted(.number.precision(.fractionLength(1)).locale(AppStrings.shared.locale))
        return "\(formatted) \(tr("model.mib"))"
    }
}
