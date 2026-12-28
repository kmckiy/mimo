import AppKit
import Carbon.HIToolbox

// An accessory app has no Edit menu. Forward its shortcuts to this field's
// own editor only, including when a Cyrillic keyboard layout is active.
private final class LexiconField: NSTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard event.type == .keyDown, modifiers == .command,
              let editor = currentEditor() as? NSTextView, editor === window?.firstResponder
        else { return super.performKeyEquivalent(with: event) }
        switch Int(event.keyCode) {
        case kVK_ANSI_A: editor.selectAll(nil)
        case kVK_ANSI_C: editor.copy(nil)
        case kVK_ANSI_X: editor.cut(nil)
        case kVK_ANSI_V: editor.pasteAsPlainText(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

final class LexiconEditor: NSObject, NSPopoverDelegate, NSTextFieldDelegate {
    var onEnd: (() -> Void)?
    var onSave: ((String, [String]) -> String?)?
    var visible: Bool { popover.isShown }

    private let popover = NSPopover()
    private let title = NSTextField(labelWithString: "Новая замена")
    private let spelling = LexiconField()
    private let alternatives = LexiconField()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let save = NSButton(title: "Сохранить", target: nil, action: nil)
    private let cancel = NSButton(title: "Отмена", target: nil, action: nil)
    private let hint = "Разделяйте варианты запятыми. Можно указать целые фразы."
    private let width: CGFloat = 368
    private let inset: CGFloat = 20
    private var showingError = false

    override init() {
        super.init()
        let controller = NSViewController()
        let view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 254))
        controller.view = view
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "text.book.closed", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 17, weight: .medium)
        icon.contentTintColor = .controlAccentColor
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        let heading = NSStackView(views: [icon, title])
        heading.alignment = .centerY
        heading.spacing = 8
        let first = NSTextField(labelWithString: "Правильное написание")
        let second = NSTextField(labelWithString: "Варианты распознавания")
        for (label, field, example) in [(first, spelling, "GitHub"), (second, alternatives, "гитхаб, гит хаб, гид хаб")] {
            label.font = .systemFont(ofSize: 12, weight: .medium)
            field.setAccessibilityLabel(label.stringValue)
            field.placeholderString = example
            field.delegate = self
            field.bezelStyle = .roundedBezel
            field.controlSize = .large
            field.font = .systemFont(ofSize: 14)
            field.maximumNumberOfLines = 1
            field.cell?.isScrollable = true
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        spelling.nextKeyView = alternatives
        alternatives.nextKeyView = save
        save.nextKeyView = cancel
        cancel.nextKeyView = spelling
        message.font = .systemFont(ofSize: 12)
        message.preferredMaxLayoutWidth = width - 2 * inset
        message.lineBreakMode = .byWordWrapping
        for button in [save, cancel] {
            button.target = self
            button.bezelStyle = .rounded
            button.keyEquivalentModifierMask = []
        }
        save.action = #selector(commit)
        save.keyEquivalent = "\r"
        cancel.action = #selector(dismiss)
        cancel.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [cancel, save])
        buttons.alignment = .centerY
        buttons.spacing = 8

        let rows: [(NSView, CGFloat)] = [
            (heading, 18), (first, 17), (spelling, 6), (second, 14),
            (alternatives, 6), (message, 7), (buttons, 16)
        ]
        var top = view.topAnchor
        for (row, gap) in rows {
            row.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(row)
            if row === buttons {
                row.topAnchor.constraint(greaterThanOrEqualTo: top, constant: gap).isActive = true
            } else {
                row.topAnchor.constraint(equalTo: top, constant: gap).isActive = true
            }
            if row !== buttons {
                row.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset).isActive = true
            }
            if row === buttons || row === message || row is LexiconField {
                row.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset).isActive = true
            }
            top = row.bottomAnchor
        }
        buttons.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16).isActive = true
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        feedback(nil)
    }

    func show(_ button: NSStatusBarButton, replacement: String = "", variants: [String] = []) {
        guard !visible else { return }
        title.stringValue = replacement.isEmpty ? "Новая замена" : "Изменить замену"
        spelling.stringValue = replacement
        alternatives.stringValue = variants.joined(separator: ", ")
        feedback(nil)
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        let window = popover.contentViewController?.view.window
        window?.makeKey()
        window?.makeFirstResponder(spelling)
        spelling.selectText(nil)
    }

    private func feedback(_ error: String?) {
        showingError = error != nil
        message.stringValue = error ?? hint
        message.textColor = showingError ? .systemRed : .secondaryLabelColor
        guard let view = popover.contentViewController?.view else { return }
        popover.contentSize = NSSize(width: width, height: max(254, ceil(view.fittingSize.height)))
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        guard let field = notification.object as? LexiconField,
              let editor = field.currentEditor() as? NSTextView else { return }
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
    }

    func controlTextDidChange(_ notification: Notification) {
        if showingError { feedback(nil) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): commit()
        case #selector(NSResponder.cancelOperation(_:)): dismiss()
        default: return false
        }
        return true
    }

    @objc private func commit() {
        let correct = spelling.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let variants = alternatives.stringValue.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !correct.isEmpty else { feedback("Укажите правильное написание."); return }
        guard let onSave else { feedback("Не удалось сохранить замену."); return }
        if let error = onSave(correct, variants) { feedback(error); return }
        dismiss()
    }

    @objc private func dismiss() { popover.performClose(nil) }

    func popoverDidClose(_ notification: Notification) {
        spelling.stringValue = ""
        alternatives.stringValue = ""
        onEnd?()
    }
}
