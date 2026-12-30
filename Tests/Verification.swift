import AppKit
import AVFoundation
import AutoSubNative
import Foundation

private struct VerificationError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

private func expect(_ condition: @autoclosure () -> Bool, _ label: String) throws {
    guard condition() else { throw VerificationError(label) }
    print("PASS \(label)")
}

private func readFixture(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let maximum: AVAudioFrameCount = 4096
    guard file.processingFormat.channelCount == 1,
          let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: maximum),
          let resampler = Resampler(rate: file.processingFormat.sampleRate, frames: maximum) else {
        throw VerificationError("fixture format")
    }
    var result: [Float] = []
    while file.framePosition < file.length {
        try file.read(into: input)
        guard let data = input.floatChannelData?[0], input.frameLength > 0 else { break }
        resampler.convert(data, count: Int(input.frameLength)) {
            result.append(contentsOf: UnsafeBufferPointer(start: $0, count: $1))
        }
    }
    return result
}

private func rssMiB() -> Int {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Int(info.resident_size / 1_048_576) : 0
}

private func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
        + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
}

@main struct Verification {
    @MainActor static func main() {
        setbuf(stdout, nil)
        do { try run() }
        catch {
            fputs("FAIL \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    @MainActor static func run() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let root = URL(fileURLWithPath: args[0], isDirectory: true)
        let manifest = URL(fileURLWithPath: args[1])
        let catalog = try JSONDecoder().decode(ModelCatalog.self, from: Data(contentsOf: manifest))
        let pack = catalog.packs.first { $0.languages.contains("ru") }!
        try expect(catalog.packs.count == 37 && catalog.languages.count == 95, "pinned catalog counts")
        try expect(Set(catalog.languages.map(\.id)).count == 95, "no duplicate language codes")
        try expect(catalog.languages.first { $0.id == "en" }?.pack == pack, "Russian and English share a pack")
        try expect(!ModelFiles.available(pack, in: root), "missing model asset detected")
        do {
            try ModelFiles.delete(pack, in: root, protecting: pack)
            throw VerificationError("active model deletion succeeded")
        } catch ModelError.inUse {
            print("PASS active pack protected")
        }
        try expect(SourceRouting.owns(bundle: "com.browser.app.helper", parentBundles: [], selected: ["com.browser.app"]),
                   "nested helper routes to selected app")
        try expect(SourceRouting.owns(bundle: "", parentBundles: ["com.browser.app"], selected: ["com.browser.app"]),
                   "unlabelled subprocess routes to selected ancestor")
        try expect(!SourceRouting.owns(bundle: "com.browser.app2", parentBundles: [], selected: ["com.browser.app"]),
                   "near-matching unrelated app excluded")

        let settingsRoot = root.appendingPathComponent("legacy-appearance", isDirectory: true)
        var saved = Preferences()
        saved.fontSize = 26
        saved.translatedFontSize = 45
        saved.speakerColors = true
        var oldStyle = CaptionStyle()
        oldStyle.speakerPlacement = .lanes
        oldStyle.widthFraction = 0.73
        saved.appearance = oldStyle
        try expect(!saved.useSpeakerColors && !saved.useSpeakerLanes(preview: true) && !saved.useSpeakerLanes(preview: false),
                   "voice routing is disabled for both live and preview even with a legacy opt-in")
        try saved.write(to: settingsRoot)
        let restored = Preferences.read(from: settingsRoot)
        try expect(restored.speakerColors != true && !restored.style.lanes,
                   "legacy active voice settings reopen in one neutral stack")
        try expect(restored.fontSize == 26 && restored.translationSize == 45 && restored.style.widthFraction == 0.73,
                   "retiring voice routing preserves independent font sizes and stack width")

        oldStyle.glassStrength = 0
        saved.appearance = oldStyle
        try saved.write(to: settingsRoot)
        try expect(Preferences.read(from: settingsRoot).style.glassOpacity == 0, "fully transparent glass survives reopening")
        oldStyle.glassStrength = 3.8
        try expect(oldStyle.glassOpacity == 1, "invalid glass strength clamped")
        let provider = TranslationController(root: settingsRoot)
        let russian = TranslationPreferences(mode: .translated, engine: .m2m, target: "ru")
        provider.update(russian, source: "ru")
        try expect(provider.packSize > 0, "translation manifest is present")
        try expect(provider.targets.contains { $0.id == "ru" }, "Russian stays selectable with Russian speech")
        try expect(provider.availability.rawValue == "sameLanguage", "same-language display needs no translation download")
        provider.update(russian, source: "en")
        try expect(provider.settings.target == "ru" && provider.availability == .missing,
                   "new detected language keeps the chosen target and checks the real pair")
        provider.update(TranslationPreferences(mode: .off, engine: .m2m, target: "ru"), source: "ru")
        try expect(provider.availability == .off && provider.targets.count == 100,
                   "quick target list is independent of input and translation mode")
        let ring = ASRingCreate(8)!
        defer { ASRingDestroy(ring) }
        let values = (0..<12).map(Float.init)
        let count = values.withUnsafeBufferPointer { ASRingWrite(ring, $0.baseAddress!, UInt32($0.count)) }
        try expect(count == 8 && ASRingDropped(ring) == 4 && ASRingReceived(ring) == 12, "bounded ring drops excess")
        var output = [Float](repeating: -1, count: 12)
        let read = ASRingRead(ring, &output, 5)
        try expect(read == 5 && Array(output.prefix(5)) == Array(values.prefix(5)), "ring preserves audio order")
        _ = values.withUnsafeBufferPointer { ASRingWrite(ring, $0.baseAddress!.advanced(by: 8), 4) }
        _ = ASRingRead(ring, &output, 7)
        try expect(Array(output.prefix(7)) == [5, 6, 7, 8, 9, 10, 11], "ring wraps correctly")
        _ = values.withUnsafeBufferPointer { ASRingWrite(ring, $0.baseAddress!, 3) }
        ASRingDiscard(ring)
        try expect(ASRingRead(ring, &output, 8) == 0, "consumer can discard discontinuous input")

        let model = root.appendingPathComponent("en-ru-uk.tzf")
        let vad = root.appendingPathComponent("silero_vad.onnx")
        let start = ProcessInfo.processInfo.systemUptime
        let recognizer = try Recognizer(model: model, vad: vad)
        print("model_load_process_first_ms=\((ProcessInfo.processInfo.systemUptime - start) * 1000) rss_mib=\(rssMiB()) chunk_ms=\(recognizer.chunkMS)")
        let otherStart = ProcessInfo.processInfo.systemUptime
        let warm = try Recognizer(model: model, vad: vad)
        let warmLoad = (ProcessInfo.processInfo.systemUptime - otherStart) * 1000
        withExtendedLifetime(warm) { print("model_load_os_cache_ms=\(warmLoad)") }
        do {
            _ = try Recognizer(model: root.appendingPathComponent("ru.aiff"), vad: vad)
            throw VerificationError("invalid model load succeeded")
        } catch ModelError.corrupt {
            print("PASS corrupt model rejected")
        }

        let fixtures = try ["ru", "en", "mixed"].map { try readFixture(root.appendingPathComponent($0 + ".aiff")) }
        let paddedQuiet = [Float](repeating: 0, count: 48_000)
        var noise = UInt32(197)
        let quietNoise = (0..<80_000).map { _ -> Float in
            noise = 1_664_525 &* noise &+ 1_013_904_223
            return (Float(noise >> 8) / 8_388_608 - 1) * 0.014
        }

        func feed(_ pcm: [Float], _ use: ([RecognitionEvent], Double) -> Void) {
            pcm.withUnsafeBufferPointer { samples in
                for offset in stride(from: 0, to: samples.count, by: 512) {
                    let end = min(offset + 512, samples.count)
                    let events = recognizer.push(samples.baseAddress!.advanced(by: offset), count: end - offset)
                    if !events.isEmpty { use(events, Double(end) / 16_000) }
                }
            }
        }

        for (index, lang) in ["ru", "en", "ru"].enumerated() {
            try recognizer.start(language: lang)
            let pcm = fixtures[index] + paddedQuiet
            var firstDraft: Double?
            var finalAt: Double?
            var rendered = ""
            var timedWords: [TimedWord] = []
            let started = ProcessInfo.processInfo.systemUptime
            feed(pcm) { events, sampleTime in
                for event in events {
                    if event.type == .partial, firstDraft == nil,
                       !TimedWord.render((event.open ?? []) + (event.tail ?? [])).isEmpty {
                        firstDraft = sampleTime
                    }
                    if event.type == .commit, let words = event.words, !words.isEmpty {
                        finalAt = sampleTime
                        timedWords += words
                        rendered += TimedWord.render(words) + " "
                    }
                }
            }
            let wall = ProcessInfo.processInfo.systemUptime - started
            let fixtureDuration = Double(fixtures[index].count) / 16_000
            print("fixture=\(["ru", "en", "mixed"][index]) audio_seconds=\(fixtureDuration) first_draft_audio_seconds=\(firstDraft ?? -1) final_audio_seconds=\(finalAt ?? -1) rtf=\(wall * 16_000 / Double(pcm.count)) output=\(rendered)")
            try expect(firstDraft != nil && finalAt != nil && !rendered.isEmpty, "streaming partial and final \(index)")
            try expect(timedWords.allSatisfy { $0.start.isFinite && $0.end.isFinite && $0.end >= $0.start },
                       "valid timestamps \(index)")
            if index == 0 {
                let final = rendered.lowercased()
                try expect(final.contains("яблок") && final.contains("груш"), "Russian fruit phrase recognized")
                try expect(final.contains("23") || final.contains("двадцать три"), "Russian number recognized")
            }
            if index == 1 {
                let final = rendered.lowercased()
                try expect(final.contains("apple") || final.contains("pear"), "English fruit phrase recognized")
            }
        }

        func textEvents(_ changes: [RecognitionEvent]) -> Bool {
            changes.contains { !(($0.words ?? []) + ($0.open ?? []) + ($0.tail ?? [])).isEmpty }
        }

        try recognizer.start(language: "ru")
        var hallucinated = false
        feed(paddedQuiet + quietNoise + paddedQuiet) { events, _ in
            hallucinated = hallucinated || textEvents(events)
        }
        try expect(!hallucinated && !textEvents(recognizer.finish()), "no captions on silence or low-level seeded noise")

        try recognizer.start(language: "ru")
        let hello = TimedWord(text: "Hello", start: 0, end: 0.4, join: nil)
        let world = TimedWord(text: "world.", start: 0.5, end: 0.9, join: nil)
        var state = CaptionPlayback()
        let layout = CaptionLayout(width: 450, font: .systemFont(ofSize: 24), lineLimit: 2)
        state.accept([RecognitionEvent(type: .partial, words: nil, open: [hello], tail: nil, at: nil)], now: 0)
        state.update(layout: layout, now: 0, clear: true)
        let stableID = state.pageID
        state.accept([RecognitionEvent(type: .partial, words: nil, open: [hello], tail: [world], at: nil)], now: 0.1)
        state.update(layout: layout, now: 0.1, clear: true)
        try expect(state.page.lines.first?.draft == "Hello world." && state.pageID == stableID,
                   "partial updates its card without duplication")
        state.accept([RecognitionEvent(type: .commit, words: [hello, world], open: nil, tail: nil, at: nil)], now: 0.2)
        state.update(layout: layout, now: 0.2, clear: true)
        try expect(state.page.lines.first?.draft.isEmpty == true && state.page.lines.first?.final == "Hello world."
            && state.pageID == stableID, "commit preserves the visible card identity")

        let phrase = "сегодня мы открыли большое окно затем взяли тетрадь и прочитали длинный рассказ после звонка на столе осталось двадцать три яблока и четыре груши мы вернулись домой вечером"
        let words = phrase.split(separator: " ").enumerated().map { idx, word in
            TimedWord(text: String(word), start: Double(idx) * 0.22, end: Double(idx) * 0.22 + 0.19, join: nil)
        }
        var rolling = CaptionPlayback()
        rolling.accept([RecognitionEvent(type: .commit, words: words, open: nil, tail: nil, at: nil)], now: 0)
        let narrow = CaptionLayout(width: 150, font: .systemFont(ofSize: 24), lineLimit: 2)
        var seen: [[String]] = []
        var lastID: UInt64?
        for tick in 0...20 {
            rolling.update(layout: tick < 3 ? narrow : layout, now: Double(tick) * 4, clear: false,
                           previousCards: 2, hold: 9)
            let visibleWords = rolling.page.lines.flatMap { $0.text.split(separator: " ").map(String.init) }
            if rolling.pageID != lastID {
                lastID = rolling.pageID
                seen.append(visibleWords)
            } else {
                seen[seen.count - 1] = visibleWords
            }
            guard rolling.cards.count <= 3 else { throw VerificationError("stack not bounded") }
        }
        try expect(seen.flatMap { $0 } == phrase.split(separator: " ").map(String.init), "rolling pages preserve every word through width change")
        var paused = CaptionPlayback()
        paused.accept([RecognitionEvent(type: .commit, words: [
            TimedWord(text: "Одна", start: 0, end: 0.3, join: nil),
            TimedWord(text: "реплика.", start: 0.4, end: 0.8, join: nil),
            TimedWord(text: "Другая", start: 1.6, end: 1.9, join: nil),
            TimedWord(text: "фраза.", start: 2, end: 2.3, join: nil)
        ], open: nil, tail: nil, at: nil)], now: 0)
        paused.update(layout: layout, now: 0, clear: true, previousCards: 2, hold: 5)
        try expect(paused.page.wordCount == 2, "punctuation and pause end the first page")
        paused.update(layout: layout, now: 1.5, clear: true, previousCards: 2, hold: 5)
        try expect(paused.cards.count == 2 && !paused.cards[0].current && paused.cards[1].current,
                   "old card remains above current card")
        paused.update(layout: layout, now: 8, clear: true, previousCards: 2, hold: 5)
        try expect(paused.cards.isEmpty, "cards expire after reading hold in silence")

        let fast = [TimedWord(text: "Проверили.", start: 0, end: 0.4, join: nil),
                    TimedWord(text: "Работаем.", start: 0.5, end: 0.9, join: nil),
                    TimedWord(text: "Начинаем.", start: 1, end: 1.4, join: nil),
                    TimedWord(text: "Вперёд.", start: 1.5, end: 1.9, join: nil)]
        var wide = layout
        wide.density = .rapid
        try expect(wide.firstPage(confirmed: fast, partial: []).wordCount == fast.count,
                   "fast consecutive short sentences share one readable card")
        var pacing = SpeechPacing()
        let speedWords = (0..<20).map {
            TimedWord(text: "субтитры", start: Double($0) * 0.19, end: Double($0) * 0.19 + 0.17, join: nil)
        }
        pacing.accept([RecognitionEvent(type: .partial, words: nil, open: speedWords, tail: nil, at: nil)], now: 3)
        try expect(pacing.density(at: 3) == .rapid, "rapid speech widens the layout")
        var strict = Preferences()
        strict.automaticLanguage = true
        try expect(strict.manualLanguage == nil, "automatic speech leaves every manual language unselected")
        strict.automaticLanguage = false
        try expect(strict.manualLanguage == strict.language, "manual selection restores exactly its language")
        strict.translation = TranslationPreferences(mode: .translated, engine: .m2m, target: "en")
        var translated = TranslatedCaptionPlayback()
        try expect(translated.cards(original: state, preferences: strict, layout: layout, targetLayout: layout).isEmpty,
                   "translation-only shows no original while waiting")
        let match = TranslationMatch(job: TranslationJob(words: [TimedWord(text: "Привет!", start: 0, end: 0.7, join: nil)]),
                                     text: "Hello!", duration: 0.1)
        translated.append(match)
        _ = translated.update(now: 1, preferences: strict, layout: layout, targetLayout: layout)
        var nextOriginal = CaptionPlayback()
        let nextWord = TimedWord(text: "Следующая", start: 1.2, end: 1.65, join: nil)
        nextOriginal.accept([RecognitionEvent(type: .partial, words: nil, open: [nextWord], tail: nil, at: nil)], now: 1.6)
        nextOriginal.update(layout: layout, now: 1.6, clear: true)
        let only = translated.cards(original: nextOriginal, preferences: strict, layout: layout, targetLayout: layout)
        try expect(only.count == 1 && only[0].lines.first?.text == "Hello!" && only[0].translationOnly,
                   "translation-only does not append the next source draft")
        let same = translated.cards(original: nextOriginal, preferences: strict, layout: layout, targetLayout: layout, sameLanguage: true)
        try expect(same.count == 1 && same.first?.lines == nextOriginal.cards.first?.lines && same.first?.translationOnly == true,
                   "translation only shows matching speech once at translation size")
        strict.translation?.mode = .both
        try expect(translated.cards(original: nextOriginal, preferences: strict, layout: layout, targetLayout: layout, sameLanguage: true) == nextOriginal.cards,
                   "bilingual mode never duplicates same-language speech")
        let both = translated.cards(original: nextOriginal, preferences: strict, layout: layout, targetLayout: layout)
        try expect(both.count == 2 && both.first?.translation.first?.text == "Hello!",
                   "bilingual mode retains original and translated cards")

        let lid = root.appendingPathComponent("tinylid.bin")
        if FileManager.default.fileExists(atPath: lid.path) {
            guard let detector = LanguageIdentifier(model: lid, vad: vad) else { throw VerificationError("TinyLID model") }
            for (index, language) in ["ru", "en"].enumerated() {
                let result = detector.identify(fixtures[index])
                print("lid=\(language) predicted=\(result?.code ?? "none") confidence=\(result?.confidence ?? 0)")
                try expect(result?.code == language, "TinyLID detects \(language) once at speech onset")
            }
            try expect(detector.speechCount(paddedQuiet) == 0, "TinyLID leaves silence pending")
            let choices = ["ru","en","ja"].map { LanguageCandidate(choiceID: $0, code: $0, model: root) }
            let monitor = LiveLanguageMonitor(detector: detector, candidates: choices, current: "ru")
            func window(_ audio: [Float]) -> String? {
                let pcm = Array((audio + audio).prefix(LiveLanguageMonitor.window))
                return pcm.withUnsafeBufferPointer {
                    if case .flush(let buffered, let next) = monitor.append($0.baseAddress!, count: $0.count) {
                        precondition(buffered.count == LiveLanguageMonitor.window)
                        return next?.code
                    }
                    return nil
                }
            }
            try expect(window(fixtures[1]) == nil && window(fixtures[0]) == nil && window(paddedQuiet) == nil,
                       "brief insert, return and silence do not switch language")
            try expect(window(fixtures[1]) == nil && window(fixtures[1]) == "en", "live RU to EN")
            monitor.accept("en")
            if args.contains("--major") {
                let japanese = try readFixture(root.appendingPathComponent("ja.aiff"))
                try expect(window(japanese) == nil && window(japanese) == "ja", "live EN to JA")
                monitor.accept("ja")
            }
            try expect(window(fixtures[0]) == nil && window(fixtures[0]) == "ru", "return to original language")
        }

        let long = root.appendingPathComponent("long.aiff")
        if FileManager.default.fileExists(atPath: long.path) {
            try recognizer.start(language: "ru")
            let phrase = try readFixture(long) + paddedQuiet
            var words: [TimedWord] = []
            feed(phrase) { events, _ in
                for event in events where event.type == .commit { words += event.words ?? [] }
            }
            words += recognizer.finish().flatMap { $0.words ?? [] }
            print("long_frase seconds=\(Double(phrase.count) / 16_000) recognized_words=\(words.count)")
            let output = TimedWord.render(words).lowercased()
            try expect(output.contains("субтитр") && output.contains("маяк"), "long continuous Russian phrase reaches its ending")
        }

        if args.contains("--major") {
            for (code, fixture) in [("ja", "ja"), ("zh-Hans", "zh"), ("ko", "ko"), ("de", "de"),
                                    ("fr", "fr"), ("es", "es"), ("it", "it"), ("pt", "pt")] {
                let choice = catalog.languages.first { $0.code == code }!
                let engine = try Recognizer(model: root.appendingPathComponent(choice.pack.id), vad: vad)
                try engine.start(language: code)
                let sentence = try readFixture(root.appendingPathComponent(fixture + ".aiff")) + paddedQuiet
                var recognized: [TimedWord] = []
                var partialCount = 0
                sentence.withUnsafeBufferPointer { audio in
                    for offset in stride(from: 0, to: audio.count, by: 512) {
                        let events = engine.push(audio.baseAddress!.advanced(by: offset), count: min(512, audio.count - offset))
                        recognized += events.flatMap { $0.words ?? [] }
                        partialCount += events.filter { $0.type == .partial }.count
                    }
                }
                recognized += engine.finish().flatMap { $0.words ?? [] }
                print("asr=\(code) partials=\(partialCount) text=\(TimedWord.render(recognized))")
                try expect(partialCount > 0 && !recognized.isEmpty, "streaming ASR in \(code)")
                if code == "ja" {
                    try expect(recognized.contains { $0.join == true } && Set(recognized.map(\.end)).count > 2,
                               "Japanese stream emits joined units with independent token times")
                }
            }
        }

        let kana = ["こ","ん","に","ち","は。","さ","よ","う","な","ら。"].enumerated().map { i, s in
            TimedWord(text: s, start: Double(i)*0.2, end: Double(i+1)*0.2, join: i > 0)
        }
        var segmenter = TranslationSegments()
        func observe(_ words: [TimedWord], final: Bool = false, source: String = "ja") -> [String] {
            let event = RecognitionEvent(type: final ? .commit : .partial, words: final ? words : nil,
                                         open: final ? nil : words, tail: nil, at: nil)
            return segmenter.collect([event], source: source).map(\.text)
        }
        try expect(observe(Array(kana.prefix(5))).isEmpty, "provisional Japanese needs confirmation")
        try expect(observe(kana) == ["こんにちは。"], "confirmed Japanese sentence translates before final")
        try expect(observe(kana) == ["さようなら。"], "Japanese punctuation splits a continuous turn")
        try expect(observe(kana, final: true).isEmpty, "no repeated Japanese translation at commit")
        segmenter = TranslationSegments()
        try expect(observe(kana, final: true) == ["こんにちは。", "さようなら。"], "short Japanese finals split")
        for (code, first, second) in [("ru","Привет!","Пока."), ("en","Hello.","Goodbye!"),
                                      ("ko","안녕하세요.","안녕히!"), ("zh","你好。","再见！"),
                                      ("ar","مرحبا؟","شكرا."), ("hi","नमस्ते।","धन्यवाद।")] {
            segmenter = TranslationSegments()
            let pair = [TimedWord(text:first,start:0,end:0.7,join:false),
                        TimedWord(text:second,start:0.76,end:1.5,join:false)]
            try expect(observe(pair,source:code).isEmpty && observe(pair,source:code) == [first,second],
                       "\(code) short sentences dispatched before commit")
            try expect(observe(pair,final:true,source:code).isEmpty, "\(code) final does not replay translation")
        }
        segmenter = TranslationSegments()
        let stream = (0..<15).map { i in
            TimedWord(text:"word\(i)", start:0.43*Double(i), end:0.43*Double(i)+0.3, join:false)
        }
        _ = observe(stream,source:"en")
        let early = observe(stream,source:"en")
        let rest = observe(stream,final:true,source:"en")
        try expect(!early.isEmpty && (early + rest).joined(separator:" ") == TimedWord.render(stream),
                   "continuous speech has bounded segments and keeps every word")
        let narrowCJK = CaptionLayout(width: 100, font: .systemFont(ofSize: 20), lineLimit: 3)
        let wrapped = narrowCJK.wrapTranslation(TimedWord.render(kana))
        try expect(wrapped.count > 1 && wrapped.map(\.text).joined() == TimedWord.render(kana),
                   "wrap unspaced text without extra whitespace")
        if args.contains("--paced") {
            try paced(recognizer, speech: fixtures[0], pause: paddedQuiet)
        }
    }

    private static func paced(_ recognizer: Recognizer, speech: [Float], pause: [Float]) throws {
        try recognizer.start(language: "ru")
        let unit = speech + pause
        let rounds = Int(ceil(300 * 16_000 / Double(unit.count)))
        let start = ProcessInfo.processInfo.systemUptime
        let cpuStart = cpuSeconds()
        var first: [Double] = []
        var finals: [Double] = []
        var memory: [Int] = []
        for round in 0..<rounds {
            var draft: Double?
            var final: Double?
            unit.withUnsafeBufferPointer { buffer in
                for offset in stride(from: 0, to: buffer.count, by: 512) {
                    let finish = min(offset + 512, buffer.count)
                    let time = start + Double(round * unit.count + finish) / 16_000
                    let delay = time - ProcessInfo.processInfo.systemUptime
                    if delay > 0 { Thread.sleep(forTimeInterval: delay) }
                    let events = recognizer.push(buffer.baseAddress!.advanced(by: offset), count: finish - offset)
                    for event in events {
                        if event.type == .partial, draft == nil,
                           !TimedWord.render((event.open ?? []) + (event.tail ?? [])).isEmpty {
                            draft = ProcessInfo.processInfo.systemUptime - start - Double(round * unit.count) / 16_000
                        }
                        if event.type == .commit, let words = event.words, !words.isEmpty {
                            final = ProcessInfo.processInfo.systemUptime - start
                                - Double(round * unit.count + speech.count) / 16_000
                        }
                    }
                }
            }
            if let draft { first.append(draft) }
            if let final { finals.append(final) }
            memory.append(rssMiB())
            if round % 8 == 0 {
                print("paced_round=\(round + 1)/\(rounds) rss_mib=\(memory.last!)")
                fflush(stdout)
            }
        }
        let wall = ProcessInfo.processInfo.systemUptime - start
        func quantile(_ samples: [Double], _ fraction: Double) -> Double {
            let values = samples.sorted()
            guard !values.isEmpty else { return -1 }
            return values[min(values.count - 1, Int(ceil(fraction * Double(values.count))) - 1)]
        }
        print("PACED seconds=\(wall) rounds=\(rounds) partials=\(first.count) finals=\(finals.count) partial_p50=\(quantile(first, 0.5)) partial_p95=\(quantile(first, 0.95)) final_p50=\(quantile(finals, 0.5)) final_p95=\(quantile(finals, 0.95)) cpu_percent_one_core=\((cpuSeconds() - cpuStart) / wall * 100) rss_first=\(memory.first!) rss_last=\(memory.last!) rss_max=\(memory.max()!)")
        try expect(first.count == rounds && finals.count == rounds, "paced five-minute synthetic stream")
    }
}
