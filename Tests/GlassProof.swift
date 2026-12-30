import AppKit
import ScreenCaptureKit
import SwiftUI

// Test-only artwork, never captures the desktop or other processes.
private struct ProofScene: View {
    let cards: [CaptionCard]
    let style: CaptionStyle
    var lighting: [Color]? = nil
    var body: some View {
        ZStack {
            if let lighting {
                LinearGradient(colors: lighting, startPoint: .leading, endPoint: .trailing)
            } else {
            LinearGradient(colors: [Color(red: 0.09, green: 0.18, blue: 0.36),
                                    Color(red: 0.27, green: 0.55, blue: 0.58),
                                    Color(red: 0.97, green: 0.74, blue: 0.53)],
                           startPoint: .leading, endPoint: .trailing)
            HStack(spacing: 16) {
                ForEach(0..<24, id: \.self) { _ in
                    Rectangle().fill(.white.opacity(0.34)).frame(width: 5)
                }
            }
            .rotationEffect(.degrees(-12))
            }
            CaptionView(cards: cards, fontSize: 25, translationSize: 30, tone: .white, opacity: 0.78,
                        editing: false, animated: true, style: style, accessibleSolid: false,
                        speakerLabels: false, lanes: false, speakerLabelTitle: "Голос", top: false)
                .padding(20)
        }.frame(width: 520, height: 220)
    }
}

@available(macOS 26.0, *)
@MainActor enum GlassProof {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await verify() }
            catch { print("FAIL glass proof: \(error)"); exit(1) }
            exit(0)
        }
        app.run()
    }

    static func verify() async throws {
        let panel = FloatingPanel()
        panel.setContentSize(NSSize(width: 520, height: 220))
        if let screen = NSScreen.main {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.minX + 40, y: screen.visibleFrame.maxY - 40))
        }
        let card = CaptionCard(id: 1, lines: [CaptionLine(final: "Вечерний поезд")], current: true)
        let third = CaptionCard(id: 3, lines: [CaptionLine(final: "Успеваем!")], current: true)
        let other = CaptionCard(id: 2, lines: [CaptionLine(final: "Будет через пять минут.")], current: true)
        func scene(_ cards: [CaptionCard], _ strength: Double? = nil) -> ProofScene {
            var style = CaptionStyle()
            style.duration = 0.275
            style.fit = false
            style.glassStrength = strength
            return ProofScene(cards: cards, style: style)
        }
        let host = NSHostingView(rootView: scene([]))
        host.sizingOptions = []
        panel.contentView = host
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(260))
        let list = try await SCShareableContent.currentProcess
        guard let window = list.windows.first(where: { Int($0.windowID) == panel.windowNumber }) else {
            throw CocoaError(.fileReadNoPermission)
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = 1040
        config.height = 440
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        func sample(_ name: String, delay: Int = 400) async throws -> NSBitmapImageRep {
            try await Task.sleep(for: .milliseconds(delay))
            let cg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let output = NSBitmapImageRep(cgImage: cg)
            try output.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "build/Glass-\(name).png"))
            return output
        }
        let back = try await sample("empty", delay: 10)
        host.rootView = scene([card], 1)
        let full = try await sample("full")
        host.rootView = scene([card])
        let standard = try await sample("default")
        host.rootView = scene([card], 0)
        let off = try await sample("off")
        host.rootView = scene([card, other])
        let two = try await sample("two")
        host.rootView = scene([other])
        _ = try await sample("mid", delay: 112)
        let settled = try await sample("settled")
        var fitted = CaptionStyle()
        fitted.duration = 0.275
        host.rootView = ProofScene(cards: [card, other, third], style: fitted)
        let three = try await sample("fitted")
        for i in 0..<8 {
            host.rootView = scene(i.isMultiple(of: 2) ? [card, other] : [other])
            try await Task.sleep(for: .milliseconds(82))
        }
        host.rootView = scene([])
        let end = try await sample("end", delay: 600)
        func difference(_ img: NSBitmapImageRep, _ ys: Range<Int>) -> Double {
            var total = 0.0, count = 0
            for y in stride(from: ys.lowerBound, to: ys.upperBound, by: 2) {
                for x in stride(from: 40, to: 1000, by: 3) where x < 220 || x > 820 {
                    let p = img.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                    let q = back.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                    total += abs(p.redComponent-q.redComponent) + abs(p.greenComponent-q.greenComponent) + abs(p.blueComponent-q.blueComponent)
                    count += 1
                }
            }
            return total * 255 / Double(3 * count)
        }
        let maxEffect = difference(full, 304..<400)
        let normal = difference(standard, 304..<400)
        let zero = difference(off, 304..<400)
        let old = difference(settled, 172..<282)
        let empty = difference(end, 0..<440)
        print("glass mean absolute background change (8-bit RGB) full=\(maxEffect) default=\(normal) off=\(zero) removedCard=\(old) empty=\(empty)")
        func glyphs(_ bitmap: NSBitmapImageRep, _ rows: Range<Int>) -> Int {
            var count = 0
            for y in stride(from: rows.lowerBound, to: rows.upperBound, by: 2) {
                for x in stride(from: 320, to: 720, by: 2) {
                    let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                    if color.redComponent > 0.95 && color.greenComponent > 0.95 && color.blueComponent > 0.95 { count += 1 }
                }
            }
            return count
        }
        let upper = glyphs(two, 205..<290)
        let lower = glyphs(two, 310..<395)
        print("two cards, foreground samples top=\(upper) bottom=\(lower)")
        let fittedRows = [100..<184, 205..<290, 310..<395].map { glyphs(three, $0) }
        print("three fitted cards, foreground samples by row=\(fittedRows)")
        guard upper > 200, lower > 200, fittedRows.allSatisfy({ $0 > 200 }),
              glyphs(off, 310..<395) > 200, maxEffect > 1, normal < maxEffect * 0.85, normal > 0.5, zero < 0.5,
              old < 0.5, empty < 0.5, !panel.isKeyWindow, panel.ignoresMouseEvents else {
            print("FAIL transparency, caption position or removal checks")
            exit(1)
        }
        print("PASS glass strength, removal, repeated transitions and nonactivating panel")
        func brightness(_ rep:NSBitmapImageRep, _ x:Int, _ y:Int) -> Double {
            let c=rep.colorAt(x:x,y:y)!.usingColorSpace(.sRGB)!
            return 0.213*c.redComponent + 0.715*c.greenComponent + 0.072*c.blueComponent
        }
        for dark in [false,true] {
            panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let label = dark ? "Dark" : "Light"
            for (name,colors) in [("White",[Color.white,.white]),("Black",[.black,.black]),
                                   ("Gradient",[.black,.yellow,.white]),("WhiteAgain",[.white,.white])] {
                var test = scene([card])
                test.lighting = colors
                host.rootView = test
                let frame = try await sample(label + name, delay: 170)
                let base = brightness(frame,115,350)
                let range = stride(from:320,to:720,by:3).flatMap { x in
                    stride(from:325,to:382,by:3).map { brightness(frame,x,$0) }
                }
                print(label,name,"surface",base,"ink range",range.min()!,range.max()!)
                if name.hasPrefix("White") && base >= 0.999 { exit(1) }
                if name == "Black" && base <= 0.001 { exit(1) }
            }
        }
        print("PASS background response in both appearances")
    }
}
