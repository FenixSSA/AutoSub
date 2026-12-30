import AppKit
import AutoSubNative
import AVFoundation
import CoreAudio
import UniformTypeIdentifiers

private let hal = AudioObjectID(kAudioObjectSystemObject)

private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                               mElement: kAudioObjectPropertyElementMain)
}

private func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         initial: T) -> T? {
    var query = address(selector)
    var result = initial
    var size = UInt32(MemoryLayout<T>.size)
    let code = withUnsafeMutablePointer(to: &result) {
        AudioObjectGetPropertyData(object, &query, 0, nil, &size, $0)
    }
    return code == noErr ? result : nil
}

private func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
    var query = address(selector)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(hal, &query, 0, nil, &size) == noErr, size > 0 else { return [] }
    var result = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    let code = result.withUnsafeMutableBytes {
        AudioObjectGetPropertyData(hal, &query, 0, nil, &size, $0.baseAddress!)
    }
    guard code == noErr else { return [] }
    return Array(result.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
}

private func processObject(for pid: pid_t) -> AudioObjectID? {
    var query = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
    var pid = pid
    var result = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(hal, &query, UInt32(MemoryLayout<pid_t>.size),
                                           &pid, &size, &result)
    return status == noErr && result != kAudioObjectUnknown ? result : nil
}

enum SourceMode: String, Codable, CaseIterable { case all, selected }

struct AudioProcess {
    let object: AudioObjectID
    let pid: pid_t
    let bundle: String
    let playing: Bool
}

struct AppSource: Identifiable, Equatable {
    let id: String
    let name: String
    let icon: NSImage
    let playing: Bool
    let running: Bool

    static func == (left: Self, right: Self) -> Bool {
        left.id == right.id && left.name == right.name && left.running == right.running && left.playing == right.playing
    }
}

struct AudioRoute: Equatable, Sendable {
    let mode: SourceMode
    let processes: [AudioObjectID]
    let selectedBundles: [String]
    let device: AudioObjectID
    let rate: Double
}

enum SourceRouting {
    static func owns(bundle: String, parentBundles: Set<String>, selected: Set<String>) -> Bool {
        selected.contains(bundle) || !parentBundles.isDisjoint(with: selected)
            || selected.contains { bundle.hasPrefix($0 + ".") }
    }
}

@MainActor struct AudioInventory {
    let apps: [AppSource]
    let route: AudioRoute?
    let outputActive: Bool

    init(mode: SourceMode, selections: [String: String]) {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier ?? "pro.autosub.AutoSub"
        let running = NSWorkspace.shared.runningApplications.filter { $0.processIdentifier != ownPID }
        let appsByPID = Dictionary(running.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
        let visible = running.filter { $0.activationPolicy != .prohibited && $0.bundleIdentifier != nil }
        let candidates = visible.reduce(into: selections) { result, app in
            if let id = app.bundleIdentifier { result[id] = app.localizedName ?? id }
        }
        let processes = objects(kAudioHardwarePropertyProcessObjectList).compactMap { object -> AudioProcess? in
            guard let pid = property(object, kAudioProcessPropertyPID, initial: pid_t(0)), pid > 0 else { return nil }
            let bundle = appsByPID[pid]?.bundleIdentifier
                ?? property(object, kAudioProcessPropertyBundleID, initial: "" as CFString).map { $0 as String }
                ?? ""
            return AudioProcess(object: object, pid: pid, bundle: bundle,
                                playing: property(object, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0)) == 1)
        }
        var matched: [String: [AudioProcess]] = [:]
        let candidateIDs = Set(candidates.keys)
        for process in processes where process.pid != ownPID && process.bundle != ownBundle {
            var ancestorBundles: Set<String> = []
            var parent = ASParentPID(process.pid)
            for _ in 0..<12 {
                guard parent > 1 else { break }
                if let bundle = appsByPID[parent]?.bundleIdentifier { ancestorBundles.insert(bundle) }
                let next = ASParentPID(parent)
                if next == parent { break }
                parent = next
            }
            // A nested app or XPC helper can outlive its parent or be launched by launchd.
            let executable = appsByPID[process.pid]?.bundleURL?.standardizedFileURL.path
                ?? appsByPID[process.pid]?.executableURL?.standardizedFileURL.path
            if let executable {
                for app in visible {
                    if let path = app.bundleURL?.standardizedFileURL.path, let bundle = app.bundleIdentifier,
                       executable.hasPrefix(path + "/") {
                        ancestorBundles.insert(bundle)
                    }
                }
            }
            for candidate in candidateIDs
                where SourceRouting.owns(bundle: process.bundle, parentBundles: ancestorBundles, selected: [candidate]) {
                matched[candidate, default: []].append(process)
            }
        }

        apps = candidates.map { id, name in
            let app = visible.first { $0.bundleIdentifier == id }
            let icon = app?.icon ?? NSWorkspace.shared.icon(for: .application)
            return AppSource(id: id, name: name, icon: icon, playing: matched[id]?.contains(where: \.playing) == true,
                             running: app != nil || matched[id]?.isEmpty == false)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let device = property(hal, kAudioHardwarePropertyDefaultOutputDevice, initial: AudioObjectID(0)) ?? 0
        let rate = property(device, kAudioDevicePropertyNominalSampleRate, initial: Double(0)) ?? 0
        let ownObjects = processes.filter { $0.pid == ownPID || $0.bundle == ownBundle }.map(\.object)
        let selected = selections.keys.flatMap { matched[$0] ?? [] }
        if mode == .all {
            let exclude = Set(ownObjects + (processObject(for: ownPID).map { [$0] } ?? []))
            route = AudioRoute(mode: .all, processes: exclude.sorted(), selectedBundles: [ownBundle],
                               device: device, rate: rate)
            outputActive = processes.contains { $0.playing && $0.pid != ownPID && $0.bundle != ownBundle }
        } else {
            outputActive = selected.contains(where: \.playing)
            route = selected.isEmpty ? nil : AudioRoute(mode: .selected, processes: Set(selected.map(\.object)).sorted(),
                                                        selectedBundles: selections.keys.sorted(), device: device, rate: rate)
        }
    }
}

enum CaptureFailure: LocalizedError {
    case os(String, OSStatus), format, memory
    var permission: Bool {
        guard case .os(_, let code) = self else { return false }
        // Core Audio reports 'perm' and, depending on the HAL path, POSIX EACCES/EPERM.
        return [OSStatus(kAudioDevicePermissionsError), 1, 13].contains(code)
    }
    var errorDescription: String? {
        switch self {
        case .os(let step, let code): "\(tr(permission ? "capture.permission" : "capture.failed")) (\(step), \(code))"
        case .format: tr("capture.format")
        case .memory: tr("capture.memory")
        }
    }
}

private func require(_ status: OSStatus, _ step: String) throws {
    if status != noErr { throw CaptureFailure.os(step, status) }
}

private final class ProcessTap {
    let ring: OpaquePointer
    private(set) var format = AudioStreamBasicDescription()
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var running = false

    init(route: AudioRoute) throws {
        guard let ring = ASRingCreate(65_536) else { throw CaptureFailure.memory }
        self.ring = ring
        do {
            try connect(route)
        } catch {
            close()
            throw error
        }
    }

    deinit { close(); ASRingDestroy(ring) }

    private func connect(_ route: AudioRoute) throws {
        let description = route.mode == .all
            ? CATapDescription(monoGlobalTapButExcludeProcesses: route.processes)
            : CATapDescription(monoMixdownOfProcesses: route.processes)
        description.name = "AutoSub"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        if #available(macOS 26.0, *), route.mode == .all {
            description.bundleIDs = route.selectedBundles
        }
        try require(AudioHardwareCreateProcessTap(description, &tap), "tap")
        guard let format = currentFormat(), format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32, format.mChannelsPerFrame == 1,
              format.mBytesPerFrame == 4, format.mSampleRate.isFinite,
              (8_000...384_000).contains(format.mSampleRate) else { throw CaptureFailure.format }
        self.format = format

        let tapUID = property(tap, kAudioTapPropertyUID, initial: "" as CFString).map { $0 as String }
            ?? description.uuid.uuidString
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AutoSub",
            kAudioAggregateDeviceUIDKey: "pro.autosub.capture.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID,
                                              kAudioSubTapDriftCompensationKey: true]]
        ]
        try require(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device), "aggregate")
        try require(ASCreateIOProc(device, ring, &proc), "IOProc")
        try require(AudioDeviceStart(device, proc), "start")
        running = true
    }

    func currentFormat() -> AudioStreamBasicDescription? {
        property(tap, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
    }

    private func close() {
        if running { AudioDeviceStop(device, proc); running = false }
        if let proc { AudioDeviceDestroyIOProcID(device, proc); self.proc = nil }
        if device != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(device)
            device = AudioObjectID(kAudioObjectUnknown)
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
            tap = AudioObjectID(kAudioObjectUnknown)
        }
    }
}

enum CaptureEvent {
    case prepared
    case connected(origin: UInt64)
    case language(LanguageDetection)
    case captions([RecognitionEvent])
    case speaker(VoiceTurn?)
    case gaps(UInt64)
    case inputStalled
    case formatChanged
    case failed(Error)
}

final class CaptureWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "pro.autosub.recognition", qos: .userInitiated)
    private var recognizer: Recognizer?
    private var modelPaths: [URL] = []
    private var capture: ProcessTap?
    private var timer: DispatchSourceTimer?
    private var generation: UUID?
    private var resampler: Resampler?
    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: 4_096)
    private var dropped: UInt64 = 0
    private var received: UInt64 = 0
    private var lastInput = 0.0
    private var lastFormatCheck = 0.0
    private var stalledReported = false
    private let voice = VoiceWorker()
    private var voiceHistory: VoiceHistory?
    private var voiceConfig: VoiceConfig?
    private var voiceEpoch = UUID()
    private var languageConfig: LanguageConfiguration?
    private var identification: LanguageIdentifier?
    private var languageProbe: LanguageProbe?
    private var monitor: LiveLanguageMonitor?
    private var activeLanguage = ""
    private var consumedFrames = 0

    deinit { samples.deallocate() }

    func prepare(id: UUID, files: (model: URL, vad: URL), language: String,
                 detection: LanguageConfiguration?,
                 tell: @escaping (CaptureEvent) -> Void) {
        queue.async {
            self.disconnect()
            self.generation = id
            self.languageConfig = detection
            self.identification = detection.flatMap { LanguageIdentifier(model: $0.model, vad: $0.vad) }
            self.languageProbe = nil
            do {
                let paths = [files.model, files.vad]
                if self.modelPaths != paths || self.recognizer == nil {
                    self.recognizer = nil
                    self.recognizer = try Recognizer(model: files.model, vad: files.vad)
                    self.modelPaths = paths
                }
                try self.recognizer?.start(language: language)
                self.activeLanguage = language
                tell(.prepared)
                if detection != nil && self.identification == nil {
                    self.languageConfig = nil
                    tell(.language(LanguageDetection(code: nil, choiceID: nil, skippedSeconds: 0)))
                }
            } catch {
                self.recognizer = nil
                tell(.failed(error))
            }
        }
    }

    func connect(id: UUID, route: AudioRoute?, speaker: VoiceConfig? = nil, tell: @escaping (CaptureEvent) -> Void) {
        queue.async { [self] in
            guard self.generation == id, let recognizer = self.recognizer else { return }
            self.disconnect()
            guard let route else { self.voice.reset(keepModel: false); return }
            self.languageProbe = self.identification.map(LanguageProbe.init(detector:))
            self.voiceConfig = speaker
            self.voiceHistory = speaker == nil ? nil : VoiceHistory()
            self.voice.reset(keepModel: speaker != nil)
            do {
                try recognizer.restart()
                let capture = try ProcessTap(route: route)
                self.resampler = Resampler(rate: capture.format.mSampleRate, frames: 4_096)
                guard self.resampler != nil else { throw CaptureFailure.format }
                self.capture = capture
                self.dropped = 0
                self.received = 0
                self.lastInput = ProcessInfo.processInfo.systemUptime
                self.lastFormatCheck = self.lastInput
                self.stalledReported = false
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now(), repeating: .milliseconds(32), leeway: .milliseconds(6))
                timer.setEventHandler { [weak self] in self?.drain(tell: tell) }
                self.timer = timer
                timer.resume()
            } catch {
                self.disconnect()
                tell(.failed(error))
            }
        }
    }

    func stop(releaseModel: Bool = false, complete: (() -> Void)? = nil) {
        queue.async {
            self.generation = nil
            self.disconnect()
            self.recognizer?.end()
            self.languageConfig = nil
            self.identification = nil
            self.languageProbe = nil
            self.voice.reset(keepModel: false)
            if releaseModel {
                self.recognizer = nil
                self.modelPaths = []
            }
            complete?()
        }
    }

    private func disconnect() {
        timer?.cancel()
        timer = nil
        capture = nil
        resampler = nil
        voiceHistory = nil
        voiceConfig = nil
        languageProbe = nil
        monitor = nil
        consumedFrames = 0
        voiceEpoch = UUID()
    }

    private func drain(tell: @escaping (CaptureEvent) -> Void) {
        guard let capture, recognizer != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let total = ASRingReceived(capture.ring)
        if total > received {
            if received == 0 || stalledReported { tell(.connected(origin: ASRingInputHostTime(capture.ring))) }
            lastInput = now
            stalledReported = false
            received = total
        } else if now - lastInput >= 4, !stalledReported {
            stalledReported = true
            tell(.inputStalled)
        }

        if now - lastFormatCheck >= 1 {
            lastFormatCheck = now
            if let format = capture.currentFormat(), format.mSampleRate != capture.format.mSampleRate
                || format.mFormatFlags != capture.format.mFormatFlags {
                disconnect()
                tell(.formatChanged)
                return
            }
        }

        let newDropped = ASRingDropped(capture.ring)
        if newDropped != dropped {
            ASRingDiscard(capture.ring)
            tell(.gaps(newDropped - dropped))
            dropped = newDropped
            do {
                try recognizer?.restart()
                languageProbe = identification.map(LanguageProbe.init(detector:))
                monitor = nil
                consumedFrames = 0
                resampler = Resampler(rate: capture.format.mSampleRate, frames: 4_096)
                if voiceConfig != nil {
                    voiceEpoch = UUID()
                    voiceHistory = VoiceHistory()
                    voice.reset(keepModel: true)
                }
            } catch {
                disconnect()
                tell(.failed(error))
            }
            return
        }

        for _ in 0..<4 {
            let count = Int(ASRingRead(capture.ring, samples, 4_096))
            guard count > 0 else { return }
            resampler?.convert(samples, count: count) { pcm, frames in
                self.recognize(pcm, frames: frames, tell: tell)
            }
        }
    }
    private func select(_ candidate: LanguageCandidate, vad: URL) -> Bool {
        do {
            let paths = [candidate.model, vad]
            if modelPaths == paths, let recognizer {
                try recognizer.start(language: candidate.code)
            } else {
                let replacement = try Recognizer(model: candidate.model, vad: vad)
                try replacement.start(language: candidate.code)
                recognizer = replacement
                modelPaths = paths
            }
            activeLanguage = candidate.code
            return true
        } catch { return false }
    }

    private func recognize(_ pcm: UnsafePointer<Float>, frames: Int, tell: @escaping (CaptureEvent) -> Void) {
        if languageProbe != nil, let config = languageConfig {
            guard languageProbe?.append(pcm, count: frames) == true, let probe = languageProbe else { return }
            let code = probe.result()
            if code == nil && probe.pending.count < LanguageProbe.maxFrames { return }
            let selected = code.flatMap { LanguageProbe.match($0, candidates: config.candidates) }
            let found = selected.flatMap { select($0, vad: config.vad) ? $0 : nil }
            consumedFrames = Int((probe.skippedSeconds * 16_000).rounded())
            let current = config.candidates.first { $0.code == activeLanguage }
            let fallback = current?.choiceID == config.candidates.first?.choiceID ? nil : current?.choiceID
            tell(.language(LanguageDetection(code: code, choiceID: found?.choiceID ?? fallback,
                                             skippedSeconds: probe.skippedSeconds)))
            languageProbe = nil
            if config.candidates.count > 1 {
                monitor = LiveLanguageMonitor(detector: probe.detector, candidates: config.candidates, current: activeLanguage)
            }
            replay(probe.pending, tell: tell)
            return
        }
        switch monitor?.append(pcm, count: frames) {
        case .hold: return
        case .flush(let audio, let next):
            if let next, let config = languageConfig, select(next, vad: config.vad) {
                monitor?.accept(next.code)
                voiceEpoch = UUID()
                if voiceConfig != nil { voiceHistory = VoiceHistory(); voice.reset(keepModel: true) }
                tell(.language(LanguageDetection(code: next.code, choiceID: next.choiceID,
                                                 skippedSeconds: Double(consumedFrames) / 16_000)))
            }
            replay(audio, tell: tell)
        case .forward, nil:
            feed(pcm, frames: frames, tell: tell)
        }
    }

    private func replay(_ audio: [Float], tell: @escaping (CaptureEvent) -> Void) {
        audio.withUnsafeBufferPointer { buffer in
            guard let samples = buffer.baseAddress else { return }
            for index in stride(from: 0, to: buffer.count, by: 512) {
                feed(samples.advanced(by: index), frames: min(512, buffer.count - index), tell: tell)
            }
        }
    }

    private func feed(_ pcm: UnsafePointer<Float>, frames: Int, tell: @escaping (CaptureEvent) -> Void) {
        guard let recognizer else { return }
        consumedFrames += frames
        voiceHistory?.append(pcm, count: frames)
        let events = recognizer.push(pcm, count: frames)
        guard !events.isEmpty else { return }
        tell(.captions(events))
        if let voiceConfig, let window = voiceHistory?.window(for: events) {
            let epoch = voiceEpoch
            voice.analyze(window.samples, start: window.start, end: window.end, config: voiceConfig) { [weak self] turn in
                guard let self else { return }
                self.queue.async {
                    if self.voiceEpoch == epoch { tell(.speaker(turn)) }
                }
            }
        }
    }

}
