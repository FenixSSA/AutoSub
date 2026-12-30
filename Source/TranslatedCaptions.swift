import AppKit

struct TranslatedCaptionPlayback {
    private struct Entry {
        let id: UInt64
        let match: TranslationMatch
        let shownAt: Double
    }

    private var queued: [TranslationMatch] = []
    private var previous: [Entry] = []
    private var active: Entry?
    private var nextID: UInt64 = 1 << 48
    private(set) var overloaded = false
    var needsClock: Bool { !queued.isEmpty || active != nil || !previous.isEmpty }

    mutating func append(_ match: TranslationMatch) {
        if queued.count >= 8 {
            queued.removeFirst()
            overloaded = true
        }
        queued.append(match)
    }

    mutating func update(now: Double, preferences: Preferences, layout: CaptionLayout? = nil,
                         targetLayout: CaptionLayout? = nil, speakerAt: (Double) -> Int? = { _ in nil }) -> TranslationMatch? {
        previous.removeAll { now - $0.shownAt > preferences.hold + Self.readingTime($0.match, mode: preferences.mt.mode) }
        if previous.count > preferences.previousCards { previous.removeFirst(previous.count - preferences.previousCards) }
        if let active {
            if let next = queued.first, let layout, let targetLayout,
               let combined = join(active.match, next, layout: layout, targetLayout: targetLayout,
                                   mode: preferences.mt.mode, speakerAt: speakerAt) {
                queued.removeFirst()
                self.active = Entry(id: active.id, match: combined, shownAt: active.shownAt)
                return next
            }
            let read = Self.readingTime(active.match, mode: preferences.mt.mode)
            let elapsed = now - active.shownAt
            if queued.isEmpty && preferences.clearAfterSilence && elapsed >= max(preferences.holdForSilence + (layout?.density == .sparse ? 1.4 : 0), read) {
                self.active = nil
            } else if !queued.isEmpty && elapsed >= (preferences.previousCards > 0 ? max(1.06, min(read, 1.55)) : read) {
                if preferences.previousCards > 0 {
                    previous.append(active)
                    if previous.count > preferences.previousCards { previous.removeFirst() }
                }
                self.active = nil
            }
        }
        guard active == nil, !queued.isEmpty else { return nil }
        let match = queued.removeFirst()
        active = Entry(id: nextID, match: match, shownAt: now)
        nextID &+= 1
        return match
    }

    func cards(original: CaptionPlayback, preferences: Preferences, layout: CaptionLayout, targetLayout: CaptionLayout, sameLanguage: Bool = false) -> [CaptionCard] {
        let mode = preferences.mt.mode
        if sameLanguage || mode == .off {
            return original.cards.map { item in
                var card = item
                card.translationOnly = mode == .translated
                return card
            }
        }
        guard let active else { return mode == .translated ? [] : original.cards }
        let all = previous + [active]
        var cards = all.map { entry -> CaptionCard in
            let target = targetLayout.wrapTranslation(entry.match.text).map {
                entry.match.job.provisional && entry.id == active.id ? CaptionLine(draft: $0.final) : $0
            }
            let start = entry.match.job.start
            let end = max(start, entry.match.job.end)
            let voiceTime = start + min(0.85, (end - start) * 0.55)
            let voiceRange = start...end
            if mode == .translated {
                return CaptionCard(id: entry.id, lines: target, current: entry.id == active.id, translationOnly: true, voiceTime: voiceTime, voiceRange: voiceRange)
            }
            let source = layout.wrapTranslation(entry.match.job.text)
            return CaptionCard(id: entry.id, lines: source, current: entry.id == active.id, translation: target, voiceTime: voiceTime, voiceRange: voiceRange)
        }
        if mode == .both && preferences.previousCards > 0,
           let currentOriginal = original.cards.last, currentOriginal.current,
           let start = original.page.firstStart, start > active.match.job.end + 0.18 {
            // The upcoming line remains visible while translation works on its complete phrase.
            cards[cards.count - 1].current = false
            cards.append(currentOriginal)
        }
        return Array(cards.suffix(preferences.previousCards + 1))
    }

    private func join(_ left: TranslationMatch, _ right: TranslationMatch,
                      layout: CaptionLayout, targetLayout: CaptionLayout,
                      mode: TranslationMode, speakerAt: (Double) -> Int?) -> TranslationMatch? {
        let gap = right.job.start - left.job.end
        guard (-0.05...0.23).contains(gap), right.job.end - left.job.start < 5.5,
              left.job.provisional == right.job.provisional else { return nil }
        let leftVoice = speakerAt(left.job.start + 0.25)
        let rightVoice = speakerAt(right.job.start + 0.25)
        guard leftVoice == rightVoice else { return nil }
        let text = left.text + " " + right.text
        let job = TranslationJob(words: left.job.words + right.job.words, provisional: left.job.provisional)
        guard targetLayout.fits(text), mode == .translated || layout.fits(job.text) else { return nil }
        return TranslationMatch(job: job, text: text, duration: right.duration)
    }

    private static func readingTime(_ item: TranslationMatch, mode: TranslationMode) -> Double {
        let amount = mode == .both ? max(item.job.text.count, item.text.count) : item.text.count
        return min(4.3, max(0.8, Double(amount) / 18))
    }
}
