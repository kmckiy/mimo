import Foundation

/// A snapshot for one dictation. The same transform is used for every helper.
/// Apply once before the result is handed to the foreground app and history.
struct DictationText: Sendable {
    private let lexicon: SmartLexicon
    let questions: Bool

    init(custom: [SmartLexicon.Rule] = [], brands: Bool = true, terms: Bool = true,
         contextual: Bool = true, questions: Bool = true) {
        lexicon = SmartLexicon(custom:custom, brands:brands, terms:terms, contextual:contextual)
        self.questions = questions
    }

    func apply(_ original:String) -> String {
        let named = lexicon.apply(original)
        let result = questions ? QuestionPunctuation.apply(named) : named
        return result.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? original : result
    }
}

/// Menu-owned state. Only the user's explicit spellings are persisted here.
/// No transcripts, training corpus, model identifiers or automatic learning.
final class TextRules {
    enum Option: String, CaseIterable {
        case brands, terms, personal, contextual, questions
        var title: String {
            switch self {
            case .brands: return "Названия и сервисы"
            case .terms: return "Английские IT-термины"
            case .personal: return "Мои замены"
            case .contextual: return "Учитывать контекст"
            case .questions: return "Вопросительные знаки"
            }
        }
        var hint: String? {
            switch self {
            case .brands: return "ChatGPT, Telegram, YouTube"
            case .terms: return "feedback, dashboard, deadline"
            case .personal: return nil
            case .contextual: return "Для неоднозначных слов и фраз"
            case .questions: return "Как дела. → Как дела?"
            }
        }
    }

    struct Item: Codable, Equatable {
        let id: UUID
        let replacement: String
        let variants: [String]
        var rule: SmartLexicon.Rule { .init(replacement:replacement,variants:variants) }
    }
    private struct Store: Codable {
        var items: [Item] = []
        var off: Set<String> = []
    }
    private static let key = "dictationText.v1"
    private let defaults: UserDefaults?
    private var state: Store
    private(set) var unreadable = false
    private(set) var transform: DictationText
    var items: [Item] { state.items }

    init(defaults:UserDefaults?) {
        self.defaults = defaults
        if let blob = defaults?.data(forKey:Self.key) {
            if blob.count <= 750_000, let saved = try? JSONDecoder().decode(Store.self,from:blob),
               saved.items.count <= 300, Set(saved.items.map(\.id)).count == saved.items.count {
                state = saved
            } else {
                state = Store()
                unreadable = true
            }
        } else { state = Store() }
        transform = Self.compile(state)
    }
    private static func compile(_ s:Store) -> DictationText {
        func on(_ option:Option) -> Bool { !s.off.contains(option.rawValue) }
        return DictationText(custom:on(.personal) ? s.items.map(\.rule) : [], brands:on(.brands),
                             terms:on(.terms), contextual:on(.contextual), questions:on(.questions))
    }
    func enabled(_ option:Option) -> Bool { !state.off.contains(option.rawValue) }

    @discardableResult
    private func persist(_ next:Store) -> Bool {
        guard !unreadable, let data = try? JSONEncoder().encode(next), data.count <= 750_000 else { return false }
        defaults?.set(data,forKey:Self.key)
        state = next
        transform = Self.compile(next)
        return true
    }

    @discardableResult
    func toggle(_ option:Option) -> Bool {
        var next = state
        if enabled(option) { next.off.insert(option.rawValue) }
        else { next.off.remove(option.rawValue) }
        return persist(next)
    }

    @discardableResult
    func remove(_ id:UUID) -> Bool {
        guard let index = state.items.firstIndex(where:{ $0.id == id }) else { return false }
        var next = state
        next.items.remove(at:index)
        return persist(next)
    }

    func save(id:UUID?,replacement:String,variants:[String]) -> String? {
        let name = replacement.trimmingCharacters(in:.whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !name.isEmpty, name.count <= 100, !name.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else {
            return "Проверьте написание. Допустимо до 100 знаков."
        }
        if let id, !items.contains(where: { $0.id == id }) { return "Запись уже удалена." }
        if id == nil && items.count >= 300 { return "В словаре уже 300 записей." }
        var keys = Set<String>(), unique = [String]()
        let canonical = SmartLexicon.normalizedKey(name)
        for value in variants {
            let v = value.trimmingCharacters(in:.whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            if v.isEmpty { continue }
            let key = SmartLexicon.normalizedKey(v)
            guard !key.isEmpty, v.count <= 100, v.rangeOfCharacter(from:.alphanumerics) != nil,
                  !v.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else {
                return "Проверьте варианты произношения. До 100 знаков каждый."
            }
            guard SmartLexicon.validVariant(v) else { return "Варианты не должны содержать ссылок, адресов или кода." }
            if keys.insert(key).inserted { unique.append(v) }
        }
        if unique.isEmpty {
            guard name.rangeOfCharacter(from:.alphanumerics) != nil, SmartLexicon.validVariant(name) else { return "Укажите вариант произношения." }
            unique = [name]
        }
        guard unique.count <= 24 else { return "Разрешено до 24 вариантов на запись." }
        if !canonical.isEmpty { keys.insert(canonical) }
        for item in items where item.id != id {
            if SmartLexicon.normalizedKey(item.replacement) == canonical {
                return "Такое слово уже есть. Отредактируйте его в «Мои слова»."
            }
            if ([item.replacement]+item.variants).contains(where:{ keys.contains(SmartLexicon.normalizedKey($0)) }) {
                return "Один из вариантов уже используется для «" + String(item.replacement.prefix(22)) + "»."
            }
        }
        let entry = Item(id:id ?? UUID(),replacement:name,variants:unique)
        var next = state
        if let id, let index = next.items.firstIndex(where:{ $0.id == id }) { next.items[index] = entry }
        else { next.items.insert(entry,at:0) }
        return persist(next) ? nil : "Не удалось сохранить словарь."
    }
}
