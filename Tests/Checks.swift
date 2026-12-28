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
    static func runGestureTests() {
        var g = Gesture(.hybrid)
        check(g.press(0,waitForChord:true) == nil,"modifier guard")
        check(g.release(0.06) == .start,"short tap starts")
        check(g.latched,"latched")
        check(g.press(1,waitForChord:true) == nil && g.arm() == nil && g.release(1.2) == .stop,"second tap stops")
        check(!g.latched && !g.down,"stopped")
        _ = g.press(2,waitForChord:true)
        check(g.arm() == .start && g.arm() == nil,"delay expires once")
        check(g.release(2.6) == .stop,"hold and release")
        _ = g.press(3,waitForChord:true)
        check(g.chord() == nil && g.arm() == nil && g.release(3.1) == nil,"quick command shortcut ignored")
        _ = g.press(4,waitForChord:true)
        check(g.arm() == .start && g.chord() == .cancel && g.release(4.5) == nil,"slow chord cancels")
        _ = g.press(5,waitForChord:false)
        check(g.press(5.1,waitForChord:false) == nil && g.release(5.2) == nil && g.latched,"repeat ignored")
        _ = g.press(6,waitForChord:true)
        check(g.chord() == nil && g.release(6.1) == nil && g.latched,"regular shortcut preserves latched take")
        g.reset()
        check(!g.down && !g.latched && g.release(7) == nil,"reset swallows trailing release")
        var push = Gesture(.hold)
        check(push.press(1,waitForChord:false) == .start && push.release(1.1) == .stop,"hold-only mode")
        var toggle = Gesture(.toggle)
        check(toggle.press(1,waitForChord:false) == .start && toggle.release(6) == nil && toggle.latched,"toggle-only mode")
        check(toggle.press(7,waitForChord:false) == nil && toggle.release(7.1) == .stop,"toggle stops")
        check(KeyBinding.defaultKey.code == 54 && !KeyBinding.defaultKey.matches(.modifier(55)),"right vs left Command")
        check(Set(SpeechModel.whisper.languages).count == 100,"Whisper manual languages")
        check(SpeechModel.parakeet.language("ru") == "auto" && SpeechModel.tiny.language("fr") == "auto","invalid language falls back")
        check(SpeechModel.tiny.language("ru") == "ru" && SpeechModel.whisper.language("ja") == "ja","language selection")
        check(PCM.voiced([]) == nil && PCM.voiced(.init(repeating:0,count:32000)) == nil,"silence filter")
        check(PCM.voiced([1]+Array(repeating:0,count:4800)) == nil,"isolated transient")
        let voice = Array(repeating:Float(0.03),count:16000)
        let signal = [Float](repeating:0,count:6400)+voice+[Float](repeating:0,count:6400)
        check(PCM.voiced(signal)?.count == 24800,"speech padding")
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
            flags(0x100010,54); flags(0x120012,56); flags(0x100010,56); flags(0,54)
            check(actions.isEmpty,"right command with shift suppressed")
            flags(0x100010,54); flags(0,54)
            flags(0x100010,54); flags(0,54)
            check(actions == [.start,.stop],"right command start and stop")
            flags(0x100000,55); flags(0,55)
            flags(0x100000,54); flags(0x120000,56); flags(0x100000,56); flags(0,54)
            check(actions == [.start,.stop],"generic modifiers ignore left side and combos")
            flags(0x100000,54); flags(0x100000,54); flags(0,54); flags(0,54)
            flags(0x100000,54); flags(0,54)
            check(actions == [.start,.stop,.start,.stop],"generic right Command and duplicate events")
            actions.removeAll()
            check(keys.configure(.init(kind:.key,code:80,title:"F19"),mode:.hold),"F19 registration")
            check(keys.configure(.init(kind:.key,code:13,mask:2048,title:"⌥W"),mode:.toggle),"key combination registration")
            check(keys.configure(.modifier(61),mode:.toggle),"assign right Option")
            flags(0x80040,61); flags(0,61)
            check(actions == [.start],"right Option starts")
            let demo = AppController()
            let menu = NSMenu()
            demo.redraw(menu)
            check(menu.items.count > 6 && menu.items.filter { $0.submenu != nil }.count == 4, "menu contents")
            check(menu.items.compactMap{$0.submenu}.first?.items.count == 3, "three model choices")
        }
        if CommandLine.arguments.count == 4 {
            let root = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("Contents")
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
                    let text = try Recognition(contents:root).run(samples:capture.finish(),model:model,language:model == .tiny ? code:"auto")
                    print(model.name,code,text)
                    let words = code == "ru" ? ["проект","завтра","утром"] : ["project","tomorrow","morning"]
                    check(words.filter { text.lowercased().contains($0) }.count >= 2,"\(model.name) \(code) offline")
                }
            }
        }
        print("Passed \(count) checks.")
    }
}
