import AutoSubNative
import Foundation

struct LanguageCandidate {
    let choiceID: String
    let code: String
    let model: URL
}

struct LanguageConfiguration {
    let model: URL
    let vad: URL
    let candidates: [LanguageCandidate]
}

struct LanguageDetection {
    let code: String?
    let choiceID: String?
    let skippedSeconds: Double
}

final class LanguageIdentifier {
    private let library: OpaquePointer

    init?(model: URL, vad: URL) {
        guard let modelBytes = try? Data(contentsOf: model), let vadBytes = try? Data(contentsOf: vad),
              let value = modelBytes.withUnsafeBytes({ tinylid_load($0.bindMemory(to: UInt8.self).baseAddress,
                                                                   $0.count) }) else { return nil }
        let ready = vadBytes.withUnsafeBytes {
            tinylid_set_vad(value, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }
        guard ready == 0 else {
            tinylid_free(value)
            return nil
        }
        library = value
    }

    deinit { tinylid_free(library) }

    func speechCount(_ samples: [Float]) -> Int {
        var speech = [Float](repeating: 0, count: samples.count)
        return Int(tinylid_speech(library, samples, samples.count, &speech))
    }

    func identify(_ samples: [Float]) -> (code: String, confidence: Float)? {
        var code = [CChar](repeating: 0, count: 48)
        var confidence: Float = 0
        let count = code.count
        let status = tinylid_detect(library, samples, samples.count, nil, &code, count, &confidence)
        guard status == 1, code[0] != 0 else { return nil }
        return (String(cString: code), confidence)
    }
}

struct LanguageProbe {
    static let maxFrames = 86_400
    let detector: LanguageIdentifier
    private(set) var pending: [Float] = []
    private(set) var skippedSeconds = 0.0
    private var lastCheck = 0

    init(detector: LanguageIdentifier) { self.detector = detector }

    mutating func append(_ samples: UnsafePointer<Float>, count: Int) -> Bool {
        guard count > 0 else { return false }
        if pending.isEmpty {
            let hasSignal = UnsafeBufferPointer(start: samples, count: count).contains { abs($0) > 0.013 }
            if !hasSignal {
                skippedSeconds += Double(count) / 16_000
                return false
            }
        }
        pending.append(contentsOf: UnsafeBufferPointer(start: samples, count: count))
        if pending.count >= Self.maxFrames { return true }
        guard pending.count >= 41_600, pending.count - lastCheck >= 10_000 else { return false }
        lastCheck = pending.count
        return detector.speechCount(pending) >= 24_000
    }

    func result() -> String? {
        guard let result = detector.identify(pending), result.confidence >= 0.60,
              result.code != "nospeech", result.code != "other" else { return nil }
        return result.code
    }

    static func match(_ code: String, candidates: [LanguageCandidate]) -> LanguageCandidate? {
        let special: Set<String> = ["ku-kurmanji", "ku-sorani"]
        let normalized = code.lowercased()
        if let exact = candidates.first(where: { $0.code.lowercased() == normalized }) { return exact }
        guard !special.contains(normalized) else { return nil }
        return candidates.first { base($0.code) == base(code) }
    }

    private static func base(_ code: String) -> String {
        code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() } ?? code.lowercased()
    }
}

// Runs only on the recognition queue. During normal speech every frame goes
// straight to ASR. Only a possible change holds one independent second window,
// which is delivered once, to the old or new recognizer after confirmation.
final class LiveLanguageMonitor {
    enum Action {
        case forward, hold
        case flush([Float], LanguageCandidate?)
    }

    static let window = 41_600
    private let detector: LanguageIdentifier
    private let candidates: [LanguageCandidate]
    private var current: String
    private var suspected: String?
    private var samples: [Float] = []

    init(detector: LanguageIdentifier, candidates: [LanguageCandidate], current: String) {
        self.detector = detector
        self.candidates = candidates
        self.current = current
        samples.reserveCapacity(Self.window + 4096)
    }

    func accept(_ code: String) { current = code }

    func append(_ pcm: UnsafePointer<Float>, count: Int) -> Action {
        samples.append(contentsOf: UnsafeBufferPointer(start: pcm, count: count))
        guard samples.count >= Self.window else { return suspected == nil ? .forward : .hold }
        defer { samples.removeAll(keepingCapacity: true) }
        let next = candidate()
        if let suspected {
            self.suspected = nil
            return .flush(samples, next?.choiceID == suspected ? next : nil)
        }
        suspected = next?.choiceID
        return .forward
    }

    private func candidate() -> LanguageCandidate? {
        guard samples.contains(where: { abs($0) > 0.013 }),
              detector.speechCount(samples) >= 19_200,
              let result = detector.identify(samples), result.confidence >= 0.60,
              let match = LanguageProbe.match(result.code, candidates: candidates),
              LanguageProbe.match(result.code, candidates: candidates.filter { $0.code == current }) == nil
        else { return nil }
        return match
    }
}
