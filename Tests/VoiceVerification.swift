import AVFoundation
import Foundation

@main struct VoiceVerification {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let library = URL(fileURLWithPath: CommandLine.arguments[2])
        let initial = ProcessInfo.processInfo.systemUptime
        guard let model = VoiceEmbedding(config: VoiceConfig(library: library,
                                                            model: root.appendingPathComponent("campplus.onnx"))) else {
            print("FAIL optional speaker runtime failed to load")
            exit(1)
        }
        print("speaker_model_load_ms=\((ProcessInfo.processInfo.systemUptime - initial) * 1000)")
        let a = try read("A", in: root)
        let b = try read("B", in: root)
        let c = try read("C", in: root)
        let firstA = a[5600..<36_000]
        let firstB = b[5600..<36_000]
        let againA = a[43_000..<73_400]
        let firstC = c[5600..<36_000]
        let overlapping = Array(zip(firstA, firstB).map { 0.5 * $0.0 + 0.5 * $0.1 })
        let rapid = Array(firstA.prefix(15_200)) + Array(firstB.suffix(15_200))
        let test: [(String, ArraySlice<Float>, Int?)] = [
            ("A confirmation pending", firstA, nil), ("A", a[8500..<38_900], 1),
            ("B confirmation pending", firstB, nil), ("B", b[8500..<38_900], 2),
            ("A returns", againA, 1), ("C confirmation pending", firstC, nil), ("C", c[8500..<38_900], 3),
            ("A+B overlap", overlapping[...], nil), ("quick A/B boundary", rapid[...], nil)
        ]
        let references = [model.extract(firstA)!, model.extract(firstB)!, model.extract(firstC)!]
        var clustering = VoiceClusters()
        var allPassed = true
        for (scenario, pcm, expected) in test {
            let started = ProcessInfo.processInfo.systemUptime
            let middle = pcm.startIndex + pcm.count / 2
            guard let whole = model.extract(pcm), let first = model.extract(pcm[..<middle]),
                  let last = model.extract(pcm[middle...]) else {
                print("FAIL embedding \(scenario)")
                exit(1)
            }
            let similarity = VoiceEmbedding.similarity(first, last)
            let fullScores = references.map { VoiceEmbedding.similarity($0, whole) }
            let leftScores = references.map { VoiceEmbedding.similarity($0, first) }
            let rightScores = references.map { VoiceEmbedding.similarity($0, last) }
            print("scores \(scenario) full=\(fullScores) halves=\(leftScores)/\(rightScores)")
            let label = clustering.identify(whole: whole, first: first, last: last)
            let passed = label == expected
            allPassed = allPassed && passed
            let show = label.map(String.init) ?? "neutral"
            print("\(passed ? "PASS" : "FAIL") \(scenario) label=\(show) within_window_similarity=\(similarity) ms=\((ProcessInfo.processInfo.systemUptime - started) * 1000)")
        }
        let late = VoiceTurn(start: 1.4, end: 3.1, label: 3)
        let label = VoicePresentation.label(at: 0.72, range: 0.1...2.4, turns: [late])
        let mixed = VoicePresentation.label(at: 0.2, range: 0...3,
                                            turns: [VoiceTurn(start: 1, end: 2, label: 1),
                                                    VoiceTurn(start: 2, end: 3, label: 2)])
        print("\(label == 3 ? "PASS" : "FAIL") a card can use a speaker confirmed after its first words")
        print("\(mixed == nil ? "PASS" : "FAIL") competing labels keep the card neutral")
        if CommandLine.arguments.contains("--replay") { try SpeakerReplay.run(root: root, model: model) }
        if !allPassed || label != 3 || mixed != nil { exit(1) }
    }

    static func read(_ name: String, in root: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: root.appendingPathComponent(name + ".aiff"))
        let frames: AVAudioFrameCount = 4096
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)!
        let converter = Resampler(rate: file.processingFormat.sampleRate, frames: frames)!
        var samples: [Float] = []
        while file.framePosition < file.length {
            try file.read(into: buffer)
            if let input = buffer.floatChannelData?[0] {
                converter.convert(input, count: Int(buffer.frameLength)) {
                    samples.append(contentsOf: UnsafeBufferPointer(start: $0, count: $1))
                }
            }
        }
        return samples
    }
}
