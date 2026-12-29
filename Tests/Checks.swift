import AppKit
import AVFoundation

@main
struct Checks {
    static var count = 0
    static func check(_ value:Bool,_ what:String) {
        guard value else { fatalError("FAILED: " + what) }
        count += 1
        print("PASS",what)
    }
    static func installedModels(_ root:URL) throws -> [SpeechModel:URL] {
        let catalog = try ModelCatalog.packaged(in:root)
        let bundled = root.appendingPathComponent("Resources/Models",isDirectory:true)
        let fallback = URL(fileURLWithPath:FileManager.default.currentDirectoryPath,isDirectory:true).appendingPathComponent(".build/models",isDirectory:true)
        let external = ProcessInfo.processInfo.environment["MIMO_TEST_MODELS"].map { URL(fileURLWithPath:$0,isDirectory:true) }
        let base = external ?? (FileManager.default.fileExists(atPath:bundled.path) ? bundled:fallback)
        return try Dictionary(uniqueKeysWithValues:SpeechModel.allCases.map { model -> (SpeechModel,URL) in
            let path = base.appendingPathComponent(model.rawValue,isDirectory:true).resolvingSymlinksInPath()
            try ModelFiles.verify(path,assets:catalog[model])
            return (model,path)
        })
    }

    static func runGestureTests() {
        var g = Gesture(.hybrid)
        check(g.press(0) == .start && g.down,"down immediately starts a take")
        check(g.press(0.1) == nil,"no repeated start while down")
        check(g.release(0.399) == nil && g.latched,"399 ms latches")
        check(g.release(0.41) == nil && g.latched,"duplicate release ignored")
        check(g.press(1) == .stop && !g.latched,"latched take stops on second down")
        check(g.press(1.01) == nil && g.chord() == nil,"repeat cannot restart or cancel stopped take")
        check(g.release(1.9) == nil && !g.down,"trailing up after stop does nothing")
        check(g.press(2) == .start && g.release(2.4) == .stop && !g.latched,"400 ms is a hold")
        check(g.press(3) == .start && g.release(3.401) == .stop,"401 ms is a hold")
        check(g.press(4) == .start && g.chord() == .cancel,"later chord discards the take")
        check(g.chord() == nil && g.release(4.1) == nil && !g.latched,"cancel once without stop or latch")
        check(g.press(6) == .start,"fresh press after cancellation")
        g.reset()
        check(!g.down && !g.latched && g.release(7) == nil,"reset swallows trailing release")
        var push = Gesture(.hold)
        check(push.press(1) == .start && push.release(1.05) == .stop,"hold-only mode stops even on a short tap")
        var toggle = Gesture(.toggle)
        check(toggle.press(1) == .start && toggle.release(6) == nil && toggle.latched,"toggle-only mode")
        check(toggle.press(7) == .stop && toggle.release(7.1) == nil && !toggle.latched,"toggle stops on down")
        check(KeyBinding.defaultKey.code == 54 && !KeyBinding.defaultKey.matches(.modifier(55)),"right vs left Command")
        check(Set(SpeechModel.whisper.languages).count == 100,"Whisper manual languages")
        check(SpeechModel.parakeet.language("ru") == "auto" && SpeechModel.tiny.language("fr") == "auto","invalid language falls back")
        check(SpeechModel.tiny.language("ru") == "ru" && SpeechModel.whisper.language("ja") == "ja","language selection")
        check(PCM.voiced([]) == nil && PCM.voiced(.init(repeating:0,count:32000)) == nil,"silence filter")
        check(PCM.voiced([1]+Array(repeating:0,count:4800)) == nil,"isolated transient")
        let voice = Array(repeating:Float(0.03),count:16000)
        let signal = [Float](repeating:0,count:6400)+voice+[Float](repeating:0,count:6400)
        check(PCM.voiced(signal)?.count == 27200,"preserve the start and cap only the trailing silence")
    }
    static func insertionChecks() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        check(PasteTransaction(board) != nil,"empty pasteboard")
        let editorType = NSPasteboard.PasteboardType("io.github.kmckiy.mimo.rich-editor")
        let initial = NSPasteboardItem()
        initial.setString("Before",forType:.string)
        initial.setData(Data([0,2,4,8]),forType:editorType)
        board.writeObjects([initial])
        guard let tx = PasteTransaction(board) else { fatalError("rich format rejected") }
        let phrase = "Привет, как дела?"
        check(tx.stage(phrase) && tx.ownsText,"stage transcript with custom editor metadata")
        let editor = NSTextView(frame:NSRect(x:0,y:0,width:300,height:100))
        editor.isRichText = false
        editor.string = "One  two"
        editor.setSelectedRange(NSRange(location:4,length:0))
        check(editor.readSelection(from:board,type:.string),"AppKit accepts paste")
        check(editor.string == "One " + phrase + " two","insert at caret without replacing the field")
        tx.restore()
        check(board.string(forType:.string) == "Before" && board.data(forType:editorType) == Data([0,2,4,8]),"restore plain and rich representations")
        let pending = PasteTransaction(board)!
        check(pending.stage("Second"),"stage a second result")
        board.clearContents(); board.setString("User copy",forType:.string)
        pending.restore()
        check(board.string(forType:.string) == "User copy","do not overwrite newer clipboard")
        board.clearContents()
        board.setData(Data(),forType:PasteTransaction.concealed)
        check(PasteTransaction(board) == nil,"preserve protected pasteboard")
        check(Insertion.acceptsFocus(sameApp:true,switched:false,sameWindow:true,sameField:nil,clicked:false),"editor without AX node")
        check(!Insertion.acceptsFocus(sameApp:false,switched:false,sameWindow:nil,sameField:nil,clicked:false),"never paste into another application")
        check(!Insertion.acceptsFocus(sameApp:true,switched:true,sameWindow:true,sameField:true,clicked:false),"cancel after switching away and back")
        check(!Insertion.acceptsFocus(sameApp:true,switched:false,sameWindow:false,sameField:true,clicked:false),"different window")
        check(!Insertion.acceptsFocus(sameApp:true,switched:false,sameWindow:true,sameField:false,clicked:false),"different field")
        check(!Insertion.acceptsFocus(sameApp:true,switched:false,sameWindow:true,sameField:nil,clicked:true),"ambiguous field after a click")
    }
    static func main() throws {
        setbuf(stdout,nil)
        runGestureTests()
        TextRulesChecks.run(check)
        QuestionChecks.run(check)
        LexiconChecks.run(check)
        try HistoryChecks.run(check)
        try DownsampleChecks.run(check)
        try CaptureChecks.run(check)
        try ShortAudioChecks.run(check)
        RecoveryAgreementChecks.run(check)
        try RecognitionChecks.run(check)
        try ModelChecks.run(check)
        for route in [MicRoute.builtIn, .system, .device("fixture:USB-1")] {
            check(MicRoute(rawValue:route.rawValue) == route,"microphone selection round-trip")
        }
        check(MicRoute(rawValue:"device:") == nil,"ignore invalid microphone ID")
        let input = TakeBuffer(pressed:ProcessInfo.processInfo.systemUptime)
        let chunk = [Float](repeating:0.2,count:320)
        check(input.isOpen && input.snapshot().count == 0,"open on press, no prior frames")
        check(chunk.withUnsafeBufferPointer(input.append),"accept first 20 ms packet")
        let finished = input.close()
        check(!input.isOpen && finished.0 == chunk && finished.1 != nil,"key-up closes the gate synchronously")
        check(!chunk.withUnsafeBufferPointer(input.append) && input.snapshot().count == 0,"late callback after release rejected")
        let next = TakeBuffer(pressed:ProcessInfo.processInfo.systemUptime)
        check(next.close().0.isEmpty && !next.isOpen,"release before first sample, no carryover")
        if CommandLine.arguments.contains("--keys") {
            print("Built-in audio input available:",MicRoute.internalUID() != nil)
        }
        for sr:Double in [48000,44100,16000] {
            let f = AVAudioFormat(standardFormatWithSampleRate:sr,channels:1)!
            let capture = try CaptureBuffer(f)
            let b = AVAudioPCMBuffer(pcmFormat:f,frameCapacity:1024)!
            b.frameLength = 1024
            for i in 0..<1024 { b.floatChannelData![0][i] = Float(sin(Double(i)/16)*0.12) }
            for _ in 0..<50 { capture.append(b) }
            let s = capture.snapshot()
            check(!s.error && s.level > 0 && abs(Double(s.count)-50*1024*16000.0/sr)<100,"sample rate \(Int(sr))")
            check(capture.finish().count == s.count && capture.snapshot().count == 0,"release audio")
        }
        if CommandLine.arguments.contains("--keys") {
            _ = NSApplication.shared
            insertionChecks()
            let keys = Shortcuts()
            var actions: [Gesture.Action] = []
            keys.action = { actions.append($0) }
            check(keys.configure(.defaultKey,mode:.hybrid),"configure right Command")
            func flags(_ bits:UInt64,_ code:Int) { keys.simulatedFlags(bits,code:code) }
            flags(0x100008,55); flags(0,55)
            check(actions.isEmpty,"left command is ignored")
            flags(0x020002,56); flags(0x120012,54); flags(0x020002,54); flags(0,56)
            check(actions.isEmpty,"shift already pressed prevents even a temporary start")
            flags(0x100010,54); flags(0x120012,56); flags(0x100010,56); flags(0,54)
            check(actions == [.start,.cancel],"right command followed by shift cancels without delivery")
            actions.removeAll()
            let before = ProcessInfo.processInfo.systemUptime
            flags(0x100010,54)
            check(actions == [.start] && keys.lastTriggerTime >= before,"right command starts on down without a timer")
            flags(0,54); flags(0x100010,54)
            check(actions == [.start,.stop],"right command stops on second down before up")
            flags(0x100010,54); flags(0,54); flags(0,54)
            check(actions == [.start,.stop],"duplicate stop edge and trailing up ignored")
            actions.removeAll()
            flags(0x100000,55); flags(0,55)
            flags(0x020000,56); flags(0x120000,54); flags(0x020000,54); flags(0,56)
            check(actions.isEmpty,"generic modifiers ignore left side and pre-existing chords")
            flags(0x100000,54); flags(0x120000,56); flags(0x100000,56); flags(0,54)
            check(actions == [.start,.cancel],"generic right Command cancels on subsequent chord")
            actions.removeAll()
            flags(0x100000,54); flags(0x100000,54); flags(0,54); flags(0,54)
            flags(0x100000,54); flags(0,54)
            check(actions == [.start,.stop],"generic right Command and duplicate events")
            actions.removeAll()
            let timestamp = ProcessInfo.processInfo.systemUptime + 1
            var triggerTimes: [TimeInterval] = []
            keys.action = { [weak keys] action in
                actions.append(action)
                triggerTimes.append(keys?.lastTriggerTime ?? 0)
            }
            keys.simulatedFlags(0x100010,code:54,at:timestamp)
            keys.simulatedFlags(0,code:54,at:timestamp + 0.4)
            check(actions == [.start,.stop] && triggerTimes == [timestamp,timestamp + 0.4],"timestamp available inside callback and 400 ms stop")
            keys.reset()
            actions.removeAll()
            keys.action = { [weak keys] action in
                actions.append(action)
                if action == .start { keys?.reset() }
            }
            flags(0x100010,54); flags(0x100010,54); flags(0,54)
            check(actions == [.start],"synchronous reset on start failure absorbs repeats and up")
            actions.removeAll()
            keys.action = { [weak keys] action in
                actions.append(action)
                if action != .start { keys?.reset() }
            }
            flags(0x100010,54); flags(0,54)
            flags(0x100010,54); flags(0x100010,54); flags(0,54)
            flags(0x100010,54); flags(0x120012,56); flags(0x100010,56); flags(0,54)
            check(actions == [.start,.stop,.start,.cancel],"synchronous stop and cancel reset leave no extra press")
            actions.removeAll()
            keys.action = { actions.append($0) }
            check(keys.configure(.init(kind:.key,code:80,title:"F19"),mode:.hold),"F19 registration")
            check(keys.configure(.init(kind:.key,code:13,mask:2048,title:"⌥W"),mode:.toggle),"key combination registration")
            check(keys.configure(.modifier(61),mode:.toggle),"assign right Option")
            flags(0x80040,61); flags(0,61)
            check(actions == [.start],"right Option starts")
            actions.removeAll()
            check(keys.configure(.defaultKey,mode:.hold),"configure hold-only mode")
            var sequenceCorrect = true
            for _ in 0..<32 {
                flags(0x100010,54)
                if actions.last != .start { sequenceCorrect = false }
                flags(0,54)
                if actions.last != .stop { sequenceCorrect = false }
            }
            check(sequenceCorrect,"synchronous start and stop on all 32 presses")
            check(actions.count == 64,"no duplicated back-to-back events")
            let demo = AppController()
            let menu = NSMenu()
            demo.redraw(menu)
            let micMenu = menu.items.compactMap{$0.submenu}.first(where:{ $0.title.hasPrefix("Микрофон") })
            check(micMenu?.items.first?.title == "Как в macOS","system and explicit mic choices")
            check(demo.history.add("Проверка меню",model:.whisper),"history menu fixture")
            demo.redraw(menu)
            let past = menu.items.compactMap{$0.submenu}.first(where:{ $0.title == "История диктовки" })
            let phrase = past?.items.first(where:{ $0.title == "Проверка меню" })
            check(phrase?.submenu?.items.contains(where:{$0.title == "Скопировать"}) == true,"copy history entry from menu")
            check(phrase?.submenu?.items.contains(where:{$0.title == "Вставить в поле"}) == true,"paste history entry from menu")
            check(phrase?.submenu?.items.contains(where:{$0.title == "Удалить фразу"}) == true,"remove one history entry")
            check(demo.history.clear(),"clear temporary menu fixture")
            let words = menu.items.compactMap{$0.submenu}.first(where:{ $0.title == "Словарь" })
            check(words?.items.first?.title == "Добавить слово…","dictionary directly accessible")
            check(words?.items.contains(where:{$0.title == "Вопросительные знаки" && $0.state == .on}) == true,"questions enabled in menu")
            check(demo.textRules.save(id:nil,replacement:"PocketCloud",variants:["покет клауд"]) == nil,"add via menu model")
            demo.redraw(menu)
            let saved = menu.items.compactMap{$0.submenu}.first(where:{ $0.title == "Словарь" })?.items.compactMap{$0.submenu}.first
            check(saved?.items.first?.title == "PocketCloud","word appears in menu")
            check(menu.items.count > 6 && menu.items.filter { $0.submenu != nil }.count == 7, "menu contents")
            check(menu.items.contains(where:{ $0.title == "Настроить mimo…" }) &&
                  !menu.items.contains(where:{ $0.title == "Начать диктовку" }),"guide replaces recording action without a model")
            check(menu.items.compactMap{$0.submenu}.first(where:{ $0.title.hasPrefix("Модель") })?.items.count == 3, "three model choices")
        }
        if CommandLine.arguments.contains("--guide") {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.accessory)
            NSApp.finishLaunching()
            try SetupChecks.run(check)
        }
        if CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--mixed" {
            try TextRulesChecks.speech(check,root: URL(fileURLWithPath:CommandLine.arguments[2]).appendingPathComponent("Contents"), directory:URL(fileURLWithPath:CommandLine.arguments[3]))
        } else if CommandLine.arguments.count == 4 {
            let root = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("Contents")
            let directories = try installedModels(root)
            for model in SpeechModel.allCases {
                for (idx,code) in ["ru","en"].enumerated() {
                    let file = try AVAudioFile(forReading: URL(fileURLWithPath:CommandLine.arguments[2+idx]))
                    let buf = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:1024)!
                    let capture = try CaptureBuffer(file.processingFormat)
                    while file.framePosition < file.length {
                        let amount = AVAudioFrameCount(min(1024, file.length-file.framePosition))
                        try file.read(into:buf,frameCount:amount)
                        if buf.frameLength == 0 { break }
                        capture.append(buf)
                    }
                    let text = try Recognition(contents:root,models:directories).run(samples:capture.finish(),model:model,language:model == .tiny ? code:"auto")
                    print(model.name,code,text)
                    let words = code == "ru" ? ["проект","завтра","утром"] : ["project","tomorrow","morning"]
                    check(words.filter { text.lowercased().contains($0) }.count >= 2,"\(model.name) \(code) offline")
                }
            }
        }
        print("Passed \(count) checks.")
    }
}
