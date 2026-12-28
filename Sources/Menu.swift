import AppKit
import AVFoundation
import ServiceManagement

final class MenuBlock: NSView {
    init(caption:String) {
        super.init(frame:NSRect(x:0,y:0,width:306,height:64))
        let icon = NSImageView(frame:NSRect(x:15,y:12,width:40,height:40))
        icon.image = Brand.tile(40)
        let title = NSTextField(labelWithString:"mimo")
        let font = NSFont.systemFont(ofSize:20,weight:.semibold)
        title.font = NSFont(descriptor:font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor,size:20)
        title.frame = NSRect(x:63,y:30,width:112,height:26)
        let subtitle = NSTextField(labelWithString:caption)
        subtitle.font = .systemFont(ofSize:12)
        subtitle.textColor = .secondaryLabelColor
        subtitle.frame = NSRect(x:63,y:10,width:233,height:19)
        subtitle.lineBreakMode = .byTruncatingTail
        let tag = NSTextField(labelWithString:"На этом Mac")
        tag.font = .systemFont(ofSize:11,weight:.medium)
        tag.textColor = .secondaryLabelColor
        tag.alignment = .right
        tag.frame = NSRect(x:197,y:34,width:90,height:16)
        let local = NSImageView(frame:NSRect(x:195,y:35,width:13,height:13))
        local.image = NSImage(systemSymbolName:"lock.fill",accessibilityDescription:"Локальное распознавание")
        local.contentTintColor = .secondaryLabelColor
        [icon,title,subtitle,tag,local].forEach { addSubview($0) }
    }
    required init?(coder:NSCoder) { fatalError() }
}

final class MenuAction: NSMenuItem {
    private let execute: ()->Void
    init(_ title:String, _ symbol:String?, selected:Bool = false, enabled:Bool = true,
         hint:String? = nil, execute:@escaping ()->Void) {
        self.execute = execute
        super.init(title:title,action:#selector(invoke),keyEquivalent:"")
        self.target = self
        if selected { state = .on }
        isEnabled = enabled
        if let symbol { image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil) }
        if #available(macOS 14.4, *), let hint { subtitle = hint } else { toolTip = hint }
    }
    @objc func invoke() {
        let work = execute
        DispatchQueue.main.async { work() }
    }
    required init(coder:NSCoder) { fatalError() }
}

extension NSMenu {
    func group(_ title:String,_ symbol:String, enabled:Bool = true) -> NSMenu {
        let item = NSMenuItem(title:title,action:nil,keyEquivalent:"")
        item.image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
        let group = NSMenu(title:title)
        group.autoenablesItems = false
        group.minimumWidth = 194
        item.submenu = group; item.isEnabled = enabled
        addItem(item); return group
    }
    func line(_ title:String, _ symbol:String? = nil, selected:Bool = false, enabled:Bool = true,
              hint:String? = nil, _ action:@escaping ()->Void) {
        addItem(MenuAction(title,symbol,selected:selected,enabled:enabled,hint:hint,execute:action))
    }
}

extension AppController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu:NSMenu) {
        if menu == status.menu { redraw(menu) }
    }
    func redraw(_ menu:NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false; menu.minimumWidth = 306
        let ready = phase == .idle
        let audio = AVCaptureDevice.authorizationStatus(for:.audio)
        let header = NSMenuItem()
        header.view = MenuBlock(caption:caption)
        menu.addItem(header)
        menu.addItem(.separator())
        if ready {
            if audio == .authorized {
                menu.line("Начать диктовку","mic",hint:mode.name) { [weak self] in self?.start() }
            } else {
                menu.line(audio == .notDetermined ? "Разрешить микрофон…" : "Доступ к микрофону…","mic.badge.plus",
                          hint:"Для записи по горячей клавише") { [weak self] in self?.allowMicrophone() }
            }
        } else {
            if phase == .recording {
                menu.line("Завершить диктовку","stop.circle.fill") { [weak self] in self?.finish() }
            }
            menu.line(phase == .recording ? "Отменить запись" : "Отменить распознавание","xmark.circle") { [weak self] in self?.abort() }
        }
        if ready && automatic && !Insertion.canPaste {
            menu.line("Настроить автовставку…","cursorarrow.click",hint:Insertion.permitted ? "Доступ к отдельным приложениям" : "Разрешите управление в macOS") { Insertion.offerPermission() }
        }
        if last != nil {
            menu.line("Вставить последнюю фразу","text.cursor",enabled:ready) { [weak self] in self?.pasteLast() }
            menu.line("Скопировать последнюю фразу","doc.on.doc") { [weak self] in self?.copyLast() }
        }
        menu.addItem(.separator())
        let models = menu.group("Модель · " + model.name,"waveform",enabled:ready)
        for option in SpeechModel.allCases {
            models.line(option.name,selected:option == model,hint:option.summary) { [weak self] in
                self?.setModel(option)
            }
        }
        let selected = language
        let languages = menu.group("Язык · " + (selected == "auto" ? "Авто" : SpeechModel.languageName(selected)),"globe",enabled:ready)
        let addLanguage: (NSMenu,String)->Void = { [weak self] m, code in
            m.line(SpeechModel.languageName(code),selected:code == selected) { [weak self] in self?.setLanguage(code) }
        }
        addLanguage(languages,"auto")
        if model == .parakeet {
            languages.addItem(.separator())
            languages.line("Автоопределение в Parakeet",enabled:false,hint:"Для ручного выбора подойдёт Whisper.") {}
        } else {
            let popular = model == .tiny ? ["ru","en","uk"] : ["ru","en","uk","de","fr","es","it","tr","zh","ja"]
            languages.addItem(.separator())
            popular.forEach { addLanguage(languages,$0) }
            if model == .whisper {
                let extra = languages.group("Ещё языки","character.bubble")
                model.languages.filter { $0 != "auto" && !popular.contains($0) }.sorted {
                    SpeechModel.languageName($0).localizedCompare(SpeechModel.languageName($1)) == .orderedAscending
                }.forEach { addLanguage(extra,$0) }
            }
        }
        let keys = menu.group("Клавиша · " + binding.title,"keyboard",enabled:ready)
        keys.line("Назначить клавишу…","keyboard.badge.ellipsis") { [weak self] in self?.chooseKey() }
        keys.addItem(.separator())
        var quick:[KeyBinding] = [54,61,62,63].map(KeyBinding.modifier)
        quick.append(.init(kind:.key,code:13,mask:2048,title:"⌥W"))
        if !quick.contains(where: { $0.matches(binding) }) { quick.insert(binding,at:0) }
        for option in quick {
            keys.line(option.title,selected:option.matches(binding)) { [weak self] in _ = self?.assign(option) }
        }
        keys.addItem(.separator())
        keys.addItem(.sectionHeader(title:"Режим записи"))
        for option in PressMode.allCases {
            keys.line(option.name,selected:mode == option,enabled:binding.code != 57 || option == .toggle) { [weak self] in
                self?.changeMode(option)
            }
        }
        menu.addItem(.separator())
        let prefs = menu.group("Параметры","slider.horizontal.3")
        prefs.line("Вставлять автоматически",selected:automatic,enabled:ready,
                   hint:automatic && !Insertion.permitted ? "Без разрешения фраза копируется" : nil) { [weak self] in
            guard let self else { return }
            self.automatic.toggle()
            UserDefaults.standard.set(self.automatic,forKey:"autoPaste")
            if self.automatic && !Insertion.permitted { Insertion.offerPermission() }
        }
        prefs.line("Доступ к приложениям…","cursorarrow.click",enabled:ready,
                   hint:Insertion.canPaste ? "Вставка в активное поле разрешена" : "Проверьте разрешение macOS") {
            Insertion.offerPermission()
        }
        let svc = SMAppService.mainApp
        prefs.line("Открывать при входе",selected:svc.status == .enabled) { [weak self] in
            do {
                if svc.status == .enabled { try svc.unregister() }
                else if svc.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                else { try svc.register() }
            } catch { self?.report("Проверьте объекты входа macOS",symbol:"exclamationmark.triangle") }
        }
        prefs.addItem(.separator())
        prefs.line("Забыть последнюю фразу","eraser",enabled:last != nil) { [weak self] in self?.forget() }
        prefs.line("Только на этом Mac","lock",enabled:false,hint:"Без сети и сохранения записей") {}
        let v = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "dev"
        prefs.line("mimo  \(v)","info.circle",enabled:false) {}
        menu.line("Завершить mimo","power") { NSApp.terminate(nil) }
    }
}
