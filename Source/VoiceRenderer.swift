import Foundation

struct VoiceRequest: Sendable {
    let helper: URL
    let phonetic: URL
    let resources: URL
    let model: URL
    let voices: URL
    let vocab: [String: Int]
    let language: String
    let key: String
    let speed: Double
}

enum VoiceError: Error { case failed, tooLong }

/// Single-use, off the main thread. Native tools receive text and PCM only through pipes.
final class VoiceRenderer: @unchecked Sendable {
    private let lock = NSLock()
    private var active: Process?
    private var cancelled = false

    func cancel() {
        lock.withLock {
            cancelled = true
            if let active, active.isRunning { active.terminate() }
        }
    }

    private func execute(_ url: URL, _ args: [String], _ input: String) throws -> Data {
        let process = Process(), source = Pipe(), sink = Pipe()
        process.executableURL = url
        process.arguments = args
        process.standardInput = source
        process.standardOutput = sink
        process.standardError = FileHandle.nullDevice
        process.environment = ["LC_ALL": "en_US.UTF-8"]
        let bytes = Data((input + "\n").utf8)
        guard bytes.count <= 4096 else { throw VoiceError.tooLong }
        // The bounded input fits the pipe before launch, even if exec fails.
        try source.fileHandleForWriting.write(contentsOf: bytes)
        try source.fileHandleForWriting.close()
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            try process.run()
            active = process
        }
        let timeout = DispatchWorkItem { [weak self, weak process] in
            guard let self, let process else { return }
            self.lock.withLock {
                if self.active === process && process.isRunning { process.terminate() }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: timeout)
        defer { timeout.cancel(); lock.withLock { active = nil } }
        let data = try sink.fileHandleForReading.readToEnd()
        process.waitUntilExit()
        guard !lock.withLock({ cancelled }) else { throw CancellationError() }
        guard process.terminationStatus == 0, let data, !data.isEmpty else { throw VoiceError.failed }
        return data
    }

    private func phones(_ text: String, _ request: VoiceRequest) throws -> [Int] {
        let lang = request.language
        let voice = ["en":"en-us","pt":"pt-br","fr":"fr-fr"][lang] ?? lang
        let args = ["--path=" + request.resources.path, "-q", "-v", voice, "--ipa", "--tie=^", "--stdin"]
        var normalized = text.replacingOccurrences(of: "।", with: ".")
            .replacingOccurrences(of: #"[\[\]<>\n\r]"#, with: " ", options: .regularExpression)
        if lang == "ru" {
            for (a,b) in [("USB","ю эс би"),("API","эй пи ай"),("CPU","си пи ю"),("ГБ","гигабайт"),("МГц","мегагерц")] {
                normalized = normalized.replacingOccurrences(of: "\\b" + a + "\\b", with: b, options: .regularExpression)
            }
        }
        let raw = try execute(request.phonetic, args, normalized)
        var value = String(decoding: raw, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\([a-z0-9-]+\)"#, with: "", options: .regularExpression)
        let marks = normalized.filter { ".,!?;:…".contains($0) }
        let clauses = value.split(separator: "\n", omittingEmptySubsequences: true)
        value = clauses.enumerated().map { i, clause in
            let mark = i == clauses.count-1 ? normalized.last.flatMap { ".,!?;:…".contains($0) ? $0 : nil }
                : marks.dropFirst(i).first ?? ","
            return String(clause) + (mark.map(String.init) ?? "")
        }.joined(separator: " ")
        for (a,b) in [("a^ɪ","I"),("a^ʊ","W"),("d^z","ʣ"),("d^ʒ","ʤ"),("e^ɪ","A"),("o^ʊ","O"),
                      ("ə^ʊ","Q"),("s^s","S"),("t^s","ʦ"),("t^ʃ","ʧ"),("ɔ^ɪ","Y"),("^",""),
                      ("ɭ","l"),("ɫ","l"),("ɵ","ø"),("ε","ɛ"),(" "," "),("r.h","ɽʰ"),("r.","ɽ")] {
            if lang != "hi" && a.hasPrefix("r.") { continue }
            value = value.replacingOccurrences(of: a, with: b)
        }
        if lang == "en" {
            value = value.replacingOccurrences(of: "ɜː", with: "ɜɹ")
                .replacingOccurrences(of: "ː", with: "").replacingOccurrences(of: "ɾ", with: "T")
        }
        let tokens = value.unicodeScalars.compactMap { request.vocab[String($0)] }
        guard !tokens.isEmpty, tokens.count <= 245 else { throw VoiceError.tooLong }
        return tokens
    }

    func render(_ text: String, request: VoiceRequest) throws -> Data {
        let tokens = try phones(text, request)
        let input = String(request.speed) + " " + tokens.map(String.init).joined(separator: " ")
        let pcm = try execute(request.helper, [request.model.path, request.voices.path, request.key], input)
        guard pcm.count % 2 == 0 && pcm.count <= 36 * 48000 else { throw VoiceError.failed }
        return pcm
    }

    // Kitten's mono 24 kHz, signed 16-bit PCM has variable padding. Keep
    // 70 ms before and 110 ms after anything above -63 dBFS. Never gate
    // silence within an utterance or process the captured system audio.
    static func trimPadding(_ pcm: Data) -> Data {
        pcm.withUnsafeBytes { bytes in
            let samples = bytes.bindMemory(to: Int16.self)
            guard let first = samples.firstIndex(where: { $0.magnitude > 24 }),
                  let last = samples.lastIndex(where: { $0.magnitude > 24 }) else { return pcm }
            let start = max(0, first - 1680)
            let end = min(samples.count, last + 1 + 2640)
            return Data(bytes[(start*2)..<(end*2)])
        }
    }

    static func wav(_ samples: Data) -> Data {
        var out = Data("RIFF".utf8)
        func bytes<T: FixedWidthInteger>(_ n: T) {
            withUnsafeBytes(of: n.littleEndian) { out.append(contentsOf: $0) }
        }
        bytes(UInt32(36 + samples.count))
        out.append(Data("WAVEfmt ".utf8))
        bytes(UInt32(16)); bytes(UInt16(1)); bytes(UInt16(1))
        bytes(UInt32(24000)); bytes(UInt32(48000)); bytes(UInt16(2)); bytes(UInt16(16))
        out.append(Data("data".utf8)); bytes(UInt32(samples.count))
        out.append(samples)
        return out
    }
}
