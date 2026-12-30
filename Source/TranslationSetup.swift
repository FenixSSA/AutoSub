import SwiftUI
import Translation

@available(macOS 26.0, *)
struct AppleTranslationSetup: ViewModifier {
    @ObservedObject var controller: TranslationController

    func body(content: Content) -> some View {
        content
            .background {
                if let request = controller.applePreparation {
                    // A fresh identity also restarts an identical language pair.
                    // Bind the callback to this specific request, never a later one.
                    Color.clear.frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                        .translationTask(configuration(for: request)) { session in
                            await controller.prepare(session, request: request)
                        }
                        .id(request.id)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                controller.refreshAppleIfMissing()
            }
    }

    private func configuration(for request: ApplePreparation) -> TranslationSession.Configuration {
        let source = Locale.Language(identifier: request.source)
        let target = Locale.Language(identifier: request.target)
        if #available(macOS 26.4, *), request.lowLatency {
            return .init(source: source, target: target, preferredStrategy: .lowLatency)
        }
        return .init(source: source, target: target)
    }
}
