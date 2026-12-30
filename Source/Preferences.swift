import AppKit
import Foundation

enum CaptionAnchor: String, Codable, CaseIterable { case bottom, top, custom }
enum CaptionTone: String, Codable, CaseIterable { case white, yellow, cyan }
enum AppTheme: String, Codable, CaseIterable {
    case system, light, dark
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

struct CaptionPlacement: Codable {
    let x: Double
    let y: Double
}

struct VoicePreferences: Codable, Equatable {
    var enabled = false
    var voiceOnly: Bool?
    var choices: [String:String] = [:]
    var model = "nano"
    var rate = 1.0
    var adaptiveRate: Bool?
    var level = 0.75
}

struct Preferences: Codable {
    var interfaceLanguage: InterfaceLanguage?
    var speechOutput: VoicePreferences?
    var speech: VoicePreferences { speechOutput ?? VoicePreferences() }
    var theme: AppTheme?
    var language = "ru"
    var automaticLanguage: Bool?
    var source = SourceMode.all
    var applications: [String: String] = [:]
    var manualLanguage: String? { automaticLanguage == true ? nil : language }
    var fontSize = 34.0
    var translatedFontSize: Double?
    var translationSize: Double { min(80, max(18, translatedFontSize ?? 42)) }
    var width = 760.0
    var opacity = 0.78
    var lines = 2
    var tone = CaptionTone.white
    var anchor = CaptionAnchor.bottom
    var screen: String?
    var x = 0.5
    var y = 0.12
    var placements: [String: CaptionPlacement]?
    var rolling: Bool?
    var retainedCards: Int?
    var readingHold: Double?
    var transitions: Bool?
    var translation: TranslationPreferences?
    var appearance: CaptionStyle?
    // CAM++ is kept for offline evaluation. Re-enable only after the streaming
    // speaker replay can separate short answers and stop splitting a monologue.
    static let speakerSeparationAvailable = false
    var speakerColors: Bool?
    var useSpeakerColors: Bool { Self.speakerSeparationAvailable && speakerColors == true }
    func useSpeakerLanes(preview: Bool) -> Bool {
        Self.speakerSeparationAvailable && style.lanes && (speakerColors == true || preview)
    }
    var speakerLabels: Bool?
    var style: CaptionStyle { appearance ?? CaptionStyle() }
    var mt: TranslationPreferences { translation ?? TranslationPreferences() }
    var previousCards: Int { (rolling ?? true) ? min(2, max(1, retainedCards ?? 2)) : 0 }
    var hold: Double { min(9, max(2, readingHold ?? 4)) }
    var adaptivePacing: Bool?
    var silenceHold: Double?
    var holdForSilence: Double { min(14, max(3, silenceHold ?? 7)) }
    var clearAfterSilence = true
    var shortcutEnabled = true
    var shortcut = Shortcut.standard
    var sound = true
    var hud = true

    static func read(from root: URL) -> Self {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("Settings.json")),
              var settings = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        if !Self.speakerSeparationAvailable {
            settings.speakerColors = false
            if settings.style.lanes { settings.appearance?.speakerPlacement = .stack }
        }
        settings.fontSize = min(max(settings.fontSize, 18), 64)
        settings.width = min(max(settings.width, 360), 1400)
        settings.opacity = min(max(settings.opacity, 0.15), 1)
        settings.lines = min(max(settings.lines, 1), 3)
        settings.x = min(max(settings.x, 0), 1)
        settings.y = min(max(settings.y, 0), 1)
        return settings
    }

    func write(to root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: root.appendingPathComponent("Settings.json"), options: .atomic)
    }
}
