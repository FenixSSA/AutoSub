import AppKit
import CoreAudio

// Enabled only for a synthetic playback run. The report contains timings and counts.
@MainActor final class CaptureMetrics {
    private let destination: URL
    private var started = ProcessInfo.processInfo.systemUptime
    private var cpuStart = 0.0
    private var origin: UInt64 = 0
    private var initialSilence = 0.0
    private var partial: [Double] = []
    private var final: [Double] = []
    private var translations: [Double] = []
    private var inferenceTimes: [Double] = []
    private var speakerMatches: [Int: Int] = [:]
    private var visibleSpeakers: Set<Int> = []
    private var neutralWindows = 0
    private var pageID: UInt64?
    private var lastFinal: Double?
    private var rss: [Int] = []
    private var lastSample = 0.0

    static func forProjectRun() -> CaptureMetrics? {
        guard CommandLine.arguments.contains("--measure-capture") else { return nil }
        let build = Bundle.main.bundleURL.deletingLastPathComponent()
        guard build.lastPathComponent == "build" else { return nil }
        return CaptureMetrics(destination: build.appendingPathComponent("CaptureMetrics.json"))
    }

    private init(destination: URL) { self.destination = destination }

    func start() {
        started = ProcessInfo.processInfo.systemUptime
        cpuStart = cpuTime()
        origin = 0
        initialSilence = 0
        partial = []
        final = []
        translations = []
        inferenceTimes = []
        speakerMatches = [:]
        visibleSpeakers = []
        neutralWindows = 0
        rss = []
        lastSample = 0
        pageID = nil
        lastFinal = nil
    }

    func synchronize(to hostTime: UInt64) {
        origin = hostTime
        initialSilence = 0
        pageID = nil
        lastFinal = nil
    }

    func skipAtStart(_ seconds: Double) { initialSilence = max(0, seconds) }

    func observe(_ page: CaptionPage, id: UInt64, visible: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastSample > 1 {
            lastSample = now
            if rss.count < 1000 { rss.append(rssMiB()) }
        }
        let current = AudioGetCurrentHostTime()
        guard visible, origin > 0, current > origin else { return }
        let recorded = Double(AudioConvertHostTimeToNanos(current - origin)) / 1e9 - initialSilence
        if pageID != id, let first = page.firstStart {
            pageID = id
            if page.lines.contains(where: { !$0.draft.isEmpty }), partial.count < 2000 {
                partial.append(max(0, recorded - first))
            }
        }
        if let end = page.finalEnd, lastFinal != end {
            lastFinal = end
            if final.count < 2000 { final.append(max(0, recorded - end)) }
        }
    }

    func observeVoice(_ label: Int?) {
        if let label { speakerMatches[label, default: 0] += 1 }
        else { neutralWindows += 1 }
    }

    func observeVisibleSpeakers(_ labels: [Int]) {
        visibleSpeakers.formUnion(labels)
    }

    func observeTranslation(end: Double, inference: Double) {
        let current = AudioGetCurrentHostTime()
        guard origin > 0, current > origin, translations.count < 2000 else { return }
        let elapsed = Double(AudioConvertHostTimeToNanos(current - origin)) / 1e9 - initialSilence
        translations.append(max(0, elapsed - end))
        inferenceTimes.append(inference)
    }

    func finish(dropped: UInt64) {
        let seconds = max(0.001, ProcessInfo.processInfo.systemUptime - started)
        let report: [String: Any] = [
            "durationSeconds": seconds,
            "droppedFrames": dropped,
            "cpuPercentOneCore": 100 * (cpuTime() - cpuStart) / seconds,
            "rssMiBFirst": rss.first ?? 0,
            "rssMiBLast": rss.last ?? 0,
            "rssMiBMax": rss.max() ?? 0,
            "partialVisiblePageCount": partial.count,
            "partialP50Seconds": quantile(partial, fraction: 0.5),
            "partialP95Seconds": quantile(partial, fraction: 0.95),
            "finalPageCount": final.count,
            "finalP50SecondsFromLastWord": quantile(final, fraction: 0.5),
            "finalP95SecondsFromLastWord": quantile(final, fraction: 0.95),
            "translationCount": translations.count,
            "translationP95SecondsFromLastWord": quantile(translations, fraction: 0.95),
            "translationInferenceP95Seconds": quantile(inferenceTimes, fraction: 0.95),
            "speakerMatchCounts": speakerMatches.sorted { $0.key < $1.key }.map(\.value),
            "speakerColorsPresented": visibleSpeakers.count,
            "neutralSpeakerWindows": neutralWindows
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: destination, options: .atomic)
        }
    }

    private func quantile(_ values: [Double], fraction: Double) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[Int(ceil(fraction * Double(sorted.count))) - 1]
    }

    private func cpuTime() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    private func rssMiB() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let error = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return error == KERN_SUCCESS ? Int(info.resident_size / 1_048_576) : 0
    }
}
