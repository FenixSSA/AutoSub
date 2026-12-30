import AppKit
import SwiftUI

// A 400 ms beat reveals words within a card. Only a change of cue starts a
// transition. Timestamps and IDs continue across the end of each loop.
struct CaptionDemo {
    let beat: Int
    private static let starts = [0, 5, 9, 13, 19, 24, 29]
    private static let period = 44

    func cards(_ prefs: Preferences, width: CGFloat, mode: TranslationMode) -> [CaptionCard] {
        let starts = Self.starts
        let cycle = beat / Self.period
        let index = starts.lastIndex { $0 <= beat % Self.period } ?? 0
        let active = cycle * starts.count + index
        func start(_ i: Int) -> Int {
            i / starts.count * Self.period + starts[i % starts.count]
        }
        if prefs.clearAfterSilence && Double(beat - start(active) - 3) * 0.4 >= prefs.holdForSilence { return [] }
        func lines(_ text: String, _ size: CGFloat, _ age: Int) -> [CaptionLine] {
            let words = text.split(separator: " ")
            let visible = age >= 2 ? text : words.prefix(age == 0 ? 1 : max(2,words.count - 1)).joined(separator: " ")
            let layout = CaptionLayout(width: max(32, width - prefs.style.inset * 2 - 2),
                                       font: .systemFont(ofSize: size, weight: prefs.style.weight.appKit),
                                       lineLimit: prefs.lines)
            return layout.wrapTranslation(visible).map { age < 3 ? CaptionLine(draft: $0.text) : $0 }
        }
        return (max(0, active - prefs.previousCards)...active).compactMap { i in
            if i < active, Double(beat - start(i + 1)) * 0.4 >= prefs.hold { return nil }
            let cue = i % starts.count
            let age = beat - start(i)
            let source = tr(cue == 0 ? "sample.speech" : "sample.speech.\(cue)")
            let target = tr(cue == 0 ? "sample.translation" : "sample.translation.\(cue)")
            let original = lines(source, prefs.fontSize, age)
            let translation = lines(target, prefs.translationSize, age)
            return CaptionCard(id: (1 << 60) + UInt64(i), lines: mode == .translated ? translation : original,
                               current: i == active, translation: mode == .both ? translation : [],
                               translationOnly: mode == .translated)
        }
    }
}

// The settings sample shares the panel renderer, without starting audio or translation.
struct CaptionSample: View {
    let preferences: Preferences
    let demo: CaptionDemo?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { geometry in
            let scale = min(0.64, geometry.size.width / 960)
            let original = CaptionLine(final: tr("sample.speech"))
            let translated = CaptionLine(final: tr("sample.translation"))
            let preview = CaptionCard(id: 1, lines: [original], current: true, translation: [translated])
            let header = preferences.anchor == .top
            ZStack {
                landscape
                if let demo {
                    playing(demo, in: geometry.size)
                } else {
                    CaptionView(cards: [preview], fontSize: preferences.fontSize * scale,
                            translationSize: preferences.translationSize * scale,
                            tone: preferences.tone, opacity: preferences.opacity,
                            editing: false, animated: false, style: sampleStyle,
                            accessibleSolid: reduceTransparency || contrast == .increased,
                            speakerLabels: false, lanes: false, speakerLabelTitle: "", top: header)
                    .frame(width: max(110, (geometry.size.width - 20) * preferences.style.widthFraction))
                    .padding(header ? .top : .bottom, 10 + preferences.style.verticalOffset * 0.1)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .frame(height: 128)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.09)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("sample.label"))
    }

    private func playing(_ demo: CaptionDemo, in size: CGSize) -> some View {
        // Reserve a constant height for the whole stack so arriving words never
        // resize the landscape, or push the controls below it.
        let prefs = preferences
        let count = CGFloat(prefs.previousCards + 1)
        let fontHeight = switch prefs.mt.mode {
        case .off: prefs.fontSize
        case .translated: prefs.translationSize
        case .both: prefs.fontSize + prefs.translationSize
        }
        let height = count * (fontHeight * 1.27 + 22) + (count - 1) * prefs.style.gap
        let width = max(110, (size.width - 20) * prefs.style.widthFraction)
        let scale = max(0.01, min(size.width / 960, (size.height - 16) / height))
        let header = prefs.anchor == .top
        let custom = prefs.anchor == .custom
        let place = prefs.placements?[prefs.screen ?? NSScreen.main?.displayID ?? ""] ?? CaptionPlacement(x: prefs.x, y: prefs.y)
        let available = max(0, size.height - 16 - height * scale)
        let y = custom ? (0.5 - place.y) * available
            : (header ? 1.0 : -1.0) * (8 + min(available, prefs.style.verticalOffset * 0.1))
        return CaptionView(cards: demo.cards(prefs, width: width / scale, mode: prefs.mt.mode),
                           fontSize: prefs.fontSize, translationSize: prefs.translationSize,
                           tone: prefs.tone, opacity: prefs.opacity, editing: false,
                           animated: (prefs.transitions ?? true) && !reduceMotion,
                           style: prefs.style, accessibleSolid: reduceTransparency || contrast == .increased,
                           speakerLabels: false, lanes: false, speakerLabelTitle: "", top: header)
            .frame(width: width / scale, height: custom ? height : size.height / scale)
            .scaleEffect(scale)
            .frame(width: width, height: size.height)
            .offset(x: custom ? (place.x - 0.5) * (size.width - width - 20) : 0, y: y)
    }

    private var sampleStyle: CaptionStyle {
        var style = preferences.style
        style.inset *= 0.65
        style.radius *= 0.75
        return style
    }

    private var landscape: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let bounds = Path(CGRect(origin: .zero, size: size))
            context.fill(bounds, with: .linearGradient(Gradient(colors: [
                Color(red: 0.14, green: 0.25, blue: 0.53), Color(red: 0.57, green: 0.54, blue: 0.76),
                Color(red: 0.99, green: 0.72, blue: 0.59), Color(red: 0.96, green: 0.56, blue: 0.41)
            ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: h * 0.85)))
            let sun = CGPoint(x: w * 0.74, y: h * 0.43)
            context.fill(bounds, with: .radialGradient(Gradient(colors: [.orange.opacity(0.72), .clear]),
                                                       center: sun, startRadius: 4, endRadius: w * 0.46))
            context.fill(Path(ellipseIn: CGRect(x: sun.x-13, y: sun.y-13, width: 26, height: 26)),
                         with: .color(Color(red: 1, green: 0.91, blue: 0.77)))
            func ridge(_ heights: [Double], _ color: Color) {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: h))
                for (index, value) in heights.enumerated() {
                    path.addLine(to: CGPoint(x: w * Double(index) / Double(heights.count - 1), y: h * value))
                }
                path.addLine(to: CGPoint(x: w, y: h))
                path.closeSubpath()
                context.fill(path, with: .color(color))
            }
            ridge([0.32,0.34,0.42,0.41,0.46,0.42,0.47,0.44,0.51,0.49,0.53,0.58,0.51,0.55,0.60,0.62,0.58,0.54,0.49,0.51,0.47,0.40,0.42],
                  Color(red: 0.40, green: 0.35, blue: 0.58).opacity(0.58))
            ridge([0.22,0.31,0.32,0.4,0.44,0.49,0.45,0.56,0.58,0.62,0.73,0.77,0.74,0.69,0.64,0.68,0.61,0.55,0.45,0.47,0.42],
                  Color(red: 0.21, green: 0.21, blue: 0.44).opacity(0.83))
            ridge([0.54,0.56,0.61,0.56,0.62,0.65,0.71,0.73,0.77,0.82,0.80,0.87,0.90,0.83,0.8,0.69,0.57,0.58,0.49,0.47,0.39,0.32],
                  Color(red: 0.09, green: 0.13, blue: 0.29))
        }
        .accessibilityHidden(true)
    }
}
