import Foundation

@main struct VoiceBench {
    static let samples = [
        "ru":["Сегодня в семь часов поезд отправляется в Казань.",
              "Сергей купил двадцать три яблока и четыре груши.",
              "В старом замке сломался дверной замок.",
              "Я плачу за билет и плачу от радости.",
              "Поезд номер 23 прибудет в 18:45.",
              "Проверьте USB и API. Доступно 16 ГБ памяти.",
              "Мы успели до заката! Красиво, правда?",
              "Москва, Санкт-Петербург и Нижний Новгород.",
              "Алёна передала Анне три важных сообщения.",
              "Когда мы подошли к станции, на улице уже стемнело, но в окнах последнего вагона ещё горел свет."],
        "en":["Our train leaves at seven in the morning."],
        "de":["Der nächste Zug fährt um sieben Uhr."],
        "fr":["Le prochain train part à sept heures."],
        "es":["El próximo tren sale a las siete."],
        "pt":["O próximo trem sai às sete horas."],
        "it":["Il prossimo treno parte alle sette."],
        "hi":["अगली ट्रेन सात बजे निकलती है।"]]
    static func main() throws {
        let a=CommandLine.arguments, name=a[1], lang=a[2], bit=a[3]
        let voice=URL(fileURLWithPath:"build/Voice")
        let dir=voice.appendingPathComponent(name)
        let config=try JSONSerialization.jsonObject(with: Data(contentsOf:dir.appendingPathComponent("config.json"))) as! [String:Any]
        let voices=(config["voices"] as! [String:[[String:String]]])[lang]!
        let vocab=try JSONDecoder().decode([String:Int].self,from:Data(contentsOf:dir.appendingPathComponent("vocab.json")))
        let model="kitten_tts_2_" + name + (name=="mini" ? "" : "_"+lang) + (bit=="4" ? "_int4" : "") + ".onnx"
        let key = a.count>4 ? a[4] : voices[0]["key"]!
        let app=URL(fileURLWithPath:"build/AutoSub.app/Contents")
        let r=VoiceRequest(helper:app.appendingPathComponent("Helpers/RenderVoice"),
            phonetic:app.appendingPathComponent("Helpers/espeak-ng"),
            resources:app.appendingPathComponent("Resources"),
            model:dir.appendingPathComponent(model),voices:dir.appendingPathComponent("voices_"+lang+".npz"),
            vocab:vocab,language:lang,key:key,speed:1)
        var durations=[Double](), audio=0.0
        func now()->Double { ProcessInfo.processInfo.systemUptime }
        let inputs = samples[lang]!
        for i in 0..<(lang=="ru" ? 20 : 2) {
            let t=now()
            let pcm=try VoiceRenderer().render(inputs[i%inputs.count],request:r)
            let elapsed=now()-t
            let seconds=Double(pcm.count)/48000
            durations.append(elapsed);audio+=seconds
            if lang=="ru" && i==0 {
                let file="build/fixtures/voice-" + name + bit + "-" + key + ".wav"
                try VoiceRenderer.wav(pcm).write(to:URL(fileURLWithPath:file))
            }
            print("sample",i,Int(elapsed*1000),String(format:"%.3f",seconds))
        }
        var u=rusage()
        getrusage(RUSAGE_CHILDREN,&u)
        let cpu = Double(u.ru_utime.tv_sec+u.ru_stime.tv_sec)+Double(u.ru_utime.tv_usec+u.ru_stime.tv_usec)*1e-6
        let wall=durations.reduce(0,+)
        let d=durations.sorted()
        print("RESULT",name,bit,lang,key,d.count,Int(d[(d.count-1)/2]*1000),Int(d[Int(ceil(Double(d.count)*0.95))-1]*1000),String(format:"rtf=%.3f cpu=%.1f rss=%.1f",wall/audio,cpu/wall*100,Double(u.ru_maxrss)/1048576))
    }
}
