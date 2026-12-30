import Foundation

enum CaptionDensity: Equatable { case sparse, normal, rapid }

struct SpeechPacing {
    private var committed: [TimedWord] = []
    private var partial: [TimedWord] = []
    private var rapidUntil = 0.0

    mutating func accept(_ events: [RecognitionEvent], now: Double) {
        for event in events {
            if event.type == .commit {
                committed += event.words ?? []
                partial.removeAll(keepingCapacity: true)
            } else if event.type == .partial {
                partial = (event.open ?? []) + (event.tail ?? [])
            }
        }
        let newest = max(committed.last?.end ?? 0, partial.last?.end ?? 0)
        committed.removeAll { $0.end < newest - 7 }
        if committed.count > 160 { committed.removeFirst(committed.count - 160) }
        let estimate = rate()
        if estimate >= 18.5 { rapidUntil = now + 5.5 }
    }

    func density(at now: Double) -> CaptionDensity {
        if now < rapidUntil { return .rapid }
        let estimate = rate()
        return estimate < 9 ? .sparse : .normal
    }

    private func rate() -> Double {
        let cutoff = max(committed.last?.end ?? 0, partial.last?.end ?? 0) - 4.6
        let ready = committed.filter { $0.end >= cutoff }
        let stretch = ready + partial.filter { $0.end >= cutoff && $0.start >= (ready.last?.end ?? 0) - 0.10 }
        guard stretch.count >= 4, let start = stretch.first?.start, let end = stretch.last?.end,
              end - start >= 1.65 else { return 0 }
        let amount = stretch.reduce(0) { $0 + $1.text.count + ($1.join == true ? 0 : 1) }
        return Double(amount) / max(2.1, end - max(start, cutoff))
    }
}
