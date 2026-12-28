import AppKit

/// Shown only from the menu bar, with local events confined to this popover.
final class KeyRecorder: NSObject, NSPopoverDelegate {
    private let pop = NSPopover()
    private let preview = NSTextField(labelWithString: "Нажмите клавишу")
    private let help = NSTextField(wrappingLabelWithString: "")
    private let save = NSButton(title:"Готово",target:nil,action:nil)
    private var listener: Any?
    private var tried: KeyBinding?
    private var pendingModifier: Int?
    var onCommit: ((KeyBinding)->Bool)?
    var onEnd: (() -> Void)?
    var visible: Bool { pop.isShown }

    override init() {
        super.init()
        let vc = NSViewController()
        let v = NSView(frame:NSRect(x:0,y:0,width:316,height:200))
        let title = NSTextField(labelWithString:"Клавиша диктовки")
        title.font = .systemFont(ofSize:14,weight:.semibold)
        title.frame = NSRect(x:19,y:161,width:283,height:22)
        title.alignment = .center
        let box = NSBox(frame:NSRect(x:19,y:101,width:278,height:53))
        box.boxType = .custom; box.cornerRadius = 11; box.borderWidth = 1
        box.borderColor = NSColor.separatorColor; box.fillColor = NSColor.textBackgroundColor.withAlphaComponent(0.55)
        preview.frame = NSRect(x:23,y:113,width:270,height:28)
        preview.font = .systemFont(ofSize:18, weight:.medium); preview.alignment = .center
        help.frame = NSRect(x:15,y:49,width:286,height:44)
        help.alignment = .center; help.font = .systemFont(ofSize:12); help.textColor = .secondaryLabelColor
        let close = NSButton(title:"Отмена",target:self,action:#selector(cancel))
        close.frame = NSRect(x:118,y:11,width:91,height:33)
        save.target = self; save.action = #selector(commit)
        save.frame = NSRect(x:208,y:11,width:96,height:33)
        save.bezelStyle = .rounded; close.bezelStyle = .rounded
        [title,box,preview,help,close,save].forEach { v.addSubview($0) }
        vc.view = v; pop.contentViewController = vc
        pop.behavior = .transient; pop.animates = false; pop.delegate = self
    }
    func show(_ button:NSStatusBarButton) {
        tried = nil; pendingModifier = nil; save.isEnabled = false
        preview.stringValue = "Нажмите клавишу"
        help.stringValue = "Можно нажать правую ⌘, сочетание или боковую кнопку мыши."
        NSApp.activate(ignoringOtherApps:true)
        pop.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
        pop.contentViewController?.view.window?.makeKey()
        listener = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.flagsChanged,.otherMouseDown]) { [weak self] e in
            guard let self, self.pop.isShown, let window = self.pop.contentViewController?.view.window, window.isKeyWindow else { return e }
            if e.type == .keyDown {
                guard !e.isARepeat else { return nil }
                self.pendingModifier = nil
                self.offer(KeyName.binding(e))
            } else if e.type == .otherMouseDown {
                self.pendingModifier = nil
                self.offer(.init(kind:.mouse,code:e.buttonNumber,title:e.buttonNumber == 2 ? "Средняя кнопка" : "Кнопка мыши \(e.buttonNumber+1)"))
            } else {
                let key = Int(e.keyCode)
                guard KeyBinding.modifierNames[key] != nil else { return e }
                if key == 57 { self.offer(.modifier(key)); return e }
                if self.pendingModifier == key {
                    self.pendingModifier = nil; self.offer(.modifier(key))
                } else if !e.modifierFlags.intersection([.command,.shift,.option,.control,.function]).isEmpty {
                    self.pendingModifier = key
                } else { self.pendingModifier = nil }
                return e
            }
            return nil
        }
    }
    private func offer(_ key: KeyBinding) {
        tried = key
        preview.stringValue = key.title
        save.isEnabled = key.valid
        if key.kind == .key {
            help.stringValue = "Пока mimo запущена, эту клавишу или сочетание будет использовать диктовка."
        } else if key.code == 57 {
            help.stringValue = "Caps Lock по-прежнему меняет регистр. Для диктовки работают нажатия."
        } else {
            help.stringValue = "Нажмите «Готово», чтобы сохранить. Изменить клавишу можно в этом меню."
        }
    }
    @objc private func commit() {
        guard let tried else { return }
        if onCommit?(tried) == true { pop.performClose(nil) }
        else { help.stringValue = "Клавиша недоступна или уже занята. Попробуйте другую."; save.isEnabled = false }
    }
    @objc private func cancel() { pop.performClose(nil) }
    func popoverDidClose(_ notification: Notification) {
        if let listener { NSEvent.removeMonitor(listener); self.listener = nil }
        onEnd?()
    }
}
