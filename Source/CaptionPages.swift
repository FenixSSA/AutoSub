import AppKit
import CoreText

struct CaptionLine: Equatable {
    var final = ""
    var draft = ""
    var text: String { TimedWord.normalizePunctuation(final + draft) }
}

struct CaptionPage {
    var lines: [CaptionLine] = []
    var wordCount = 0
    var firstStart: Double?
    var finalEnd: Double?
    var lastEnd: Double?
    var voiceRange: ClosedRange<Double>? {
        guard let firstStart, let lastEnd else { return nil }
        return firstStart...max(firstStart, lastEnd)
    }
    var voiceTime: Double? {
        if let firstStart, let lastEnd { return firstStart + min(0.85, max(0, (lastEnd - firstStart) * 0.55)) }
        return firstStart
    }
    var characterCount: Int { lines.reduce(0) { $0 + $1.text.count } }
    var empty: Bool { lines.isEmpty }
}

struct CaptionCard: Identifiable, Equatable {
    let id: UInt64
    let lines: [CaptionLine]
    var current: Bool
    var translation: [CaptionLine] = []
    var translationOnly = false
    var speaker: Int?
    var voiceTime: Double?
    var voiceRange: ClosedRange<Double>?
}

private struct RecentCaption {
    let id: UInt64
    let lines: [CaptionLine]
    let expires: Double
    let voiceTime: Double?
    let voiceRange: ClosedRange<Double>?
}

struct CaptionLayout: Equatable {
    let width: CGFloat
    let font: NSFont
    let lineLimit: Int
    var density = CaptionDensity.normal

    func fits(_ text: String) -> Bool {
        let attributes = [NSAttributedString.Key.font: font]
        return wrapTranslation(text).allSatisfy { $0.text.size(withAttributes: attributes).width <= width }
    }

    func wrapTranslation(_ text: String) -> [CaptionLine] {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return [] }
        guard lineLimit > 1 else { return [CaptionLine(final: value)] }
        let attributed = NSAttributedString(string: value, attributes: [.font: font])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        var lines: [CaptionLine] = []
        var offset = 0
        while offset < attributed.length {
            let count = CTTypesetterSuggestLineBreak(typesetter, offset, width)
            let size = count > 0 && lines.count + 1 < lineLimit ? count : attributed.length - offset
            let part = attributed.attributedSubstring(from: NSRange(location: offset, length: size))
                .string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty { lines.append(CaptionLine(final: part)) }
            offset += size
        }
        return lines
    }

    func firstPage(confirmed: [TimedWord], partial: [TimedWord]) -> CaptionPage {
        let words = confirmed + partial
        var page = CaptionPage()
        var line = CaptionLine()
        var previous: TimedWord?
        let attributes = [NSAttributedString.Key.font: font]
        for (index, word) in words.enumerated() {
            guard !word.text.isEmpty else { continue }
            if let previous, page.wordCount >= 2 {
                let elapsed = word.start - (words.first?.start ?? 0)
                let last = previous.text.trimmingCharacters(in: CharacterSet(charactersIn: "”’»\"’)]}"))
                let terminal = last.last.map { ".!?。！？".contains($0) } ?? false
                let clause = last.last.map { ",;:，；：".contains($0) } ?? false
                let pause = word.start - previous.end
                let rapid = density == .rapid
                let sentenceBoundary = rapid ? pause >= 0.36
                    : (page.wordCount >= 8 || elapsed >= 2.7 || pause >= 0.27)
                let maxSpan = rapid ? 5.4 : 4.1
                if pause >= 0.58 || (terminal && sentenceBoundary)
                    || (page.wordCount >= 5 && (elapsed > maxSpan || (!rapid && elapsed > 2.6 && clause))) {
                    break
                }
            }

            let display = TimedWord.normalizePunctuation(word.text)
            if display == ".", let last = line.text.last, "。！？".contains(last) {
                page.wordCount = index + 1
                continue
            }
            var lead = line.text.isEmpty || word.join == true ? "" : " "
            if !line.text.isEmpty && (line.text + lead + display).size(withAttributes: attributes).width > width {
                guard page.lines.count + 1 < lineLimit else { break }
                page.lines.append(line)
                line = CaptionLine()
                lead = ""
            }
            if index < confirmed.count { line.final += lead + display }
            else { line.draft += lead + display }
            page.wordCount = index + 1
            if page.firstStart == nil { page.firstStart = word.start }
            page.lastEnd = word.end
            if index < confirmed.count { page.finalEnd = word.end }
            previous = word
        }
        if !line.text.isEmpty { page.lines.append(line) }
        return page
    }
}

// Only the current read queue and displayed draft prefix are retained, never a transcript history.
struct CaptionPlayback {
    private var confirmed: [TimedWord] = []
    private var partial: [TimedWord] = []
    private var previousPartial: [TimedWord] = []
    private var shownDraft: [TimedWord] = []
    private var displayedSince: Double?
    private var activeLayout: CaptionLayout?
    private var lastChange: Double = 0
    private var recent: [RecentCaption] = []
    private var currentID: UInt64 = 0
    private(set) var page = CaptionPage()
    private(set) var skippedPages = 0
    var hasText: Bool { !confirmed.isEmpty || !partial.isEmpty }
    var needsClock: Bool { hasText || !recent.isEmpty }

    var pageID: UInt64 { currentID }

    var cards: [CaptionCard] {
        var result = recent.map { CaptionCard(id: $0.id, lines: $0.lines, current: false, voiceTime: $0.voiceTime, voiceRange: $0.voiceRange) }
        if !page.empty { result.append(CaptionCard(id: currentID, lines: page.lines, current: true, voiceTime: page.voiceTime, voiceRange: page.voiceRange)) }
        return result
    }

    mutating func accept(_ events: [RecognitionEvent], now: Double) {
        for event in events {
            switch event.type {
            case .commit:
                let committed = (event.words ?? []).filter { !$0.text.isEmpty }
                guard !committed.isEmpty else { continue }
                let common = commonPrefix(committed, shownDraft)
                confirmed.append(contentsOf: committed.dropFirst(common))
                if common < min(committed.count, shownDraft.count) { shownDraft.removeAll() }
                else { shownDraft.removeFirst(common) }
                previousPartial.removeAll(keepingCapacity: true)
                partial.removeAll(keepingCapacity: true)
                lastChange = now
            case .partial:
                let incoming = ((event.open ?? []) + (event.tail ?? [])).filter { !$0.text.isEmpty }
                let common = commonPrefix(incoming, shownDraft)
                if common < min(incoming.count, shownDraft.count) { shownDraft.removeSubrange(common...) }
                let next = Array(incoming.dropFirst(common))
                if partial != next {
                    previousPartial = partial
                    partial = next
                    lastChange = now
                }
            case .replace:
                // Without TinyPar the engine does not send this event.
                confirmed = (event.words ?? []).filter { !$0.text.isEmpty }
                partial.removeAll()
                previousPartial.removeAll()
                shownDraft.removeAll()
                lastChange = now
            case .eou:
                break
            }
        }
        // Under highly unusual input rates, preserve a bounded amount of unread text.
        if confirmed.count > 320 {
            confirmed.removeFirst(confirmed.count - 320)
            skippedPages += 1
            displayedSince = nil
        }
    }

    mutating func update(layout: CaptionLayout, now: Double, clear: Bool,
                         previousCards: Int = 0, hold: Double = 4, silenceHold: Double = 7) {
        recent.removeAll { $0.expires <= now }
        if recent.count > previousCards { recent.removeFirst(recent.count - previousCards) }
        if confirmed.isEmpty && partial.isEmpty {
            page = CaptionPage()
            displayedSince = nil
            return
        }

        let next = layout.firstPage(confirmed: confirmed, partial: partial)
        if displayedSince == nil || (activeLayout != layout && page.wordCount != next.wordCount) {
            displayedSince = now
        }
        activeLayout = layout
        let elapsed = now - (displayedSince ?? now)
        let remaining = confirmed.count + partial.count - next.wordCount
        let readSeconds = min(3.3, max(0.7, Double(next.characterCount) / 19))
        let crowded = remaining > next.wordCount * 2
        let wait = previousCards > 0
            ? max(crowded ? 0.90 : 1.08, readSeconds * (crowded ? 0.58 : 0.79))
            : readSeconds

        if next.wordCount > 0 && remaining > 0 && elapsed >= wait {
            let finalCount = min(confirmed.count, next.wordCount)
            let draftCount = next.wordCount - finalCount
            let stable = commonPrefix(partial, previousPartial)
            if draftCount == 0 || stable >= draftCount {
                if previousCards > 0 {
                    var settled = next.lines
                    for index in settled.indices {
                        settled[index] = CaptionLine(final: settled[index].text)
                    }
                    recent.append(RecentCaption(id: currentID, lines: settled,
                                                expires: now + max(hold, readSeconds), voiceTime: next.voiceTime,
                                                voiceRange: next.voiceRange))
                    if recent.count > previousCards { recent.removeFirst(recent.count - previousCards) }
                }
                currentID &+= 1
                confirmed.removeFirst(finalCount)
                shownDraft.append(contentsOf: partial.prefix(draftCount))
                partial.removeFirst(draftCount)
                previousPartial.removeFirst(min(draftCount, previousPartial.count))
                displayedSince = now
                page = layout.firstPage(confirmed: confirmed, partial: partial)
                return
            }
        }

        if clear && remaining == 0 && now - lastChange >= max(silenceHold + (layout.density == .sparse ? 1.4 : 0), readSeconds) && elapsed >= readSeconds {
            // Keep the displayed draft prefix for later reconciliation if this was a pause.
            shownDraft.append(contentsOf: partial)
            confirmed.removeAll(keepingCapacity: true)
            partial.removeAll(keepingCapacity: true)
            previousPartial.removeAll(keepingCapacity: true)
            displayedSince = nil
            currentID &+= 1
            page = CaptionPage()
        } else {
            page = next
        }
    }

    private func commonPrefix(_ left: [TimedWord], _ right: [TimedWord]) -> Int {
        var count = 0
        for (a, b) in zip(left, right) {
            let letters = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
            let aKey = a.text.trimmingCharacters(in: letters).lowercased()
            let bKey = b.text.trimmingCharacters(in: letters).lowercased()
            guard aKey == bKey && abs(a.start - b.start) <= 0.45 else { break }
            count += 1
        }
        return count
    }
}
