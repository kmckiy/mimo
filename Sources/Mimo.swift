import AppKit
import AVFoundation
import OSLog
import Carbon.HIToolbox
import UniformTypeIdentifiers

final class AppController: NSObject, NSApplicationDelegate {
    enum Phase { case idle, recording, recognizing }
    private(set) var phase: Phase = .idle
    let status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
    private let mark = Brand.template()
    private let mic = Microphone()
    private let shortcuts = Shortcuts()
    private let recorder = KeyRecorder()
    let guide = QuickStart()
    #if TESTING
    var library = ModelLibrary(root:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
        catalog:try? ModelCatalog(data:Data(contentsOf:URL(fileURLWithPath:".build/ModelCatalog.json"))))
    #else
    let library = ModelLibrary()
    #endif
    private var initialScan = true
    private var recordingPractice = false
    private var keepActiveModel = false
    private var deferredModel:SpeechModel?
    private lazy var wordEditor = LexiconEditor()
    #if TESTING
    let textRules = TextRules(defaults:nil)
    #else
    let textRules = TextRules(defaults:.standard)
    #endif
    private var target: Insertion.Target?
    private var currentTake: UUID?
    private(set) var route: MicRoute = .system
    #if TESTING
    let history = DictationHistory(directory:URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent(".build/mimo-test-"+UUID().uuidString))
    #else
    let history = DictationHistory()
    #endif
    private var lastEntryID: UUID?
    private(set) var historyEnabled = true
    private(set) var saveFailed = false
    private final class Phrase {
        let id: UUID
        let request: Recognition
        let practice:Bool
        let model:SpeechModel
        var target: Insertion.Target?
        var result: Result<String,Error>?
        init(id:UUID, target:Insertion.Target?, model:SpeechModel, practice:Bool, directories:[SpeechModel:URL]) {
            self.id = id; self.target = target; self.model = model; self.practice = practice
            self.request = Recognition(models:directories)
        }
    }
    private var phrases: [Phrase] = []
    private let recognitionQueue = DispatchQueue(label:"io.github.kmckiy.mimo.transcribe",qos:.userInitiated)
    private var deliveredAt = -Double.infinity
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
    #if TESTING
    private let settings = UserDefaults(suiteName:"io.github.kmckiy.mimo.tests."+UUID().uuidString)!
    #else
    private let settings = UserDefaults.standard
    #endif
    private(set) var model: SpeechModel = .parakeet
    private(set) var mode: PressMode = .hold
    var binding: KeyBinding { shortcuts.binding }
    var language: String { model.language(settings.string(forKey:"lang."+model.rawValue) ?? (model == .tiny ? "ru" : "auto")) }
    var automatic = true
    var caption: String {
        switch phase {
        case .recording: return "Слушаю · " + duration
        case .recognizing: return "Распознаю · " + model.name
        case .idle:
            if let notification { return notification }
            if library.scanning { return "Проверка моделей…" }
            if let job = library.transfer { return job.model.name + " · " + String(Int(job.fraction*100)) + " %" }
            if let problem = library.problem { return problem.localizedDescription }
            if !library.isLocal(model) { return "Выберите и скачайте модель" }
            if let lastStatus { return lastStatus }
            if automatic && Insertion.canPaste { return "Автовставка · " + binding.title }
            if automatic && Insertion.permitted { return "Доступ по приложениям · " + binding.title }
            return "В буфер обмена · " + binding.title
        }
    }
    private var elapsed: Double { ProcessInfo.processInfo.systemUptime - started }
    private var duration: String { String(format:"%d:%02d",Int(elapsed)/60,Int(elapsed)%60) }

    #if TESTING
    // Exercise the real ordering and delivery path with an isolated, synthetic result.
    func simulatedGuideResult(_ value:Result<String,Error>?) {
        precondition(guide.trying && phase == .idle)
        let item = Phrase(id:UUID(),target:nil,model:model,practice:true,directories:library.ready)
        phrases.append(item)
        phase = .recognizing
        guide.practice = .processing
        item.result = value
        flush()
    }
    func setupTestLibrary(_ injected: ModelLibrary) {
        library = injected
        initialScan = false
        library.onEvent = { [weak self] in self?.modelsChanged($0) }
        library.scan()
    }
    #endif

    func applicationDidFinishLaunching(_ note:Notification) {
        NSApp.setActivationPolicy(.accessory)
        settings.register(defaults:["autoPaste":true,"historyEnabled":true])
        historyEnabled = settings.bool(forKey:"historyEnabled")
        automatic = settings.bool(forKey:"autoPaste")
        model = SpeechModel(rawValue:settings.string(forKey:"model") ?? "") ?? .parakeet
        mode = PressMode(rawValue:settings.string(forKey:"mode") ?? "") ?? .hold
        route = MicRoute(rawValue:settings.string(forKey:"micRoute") ?? "") ??
            (MicRoute.internalUID() == nil ? .system : .builtIn)
        var key = KeyBinding.defaultKey
        if let data = settings.data(forKey:"key"), let value = try? JSONDecoder().decode(KeyBinding.self,from:data),
           value.valid { key = value }
        shortcuts.action = { [weak self] in self?.handle($0) }
        shortcuts.cancel = { [weak self] in self?.abort() }
        recorder.onCommit = { [weak self] in self?.assign($0) ?? false }
        recorder.onEnd = { [weak self] in self?.shortcuts.suspended = false }
        wordEditor.onEnd = { [weak self] in self?.shortcuts.suspended = false }
        let menu = NSMenu(title:"mimo")
        menu.delegate = self; menu.autoenablesItems = false
        status.menu = menu
        status.button?.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        status.button?.imagePosition = .imageLeading
        if key.kind == .modifier && key.code == 57 { mode = .toggle }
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
                self?.guide.dismiss(); self?.abort(); self?.mic.invalidate(); self?.forget()
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(nc.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                guard let self, self.phase == .idle else { return }
                self.shortcuts.reset()
                self.mic.prepare(self.route)
            })
        }
        redraw(menu)
        library.onEvent = { [weak self] in self?.modelsChanged($0) }
        library.scan()
    }
    func applicationShouldHandleReopen(_ sender:NSApplication, hasVisibleWindows flag:Bool) -> Bool {
        if !guide.visible && !recorder.visible && !wordEditor.visible {
            if library.ready.isEmpty && phase == .idle { showSetup() }
            else { status.button?.performClick(nil) }
        }
        return true
    }
    func applicationWillTerminate(_ note:Notification) {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        pulse?.invalidate(); resetTimer?.invalidate()
        library.shutdown(); mic.shutdown(); phrases.forEach { $0.request.cancel() }; Insertion.restoreClipboard()
    }
    func setRoute(_ value:MicRoute) {
        guard phase == .idle, value == .system || MicRoute.inputs().contains(where:{ $0.route == value }) else { return }
        route = value
        settings.set(value.rawValue,forKey:"micRoute")
        mic.prepare(value)
        idle()
    }
    func setModel(_ value:SpeechModel) {
        guard phase == .idle, library.isLocal(value) else { return }
        model = value; settings.set(value.rawValue,forKey:"model")
        lastStatus = nil
        mic.prepare(route)
        idle()
    }

    private func modelsChanged(_ event:ModelLibrary.Event) {
        switch event {
        case .scanned:
            if let available = library.selectAvailable(model) {
                if phase == .idle { setModel(available) } else { deferredModel = available }
            } else { idle() }
            if initialScan {
                initialScan = false
                let first = !settings.bool(forKey:"quickStart.v2.seen")
                if first || library.ready.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.3) { [weak self] in
                        guard let self, self.phase == .idle, !self.guide.visible else { return }
                        self.showSetup()
                    }
                }
            }
        case .installed(let value):
            let activate = !keepActiveModel || !library.isLocal(model)
            keepActiveModel = false
            if activate {
                if phase == .idle { setModel(value) } else { deferredModel = value }
            }
            guide.installed()
            report(value.name + " · на Mac",symbol:"checkmark")
        case .cancelled: keepActiveModel = false; idleIfAvailable()
        case .failed(let reason):
            keepActiveModel = false
            report(reason.localizedDescription,symbol:"exclamationmark.circle",label:"Модель")
        case .removed:
            if let active = library.selectAvailable(model) { setModel(active) }
            else { mic.invalidate(); lastStatus = nil; idle() }
        }
    }

    private func idleIfAvailable() { if phase == .idle { idle() } }

    func showSetup(preferred:SpeechModel? = nil, manage:Bool = false, verifier:Bool = false,
                   restart:Bool = false) {
        guard phase == .idle, !recorder.visible, !wordEditor.visible, !guide.visible else { return }
        let current = library.isLocal(model)
        let restoring = settings.bool(forKey:"quickStart.v2.seen") || settings.bool(forKey:"shownMenu")
        let page:SetupPage = current && !restart && !manage && restoring && library.transfer == nil ? .permissions : .models
        let selected = library.transfer?.model ?? preferred ?? (current ? model : .tiny)
        guide.show(self,page:page,selected:selected,manage:manage && current,verifier:verifier || keepActiveModel)
        if guide.visible { settings.set(true,forKey:"quickStart.v2.seen") }
    }

    func setupDidChange() {
        shortcuts.suspended = !guide.trying
    }
    func setupWillClose() {
        if recordingPractice || phrases.contains(where: { $0.practice }) { abort() }
        shortcuts.suspended = false
        shortcuts.reset()
    }
    func finishSetup() {
        settings.set(true,forKey:"quickStart.v2.done")
        settings.set(true,forKey:"shownMenu")
        idleIfAvailable()
    }
    var setupIncomplete:Bool { !settings.bool(forKey:"quickStart.v2.done") || library.ready.isEmpty }
    func setAutomatic(_ enabled:Bool) {
        automatic = enabled
        settings.set(enabled,forKey:"autoPaste")
        lastStatus = nil
        idleIfAvailable()
    }
    func enableSetupPaste() {
        setAutomatic(true)
        if !Insertion.canPaste && !Insertion.permitted { Insertion.offerPermission() }
    }
    func prepareForPractice() {
        mic.prepare(route)
        accessSummary()
    }
    func fetchModel(_ option:SpeechModel, from directory:URL? = nil, keepSelection:Bool = false) {
        guard phase == .idle, !library.busy else { return }
        keepActiveModel = keepSelection
        if !library.install(option,from:directory) { keepActiveModel = false }
        lastStatus = nil
        idle()
    }

    func importModel(_ option:SpeechModel,keepSelection:Bool = false) {
        guard !library.busy, phase == .idle else { return }
        let managing = guide.manageOnly
        guide.dismiss()
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle,.folder]
        picker.canChooseFiles = true
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.treatsFilePackagesAsDirectories = false
        picker.prompt = "Импортировать"
        picker.message = "Выберите прежнюю mimo.app с моделями или папку с файлами " + option.name + "."
        shortcuts.suspended = true
        picker.begin { [weak self] result in
            guard let self else { return }
            self.shortcuts.suspended = false
            self.showSetup(preferred:option,manage:managing,verifier:keepSelection)
            if result == .OK, let url = picker.url {
                let source = ModelLibrary.importSource(url,model:option)
                self.fetchModel(option,from:source,keepSelection:keepSelection)
            }
        }
    }

    func removeModel(_ option:SpeechModel) {
        guard phase == .idle, !library.busy, library.canRemove(option) else { return }
        let alert = NSAlert()
        alert.messageText = "Переместить " + option.name + " в Корзину?"
        alert.informativeText = "Модель можно скачать снова. История и словарь сохранятся."
        alert.addButton(withTitle:"Отмена")
        alert.addButton(withTitle:"В Корзину")
        shortcuts.suspended = true
        defer { shortcuts.suspended = false }
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn {
            do { try library.remove(option) }
            catch { report("Не удалось удалить модель",symbol:"exclamationmark.triangle") }
        }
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
    func editWord(item: TextRules.Item? = nil, suggested: String = "") {
        guard phase == .idle, !recorder.visible, !wordEditor.visible, let button = status.button else { return }
        let editID = item?.id
        wordEditor.onSave = { [weak self] name, variants in
            guard let self else { return "Меню закрыто." }
            let error = self.textRules.save(id:editID,replacement:name,variants:variants)
            if error == nil {
                let note = self.textRules.enabled(.personal) ? "Слово сохранено" : "Сохранено · включите «Мои замены»"
                self.report(note,symbol:"checkmark")
            }
            return error
        }
        shortcuts.suspended = true
        wordEditor.show(button,replacement:item?.replacement ?? suggested,variants:item?.variants ?? [])
        if !wordEditor.visible { shortcuts.suspended = false }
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
                    if self.guide.visible {
                        self.guide.requestingMicrophone(false)
                        self.guide.updatePermissions()
                    }
                    if ok { self.mic.prepare(self.route); self.accessSummary(); self.report("Нажмите ещё раз · "+self.binding.title,symbol:"checkmark") }
                    else { self.report("Нужен доступ к микрофону",symbol:"mic.slash") }
                }
            }
        } else {
            guide.requestingMicrophone(false)
            Insertion.showPrivacy(.microphone)
        }
    }
    private func handle(_ action:Gesture.Action) {
        switch (phase,action) {
        case (.idle,.start), (.recognizing,.start): start(trigger:shortcuts.lastTriggerTime)
        case (.recording,.stop), (.recording,.start): finish(trigger:shortcuts.lastTriggerTime)
        case (.recording,.cancel): cancelTake()
        default: break
        }
    }
    func start(trigger:Double? = nil) {
        guard phase != .recording, !recorder.visible, !wordEditor.visible else { return }
        if guide.visible && (!guide.trying || phase != .idle) { shortcuts.reset(); return }
        guard !library.scanning, library.isLocal(model) else {
            shortcuts.reset()
            if !library.scanning && !guide.visible {
                // A right-Command chord must never bring a popover over another app.
                if trigger == nil { showSetup() }
                else { report("Откройте mimo и выберите модель",symbol:"arrow.down.circle",label:"Модель") }
            }
            return
        }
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
        started = trigger ?? ProcessInfo.processInfo.systemUptime
        mic.start(route,at:started)
        recordingPractice = guide.trying
        if recordingPractice { guide.practice = .listening }
        phase = .recording
        lastFrames = 0; lastFramesTime = 0
        resetTimer?.invalidate(); pulse?.invalidate()
        let t = Timer(timeInterval:0.06,repeats:true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t,forMode:.common); pulse = t
        tick()
        guard phase == .recording else { return }
        shortcuts.enableCancel(true)
        let id = UUID()
        currentTake = id
        target = recordingPractice ? nil : Insertion.destination()
        if automatic, let base = target {
            DispatchQueue.global(qos:.userInitiated).async { [weak self] in
                let resolved = Insertion.resolve(base)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if self.currentTake == id { self.target = resolved }
                    else { self.phrases.first(where:{ $0.id == id })?.target = resolved }
                }
            }
        }
    }
    private func tick() {
        guard phase != .idle else { return }
        if phase == .recording {
            if IsSecureEventInputEnabled() { abort(); return }
            let sound = mic.state
            if sound.count != lastFrames { lastFrames = sound.count; lastFramesTime = elapsed }
            if !mic.running || sound.error || elapsed - lastFramesTime > 4 {
                cancelTake(); mic.invalidate(); mic.prepare(route); report("Выберите микрофон в меню",symbol:"mic.slash",label:"Микрофон"); return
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
    func finish(trigger:Double? = nil) {
        guard phase == .recording else { return }
        let phrase = Phrase(id:currentTake ?? UUID(),target:target,model:model,
                            practice:recordingPractice,directories:library.ready)
        if recordingPractice { guide.practice = .processing }
        recordingPractice = false
        phrases.append(phrase)
        target = nil; currentTake = nil
        let selected = model, code = language, rules = textRules.transform
        // stop() closes the take now. Its callback only runs after the device
        // has stopped. A later key-down does not wait for conversion or ASR.
        mic.stop(at:trigger) { [weak self,weak phrase] captured in
            self?.recognitionQueue.async { [weak self,weak phrase] in
                guard let phrase else { return }
                let result = Result<String,Error> {
                    let recording = try captured.get()
                    // A release before the first input block is not an explicit
                    // cancellation. Let preparation report empty_capture.
                    let samples: [Float]
                    do { samples = try recording.modelSamples() }
                    catch { throw MimoError.changedInput }
                    return try phrase.request.run(samples:samples,model:selected,language:code,textRules:rules)
                }
                DispatchQueue.main.async { [weak self,weak phrase] in
                    guard let self, let phrase, self.phrases.contains(where: { $0 === phrase }) else { return }
                    phrase.result = result
                    self.flush()
                }
            }
        }
        if trigger == nil { shortcuts.reset() }
        phase = .recognizing; started = ProcessInfo.processInfo.systemUptime
        tick()
        flush()
    }
    // A slow model must never block the next key-down. Deliver in order and
    // avoid injecting a paste shortcut while the user is holding a modifier.
    private func flush() {
        guard phase != .recording else { return }
        guard let first = phrases.first else {
            phase = .idle; pulse?.invalidate(); shortcuts.enableCancel(false); idle()
            return
        }
        guard let result = first.result else { return }
        let delay = first.practice ? 0 : 1.0 - (ProcessInfo.processInfo.systemUptime-deliveredAt)
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline:.now()+delay) { [weak self,weak first] in
                guard let self, let first, self.phrases.first === first else { return }
                self.flush()
            }
            return
        }
        phrases.removeFirst()
        if phrases.isEmpty {
            phase = .idle; pulse?.invalidate()
            shortcuts.enableCancel(false)
        }
        if phrases.isEmpty { activateDeferredModel() }
        if first.practice {
            // Never route trial text to the general clipboard, another app, history or "last".
            if guide.trying {
                switch result {
                case let .success(text): guide.practice = .text(text)
                case let .failure(error): guide.practice = .issue(error.localizedDescription)
                }
            }
            if phrases.isEmpty { idle() } else { flush() }
            return
        }
        switch result {
        case let .success(text):
            let output = Insertion.deliver(text,to:first.target,automatic:automatic)
            display(output)
            if output != .protected {
                last = text
                lastEntryID = nil
                if historyEnabled {
                    saveFailed = !history.add(text,model:first.model)
                    if !saveFailed { lastEntryID = history.entries.first?.id }
                }
            }
            deliveredAt = ProcessInfo.processInfo.systemUptime
        case let .failure(error) where error as? MimoError == .cancelled:
            if phrases.isEmpty { idle() }
        case let .failure(error):
            let reason = (error as? MimoError) ?? .engine
            events.notice("recognition=\(reason.rawValue,privacy:.public)")
            report(reason.localizedDescription,symbol:"exclamationmark.circle",label:reason.retryableInput ? "Повторите" : "Ошибка")
            if reason == .missing || reason == .engine { library.scan() }
        }
        if !phrases.isEmpty { flush() }
    }
    private func cancelTake() {
        mic.stop()
        if guide.practice.busy { guide.practice = .empty }
        recordingPractice = false
        currentTake = nil; target = nil
        shortcuts.reset()
        if !phrases.isEmpty {
            phase = .recognizing; started = ProcessInfo.processInfo.systemUptime
            tick(); flush()
        } else {
            pulse?.invalidate(); shortcuts.enableCancel(false); phase = .idle; idle()
        }
    }
    func abort() {
        phrases.forEach { $0.request.cancel() }; phrases.removeAll()
        cancelTake()
    }
    private func display(_ result:Insertion.Outcome) {
        let code = result.diagnosticCode
        events.notice("delivery=\(code,privacy:.public) reason=\(result.rawValue,privacy:.public)")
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
    func toggleHistory() {
        historyEnabled.toggle()
        settings.set(historyEnabled,forKey:"historyEnabled")
        saveFailed = false
        report(historyEnabled ? "История включена" : "История приостановлена",symbol:"clock")
    }
    func deleteEntry(_ id:UUID) {
        guard history.remove(id) else { report("Не удалось удалить",symbol:"exclamationmark.triangle"); return }
        if id == lastEntryID { forget() }
        saveFailed = false
        report("Фраза удалена",symbol:"trash")
    }
    func clearHistory() {
        guard history.clear() else { report("Не удалось очистить историю",symbol:"exclamationmark.triangle"); return }
        forget(); saveFailed = false
        report("История очищена",symbol:"trash")
    }
    func copyEntry(_ text:String) {
        if Insertion.copy(text) { report("Скопировано · ⌘V",symbol:"doc.on.doc",label:"⌘V") }
    }
    func pasteEntry(_ entry:DictationHistory.Entry) {
        DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { [weak self] in
            guard let self, self.phase == .idle,self.history.entries.contains(where:{ $0.id == entry.id }) else { return }
            self.display(Insertion.deliver(entry.text,to:Insertion.capture(),automatic:true))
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
    func forget() { last = nil; lastEntryID = nil; lastStatus = nil; if phase == .idle { idle() } }
    private func activateDeferredModel() {
        if phase == .idle, let pending = deferredModel {
            deferredModel = nil
            if library.isLocal(pending) {
                model = pending; settings.set(model.rawValue,forKey:"model"); lastStatus = nil
            }
        }
    }
    private func idle() {
        activateDeferredModel()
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
