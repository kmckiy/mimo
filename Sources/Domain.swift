import Foundation

enum SpeechModel: String, CaseIterable {
    case parakeet, tiny, whisper
    var name: String {
        switch self {
        case .parakeet: return "Parakeet V3"
        case .tiny: return "TinyASR"
        case .whisper: return "Whisper Turbo"
        }
    }
    var summary: String {
        switch self {
        case .parakeet: return "25 языков · Neural Engine"
        case .tiny: return "Русский, английский, украинский"
        case .whisper: return "99 языков · Large V3 Turbo"
        }
    }
    var languages: [String] {
        switch self {
        case .parakeet: return ["auto"]
        case .tiny: return ["auto", "ru", "en", "uk"]
        case .whisper: return ["auto"] + "ru en uk de fr es it tr pt pl ca zh ja ko ar nl el sv hi he cs fi ro da hu ta no th ur hr bg lt la mi ml cy sk te fa lv bn sr az sl kn et mk br eu is hy ne mn bs kk sq sw gl mr pa si km sn yo so af oc ka be tg sd gu am yi lo uz fo ht ps tk nn mt sa lb my bo tl mg as tt haw ln ha ba jw su ms vi id".split(separator: " ").map(String.init)
        }
    }
    func language(_ choice: String) -> String { languages.contains(choice) ? choice : "auto" }
    static func languageName(_ language: String) -> String {
        if language == "auto" { return "Определять автоматически" }
        let override = ["jw":"Яванский", "haw":"Гавайский", "zh":"Китайский", "be":"Белорусский"]
        if let name = override[language] { return name }
        let value = Locale(identifier: "ru").localizedString(forLanguageCode: language) ?? language
        return value.prefix(1).uppercased() + String(value.dropFirst())
    }
    var budget: TimeInterval { self == .tiny ? 45 : 105 }
}

struct KeyBinding: Codable, Equatable {
    enum Kind: String, Codable { case modifier, key, mouse }
    var kind: Kind
    var code: Int
    var mask: Int = 0
    var title: String
    static let modifierNames = [
        54:"Правая ⌘", 55:"Левая ⌘", 56:"Левый ⇧", 57:"Caps Lock", 58:"Левая ⌥",
        59:"Левый ⌃", 60:"Правый ⇧", 61:"Правая ⌥", 62:"Правый ⌃", 63:"Fn"
    ]
    static func modifier(_ code: Int) -> KeyBinding {
        .init(kind: .modifier, code: code, title: modifierNames[code] ?? "Клавиша \(code)")
    }
    static let defaultKey = modifier(54)
    static let escape = KeyBinding(kind: .key, code: 53, title: "Esc")
    func matches(_ other: KeyBinding) -> Bool {
        kind == other.kind && code == other.code && mask == other.mask
    }
    var valid: Bool {
        switch kind {
        case .modifier: return Self.modifierNames[code] != nil && mask == 0
        case .key: return (0...127).contains(code) && mask >= 0 && mask <= 0xffff
        case .mouse: return (2...31).contains(code) && mask == 0
        }
    }
}

enum PressMode: String, CaseIterable {
    case hybrid, toggle, hold
    var name: String {
        switch self {
        case .hybrid: return "Нажатие и удержание"
        case .toggle: return "Нажать для старта и остановки"
        case .hold: return "Только при удержании"
        }
    }
}

/// A clean press always acts immediately. Only its release distinguishes a
/// short tap from a hold. After stopping or cancelling, swallow the matching up.
struct Gesture {
    enum Action: Equatable { case start, stop, cancel }
    private enum State {
        case idle, pressed(Double), latched, swallowRelease
    }
    private var state: State = .idle
    let mode: PressMode
    let holdThreshold = 0.4
    init(_ mode: PressMode) { self.mode = mode }
    var latched: Bool {
        if case .latched = state { return true }
        return false
    }
    var down: Bool {
        switch state {
        case .pressed, .swallowRelease: return true
        case .idle, .latched: return false
        }
    }

    mutating func press(_ time: Double) -> Action? {
        switch state {
        case .idle:
            state = .pressed(time)
            return .start
        case .latched:
            state = .swallowRelease
            return .stop
        case .pressed, .swallowRelease:
            return nil
        }
    }
    mutating func chord() -> Action? {
        guard case .pressed = state else { return nil }
        state = .swallowRelease
        return .cancel
    }
    mutating func release(_ time: Double) -> Action? {
        switch state {
        case .pressed(let start):
            if mode == .hold || (mode == .hybrid && time >= start + holdThreshold) {
                state = .idle
                return .stop
            }
            state = .latched
        case .swallowRelease:
            state = .idle
        case .idle, .latched:
            break
        }
        return nil
    }
    mutating func reset() { state = .idle }
}

struct PCM {
    static let rate = 16000
    static let maxSeconds = 600
    /// On longer takes a quiet word before a pause can be the negation.
    /// Use the level threshold to reject silence and limit *trailing* silence only.
    static func voiced(_ samples: [Float]) -> [Float]? {
        let n = 320
        var last = 0, active = 0
        for start in stride(from: 0, to: samples.count, by: n) {
            let end = min(start + n, samples.count)
            var energy: Float = 0
            for i in start..<end { energy += samples[i] * samples[i] }
            if energy > Float(end-start) * 0.00000225 {
                last = end; active += 1
            }
        }
        guard active >= 4 else { return nil }
        guard last + 4800 < samples.count else { return samples }
        return Array(samples.prefix(last + 4800))
    }
}
