import AppKit
import SwiftUI

@main struct CaptionProof {
    @MainActor static func main() throws {
        if #available(macOS 26.0, *), CommandLine.arguments.contains("--glass") { GlassProof.run(); return }
        _ = NSApplication.shared
        let card1 = CaptionCard(id: 1, lines: [CaptionLine(final: "Я открыл окно и вернулся к столу.")], current: false, speaker: 1)
        let card2 = CaptionCard(id: 2, lines: [CaptionLine(final: "Вдалеке послышался короткий звонок.")], current: false, speaker: 2)
        let card3 = CaptionCard(id: 3, lines: [CaptionLine(final: "В конце мы услышали тихое ", draft: "слово «маяк».")],
                                current: true, translation: [CaptionLine(final: "At the end we heard the quiet word “lighthouse.”")], speaker: 1)
        var style = CaptionStyle()
        style.fit = false
        style.preset = .cinema
        let view = CaptionView(cards: [card1, card2, card3], fontSize: 23, translationSize: 29, tone: .white, opacity: 0.86,
                               editing: false, animated: false, style: style, accessibleSolid: false, speakerLabels: true, lanes: false, speakerLabelTitle: "Голос", top: false)
        let width = 790.0
        let height = 275.0
        let light = Color(red: 0.89, green: 0.92, blue: 0.97)
        let dark = Color(red: 0.09, green: 0.13, blue: 0.20)
        let proof = VStack(spacing: 0) {
            view.padding(.horizontal, 53).padding(.bottom, 23)
                .frame(width: width, height: height)
                .background(light)
            view.padding(.horizontal, 53).padding(.bottom, 23)
                .frame(width: width, height: height)
                .background(dark)
        }
        let renderer = ImageRenderer(content: proof)
        renderer.scale = 2
        if let bitmap = renderer.cgImage {
            let image = NSBitmapImageRep(cgImage: bitmap)
            try image.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        } else {
            exit(1)
        }
    }
}
