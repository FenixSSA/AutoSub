import AutoSubSpeaker
import Accelerate
import Foundation

struct VoiceTurn {
    let start: Double
    let end: Double
    let label: Int?
}

enum VoicePresentation {
    static func label(at point: Double, range: ClosedRange<Double>?, turns: [VoiceTurn]) -> Int? {
        if let turn = turns.last(where: { $0.start - 0.18 <= point && $0.end + 0.08 >= point }),
           let label = turn.label { return label }
        guard let range, range.upperBound - range.lowerBound >= 0.30 else { return nil }
        var evidence: [Int: Double] = [:]
        for turn in turns {
            guard let label = turn.label else { continue }
            let overlap = min(range.upperBound, turn.end) - max(range.lowerBound, turn.start)
            guard overlap >= 0.29 else { continue }
            evidence[label] = max(evidence[label] ?? 0, overlap)
        }
        let strongest = evidence.sorted { $0.value > $1.value }
        guard let first = strongest.first else { return nil }
        if strongest.count > 1 && strongest[1].value >= first.value * 0.65 { return nil }
        return first.key
    }
}

struct VoiceConfig: Equatable, Sendable {
    let library: URL
    let model: URL
}

final class VoiceEmbedding {
    private let engine: OpaquePointer
    private let size: Int

    init?(config: VoiceConfig) {
        guard let engine = ASVoiceCreate(config.library.path, config.model.path) else { return nil }
        let size = Int(ASVoiceDimension(engine))
        guard (16...2048).contains(size) else { ASVoiceDestroy(engine); return nil }
        self.engine = engine
        self.size = size
    }

    deinit { ASVoiceDestroy(engine) }

    func extract(_ data: ArraySlice<Float>) -> [Float]? {
        var result = [Float](repeating: 0, count: size)
        let success = data.withUnsafeBufferPointer {
            ASVoiceEmbed(engine, $0.baseAddress, Int32($0.count), &result, Int32(size))
        }
        return success == 1 ? Self.normalized(result) : nil
    }

    static func similarity(_ left: [Float], _ right: [Float]) -> Float {
        guard left.count == right.count else { return 0 }
        var score: Float = 0
        vDSP_dotpr(left, 1, right, 1, &score, vDSP_Length(left.count))
        return score
    }

    static func normalized(_ values: [Float]) -> [Float]? {
        let length = sqrt(similarity(values, values))
        guard length > 0.0001, length.isFinite else { return nil }
        return values.map { $0 / length }
    }
}

struct VoiceClusters {
    private var centers: [[Float]] = []
    private var candidate: [Float]?

    mutating func identify(whole: [Float], first: [Float], last: [Float]) -> Int? {
        let agreement = VoiceEmbedding.similarity(first, last)
        guard agreement > 0.43 else { candidate = nil; return nil }

        let ranked = centers.enumerated().map { index, center in
            (index, VoiceEmbedding.similarity(center, whole))
        }.sorted { $0.1 > $1.1 }
        let runnerUp = ranked.dropFirst().first?.1 ?? 0
        if let best = ranked.first, best.1 >= 0.64 {
            candidate = nil
            let center = centers[best.0]
            guard ranked.count == 1 || best.1 - runnerUp > 0.13 else { return nil }
            let adapted = zip(center, whole).map { 0.88 * $0.0 + 0.12 * $0.1 }
            if let mean = VoiceEmbedding.normalized(adapted) { centers[best.0] = mean }
            return best.0 + 1
        }
        let bestScore = ranked.first?.1 ?? 0
        guard agreement > 0.60, bestScore < 0.60, runnerUp < 0.32, centers.count < 3 else {
            candidate = nil
            return nil
        }
        guard let previous = candidate, VoiceEmbedding.similarity(previous, whole) >= 0.62 else {
            candidate = whole
            return nil
        }
        candidate = nil
        let mean = zip(previous, whole).map { ($0.0 + $0.1) * 0.5 }
        centers.append(VoiceEmbedding.normalized(mean) ?? whole)
        return centers.count
    }
}

// Allocated only when the optional mode is enabled. This ring runs on the
// ASR worker, separate from the Core Audio realtime callback.
struct VoiceHistory {
    private var values = [Float](repeating: 0, count: 16_000 * 14)
    private var written = 0
    private var nextEnd = 0.0

    mutating func append(_ data: UnsafePointer<Float>, count: Int) {
        for index in 0..<count { values[(written + index) % values.count] = data[index] }
        written += count
    }

    mutating func window(for events: [RecognitionEvent]) -> (samples: [Float], start: Double, end: Double)? {
        let words = events.flatMap { event in event.words ?? ((event.open ?? []) + (event.tail ?? [])) }
        guard let last = words.last, last.end.isFinite, last.end >= nextEnd else { return nil }
        var first = last.start
        var boundary = last.start
        for word in words.reversed() {
            guard boundary - word.end < 0.32, last.end - word.start <= 2.4 else { break }
            first = word.start
            boundary = word.start
        }
        let end = min(last.end, Double(written) / 16_000)
        guard end > first + 1.05 else { return nil }
        let start = max(first, end - 1.9)
        let begin = Int(start * 16_000)
        let finish = min(Int(end * 16_000), written)
        guard begin >= max(0, written - values.count), finish > begin else { return nil }

        let pcm = (begin..<finish).map { values[$0 % values.count] }
        let mean = pcm.reduce(Float(0)) { $0 + $1 * $1 } / Float(pcm.count)
        guard mean > 0.000004 else { return nil }
        nextEnd = end + 0.68
        return (pcm, start, end)
    }
}

final class VoiceWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "pro.autosub.speakers", qos: .utility)
    private let slot = DispatchSemaphore(value: 1)
    private var model: VoiceEmbedding?
    private var config: VoiceConfig?
    private var clusters = VoiceClusters()

    func reset(keepModel: Bool) {
        queue.async {
            self.clusters = VoiceClusters()
            if !keepModel { self.model = nil; self.config = nil }
        }
    }

    func analyze(_ data: [Float], start: Double, end: Double, config: VoiceConfig,
                 complete: @escaping (VoiceTurn?) -> Void) {
        guard slot.wait(timeout: .now()) == .success else { return }
        queue.async {
            defer { self.slot.signal() }
            if self.config != config {
                self.model = VoiceEmbedding(config: config)
                self.config = config
            }
            guard let model = self.model else { complete(nil); return }
            let middle = data.count / 2
            guard let whole = model.extract(data[...]),
                  let first = model.extract(data[..<middle]),
                  let last = model.extract(data[middle...]) else { return }
            let label = self.clusters.identify(whole: whole, first: first, last: last)
            complete(VoiceTurn(start: start, end: end, label: label))
        }
    }
}
