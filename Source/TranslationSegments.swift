import Foundation
import NaturalLanguage

enum TranslationMode: String, Codable, CaseIterable { case off, translated, both }
enum TranslationEngine: String, Codable, CaseIterable { case apple, m2m }

struct TranslationPreferences: Codable, Equatable {
    var mode = TranslationMode.off
    var engine = TranslationEngine.apple
    var target = "en"

    func matchesSpeech(_ source: String) -> Bool {
        let a = Locale.Language(identifier: source.replacingOccurrences(of: "_", with: "-"))
        let b = Locale.Language(identifier: target)
        guard let code = a.languageCode, code == b.languageCode else { return false }
        if code.identifier == "zh", target == "zh" { return true }
        return a.script == b.script
    }
}

struct TranslationMatch {
    let job: TranslationJob
    let text: String
    let duration: Double
}


struct TranslationJob {
    let words: [TimedWord]
    var provisional = false
    var text: String { TimedWord.render(words) }
    var start: Double { words.first?.start ?? 0 }
    var end: Double { words.last?.end ?? 0 }
}

// Translation follows the speech timeline. Neither font size nor panel width
// should determine the text sent to the provider and the voice queue.
struct TranslationSegments {
    private var precedingOpen: [TimedWord] = []
    private var sentThrough = -Double.infinity
    private var lastSent: TimedWord?

    mutating func collect(_ events: [RecognitionEvent], source: String?) -> [TranslationJob] {
        var jobs: [TranslationJob] = []
        for event in events where event.type == .partial || event.type == .commit {
            let final = event.type == .commit
            // Ignore the fast decoder tail. Require agreement between two full
            // passes, including the ending mark, unless this is a commit.
            let words = (final ? event.words : event.open) ?? []
            var fresh = words.filter { !$0.text.isEmpty && $0.end > sentThrough + 0.015 }
            if let lastSent, let first = fresh.first, first.start < sentThrough - 0.06,
               first.end < sentThrough + 0.38, Self.key(first) == Self.key(lastSent) {
                fresh.removeFirst()
            }
            let stable = final ? fresh.count : zip(fresh, precedingOpen).prefix {
                $0.text == $1.text && abs($0.end - $1.end) < 0.35
            }.count
            var start = 0
            while start < stable {
                guard let cut = Self.boundary(fresh, start: start, stable: stable, final: final, source: source)
                else { break }
                let job = TranslationJob(words: Array(fresh[start..<cut]), provisional: !final)
                jobs.append(job)
                sentThrough = job.end
                lastSent = job.words.last
                start = cut
            }
            precedingOpen = final ? [] : Array(fresh.dropFirst(start))
        }
        return jobs
    }

    private static func key(_ word: TimedWord) -> String {
        word.text.trimmingCharacters(in: .punctuationCharacters).lowercased()
    }

    private static func boundary(_ words: [TimedWord], start: Int, stable: Int, final: Bool,
                                 source: String?) -> Int? {
        var characters = 0
        for i in start..<stable {
            let next = i + 1
            let word = words[i]
            let mark = word.text.trimmingCharacters(in: CharacterSet(charactersIn: "”’»\"’)]}」』）")).last
            let span = word.end - words[start].start
            let follows = next < words.count
            let pause = follows && words[next].start - word.end >= 0.40
            characters += word.text.count
            let ending = mark.map { ".!?。！？؟۔।॥።។။".contains($0) } == true
                && !word.text.hasSuffix("...")
            let clause = mark.map { ",;:，、；：،؛".contains($0) } == true
            if ending || (clause && span >= 1.5) { return next }
            if pause && (next - start >= 2 || words[next].join != true) { return next }
            guard follows, span >= 3.2 || characters >= 64 || next - start >= 22 else { continue }
            if words[next].join != true { return next }
            if let cut = wordBreak(words[start..<next], source: source) { return cut }
            // A tokenizer may not have a dictionary for this script.
            if span >= 4.5 || next - start >= 32 { return next }
        }
        return final ? stable : nil
    }

    private static func wordBreak(_ units: ArraySlice<TimedWord>, source: String?) -> Int? {
        let text = units.map(\.text).joined()
        let tokenizer = NLTokenizer(unit: .word)
        if let language = source.flatMap({ Locale.Language(identifier: $0).languageCode?.identifier }) {
            tokenizer.setLanguage(NLLanguage(rawValue: language))
        }
        tokenizer.string = text
        // Leave the last, potentially unfinished word for the next phrase.
        let ends = Set(tokenizer.tokens(for: text.startIndex..<text.endIndex).dropLast().map(\.upperBound))
        var position = text.startIndex
        var last: Int?
        for i in units.indices {
            guard let next = text.index(position, offsetBy: units[i].text.count, limitedBy: text.endIndex) else { break }
            position = next
            if ends.contains(position) && i - units.startIndex >= 2 { last = i + 1 }
        }
        return last
    }
}
