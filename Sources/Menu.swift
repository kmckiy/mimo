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
        let usable = library.isLocal(model)
        if ready && (setupIncomplete || !usable) {
            menu.line(usable ? "Завершить настройку…" : "Настроить mimo…","sparkles",
                      enabled:!library.scanning,
                      hint:library.scanning ? "Проверка моделей" : "Модель, разрешения и пробная диктовка") {
                [weak self] in self?.showSetup()
            }
        }
        if ready && usable {
            if audio == .authorized {
                menu.line("Начать диктовку","mic",hint:mode.name) { [weak self] in self?.start() }
            } else {
                menu.line(audio == .notDetermined ? "Разрешить микрофон…" : "Доступ к микрофону…","mic.badge.plus",
                          hint:"Для записи по горячей клавише") { [weak self] in self?.allowMicrophone() }
            }
        } else if !ready {
            if phase == .recording {
                menu.line("Завершить диктовку","stop.circle.fill") { [weak self] in self?.finish() }
            }
            menu.line(phase == .recording ? "Отменить запись" : "Отменить распознавание","xmark.circle") { [weak self] in self?.abort() }
        }
        if ready && usable && automatic && !Insertion.canPaste {
            menu.line("Настроить автовставку…","cursorarrow.click",hint:Insertion.permitted ? "Доступ к отдельным приложениям" : "Разрешите управление в macOS") { Insertion.offerPermission() }
        }
        if last != nil {
            menu.line("Вставить последнюю фразу","text.cursor",enabled:ready) { [weak self] in self?.pasteLast() }
            menu.line("Скопировать последнюю фразу","doc.on.doc") { [weak self] in self?.copyLast() }
        }
        addHistory(to:menu,ready:ready)
        addDictionary(to:menu,ready:ready)
        menu.addItem(.separator())
        addInputs(to:menu,ready:ready)
        addModels(to:menu, ready:ready)
        let selected = language
        let languages = menu.group("Язык · " + (selected == "auto" ? "Авто" : SpeechModel.languageName(selected)),"globe",enabled:ready && usable)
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
            self.setAutomatic(!self.automatic)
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
        prefs.line("Забыть последнюю фразу","eraser",enabled:last != nil,hint:"Только в памяти, не в истории") { [weak self] in self?.forget() }
        prefs.line("Распознавание на Mac","lock",enabled:false,hint:"Сеть нужна только для загрузки моделей") {}
        let v = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "dev"
        prefs.line("mimo  \(v)","info.circle",enabled:false) {}
        if !setupIncomplete && usable {
            menu.line("Как пользоваться mimo…","questionmark.circle",enabled:ready) {
                [weak self] in self?.showSetup(restart:true)
            }
        }
        menu.line("Завершить mimo","power") { NSApp.terminate(nil) }
    }
}

extension AppController {
    private func addModels(to menu:NSMenu, ready:Bool) {
        let local = library.isLocal(model)
        if let job = library.transfer {
            let percent = Int(job.fraction*100)
            let step = job.isImport ? "Импорт" : "Загрузка"
            menu.line(step + " · " + job.model.name + " · " + String(percent) + " %","arrow.down.circle",
                      enabled:ready, hint:"Открыть ход установки") { [weak self] in
                self?.showSetup(preferred:job.model,manage:local)
            }
            menu.line("Отменить загрузку","xmark.circle",enabled:!job.stopping) { [weak self] in self?.library.cancel() }
        }
        let models = menu.group(local ? "Модель · " + model.name : "Модель · Выбрать…","waveform",enabled:ready)
        for option in [SpeechModel.tiny,.parakeet,.whisper] {
            let installed = library.isLocal(option)
            let prefix = library.damaged.contains(option) ? "Обновить файлы" : "Скачать"
            let detail = installed ? option.summary : prefix + " · " + library.size(option) + " · " + option.summary
            models.line(option.name,installed ? nil : "arrow.down.circle",selected:installed && option == model,
                        enabled:!library.busy,hint:detail) { [weak self] in
                guard let self else { return }
                if self.library.isLocal(option) { self.setModel(option) }
                else { self.showSetup(preferred:option,manage:local) }
            }
        }
        if local, model == .tiny, !library.isLocal(.parakeet) {
            models.addItem(.separator())
            models.line("Добавить проверку TinyASR…","checkmark.bubble",enabled:!library.busy,
                        hint:"Скачать Parakeet V3 · " + library.size(.parakeet)) { [weak self] in
                self?.showSetup(preferred:.parakeet,manage:true,verifier:true)
            }
        }
        let removable = SpeechModel.allCases.filter(library.canRemove)
        if !removable.isEmpty {
            models.addItem(.separator())
            let deletion = models.group("Удалить с Mac…","trash",enabled:!library.busy)
            for item in removable {
                deletion.line(item.name + " · " + library.size(item,onDisk:true)) { [weak self] in self?.removeModel(item) }
            }
        }
    }

    private func addInputs(to menu:NSMenu, ready:Bool) {
        let inputs = MicRoute.inputs()
        let current = inputs.first { $0.route == route }
        let name: String
        switch route {
        case .system: name = "Системный"
        case .builtIn: name = current == nil ? "Недоступен" : "Встроенный"
        case .device: name = current.map { String($0.name.prefix(23)) } ?? "Отключён"
        }
        let sub = menu.group("Микрофон · " + name,"mic",enabled:ready)
        sub.line("Как в macOS",selected:route == .system,hint:inputs.first(where: { $0.isDefault })?.name) { [weak self] in
            self?.setRoute(.system)
        }
        sub.addItem(.separator())
        if route != .system && current == nil {
            sub.line("Устройство отключено",selected:true,enabled:false,hint:"Выберите доступный микрофон") {}
        }
        for item in inputs {
            let input = item.route
            let hint = item.builtIn ? "Быстрый старт без Bluetooth" : (item.bluetooth ? "Bluetooth" : nil)
            sub.line(item.builtIn ? "Встроенный микрофон Mac" : item.name,
                     selected:input == route,hint:hint) { [weak self] in self?.setRoute(input) }
        }
        sub.addItem(.separator())
        sub.line("Только для mimo",enabled:false,hint:"Системный вход не меняется") {}
    }

    private func addHistory(to menu:NSMenu, ready:Bool) {
        let entries = history.entries
        let sub = menu.group("История диктовки","clock.arrow.circlepath",enabled:ready)
        sub.line("Сохранять историю",selected:historyEnabled,hint:"До 50 фраз на этом Mac · без аудио") { [weak self] in
            self?.toggleHistory()
        }
        sub.addItem(.separator())
        if history.hasLoadError || saveFailed {
            sub.line("Ошибка доступа к истории",enabled:false,hint:"Новые записи не сохранены") {}
        } else if entries.isEmpty {
            sub.line(historyEnabled ? "Здесь появятся ваши фразы" : "Сохранение приостановлено",enabled:false) {}
        }
        if !entries.isEmpty {
            let stamp = DateFormatter()
            stamp.locale = Locale(identifier:"ru_RU")
            stamp.dateFormat = "d MMM · HH:mm"
            var group = sub
            for (index,entry) in entries.enumerated() {
                if index == 8 {
                    sub.addItem(.separator())
                    group = sub.group("Более ранние · \(entries.count-8)","clock")
                }
                let line = entry.text.prefix(200).split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
                let short = String(line.prefix(40)) + (line.count > 40 ? "…" : "")
                let row = NSMenuItem(title:short,action:nil,keyEquivalent:"")
                let when = stamp.string(from:entry.date) + " · " + entry.model.name
                if #available(macOS 14.4,*) { row.subtitle = when }
                row.toolTip = String(entry.text.prefix(1400))
                let options = NSMenu(title:short)
                options.autoenablesItems = false
                row.submenu = options; group.addItem(row)
                options.addItem(.sectionHeader(title:when))
                options.line("Вставить в поле","text.cursor") { [weak self] in self?.pasteEntry(entry) }
                options.line("Скопировать","doc.on.doc") { [weak self] in self?.copyEntry(entry.text) }
                options.addItem(.separator())
                options.line("Удалить фразу","trash") { [weak self] in self?.deleteEntry(entry.id) }
            }
        }
        if !entries.isEmpty || history.hasLoadError {
            sub.addItem(.separator())
            let confirm = sub.group("Очистить историю…","trash")
            confirm.line("Удалить все фразы с Mac","trash",hint:"Отменить это действие нельзя") { [weak self] in self?.clearHistory() }
        }
    }
}
