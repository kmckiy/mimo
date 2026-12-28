import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox

enum Insertion {
    enum Outcome { case inserted, copied, focusChanged, protected, failed }

    // Only keep the destination's identity. Never request its value or selected text.
    struct Target {
        fileprivate let app: NSRunningApplication
        fileprivate let element: AXUIElement?
        fileprivate let secure: Bool
    }

    static var permitted: Bool { AXIsProcessTrusted() }

    static func offerPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
        if !permitted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func authorized(_ app: NSRunningApplication) -> Bool {
        guard permitted else { return false }
        // Earlier SDKs lack this option. AX calls still enforce target permissions.
        #if compiler(>=6.4.4)
        if #available(macOS 27.3, *), let id = app.bundleIdentifier {
            let options = [kAXTrustedCheckOptionTargetBundleIdentifier as String: id]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        #endif
        return true
    }

    private static func focus(_ app: NSRunningApplication) -> AXUIElement? {
        let process = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(process, 0.15)
        var object: CFTypeRef?
        guard AXUIElementCopyAttributeValue(process, kAXFocusedUIElementAttribute as CFString,
                                             &object) == .success,
              let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        let element = object as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.15)
        return element
    }

    private static func secureField(_ element: AXUIElement) -> Bool {
        var subrole: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        return (subrole as? String) == kAXSecureTextFieldSubrole
    }

    static func capture() -> Target? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let secure = IsSecureEventInputEnabled()
        let field = !secure && authorized(app) ? focus(app) : nil
        return Target(app: app, element: field, secure: secure || field.map(secureField) == true)
    }

    private static func stillFocused(_ target: Target) -> Bool {
        guard !target.app.isTerminated, NSWorkspace.shared.frontmostApplication == target.app,
              let original = target.element, let current = focus(target.app) else { return false }
        return CFEqual(original, current)
    }

    static func copy(_ text: String) -> Bool {
        let pb = NSPasteboard.general
        pb.prepareForNewContents(with: .currentHostOnly)
        return pb.setString(text, forType: .string)
    }

    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    private static func copyOnly(_ text: String) -> Outcome {
        guard let types = NSPasteboard.general.types,
              !types.contains(concealed), !types.contains(transient) else { return .protected }
        return copy(text) ? .copied : .failed
    }

    static func deliver(_ text: String, to target: Target?, automatic: Bool) -> Outcome {
        guard !IsSecureEventInputEnabled(), target?.secure != true else { return .protected }
        guard automatic, permitted else { return copyOnly(text) }
        guard let target, NSWorkspace.shared.frontmostApplication == target.app else { return .focusChanged }
        guard authorized(target.app) else { return copyOnly(text) }
        guard let element = target.element else { return .protected }
        guard stillFocused(target) else { return .focusChanged }
        guard !secureField(element) else { return .protected }

        // Some editors allow replacing the selection directly, even at a zero-width caret.
        // Never set AXValue: that would replace the contents of the entire field.
        let attribute = kAXSelectedTextAttribute as CFString
        var writable: DarwinBoolean = false
        let status = AXUIElementIsAttributeSettable(element, attribute, &writable)
        if status == .apiDisabled { return copyOnly(text) }
        if status == .success && writable.boolValue {
            guard stillFocused(target) else { return .focusChanged }
            guard !IsSecureEventInputEnabled() else { return .protected }
            switch AXUIElementSetAttributeValue(element, attribute, text as CFString) {
            case .success: return .inserted
            case .apiDisabled: return copyOnly(text)
            case .attributeUnsupported, .notImplemented, .illegalArgument: break
            // An unacknowledged write might already have succeeded. Do not paste twice.
            default: return .failed
            }
        }
        guard CGPreflightPostEventAccess() else { return copyOnly(text) }
        return paste(text, into: target)
    }

    // Keep only small, ordinary text representations as opaque bytes until the paste.
    // Unknown formats, private markers and unreadable contents must survive untouched.
    private static func snapshot(_ pb: NSPasteboard) -> [NSPasteboardItem]? {
        if #available(macOS 15.4, *), pb.accessBehavior == .alwaysDeny { return nil }
        let allowed: Set<NSPasteboard.PasteboardType> = [
            .string, .html, .rtf, .URL, .init("NSStringPboardType"), .init("public.url-name"),
            .init("public.utf16-plain-text"), .init("public.utf16-external-plain-text")
        ]
        guard let types = pb.types, types.allSatisfy(allowed.contains),
              let items = pb.pasteboardItems, items.count <= 16,
              items.isEmpty == types.isEmpty else { return nil }
        var result: [NSPasteboardItem] = []
        var remaining = 2_000_000
        for item in items {
            guard !item.types.isEmpty, item.types.allSatisfy(allowed.contains) else { return nil }
            let saved = NSPasteboardItem()
            for kind in item.types {
                guard let bytes = item.data(forType: kind), bytes.count <= remaining,
                      saved.setData(bytes, forType: kind) else { return nil }
                remaining -= bytes.count
            }
            result.append(saved)
        }
        return result
    }

    private static func paste(_ text: String, into target: Target) -> Outcome {
        let pb = NSPasteboard.general
        let before = pb.changeCount
        guard let saved = snapshot(pb) else { return .protected }
        let item = NSPasteboardItem()
        let v = CGKeyCode(kVK_ANSI_V)
        guard item.setString(text, forType: .string), item.setData(Data(), forType: transient),
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false) else { return .failed }
        // Reading the pasteboard may have prompted the user. Revalidate after any delay.
        guard stillFocused(target) else { return .focusChanged }
        guard !IsSecureEventInputEnabled(), let field = target.element, !secureField(field),
              pb.changeCount == before else { return .protected }
        let cleared = pb.prepareForNewContents(with: .currentHostOnly)
        guard pb.writeObjects([item]) else {
            if pb.changeCount == cleared, !saved.isEmpty { pb.writeObjects(saved) }
            return .failed
        }
        let mine = pb.changeCount
        let pid = target.app.processIdentifier
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
            guard pb.changeCount == mine else { return }
            pb.prepareForNewContents(with: .currentHostOnly)
            if !saved.isEmpty { pb.writeObjects(saved) }
        }
        return .inserted
    }
}
