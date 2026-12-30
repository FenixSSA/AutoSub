import AppKit

// A repeatable replay using the same ASR events, PCM windowing, embedding
// and caption pagination as capture. Virtual time, no playback or microphone.
enum SpeakerReplay {
    private struct Segment {
        let speaker: String
        let start: Double
        let end: Double
        var longLabels: [Int] = []
        var windows = 0
        var labels: [Int] = []
        var cards: Set<UInt64> = []
        var colors: Set<Int> = []
    }

    static func run(root: URL, model: VoiceEmbedding) throws {
        let inputs = try (1...12).map { try VoiceVerification.read("turn\($0)", in: root) }
        let speakers = ["A","B","A","C","B","C","A","B","C","A","C","B"]
        let session = try Recognizer(model: root.deletingLastPathComponent().appendingPathComponent("en-ru-uk.tzf"),
                                     vad: root.deletingLastPathComponent().appendingPathComponent("silero_vad.onnx"))
        let overlaps = zip(inputs[0], inputs[1]).map { ($0 + $1) * 0.45 }
        let ru = try VoiceVerification.read("long", in: root.deletingLastPathComponent())
        // Same start / different lengths controls for timbre vs. window size.
        for (name, clip) in [("A",inputs[0]), ("B",inputs[1]), ("C",inputs[3]), ("D",ru)] {
            guard let reference = model.extract(clip[4800..<35200]) else { throw ModelError.corrupt }
            let lengths = [1.10, 1.25, 1.40, 1.55, 1.70, 1.85, 1.90]
            let scores = try lengths.map { duration -> String in
                guard let item = model.extract(clip[4800..<(4800+Int(duration*16000))]) else { throw ModelError.corrupt }
                return String(format: "%.2f", VoiceEmbedding.similarity(reference, item))
            }
            print("same speaker=\(name) cosine vs 1.90 s, lengths=\(lengths) scores=\(scores.joined(separator: ", "))")
        }
        try measure("dialog", clips: zip(speakers, inputs).map { ($0,$1) } + [("A+B",overlaps)],
                    gap: 0.38, session: session, model: model)
        try measure("quick", clips: zip(speakers, inputs).map { ($0,$1) }, gap: 0.03, session: session, model: model)
        try measure("ru-single", clips: [("D",ru)], gap: 0, session: session, model: model)
    }

    private static func measure(_ scenario: String, clips: [(String, [Float])], gap: Double,
                                session: Recognizer, model: VoiceEmbedding) throws {
        try session.start(language: scenario == "ru-single" ? "ru" : "en")
        var audio = [Float](repeating: 0, count: 8000)
        var reference = [Segment]()
        for (speaker, clip) in clips {
            let start = Double(audio.count) / 16000
            audio += clip
            reference.append(Segment(speaker: speaker, start: start, end: Double(audio.count) / 16000))
            audio += repeatElement(0, count: Int(gap * 16000))
        }
        audio += repeatElement(0, count: 16000 * 4)
        var history = VoiceHistory()
        var clusters = VoiceClusters()
        var longOnly = VoiceClusters()
        var turns = [VoiceTurn]()
        var playback = CaptionPlayback()
        let layout = CaptionLayout(width: 440, font: .systemFont(ofSize: 26, weight: .semibold), lineLimit: 2)
        var positions = [UInt64:Int]()
        var changes = 0
        func indexFor(_ start: Double, _ end: Double) -> Int? {
            let overlaps = reference.map { max(0, min(end, $0.end) - max(start, $0.start)) }
            guard let i = overlaps.indices.max(by: { overlaps[$0] < overlaps[$1] }), overlaps[i] > 0 else { return nil }
            return i
        }
        func observeCards() {
            for card in playback.cards {
                guard let range = card.voiceRange, let point = card.voiceTime,
                      let i = indexFor(range.lowerBound, range.upperBound) else { continue }
                let label = VoicePresentation.label(at: point, range: range, turns: turns)
                let lane = label ?? 3
                if let last = positions[card.id], last != lane { changes += 1 }
                positions[card.id] = lane
                reference[i].cards.insert(card.id)
                if let label { reference[i].colors.insert(label) }
            }
        }
        try audio.withUnsafeBufferPointer { buffer in
            for offset in stride(from: 0, to: audio.count, by: 512) {
                let n = min(512, audio.count - offset)
                let now = Double(offset + n) / 16000
                let samples = buffer.baseAddress! + offset
                history.append(samples, count: n)
                let events = session.push(samples, count: n)
                if !events.isEmpty { playback.accept(events, now: now) }
                if !events.isEmpty || offset % 2048 == 0 {
                    playback.update(layout: layout, now: now, clear: true, previousCards: 2)
                    observeCards()
                }
                guard let w = history.window(for: events) else { continue }
                let m = w.samples.count / 2
                guard let whole = model.extract(w.samples[...]), let first = model.extract(w.samples[..<m]),
                      let last = model.extract(w.samples[m...]) else { throw ModelError.corrupt }
                let label = clusters.identify(whole: whole, first: first, last: last)
                let longLabel = w.end - w.start >= 1.70
                    ? longOnly.identify(whole: whole, first: first, last: last) : nil
                if let label, scenario == "ru-single" {
                    print(String(format: "RU window length=%.2f label=%d", w.end-w.start, label))
                }
                turns.append(VoiceTurn(start: w.start, end: w.end, label: label))
                if turns.count > 24 { turns.removeFirst() }
                if let i = indexFor(w.start, w.end) {
                    reference[i].windows += 1
                    if let longLabel { reference[i].longLabels.append(longLabel) }
                    if let label { reference[i].labels.append(label) }
                }
                observeCards()
            }
        }
        let counts = reference.map(\.windows).reduce(0,+)
        let labeled = reference.map { $0.labels.count }.reduce(0,+)
        print("REPLAY \(scenario) windows=\(counts) labeled=\(labeled) neutral=\(counts-labeled) cards=\(positions.count) laneChanges=\(changes)")
        for (idx, turn) in reference.enumerated() {
            print("turn=\(idx+1) speaker=\(turn.speaker) windows=\(turn.windows) labels=\(turn.labels) cards=\(turn.cards.sorted()) colors=\(turn.colors.sorted()) longOnly=\(turn.longLabels)")
        }
        guard counts > 0, !positions.isEmpty else { throw ModelError.corrupt }
    }
}
