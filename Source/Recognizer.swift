import Foundation
import AVFoundation
import AutoSubNative

struct TimedWord: Decodable, Equatable {
    let text: String
    let start: Double
    let end: Double
    let join: Bool?

    static func render(_ words: [TimedWord]) -> String {
        var result = ""
        for word in words {
            if !result.isEmpty && word.join != true { result += " " }
            result += word.text
        }
        return normalizePunctuation(result.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    static func normalizePunctuation(_ value: String) -> String {
        value.replacingOccurrences(of: "。.", with: "。")
            .replacingOccurrences(of: "！.", with: "！")
            .replacingOccurrences(of: "？.", with: "？")
    }

}

struct RecognitionEvent: Decodable {
    enum Kind: String, Decodable { case commit, partial, replace, eou }
    let type: Kind
    let words: [TimedWord]?
    let open: [TimedWord]?
    let tail: [TimedWord]?
    let at: Double?
}

// Each instance stays on a single serial recognition queue.
final class Recognizer {
    private let model: OpaquePointer
    private var session: OpaquePointer?
    private let decoder = JSONDecoder()
    private var language: String?
    let chunkMS: UInt32

    init(model modelURL: URL, vad vadURL: URL) throws {
        var error = [CChar](repeating: 0, count: 768)
        guard let loaded = tinyasr_load_file(modelURL.path, vadURL.path, &error, error.count),
              tinyasr_chunk_ms(loaded) > 0 else { throw ModelError.corrupt }
        model = loaded
        tinyasr_set_threads(model, 1)
        chunkMS = tinyasr_chunk_ms(model)
    }

    deinit {
        tinyasr_session_free(session)
        tinyasr_free(model)
    }

    func start(language: String) throws {
        var error = [CChar](repeating: 0, count: 768)
        guard let next = tinyasr_session_new(model, language, nil, 0, 1, &error, error.count)
        else { throw ModelError.corrupt }
        end()
        session = next
        self.language = language
    }

    func restart() throws {
        if let language { try start(language: language) }
    }

    func end() {
        tinyasr_session_free(session)
        session = nil
    }

    func push(_ samples: UnsafePointer<Float>, count: Int) -> [RecognitionEvent] {
        decode(tinyasr_session_push(session, samples, count))
    }

    func finish() -> [RecognitionEvent] { decode(tinyasr_session_finish(session)) }

    private func decode(_ response: UnsafePointer<CChar>?) -> [RecognitionEvent] {
        guard let response else { return [] }
        return (try? decoder.decode([RecognitionEvent].self, from: Data(bytes: response, count: strlen(response)))) ?? []
    }
}

// Streaming sample rate conversion, with exactly one input buffer supplied per call.
final class Resampler {
    private let converter: AVAudioConverter
    private let input: AVAudioPCMBuffer
    private let output: AVAudioPCMBuffer

    init?(rate: Double, frames: AVAudioFrameCount) {
        guard let from = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let to = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let converter = AVAudioConverter(from: from, to: to),
              let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: frames),
              let output = AVAudioPCMBuffer(pcmFormat: to,
                                            frameCapacity: AVAudioFrameCount(ceil(Double(frames) * 16_000 / rate)) + 128)
        else { return nil }
        converter.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
        self.converter = converter
        self.input = input
        self.output = output
    }

    func convert(_ samples: UnsafePointer<Float>, count: Int,
                 consume: (UnsafePointer<Float>, Int) -> Void) {
        guard count > 0, count <= Int(input.frameCapacity) else { return }
        input.frameLength = AVAudioFrameCount(count)
        input.floatChannelData?[0].update(from: samples, count: count)
        var supplied = false
        var error: NSError?
        output.frameLength = 0
        let status = converter.convert(to: output, error: &error) { [input] _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return input
        }
        if status != .error, let samples = output.floatChannelData?[0], output.frameLength > 0 {
            consume(samples, Int(output.frameLength))
        }
    }
}
