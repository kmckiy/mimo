import AppKit
import AVFoundation
import OSLog
import Carbon.HIToolbox

final class AppController: NSObject, NSApplicationDelegate {
    enum Phase { case idle, recording, recognizing }
    private(set) var phase: Phase = .idle
    let status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
    private let mark = Brand.template()
    private let mic = Microphone()
    private let shortcuts = Shortcuts()
    private let recorder = KeyRecorder()
    private var target: Insertion.Target?
    private var request: Recognition?
    private var pulse: Timer?, resetTimer: Timer?
    private var started = 0.0
    private var lastFrames = 0, lastFramesTime = 0.0
    private var notification: String?
    private var lastStatus: String?
    private let events = Logger(subsystem:"io.github.kmckiy.mimo",category:"Delivery")
    private func accessSummary() {
        let mic = AVCaptureDevice.authorizationStatus(for:.audio) == .authorized
        let post = Insertion.canPaste, access = Insertion.permitted, auto = automatic
        events.notice("setup mic=\(mic,privacy:.public) ax=\(access,privacy:.public) paste=\(post,privacy:.public) auto=\(auto,privacy:.public)")
    }
    private var observers: [NSObjectProtocol] = []
    private(set) var last: String?
    private let settings = UserDefaults.standard
    private(set) var model: SpeechModel = .parakeet
    private(set) var mode: PressMode = .hybrid
    var binding: KeyBinding { shortcuts.binding }
    var language: String { model.language(settings.string(forKey:"lang."+model.rawValue) ?? (model == .tiny ? "ru" : "auto")) }
    var automatic = true
    var caption: String {
        switch phase {
        case .recording: return "Слушаю · " + duration
        case .recognizing: return "Распознаю · " + model.name
        case .idle:
            if let notification { return notification }
            if let lastStatus { return lastStatus }
            if automatic && Insertion.canPaste { return "Автовставка · " + binding.title }
            if automatic && Insertion.permitted { return "Доступ по приложениям · " + binding.title }
            return "В буфер обмена · " + binding.title
        }
    }
    private var elapsed: Double { ProcessInfo.processInfo.systemUptime - started }
    private var duration: String { String(format:"%d:%02d",Int(elapsed)/60,Int(elapsed)%60) }

    func applicationDidFinishLaunching(_ note:Notification) {
        NSApp.setActivationPolicy(.accessory)
        settings.register(defaults:["autoPaste":true])
        automatic = settings.bool(forKey:"autoPaste")
        model = SpeechModel(rawValue:settings.string(forKey:"model") ?? "") ?? .parakeet
        mode = PressMode(rawValue:settings.string(forKey:"mode") ?? "") ?? .hybrid
        var key = KeyBinding.defaultKey
        if let data = settings.data(forKey:"key"), let value = try? JSONDecoder().decode(KeyBinding.self,from:data),
           value.valid { key = value }
        shortcuts.action = { [weak self] in self?.handle($0) }
        shortcuts.cancel = { [weak self] in self?.abort() }
        recorder.onCommit = { [weak self] in self?.assign($0) ?? false }
        recorder.onEnd = { [weak self] in self?.shortcuts.suspended = false }
        let menu = NSMenu(title:"mimo")
        menu.delegate = self; menu.autoenablesItems = false
        status.menu = menu
        status.button?.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        status.button?.imagePosition = .imageLeading
        if !shortcuts.configure(key,mode:mode) {
            shortcuts.configure(.defaultKey,mode:mode)
            report("Сочетание занято. Используется правая ⌘",symbol:"exclamationmark.triangle")
        } else { idle() }
        accessSummary()
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main) { [weak self] _ in
            guard let self, self.phase != .idle else { return }
            Insertion.applicationSwitched()
        })
        for name in [NSWorkspace.willSleepNotification,NSWorkspace.screensDidSleepNotification,NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(nc.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                self?.abort(); self?.forget()
            })
        }
        observers.append(nc.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { [weak self] _ in
            self?.shortcuts.reset()
        })
        redraw(menu)
        if !settings.bool(forKey:"shownMenu") || !settings.bool(forKey:"reviewedPasteSetup") {
            settings.set(true,forKey:"shownMenu")
            settings.set(true,forKey:"reviewedPasteSetup")
            DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { [weak self] in self?.status.button?.performClick(nil) }
        }
    }
    func applicationShouldHandleReopen(_ sender:NSApplication, hasVisibleWindows flag:Bool) -> Bool {
        if !recorder.visible { status.button?.performClick(nil) }
        return true
    }
    func applicationWillTerminate(_ note:Notification) {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        pulse?.invalidate(); resetTimer?.invalidate()
        mic.stop(); request?.cancel(); Insertion.restoreClipboard()
    }
    func setModel(_ value:SpeechModel) {
        guard phase == .idle else { return }
        model = value; settings.set(value.rawValue,forKey:"model")
        idle()
    }
    func setLanguage(_ language:String) {
        guard phase == .idle else { return }
        settings.set(model.language(language),forKey:"lang."+model.rawValue)
    }
    func assign(_ value: KeyBinding) -> Bool {
        guard phase == .idle else { return false }
        let next: PressMode = value.kind == .modifier && value.code == 57 ? .toggle : mode
        guard shortcuts.configure(value,mode:next) else {
            report("Сочетание занято. Выберите другое",symbol:"exclamationmark.triangle")
            return false
        }
        mode = next
        settings.set(mode.rawValue,forKey:"mode")
        settings.set(try? JSONEncoder().encode(value),forKey:"key")
        idle()
        return true
    }
    func chooseKey() {
        guard phase == .idle,let button = status.button else { return }
        shortcuts.suspended = true
        recorder.show(button)
        if !recorder.visible { shortcuts.suspended = false }
    }
    func changeMode(_ value:PressMode) {
        guard phase == .idle, shortcuts.configure(binding,mode:value) else { return }
        mode = value
        settings.set(mode.rawValue,forKey:"mode")
    }
    func allowMicrophone() {
        if AVCaptureDevice.authorizationStatus(for:.audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for:.audio) { [weak self] ok in
                DispatchQueue.main.async {
                    guard let self, self.phase == .idle else { return }
                    self.shortcuts.reset()
                    if ok { self.accessSummary(); self.report("Нажмите ещё раз · "+self.binding.title,symbol:"checkmark") }
                    else { self.report("Нужен доступ к микрофону",symbol:"mic.slash") }
                }
            }
        } else if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
    private func handle(_ action:Gesture.Action) {
        switch (phase,action) {
        case (.idle,.start): start()
        case (.recording,.stop), (.recording,.start): finish()
        case (.recording,.cancel): abort()
        default: break
        }
    }
    func start() {
        guard phase == .idle, !recorder.visible else { return }
        guard !IsSecureEventInputEnabled() else {
            shortcuts.reset(); report("Включён защищённый ввод",symbol:"lock"); return
        }
        guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else {
            shortcuts.reset()
            if AVCaptureDevice.authorizationStatus(for:.audio) == .notDetermined { allowMicrophone() }
            else { report("Разрешите микрофон в меню mimo",symbol:"mic.slash") }
            return
        }
        lastStatus = nil
        do { try mic.start() }
        catch {
            shortcuts.reset(); target = nil
            report("Проверьте микрофон",symbol:"mic.slash"); return
        }
        phase = .recording
        target = Insertion.capture()
        started = ProcessInfo.processInfo.systemUptime
        lastFrames = 0; lastFramesTime = 0
        resetTimer?.invalidate()
        shortcuts.enableCancel(true)
        let t = Timer(timeInterval:0.1,repeats:true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t,forMode:.common); pulse = t
        tick()
    }
    private func tick() {
        guard phase != .idle else { return }
        if phase == .recording {
            if IsSecureEventInputEnabled() { abort(); return }
            let sound = mic.state
            if sound.count != lastFrames { lastFrames = sound.count; lastFramesTime = elapsed }
            if !mic.running || sound.error || elapsed - lastFramesTime > 4 {
                abort(); report("Проверьте микрофон",symbol:"mic.slash"); return
            }
            if elapsed >= Double(PCM.maxSeconds) { finish(); return }
            status.button?.image = Brand.live(sound.level,phase:elapsed)
            status.button?.title = " " + duration
        } else {
            let waiting = elapsed > 5
            status.button?.image = NSImage(systemSymbolName:"ellipsis.circle",accessibilityDescription:"Распознавание")
            status.button?.title = waiting ? " "+duration : ""
        }
        status.button?.toolTip = caption
        status.button?.setAccessibilityLabel("mimo. " + caption)
    }
    func finish() {
        guard phase == .recording else { return }
        let audio = mic.stop()
        phase = .recognizing; started = ProcessInfo.processInfo.systemUptime
        shortcuts.reset(); tick()
        let job = Recognition(); request = job
        let selected = model, code = language
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result = Result { try job.run(samples:audio, model:selected,language:code) }
            DispatchQueue.main.async { [weak self] in
                guard let self,self.request === job else { return }
                self.request = nil
                self.pulse?.invalidate(); self.shortcuts.enableCancel(false); self.shortcuts.reset()
                self.phase = .idle
                defer { self.target = nil }
                switch result {
                case let .success(text):
                    self.last = text
                    self.display(Insertion.deliver(text,to:self.target,automatic:self.automatic))
                case let .failure(error):
                    self.events.notice("recognition failed")
                    self.report(error.localizedDescription,symbol:"exclamationmark.circle",label:"Ошибка")
                }
            }
        }
    }
    func abort() {
        request?.cancel(); request = nil; target = nil
        mic.stop(); pulse?.invalidate()
        shortcuts.enableCancel(false); shortcuts.reset()
        phase = .idle; idle()
    }
    private func display(_ result:Insertion.Outcome) {
        let code = result.rawValue
        events.notice("delivery=\(code,privacy:.public)")
        switch result {
        case .inserted: report("Текст вставлен",symbol:"checkmark")
        case .pasteRequested: report("Команда вставки отправлена",symbol:"checkmark")
        case .copied: report("Скопировано · ⌘V",symbol:"doc.on.doc",label:"⌘V")
        case .needsAccess: report("Нет доступа к вставке · ⌘V",symbol:"lock",label:"Доступ")
        case .focusChanged: report("Поле ввода изменилось",symbol:"arrow.triangle.swap",label:"Смена поля")
        case .protected: report("Защищённое поле ввода",symbol:"lock",label:"Защищено")
        case .clipboardBusy: report("Буфер обмена недоступен",symbol:"lock",label:"Буфер")
        case .failed: report("Не удалось вставить фразу",symbol:"exclamationmark.circle",label:"Вставка")
        }
    }
    func pasteLast() {
        guard let last,phase == .idle else { return }
        // Let the menu close and the editor regain focus.
        DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { [weak self] in
            guard let self,self.phase == .idle,self.last == last else { return }
            self.display(Insertion.deliver(last,to:Insertion.capture(),automatic:true))
        }
    }
    func copyLast() {
        guard let last, Insertion.copy(last) else { return }
        report("Скопировано · ⌘V",symbol:"doc.on.doc",label:"⌘V")
    }
    func forget() { last = nil; lastStatus = nil; if phase == .idle { idle() } }
    private func idle() {
        resetTimer?.invalidate()
        notification = nil
        status.button?.title = ""; status.button?.image = mark
        status.button?.toolTip = "mimo · "+caption
        status.button?.setAccessibilityLabel("mimo. " + caption)
    }
    func report(_ text:String, symbol:String, label:String = "") {
        guard phase == .idle else { return }
        resetTimer?.invalidate()
        notification = text
        lastStatus = text
        status.button?.toolTip = text; status.button?.setAccessibilityLabel("mimo. "+text)
        status.button?.image = NSImage(systemSymbolName:symbol,accessibilityDescription:text)
        status.button?.title = label.isEmpty ? "" : " "+label
        let t = Timer(timeInterval:4,repeats:false) { [weak self] _ in
            if self?.phase == .idle { self?.idle() }
        }
        resetTimer = t; RunLoop.main.add(t,forMode:.common)
    }
}

#if !TESTING
@main
struct Mimo {
    static func main() {
        let app = NSApplication.shared
        if let bundle = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier:bundle)
            .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }) {
            return
        }
        let controller = AppController()
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}
#endif
