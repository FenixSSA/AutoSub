import AppKit
import SwiftUI

enum CaptionPreset: String, Codable, CaseIterable { case glass, cinema, minimal, custom }
enum CaptionWeight: String, Codable, CaseIterable {
    case medium, semibold, bold
    var appKit: NSFont.Weight {
        switch self { case .medium: .medium; case .semibold: .semibold; case .bold: .bold }
    }
    var swiftUI: Font.Weight {
        switch self { case .medium: .medium; case .semibold: .semibold; case .bold: .bold }
    }
}
enum CaptionAlignment: String, Codable, CaseIterable {
    case left, center, right
    var text: TextAlignment {
        switch self { case .left: .leading; case .center: .center; case .right: .trailing }
    }
    var frame: Alignment {
        switch self { case .left: .leading; case .center: .center; case .right: .trailing }
    }
    var horizontal: HorizontalAlignment {
        switch self { case .left: .leading; case .center: .center; case .right: .trailing }
    }
}
enum CaptionTint: String, Codable, CaseIterable {
    case neutral, blue, teal
    var color: Color {
        switch self {
        case .neutral: Color(red: 0.12, green: 0.14, blue: 0.19)
        case .blue: Color(red: 0.15, green: 0.21, blue: 0.48)
        case .teal: Color(red: 0.08, green: 0.36, blue: 0.38)
        }
    }
}
enum SpeakerPlacement: String, Codable, CaseIterable { case stack, lanes }
enum GlassVariant: String, Codable, CaseIterable { case clear, regular }
enum SubtitleContrast: String, Codable, CaseIterable { case auto, light, dark }
enum CaptionStackDirection: String, Codable, CaseIterable { case up, down }
enum CaptionMovement: String, Codable, CaseIterable {
    case none, fade, up, down, left, right
    var transition: AnyTransition {
        switch self {
        case .none: .identity
        case .fade: .opacity
        case .up: .offset(y: -12).combined(with: .opacity)
        case .down: .offset(y: 12).combined(with: .opacity)
        case .left: .offset(x: -14).combined(with: .opacity)
        case .right: .offset(x: 14).combined(with: .opacity)
        }
    }
}

struct CaptionStyle: Codable, Equatable {
    var preset = CaptionPreset.glass
    var material = CaptionPreset.glass
    var weight = CaptionWeight.semibold
    var alignment = CaptionAlignment.center
    var tint = CaptionTint.neutral
    var direction = CaptionStackDirection.up
    var enter = CaptionMovement.down
    var leave = CaptionMovement.up
    var duration = 0.20
    var gap = 6.0
    var radius = 14.0
    var inset = 16.0
    var verticalOffset = 36.0
    var widthFraction = 0.56
    var fit = true
    var economical = false
    var speakerPlacement: SpeakerPlacement?
    var laneFraction: Double?
    var previewVoices: Int?
    var glassVariant: GlassVariant?
    var contrast: SubtitleContrast?
    var glassStrength: Double?
    var glassOpacity: Double {
        min(1, max(0, glassStrength ?? (glassVariant == .regular ? 0.90 : 0.44)))
    }
    var lanes: Bool { speakerPlacement == .lanes }
    var lanesWidth: Double { laneFraction ?? 0.94 }
    var previewSpeakerCount: Int { min(3, max(1, previewVoices ?? 3)) }

    var background: CaptionPreset { preset == .custom ? material : preset }
}
