import AppKit
import AVFoundation
import Foundation

enum TextRulesChecks {
    static func run(_ check:(Bool,String)->Void) {
        let suite = "io.github.kmckiy.mimo.test." + UUID().uuidString
        let db = UserDefaults(suiteName:suite)!
        defer { db.removePersistentDomain(forName:suite) }
        let rules = TextRules(defaults:db)
        let example = "Как отправить сообщение в телеграм."
        check(rules.transform.apply(example) == "Как отправить сообщение в Telegram?", "question + product")
        check(rules.transform.apply("Как мы можем это реализовать.") == "Как мы можем это реализовать?", "direct question")
        check(rules.transform.apply("Я знаю, как это сделать.") == "Я знаю, как это сделать.", "indirect question")
        check(rules.transform.apply("Что такое чат джи пи ти. Я смотрю ролик на ютубе.") ==
              "Что такое ChatGPT? Я смотрю ролик на YouTube.", "two sentences and a multiword brand")
        check(rules.transform.apply("Какой дедлайн у проекта.") == "Какой deadline у проекта?", "IT term + question")
        check(rules.transform.apply("Я обновил дашборд, когда будет готов новый отчёт.") == "Я обновил dashboard. Когда будет готов новый отчёт?", "recover joined statement/question")
        check(rules.transform.apply("Я знаю, когда будет готов отчёт.") == "Я знаю, когда будет готов отчёт.", "do not split indirect speech")
        check(rules.transform.apply("Я отправил файл, когда пришёл домой.") == "Я отправил файл, когда пришёл домой.", "past subordinate clause")
        check(rules.transform.apply("Мы сделали обзор, что дальше?") == "Мы сделали обзор. Что дальше?", "preserve question after a joined sentence")
        check(rules.transform.apply("А интеллектуальная обработка это что.") == "А интеллектуальная обработка это что?", "trailing direct question")
        check(rules.transform.apply("А чем отличаются паракит и тайни.") == "А чем отличаются Parakeet и TinyASR?", "model comparison")
        check(rules.transform.apply("It is a tiny house.") == "It is a tiny house.", "ordinary English adjective")
        check(rules.save(id:nil,replacement:"Network",variants:["https://test.com"]) != nil, "never store a protected pattern as an unmatchable alias")
        let before = rules.transform
        check(rules.save(id:nil,replacement:"PocketCloud",variants:["покет клауд","Покет-Клауд","покетклауд"]) == nil, "save personal spelling")
        check(rules.items.first?.variants.count == 2, "ignore duplicate aliases")
        check(rules.transform.apply("Где покет клауд.") == "Где PocketCloud?", "personal phrase + question")
        check(before.apply("Где покет клауд.") == "Где покет клауд?", "previous snapshot remains valid")
        check(rules.save(id:nil,replacement:"Other",variants:["Покет Клауд"]) != nil, "reject a duplicate alias")
        check(rules.save(id:nil,replacement:"",variants:["пусто"]) != nil, "reject missing spelling")
        check(rules.save(id:nil,replacement:"MyHub",variants:[]) == nil && rules.transform.apply("myhub") == "MyHub", "case-only rule")
        let personalID = rules.items.last!.id
        check(rules.save(id:personalID,replacement:"DataFlow",variants:["дата флоу"]) == nil, "edit word")
        check(rules.transform.apply("покетклауд и дата флоу") == "покетклауд и DataFlow", "editing clears old alias")
        check(rules.toggle(.personal) && rules.transform.apply("дата флоу") == "дата флоу", "pause personal rules")
        check(rules.toggle(.questions) && rules.transform.apply(example) == "Как отправить сообщение в Telegram.", "punctuation independently disabled")
        check(rules.toggle(.brands) && rules.transform.apply(example) == example, "disable brands")
        check(rules.toggle(.terms) && rules.transform.apply("дедлайн") == "дедлайн", "disable IT vocabulary")
        let loaded = TextRules(defaults:db)
        check(!loaded.enabled(.questions) && !loaded.enabled(.personal) && loaded.items == rules.items, "restore options and words")
        check(loaded.toggle(.personal) && loaded.transform.apply("дата флоу") == "DataFlow", "reactivate dictionary")
        check(loaded.remove(personalID) && TextRules(defaults:db).items.count == 1, "delete a single word")
        check(loaded.save(id:nil,replacement:"YouTube",variants:["мой видеосервис"]) == nil, "custom name usable with stock list off")
        check(loaded.transform.apply("мой видеосервис") == "YouTube", "priority of custom spellings")
        let bypass = DictationText(brands:false,terms:false,contextual:false,questions:false)
        check(bypass.apply("Как дела. дедлайн, ютуб.") == "Как дела. дедлайн, ютуб.", "all processing can be bypassed")
        let original = "Как отправить сообщение в телеграм. Я сам знаю, как это сделать. "
        let input = String(repeating:original,count:300)
        let result = before.apply(input)
        check(result == String(repeating:"Как отправить сообщение в Telegram? Я сам знаю, как это сделать. ",count:300),"long dictation boundaries")
    }

    /// The same helper invocation and post-processing as a real recording. No history or user clipboard.
    static func speech(_ check:(Bool,String)->Void, root:URL, directory:URL) throws {
        let fixtures = [("question",["Telegram?"]),("indirect",["Telegram"]),("appnames",["Telegram","YouTube","ChatGPT"]),("pair",["dashboard","?"]),("question-en",["YouTube?"])]
        let rules = DictationText()
        let directories = try Checks.installedModels(root)
        for model in SpeechModel.allCases {
            for (file,expected) in fixtures {
                let audio = try AVAudioFile(forReading: directory.appendingPathComponent(file+".aiff"))
                let samples: [Float]
                if audio.processingFormat.sampleRate == 48_000 && audio.processingFormat.channelCount == 1 {
                    // Same conversion boundary as a stopped production AUHAL capture.
                    let buf = AVAudioPCMBuffer(pcmFormat:audio.processingFormat,frameCapacity:AVAudioFrameCount(audio.length))!
                    try audio.read(into:buf)
                    let native = Array(UnsafeBufferPointer(start:buf.floatChannelData![0],count:Int(buf.frameLength)))
                    samples = try CapturedAudio.native48(native).modelSamples()
                    check(samples.count == (native.count + 2) / 3,"48 kHz fixture including both edges")
                } else {
                    let buf = AVAudioPCMBuffer(pcmFormat:audio.processingFormat,frameCapacity:1024)!
                    let captured = try CaptureBuffer(audio.processingFormat)
                    while audio.framePosition < audio.length {
                        try audio.read(into:buf,frameCount:AVAudioFrameCount(min(1024,audio.length-audio.framePosition)))
                        if buf.frameLength == 0 { break }
                        captured.append(buf)
                    }
                    samples = captured.finish()
                }
                let language = model == .tiny ? (file == "question-en" ? "en" : "ru") : "auto"
                let result = try Recognition(contents:root,models:directories).run(samples:samples,model:model,language:language,textRules:rules)
                print("SYNTHETIC",model.name,file,result)
                check(expected.allSatisfy{result.contains($0)} && (file != "indirect" || !result.contains("?")),model.name+" "+file)
            }
        }
    }
}
