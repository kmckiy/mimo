import AppKit
import Carbon.HIToolbox

/// Only listens for changes of modifier flags. Ordinary shortcuts are registered
/// with the window server. We never request a stream of characters typed in other apps.
final class Shortcuts {
    var action: ((Gesture.Action) -> Void)?
    var cancel: (() -> Void)?
    private(set) var binding = KeyBinding.defaultKey
    private var gesture = Gesture(.hybrid)
    private var global: Any?, local: Any?, timer: Timer?
    private var ref: EventHotKeyRef?, cancelRef: EventHotKeyRef?, handler: EventHandlerRef?
    private var guardTimer: Timer?
    private var counts: [UInt32] = []
    private var lastFlags: UInt64 = 0
    private static let signature: OSType = 0x4D494D4F
    private var delay: DispatchWorkItem?
    var suspended = false { didSet { reset() } }
    private var physicalDown = false
    private static let side: [Int:UInt64] = [
        54:0x10, 55:0x08, 56:0x02, 57:0x10000, 58:0x20, 59:0x01,
        60:0x04, 61:0x40, 62:0x2000, 63:0x800000
    ]
    private static let cmdMask: UInt64 = 0x2000 | 0x7f | 0x800000
    init() {
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, opaque in
            guard let event, let opaque else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID),nil,MemoryLayout.size(ofValue: key),nil,&key)
            guard status == noErr, key.signature == Shortcuts.signature else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<Shortcuts>.fromOpaque(opaque).takeUnretainedValue()
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            if !owner.suspended {
                if key.id == 2 { if pressed { owner.cancel?() } }
                else { owner.transition(pressed, checkChord: false) }
            }
            return noErr
        },2,&types,Unmanaged.passUnretained(self).toOpaque(),&handler)
        let mask: NSEvent.EventTypeMask = [.flagsChanged,.otherMouseDown,.otherMouseUp]
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] in self?.observe($0) }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] e in self?.observe(e); return e }
    }
    deinit {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        if let handler { RemoveEventHandler(handler) }
        if let ref { UnregisterEventHotKey(ref) }
        if let cancelRef { UnregisterEventHotKey(cancelRef) }
        timer?.invalidate(); guardTimer?.invalidate()
    }
    private func register(_ key: KeyBinding, id: UInt32) -> EventHotKeyRef? {
        var registered: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key.code),UInt32(key.mask),
               EventHotKeyID(signature: Self.signature, id: id),GetApplicationEventTarget(),0,&registered)
        return status == noErr ? registered : nil
    }
    @discardableResult
    func configure(_ newKey: KeyBinding, mode: PressMode) -> Bool {
        guard newKey.valid else { return false }
        if !newKey.matches(binding) || (newKey.kind == .key && ref == nil) {
            var next: EventHotKeyRef?
            if newKey.kind == .key {
                next = register(newKey,id:1)
                guard next != nil else { return false }
            }
            if let ref { UnregisterEventHotKey(ref) }
            ref = next
        }
        binding = newKey
        guardTimer?.invalidate()
        if binding.kind == .modifier {
            // Recover a missed flagsChanged (e.g. secure input or a menu tracking loop).
            // No text or key stream, only the bitmask of modifiers.
            let watchdog = Timer(timeInterval:0.045,repeats:true) { [weak self] _ in
                guard let self, !self.suspended, let bit = Self.side[self.binding.code] else { return }
                let bits = CGEventSource.flagsState(.combinedSessionState).rawValue
                guard (bits ^ self.lastFlags) & bit != 0 else { return }
                self.flags(bits, code:self.binding.code, at:ProcessInfo.processInfo.systemUptime-0.045)
            }
            watchdog.tolerance = 0.008
            guardTimer = watchdog
            RunLoop.main.add(watchdog,forMode:.common)
        }
        gesture = Gesture(mode)
        reset()
        return true
    }
    func enableCancel(_ on: Bool) {
        if let cancelRef { UnregisterEventHotKey(cancelRef); self.cancelRef = nil }
        if on && !binding.matches(.escape) { cancelRef = register(.escape,id:2) }
    }
    var canUseEscape: Bool { cancelRef != nil }
    func reset() {
        delay?.cancel(); delay = nil
        timer?.invalidate(); timer = nil
        gesture.reset()
        lastFlags = CGEventSource.flagsState(.combinedSessionState).rawValue
        physicalDown = binding.kind == .modifier && lastFlags & (Self.side[binding.code] ?? 0) != 0
    }
    private func observe(_ event: NSEvent) {
        guard !suspended else { return }
        if binding.kind == .mouse {
            if (event.type == .otherMouseDown || event.type == .otherMouseUp) && event.buttonNumber == binding.code {
                transition(event.type == .otherMouseDown, checkChord:false)
            }
            return
        }
        guard binding.kind == .modifier, event.type == .flagsChanged else { return }
        flags(UInt64(event.modifierFlags.rawValue),code:Int(event.keyCode),at:event.timestamp)
    }
    #if TESTING
    func simulatedFlags(_ bits: UInt64, code: Int) {
        flags(bits,code:code,at:ProcessInfo.processInfo.systemUptime+0.001)
    }
    #endif
    private func flags(_ bits:UInt64, code:Int, at time:Double) {
        guard let flag = Self.side[binding.code] else { return }
        let other = bits & Self.cmdMask & ~flag
        if binding.code == 57 {
            if code == 57 && (bits ^ lastFlags) & flag != 0 && other == 0 {
                transition(true,checkChord:false); transition(false,checkChord:false)
            }
            lastFlags = bits
            return
        }
        lastFlags = bits
        let nowDown = bits & flag != 0
        if nowDown && other != 0 {
            if let a = gesture.chord() { action?(a) }
            physicalDown = true
            return
        }
        if physicalDown == nowDown { return }
        physicalDown = nowDown
        if nowDown && code != binding.code { return }
        transition(nowDown, checkChord: true)
        if nowDown, CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType:.keyDown)
                <= ProcessInfo.processInfo.systemUptime - time {
            if let a = gesture.chord() { action?(a) }
        }
    }
    // Counts only, no key codes or text. Do not start a take when ⌘ is part of e.g. ⌘C.
    private func eventCounts() -> [UInt32] {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].map {
            CGEventSource.counterForEventType(.combinedSessionState, eventType: $0)
        }
    }
    private func chord() {
        if counts != eventCounts(), let a = gesture.chord() { action?(a) }
    }
    private func transition(_ pressed: Bool, checkChord: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if pressed {
            guard !gesture.down else { return }
            if checkChord { counts = eventCounts() }
            if let a = gesture.press(now,waitForChord:checkChord) { action?(a) }
            if checkChord {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.gesture.down else { return }
                    self.chord()
                    if let a = self.gesture.arm() { self.action?(a) }
                }
                delay = work
                DispatchQueue.main.asyncAfter(deadline:.now()+0.13, execute:work)
                let clock = Timer(timeInterval:0.045,repeats:true) { [weak self] _ in
                    guard let self, self.gesture.down else { return }
                    self.chord()
                }
                timer = clock
                RunLoop.main.add(clock, forMode:.common)
            }
        } else {
            guard gesture.down else { return }
            timer?.invalidate(); timer = nil
            delay?.cancel(); delay = nil
            if checkChord { chord() }
            if let a = gesture.release(now) { action?(a) }
        }
    }
}

enum KeyName {
    static func binding(_ event: NSEvent) -> KeyBinding {
        let code = Int(event.keyCode)
        let flags = event.modifierFlags
        var mask = 0, prefix = ""
        for (flag, symbol, control) in [(NSEvent.ModifierFlags.control,"⌃",controlKey),(.option,"⌥",optionKey),
                                         (.shift,"⇧",shiftKey),(.command,"⌘",cmdKey)] where flags.contains(flag) {
            prefix += symbol; mask |= Int(control)
        }
        let functions = [122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90]
        let special = [36:"↩",48:"⇥",49:"Пробел",51:"⌫",53:"Esc",76:"⌤",114:"Help",115:"↖",116:"⇞",117:"⌦",119:"↘",121:"⇟",123:"←",124:"→",125:"↓",126:"↑"]
        let label: String
        if let fn = functions.firstIndex(of:code) { label = "F\(fn+1)" }
        else if let known = special[code] { label = known }
        else if let str = event.charactersIgnoringModifiers, !str.isEmpty, !str.unicodeScalars.contains(where: { $0.value < 32 }) {
            label = str.uppercased()
        } else { label = "Код \(code)" }
        return KeyBinding(kind:.key, code:code, mask:mask, title:prefix + label)
    }
}
