import AVFoundation
import AppKit

@MainActor enum VoiceProof {
    static func run(_ controller: AutoSubController) async throws {
        let check = SettingsProof.expect
        let base = URL(fileURLWithPath:"build")
        let fixture = base.appendingPathComponent("fixtures")
        let output = controller.speech
        var prefs = Preferences()
        prefs.translation = TranslationPreferences(mode:.translated,engine:.m2m,target:"ru")
        var voice = VoicePreferences()
        voice.level = 0.5 // SETTINGS_TEST always silences AVAudioPlayer at the sink
        prefs.speechOutput = voice
        let pack = output.current(prefs)!
        let fm = FileManager.default
        let dir = output.folder.appendingPathComponent(pack.id)
        if output.installed.contains(pack.id) { output.remove(pack) }
        check(!output.installed.contains(pack.id) && !prefs.speech.enabled, "no voice pack required when off")
        output.download(pack)
        output.cancelDownload()
        await output.shutdown()
        check(!fm.fileExists(atPath:dir.path) && !((try? fm.contentsOfDirectory(atPath:output.folder.path)) ?? []).contains(where:{$0.hasPrefix(".download-")}), "voice download cancellation leaves no staged files")
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        for asset in pack.download.assets {
            try fm.linkItem(at:base.appendingPathComponent("Voice/nano/" + asset.file),to:dir.appendingPathComponent(asset.id))
        }
        output.scan()
        check(output.installed.contains(pack.id), "test model and voices installed")
        let mtDir = controller.root.appendingPathComponent("Translation/m2m100-418M-int8-71ff2515")
        try fm.createDirectory(at:mtDir,withIntermediateDirectories:true)
        var links = [URL]()
        defer { for link in links { try? fm.removeItem(at:link) } }
        for asset in RemotePack.translation!.assets {
            let dest = mtDir.appendingPathComponent(asset.id)
            if !fm.fileExists(atPath:dest.path) {
                try fm.linkItem(at:base.appendingPathComponent("mt-fixture/" + asset.id),to:dest)
                links.append(dest)
            }
        }
        controller.translations.update(controller.settings.mt,source:controller.translationSource)
        check(controller.translations.availability == .ready && controller.status == .waitingApps,
              "ready to translate through the app without a live capture route")
        func choose(_ key: String) {
            let top = NSMenu()
            QuickSettingsMenu.populate(top,controller:controller,open:{ _ in })
            let choices = top.items.compactMap(\.submenu).first { $0.title == tr("voice.output") }!
            let index = choices.indexOfItem(withTitle:tr(key))
            check(index >= 0 && choices.items.filter { $0.state == .on }.count == 1, "quick output menu " + key)
            choices.performActionForItem(at:index)
        }
        choose("voice.only")
        check(controller.settings.speech.enabled && controller.settings.speech.voiceOnly == true,"voice-only armed in menu")
        let now = { ProcessInfo.processInfo.systemUptime }
        let file = try AVAudioFile(forReading: fixture.appendingPathComponent("en.aiff"))
        let input = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:4096)!
        let converter = Resampler(rate:file.processingFormat.sampleRate,frames:4096)!
        var pcm = [Float]()
        while file.framePosition < file.length {
            try file.read(into:input)
            converter.convert(input.floatChannelData![0],count:Int(input.frameLength)) { p,n in
                pcm.append(contentsOf:UnsafeBufferPointer(start:p,count:n))
            }
        }
        let asr = try Recognizer(model:fixture.appendingPathComponent("en-ru-uk.tzf"),vad:fixture.appendingPathComponent("silero_vad.onnx"))
        try asr.start(language:"en")
        let began = now()
        let end = began + Double(pcm.count)/16000
        pcm += [Float](repeating:0,count:16000*2)
        var words = [TimedWord]()
        for i in stride(from:0,to:pcm.count-512,by:512) {
            let wait = began + Double(i+512)/16000-now()
            if wait > 0 { try await Task.sleep(for:.seconds(wait)) }
            let events = pcm.withUnsafeBufferPointer { asr.push($0.baseAddress!.advanced(by:i),count:512) }
            words += events.filter { $0.type == .commit }.flatMap { $0.words ?? [] }
            if now() > end && !words.isEmpty && events.contains(where: { $0.type == .eou }) { break }
        }
        words += asr.finish().flatMap { $0.words ?? [] }
        let recognized = now()
        let job = TranslationJob(words: words)
        check(!job.text.isEmpty,"paced synthetic EN acquired by TinyASR")
        var received: TranslationMatch?
        var ready = 0.0
        let display = controller.translations.didTranslate
        controller.translations.didTranslate = { match in
            received = match
            ready = now()
            display?(match)
        }
        controller.translations.enqueue([job])
        for _ in 0..<650 {
            if output.playing || output.problem != nil { break }
            try await Task.sleep(for:.milliseconds(10))
        }
        let play = now()
        controller.translations.didTranslate = display
        guard let match = received else { throw TranslationFailure.result }
        check(match.text.contains(where: { "а"..."я" ~= $0 }),"local M2M100 returned Russian")
        check(output.playing && !controller.testCaptionsVisible, "real muted playback with hidden panel")
        print(String(format:"E2E input_s=%.3f end_to_asr=%.3f mt=%.3f tts_to_play=%.3f after_input=%.3f",
                     end-began,recognized-end,ready-recognized,play-ready,play-end))
        print("Synthetic:",job.text,"=>",match.text)
        choose("voice.withCaptions")
        try await Task.sleep(for:.milliseconds(120))
        check(controller.testCaptionsVisible && output.playing,"show current caption without interrupting speech")
        choose("voice.only")
        check(!controller.testCaptionsVisible && output.playing,"hide existing panel without replay")
        output.interrupt()
        try await Task.sleep(for:.milliseconds(180))
        check(controller.testCaptionsVisible && !output.busy,"interrupted speech restores actual panel")
        choose("voice.captionsOnly")
        check(!controller.settings.speech.enabled && controller.testCaptionsVisible,"captions only via status menu")
        output.configure(prefs,allowed:true)
        output.speak(match,source:"en")
        check(!output.busy, "disabled voice is idle")
        voice.enabled = true
        prefs.speechOutput = voice
        output.configure(prefs,allowed:true)
        check(!output.hidesCaptions(availability:.ready,source:"en"), "voice and captions together by default")
        voice.voiceOnly = true
        voice.level = 0.5
        prefs.speechOutput = voice
        output.configure(prefs,allowed:true)
        check(output.hidesCaptions(availability:.ready,source:"en"), "voice only hides captions with usable voice and translation")
        check(!output.hidesCaptions(availability:.missing,source:"en") &&
              !output.hidesCaptions(availability:.ready,source:"ru") &&
              !output.hidesCaptions(availability:.ready,source:nil), "same language, pending or missing translation keeps text")
        voice.level = 0
        prefs.speechOutput = voice
        output.configure(prefs,allowed:true)
        check(!output.hidesCaptions(availability:.ready,source:"en"), "zero volume restores text")
        output.speak(match,source:"en")
        check(!output.busy, "zero volume suppresses synthesis")
        voice.level = 0.5
        prefs.speechOutput = voice
        output.configure(prefs,allowed:true)
        output.speak(match,source:"ru")
        check(!output.busy,"no same-language speech")
        prefs.translation?.mode = .off
        output.configure(prefs,allowed:true)
        output.speak(match,source:"en")
        check(!output.busy,"no original when translation off")
        prefs.translation?.mode = .translated
        voice.level = 0.5
        prefs.speechOutput = voice
        output.configure(prefs,allowed:false)
        output.speak(match,source:"en")
        check(!output.busy && output.problem != nil,"unsafe output route blocked")
        output.configure(prefs,allowed:true)
        for _ in 0..<12 {
            output.speak(match,source:"en")
            output.stop()
        }
        output.speak(match,source:"en")
        try await Task.sleep(for:.milliseconds(60))
        prefs.translation?.target = "ja"
        output.configure(prefs,allowed:true)
        try await Task.sleep(for:.milliseconds(300))
        check(!output.busy && output.current(prefs) == nil, "generation invalidated by language change, unsupported target")
        var queue = SpeechQueue()
        for i in 0..<1000 {
            let span = TranslationJob(words:[TimedWord(text:"hi",start:Double(i),end:Double(i)+0.8,join:nil)])
            let test = TranslationMatch(job:span,text:"Привет",duration:0.1)
            queue.accept(test,now:0,rate:1)
            queue.accept(test,now:0,rate:1)
            if i == 5 { check(queue.items.count == 6 && queue.skipped == 0, "burst of six short phrases stays intact") }
        }
        check(queue.items.count <= 16 && queue.items.count + queue.skipped == 1000 && queue.pop(at:15)==nil,
              "1000 spans deduplicated and bounded by age and count")
        let timing = SpeechQueue.Item(text:"test",queued:0,seconds:2,sourceSeconds:2)
        let quiet = [Int16](repeating:0,count:12_000)
        let voiced = [Int16](repeating:500,count:2_400)
        let sample = (quiet + voiced + quiet + voiced + quiet).withUnsafeBytes { Data($0) }
        let trimmed = VoiceRenderer.trimPadding(sample)
        let expected = ([Int16](repeating:0,count:1680) + voiced + quiet + voiced +
                        [Int16](repeating:0,count:2640)).withUnsafeBytes { Data($0) }
        check(trimmed == expected, "trim only outer synthetic silence and retain interior pauses and consonant margins")
        check(timing.playbackRate(duration:1.5,now:0.4,remaining:0,base:1) < 1 &&
              timing.playbackRate(duration:2,now:0.4,remaining:0,base:1) == 1 &&
              timing.playbackRate(duration:3,now:0.4,remaining:0,base:1) > 1 &&
              timing.playbackRate(duration:1.5,now:4,remaining:6,base:1) == 1.32,
              "adaptive rate slows, neutralizes, accelerates and catches up within limits")
        prefs.translation?.target = "ru"
        output.configure(prefs,allowed:true)
        var rates: [Float] = []
        output.didPlay = { _, rate in rates.append(rate) }
        for (i, text) in ["Один.", "Два.", "Три.", "Четыре.", "Пять.", "Шесть."].enumerated() {
            let job = TranslationJob(words:[TimedWord(text:"count",start:Double(i),end:Double(i)+0.7,join:nil)])
            output.speak(TranslationMatch(job:job,text:text,duration:0.1),source:"en")
        }
        for _ in 0..<500 where output.busy { try await Task.sleep(for:.milliseconds(30)) }
        print("Timed speech playback rates",rates)
        check(rates.count == 6 && rates.contains(where: { $0 > 1 }) && output.skipped == 0 && !output.busy,
              "six consecutive translations reach muted speaker without omissions")
        output.didPlay = nil
        var fixedRate: Float?
        voice.adaptiveRate = false
        prefs.speechOutput = voice
        output.configure(prefs,allowed:true)
        output.didPlay = { _,rate in fixedRate = rate }
        output.speak(TranslationMatch(job:TranslationJob(words:[TimedWord(text:"hi",start:7,end:7.2,join:nil)]),
                                      text:"Добрый вечер!",duration:0.1),source:"en")
        for _ in 0..<200 where fixedRate == nil { try await Task.sleep(for:.milliseconds(20)) }
        check(fixedRate == 1, "manual playback keeps the selected synthesis rate")
        output.didPlay = nil
        output.stop()
        var invalid = output.request(pack)
        invalid = VoiceRequest(helper:invalid.helper,phonetic:invalid.phonetic,resources:invalid.resources,model:invalid.model,
            voices:invalid.voices,vocab:invalid.vocab,language:"ru",key:"missing-key",speed:1)
        do {
            _ = try VoiceRenderer().render("Один.",request:invalid)
            check(false,"bad model unexpectedly accepted")
        } catch { check(true,"synthesizer process failure isolated") }
        await output.shutdown()
        output.remove(pack)
        check(!output.installed.contains(pack.id),"delete unused voice model")
        output.configure(controller.settings,allowed:true)
    }
}
