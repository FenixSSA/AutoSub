import AppKit
import SwiftUI
import AVFoundation

extension NSScreen {
    var displayID: String {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue ?? localizedName
    }
}

@MainActor final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications, .ignoresCycle]
        animationBehavior = .none
    }
}

struct CaptionView: View, Equatable {
    let cards: [CaptionCard]
    let fontSize: CGFloat
    let translationSize: CGFloat
    let tone: CaptionTone
    let opacity: Double
    let editing: Bool
    let animated: Bool
    let style: CaptionStyle
    let accessibleSolid: Bool
    let speakerLabels: Bool
    let lanes: Bool
    let speakerLabelTitle: String
    let top: Bool

    private var glass: Bool { style.background == .glass && !style.economical && !accessibleSolid }
    private var lightInk: Bool { style.contrast != .light }
    // A translucent neutral layer mixes with the actual composited backdrop.
    // It lifts blacks and reduces highlights without sampling any screen pixels.
    private var surface: Color {
        switch style.contrast ?? .auto {
        case .light: .white
        case .dark: .black
        case .auto: Color(white: 0.27)
        }
    }
    private var glassTintStrength: Double {
        switch style.contrast ?? .auto {
        case .light: 0.78
        case .dark: 0.55
        case .auto: style.glassVariant == .regular ? 0.32 : 0.11
        }
    }

    var body: some View {
        // Independently moving captions must not morph into each other.
        stack
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: top ? .top : .bottom)
        .overlay(alignment: .bottomTrailing) {
            if editing {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(8)
            }
        }
    }

    private var stack: some View {
        let ordered = style.direction == .up ? cards : Array(cards.reversed())
        return Group {
            if lanes {
                HStack(alignment: top ? .top : .bottom, spacing: max(12, style.gap * 2)) {
                    ForEach([2, 3, 1], id: \.self) { speaker in
                        column(ordered.filter { ($0.speaker ?? 3) == speaker })
                            .frame(maxWidth: .infinity)
                    }
                }
            } else {
                column(ordered)
            }
        }
        .animation(animated ? .easeInOut(duration: style.duration) : nil, value: ordered.map(\.id))
        .animation(animated && lanes ? .easeInOut(duration: style.duration) : nil,
                   value: ordered.map(\.speaker))
    }

    private func column(_ ordered: [CaptionCard]) -> some View {
        VStack(alignment: .center, spacing: style.gap) {
            ForEach(ordered) { card in
                material(for: card)
                    .transition(animated ? .asymmetric(insertion: style.enter.transition,
                                                       removal: style.leave.transition) : .identity)
            }
        }
    }

    @ViewBuilder private func material(for card: CaptionCard) -> some View {
        let radius = glass && style.preset == .glass ? max(18, style.radius) : style.radius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let accent = speakerAccent(card.speaker)
        let content = text(for: card, accent: accent)
            .overlay {
                if let accent {
                    shape.strokeBorder(accent.opacity(accessibleSolid ? 0.85 : 0.50), lineWidth: 1.5)
                }
            }
        if #available(macOS 26.0, *), glass {
            // The glass and rim fade together. Keep glyphs outside the material
            // so changing its strength never dims the actual captions.
            content.background {
                if style.glassOpacity > 0 {
                    Color.clear
                        .glassEffect(materialGlass, in: shape)
                        .glassEffectTransition(.identity)
                        .overlay { shape.fill(surface.opacity(glassTintStrength)) }
                        .overlay {
                            shape.strokeBorder(
                                LinearGradient(stops: [
                                    .init(color: .white, location: 0),
                                    .init(color: .white.opacity(0.54), location: 0.065),
                                    .init(color: .black.opacity(0.50), location: 0.24),
                                    .init(color: .black.opacity(0.62), location: 0.50),
                                    .init(color: .black.opacity(0.50), location: 0.76),
                                    .init(color: .white.opacity(0.54), location: 0.935),
                                    .init(color: .white, location: 1)
                                ], startPoint: .top, endPoint: .bottom),
                                lineWidth: 1
                            )
                        }
                        .opacity(style.glassOpacity)
                        .allowsHitTesting(false)
                }
            }
        } else if style.background == .minimal && !accessibleSolid {
            content
        } else {
            content
                .background(surface.opacity(max(accessibleSolid ? 0.97 : 0.55, opacity)), in: shape)
                .overlay { shape.strokeBorder(.white.opacity(editing || accessibleSolid ? 0.52 : 0.14)) }
        }
    }

    @available(macOS 26.0, *)
    private var materialGlass: Glass {
        if style.glassVariant == .regular {
            return .regular.tint(style.tint.color.opacity(0.24))
        }
        if style.preset == .custom && style.tint != .neutral {
            return .clear.tint(style.tint.color.opacity(0.22))
        }
        return .clear
    }

    private func speakerAccent(_ label: Int?) -> Color? {
        switch label {
        case 1: return Color(red: 0.33, green: 0.93, blue: 0.87)
        case 2: return Color(red: 1, green: 0.72, blue: 0.37)
        case 3: return Color(red: 0.83, green: 0.69, blue: 1)
        default: return nil
        }
    }

    private func text(for card: CaptionCard, accent: Color?) -> some View {
        let bright: Color = switch tone {
        case .white: .white
        case .yellow: Color(red: 1, green: 0.89, blue: 0.54)
        case .cyan: Color(red: 0.68, green: 0.95, blue: 1)
        }
        let dark: Color = switch tone {
        case .white: .black
        case .yellow: Color(red: 0.29, green: 0.16, blue: 0.01)
        case .cyan: Color(red: 0.01, green: 0.18, blue: 0.22)
        }
        let color = lightInk ? bright : dark
        let translation = lightInk ? Color(red: 0.76, green: 0.91, blue: 1) : Color(red: 0.02, green: 0.15, blue: 0.30)
        let shadow: Color = lightInk ? .black : .white
        return VStack(alignment: style.alignment.horizontal, spacing: 1) {
            if speakerLabels, let accent, let speaker = card.speaker {
                Text(speakerLabelTitle + " " + String(speaker))
                    .font(.system(size: max(11, fontSize * 0.37), weight: .semibold))
                    .foregroundStyle(accent)
            }
            ForEach(Array(card.lines.enumerated()), id: \.offset) { _, line in
                (Text(line.final).foregroundStyle(color.opacity(card.current ? 1 : 0.94))
                 + Text(line.draft).foregroundStyle(color.opacity(0.86)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.24)
            }
            ForEach(Array(card.translation.enumerated()), id: \.offset) { _, line in
                Text(line.text)
                    .foregroundStyle(translation.opacity(line.draft.isEmpty ? 1 : 0.84))
                    .font(.system(size: translationSize, weight: style.weight.swiftUI))
                    .lineLimit(1)
                    .minimumScaleFactor(0.24)
            }
        }
        .font(.system(size: card.translationOnly ? translationSize : fontSize, weight: style.weight.swiftUI))
        .shadow(color: shadow.opacity(0.94), radius: style.background == .minimal ? 3 : 1.3, y: 1)
        .shadow(color: shadow.opacity(0.78), radius: 1, y: -0.6)
        .multilineTextAlignment(style.alignment.text)
        .frame(maxWidth: style.fit && !editing ? nil : .infinity, alignment: style.alignment.frame)
        .padding(.horizontal, style.inset)
        .padding(.vertical, 9)
    }
}

@MainActor private final class DragSurface: NSView {
    var isMoving = false
    var resize: ((Double) -> Void)?
    var finish: (() -> Void)?
    private var initialX: CGFloat?
    private var initialWidth: CGFloat = 0
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let point = convert(event.locationInWindow, from: nil)
        if point.x >= bounds.maxX - 32 && point.y <= 32 {
            initialX = NSEvent.mouseLocation.x
            initialWidth = window.frame.width
        } else {
            isMoving = true
            window.performDrag(with: event)
            isMoving = false
            finish?()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let initialX, let window, let screen = window.screen else { return }
        let maxWidth = min(1400, screen.visibleFrame.width - 36)
        resize?(min(maxWidth, max(360, initialWidth + NSEvent.mouseLocation.x - initialX)))
    }

    override func mouseUp(with event: NSEvent) {
        guard initialX != nil else { return }
        initialX = nil
        finish?()
    }

    override func resetCursorRects() {
        let grip = NSRect(x: max(0, bounds.maxX - 32), y: 0, width: 32, height: 32)
        addCursorRect(bounds, cursor: .openHand)
        addCursorRect(grip, cursor: .resizeLeftRight)
    }
}

@MainActor final class OverlayController: NSObject, NSWindowDelegate {
    private let panel = FloatingPanel()
    private let hud = FloatingPanel()
    private var captionView: NSHostingView<CaptionView>?
    private let dragSurface = DragSurface()
    private var editing = false
    private var storedFrame: NSRect?
    private var preferredScreen: String?
    private var hideHUD: Task<Void, Never>?
    private var sounds: [Bool: AVAudioPlayer] = [:]
    var captionsVisible: Bool { panel.isVisible && panel.isOnActiveSpace }
    var moved: ((Double, Double, String) -> Void)?
    var resized: ((Double, Double) -> Void)?
    var dragFinished: (() -> Void)?

    override init() {
        super.init()
        panel.delegate = self
        panel.title = tr("page.overlay")
        hud.title = "AutoSub"
        hud.level = .statusBar
        dragSurface.resize = { [weak self] width in
            guard let self, let screen = self.panel.screen else { return }
            self.resized?(width, screen.visibleFrame.width)
        }
        dragSurface.finish = { [weak self] in self?.dragFinished?() }
    }

    func prepareSounds() {
        for (active, name) in [(true, "Enabled"), (false, "Disabled")] where sounds[active] == nil {
            if let file = Bundle.main.url(forResource: name, withExtension: "wav"),
               let player = try? AVAudioPlayer(contentsOf: file) {
                player.volume = 0.35
                player.prepareToPlay()
                sounds[active] = player
            }
        }
    }

    func layout(_ preferences: Preferences, screen: NSScreen?, translated: Bool = false,
                previewLanes: Bool = false) -> CaptionLayout {
        let width = panelWidth(preferences, screen: screen, previewLanes: previewLanes)
        let lanes = preferences.useSpeakerLanes(preview: previewLanes)
        let usable = lanes ? (width - 2 * max(12, preferences.style.gap * 2)) / 3 : width
        return CaptionLayout(width: max(32, usable - preferences.style.inset * 2 - 2),
                             font: .systemFont(ofSize: translated ? preferences.translationSize : preferences.fontSize,
                                               weight: preferences.style.weight.appKit),
                             lineLimit: preferences.lines)
    }

    func panelWidth(_ preferences: Preferences, screen: NSScreen?, previewLanes: Bool = false) -> Double {
        guard let visible = screen?.visibleFrame.width else { return preferences.width }
        let lanes = preferences.useSpeakerLanes(preview: previewLanes)
        let fraction = lanes ? preferences.style.lanesWidth : preferences.style.widthFraction
        return max(170, min(visible - 32, 1800, visible * fraction))
    }

    func update(_ captions: [CaptionCard], _ preferences: Preferences, editing: Bool, previewing: Bool,
                screen: NSScreen?) {
        if self.editing != editing {
            self.editing = editing
            panel.ignoresMouseEvents = !editing
            if !editing { dragSurface.removeFromSuperview() }
        }
        guard !captions.isEmpty || editing || previewing else {
            if panel.isVisible { panel.orderOut(nil) }
            // Do not retain a removed card or its in-flight transition across a pause.
            if captionView != nil {
                panel.contentView = nil
                captionView = nil
            }
            return
        }
        guard let screen else { return }
        let visible = screen.visibleFrame
        let lanes = preferences.useSpeakerLanes(preview: previewing)
        let width = panelWidth(preferences, screen: screen, previewLanes: previewing)
        let bilingual = !editing && preferences.mt.mode == .both && (previewing || captions.contains { !$0.translation.isEmpty })
        let effectiveFont = preferences.mt.mode == .off ? preferences.fontSize
            : max(preferences.fontSize, preferences.translationSize)
        let scale = bilingual ? preferences.fontSize + preferences.translationSize : effectiveFont
        let labelHeight = preferences.useSpeakerColors && (preferences.speakerLabels ?? true)
            ? max(13, preferences.fontSize * 0.46) : 0
        let singleHeight = ceil(scale * 1.18 * Double(preferences.lines) + 21 + labelHeight)
        let count = editing ? 1 : preferences.previousCards + 1
        let height = min(visible.height - 32, singleHeight * Double(count) + Double(count - 1) * preferences.style.gap)
        let minX = visible.minX + 12
        let minY = visible.minY + 16
        let horizontal = max(0, visible.width - width - 24)
        let vertical = max(0, visible.height - height - 32)
        let placement = preferences.placements?[screen.displayID] ?? CaptionPlacement(x: preferences.x, y: preferences.y)
        let x = preferences.anchor == .custom ? minX + horizontal * placement.x : visible.midX - width / 2
        let y = switch preferences.anchor {
        case .bottom: minY + min(vertical, preferences.style.verticalOffset)
        case .top: minY + max(0, vertical - preferences.style.verticalOffset)
        case .custom: minY + vertical * placement.y
        }

        var cards = captions
        if editing || previewing {
            let examples: [String]
            if editing { examples = ["overlay.drag"] }
            else if lanes {
                examples = Array(["speaker.previewOne", "speaker.previewTwo", "speaker.previewThree"]
                    .prefix(preferences.style.previewSpeakerCount))
            } else if preferences.mt.mode == .translated {
                examples = ["overlay.previewTranslated"]
            } else {
                examples = Array(["overlay.previewFirst", "overlay.previewSecond", "overlay.previewText"].suffix(count))
            }
            cards = examples.enumerated().map { item in
                let words = tr(item.element).split(separator: " ").enumerated().map { index, word in
                    TimedWord(text: String(word), start: Double(index) * 0.28, end: Double(index + 1) * 0.28, join: nil)
                }
                let current = item.offset == examples.count - 1
                let layout = layout(preferences, screen: screen, previewLanes: previewing)
                let preview = current && !editing
                    ? layout.firstPage(confirmed: [], partial: words)
                    : layout.firstPage(confirmed: words, partial: [])
                let translated = preferences.mt.mode == .both && current && !editing
                    ? self.layout(preferences, screen: screen, translated: true, previewLanes: previewing).wrapTranslation(tr("overlay.previewTranslated")) : []
                return CaptionCard(id: UInt64.max - 8 + UInt64(item.offset), lines: preview.lines,
                                   current: current, translation: translated, translationOnly: preferences.mt.mode == .translated && !editing,
                                   speaker: !editing && (preferences.useSpeakerColors || lanes)
                                       ? (lanes ? item.offset + 1 : (item.offset % 2) + 1) : nil)
            }
        }
        let view = CaptionView(cards: cards, fontSize: preferences.fontSize, translationSize: preferences.translationSize,
                               tone: preferences.tone,
                               opacity: preferences.opacity, editing: editing,
                               animated: (preferences.transitions ?? true)
                                   && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !editing,
                               style: preferences.style,
                               accessibleSolid: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                                   || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
                               speakerLabels: (preferences.useSpeakerColors || (lanes && previewing))
                                   && (preferences.speakerLabels ?? true),
                               lanes: lanes,
                               speakerLabelTitle: tr("speaker.label"), top: preferences.anchor == .top)
        if let captionView {
            if captionView.rootView != view { captionView.rootView = view }
        }
        else {
            let hosted = NSHostingView(rootView: view)
            hosted.sizingOptions = []
            panel.contentView = hosted
            captionView = hosted
        }
        if editing, let captionView, dragSurface.superview == nil {
            dragSurface.frame = captionView.bounds
            dragSurface.autoresizingMask = [.width, .height]
            captionView.addSubview(dragSurface)
        }

        let frame = NSRect(x: x, y: y, width: width, height: height).integral
        if !dragSurface.isMoving && frame != storedFrame {
            storedFrame = frame
            panel.setFrame(frame, display: true)
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func windowDidMove(_ notification: Notification) {
        guard editing, let screen = panel.screen, panel.frame != storedFrame else { return }
        let f = screen.visibleFrame
        let rect = panel.frame
        storedFrame = rect
        preferredScreen = screen.displayID
        let x = (rect.minX - f.minX - 12) / max(1, f.width - rect.width - 24)
        let y = (rect.minY - f.minY - 16) / max(1, f.height - rect.height - 32)
        moved?(min(max(0, x), 1), min(max(0, y), 1), screen.displayID)
    }

    func signal(active: Bool, preferences: Preferences, allowSound: Bool) {
        if preferences.sound && allowSound {
            prepareSounds()
            sounds[active]?.currentTime = 0
            sounds[active]?.play()
        }
        guard preferences.hud else { return }
        presentHUD(active ? "hud.enabled" : "hud.disabled", icon: active ? "captions.bubble.fill" : "captions.bubble",
                   preferences: preferences)
    }

    func presentHUD(_ key: String, icon: String, preferences: Preferences) {
        guard preferences.hud, let screen = target(preferences.screen) else { return }
        hideHUD?.cancel()
        let view = Label(tr(key), systemImage: icon)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(2)
            .padding(.horizontal, 18)
            .frame(width: 308, height: 56)
            .background(.black.opacity(0.91), in: RoundedRectangle(cornerRadius: 15))
            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.19)) }
        hud.contentView = NSHostingView(rootView: view)
        let bounds = screen.visibleFrame
        var frame = NSRect(x: bounds.midX - 154, y: bounds.maxY - 94, width: 308, height: 56)
        if panel.isVisible && frame.intersects(panel.frame) { frame.origin.y = bounds.minY + 42 }
        hud.setFrame(frame, display: true)
        hud.alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0
        hud.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            hud.animator().alphaValue = 1
        }
        hideHUD = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self else { return }
            await NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.16
                self.hud.animator().alphaValue = 0
            }
            try? await Task.sleep(for: .milliseconds(180))
            if !Task.isCancelled { hud.orderOut(nil) }
        }
    }

    func target(_ explicit: String?) -> NSScreen? {
        let screens = NSScreen.screens
        if let explicit, let screen = screens.first(where: { $0.displayID == explicit }) { return screen }
        if screens.count > 1,
           let active = NSWorkspace.shared.frontmostApplication,
           active.bundleIdentifier != Bundle.main.bundleIdentifier,
           let origin = screens.first?.frame.maxY,
           let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]],
           let window = windows.first(where: {
               ($0[kCGWindowOwnerPID as String] as? Int32) == active.processIdentifier
                   && ($0[kCGWindowLayer as String] as? Int) == 0
           }),
           let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
           let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"],
           let screen = screens.first(where: { $0.frame.contains(NSPoint(x: x + w / 2, y: origin - y - h / 2)) }) {
            preferredScreen = screen.displayID
            return screen
        }
        return screens.first { $0.displayID == preferredScreen }
            ?? screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
    }
}
