import AVFoundation
import AutoSubNative
import CryptoKit
import Darwin
import Foundation

private struct Manifest: Decodable {
    struct Asset: Decodable { let sha256: String }
    struct Clip: Decodable {
        let id: String
        let wav: String
        let language: String
        let reference: String
        let frames: Int
        let sha256: String
        let after_pause_frame: Int?
    }
    let api: UInt32
    let chunk_frames: Int
    let sample_rate: Int
    let assets: [String: Asset]
    let cases: [Clip]
}

private struct ProbeError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private func verify(_ url: URL, sha256: String?) throws {
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    guard actual == sha256 else {
        throw ProbeError("SHA-256 mismatch: \(url.path)")
    }
}

private func normalized(_ text: String) -> String {
    text.precomposedStringWithCanonicalMapping.lowercased()
        .replacingOccurrences(of: "ё", with: "е")
        .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
}

@main private struct TinyASRAB {
    static func main() throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else { throw ProbeError("Usage: TinyASRAB <fixture directory> <model directory>") }
        let fixtures = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let models = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: fixtures.appendingPathComponent("manifest.json")))
        guard tinyasr_version() == manifest.api, manifest.chunk_frames == 512, manifest.sample_rate == 16_000 else {
            throw ProbeError("Unexpected ABI or stream configuration")
        }
        let model = models.appendingPathComponent("en-ru-uk.tzf")
        let vad = models.appendingPathComponent("silero_vad.onnx")
        for asset in [model, vad] {
            try verify(asset, sha256: manifest.assets[asset.lastPathComponent]?.sha256)
        }
        let started = ProcessInfo.processInfo.systemUptime
        let recognizer = try Recognizer(model: model, vad: vad)
        try emit(["api": tinyasr_version(), "chunk_ms": recognizer.chunkMS,
                  "model_load_ms": (ProcessInfo.processInfo.systemUptime - started) * 1000])
        for clip in manifest.cases {
            try run(clip, fixtures: fixtures, recognizer: recognizer)
        }
        var usage = rusage()
        if getrusage(RUSAGE_SELF, &usage) == 0 {
            try emit(["peak_rss_bytes": usage.ru_maxrss])
        }
    }

    private static func run(_ clip: Manifest.Clip, fixtures: URL, recognizer: Recognizer) throws {
        let url = fixtures.appendingPathComponent(clip.wav)
        try verify(url, sha256: clip.sha256)
        let audio = try AVAudioFile(forReading: url)
        guard audio.fileFormat.channelCount == 1, audio.fileFormat.sampleRate == 16_000,
              audio.fileFormat.commonFormat == .pcmFormatInt16, audio.length == clip.frames,
              let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 512) else {
            throw ProbeError("Unexpected WAV format: \(clip.wav)")
        }
        try recognizer.start(language: clip.language)
        defer { recognizer.end() }

        var trace: [[String: Any]] = []
        var final: [TimedWord] = []
        var firstPartial: Int?
        var firstFinal: Int?
        var postPauseFirstWord: String?
        var elapsed = 0.0
        var longestPush = 0.0
        var transientWords = Set<String>()

        func accept(_ events: [RecognitionEvent], frame: Int, phase: String) {
            for event in events {
                let words = event.type == .partial ? (event.open ?? []) + (event.tail ?? []) : (event.words ?? [])
                let text = TimedWord.render(words)
                var entry: [String: Any] = ["type": event.type.rawValue, "frame": frame,
                                            "phase": phase, "text": text]
                if let at = event.at { entry["at_seconds"] = at }
                trace.append(entry)
                if !text.isEmpty {
                    switch event.type {
                    case .partial:
                        firstPartial = firstPartial ?? frame
                        transientWords.formUnion(normalized(text).split(separator: " ").map(String.init))
                    case .commit, .replace:
                        firstFinal = firstFinal ?? frame
                        if event.type == .replace { final = words }
                        else { final.append(contentsOf: words) }
                        if let after = clip.after_pause_frame, postPauseFirstWord == nil {
                            let onset = Double(after) / 16_000
                            let next = words.first { $0.end > onset }
                            postPauseFirstWord = next.flatMap { normalized($0.text).split(separator: " ").first.map(String.init) }
                        }
                    case .eou: break
                    }
                }
            }
        }

        while audio.framePosition < audio.length {
            try audio.read(into: buffer)
            guard let pcm = buffer.floatChannelData?[0], buffer.frameLength > 0 else {
                throw ProbeError("Failed to read PCM: \(clip.wav)")
            }
            let start = ProcessInfo.processInfo.systemUptime
            let events = recognizer.push(pcm, count: Int(buffer.frameLength))
            let time = (ProcessInfo.processInfo.systemUptime - start) * 1000
            elapsed += time
            longestPush = max(longestPush, time)
            accept(events, frame: Int(audio.framePosition), phase: "push")
        }
        let start = ProcessInfo.processInfo.systemUptime
        let finished = recognizer.finish()
        let finishMS = (ProcessInfo.processInfo.systemUptime - start) * 1000
        accept(finished, frame: clip.frames, phase: "finish")

        let transcript = TimedWord.render(final)
        let result: [String: Any] = [
            "id": clip.id, "language": clip.language, "reference": normalized(clip.reference),
            "final": transcript, "normalized_final": normalized(transcript),
            "first_partial_frame": firstPartial.map { $0 as Any } ?? NSNull(),
            "first_final_frame": firstFinal.map { $0 as Any } ?? NSNull(),
            "post_pause_first_word": postPauseFirstWord.map { $0 as Any } ?? NSNull(),
            "no_speech_partial_words": clip.reference.isEmpty ? transientWords.sorted() : [],
            "push_ms": elapsed, "max_push_ms": longestPush, "finish_ms": finishMS, "events": trace,
        ]
        try emit(result)
    }

    private static func emit(_ value: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
        print(String(decoding: data, as: UTF8.self))
    }
}
