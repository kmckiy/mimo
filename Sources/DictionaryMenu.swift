import AppKit

extension AppController {
    func addDictionary(to menu:NSMenu, ready:Bool) {
        let sub = menu.group("Словарь","book.closed",enabled:ready)
        if textRules.unreadable {
            sub.line("Не удалось прочитать словарь","exclamationmark.triangle",enabled:false,
                     hint:"Исходные записи не перезаписаны") {}
            sub.addItem(.separator())
        }
        let editable = !textRules.unreadable
        sub.line("Добавить слово…","plus",enabled:editable) { [weak self] in self?.editWord() }
        let mine = sub.group("Мои слова · \(textRules.items.count)", "person.text.rectangle",enabled:editable)
        if textRules.items.isEmpty {
            mine.line("Пока нет своих слов",enabled:false,hint:"Укажите, как слышится и как писать") {}
            mine.line("Добавить слово…","plus") { [weak self] in self?.editWord() }
        }
        for item in textRules.items.sorted(by: { $0.replacement.localizedStandardCompare($1.replacement) == .orderedAscending }) {
            let name = Self.shortText(item.replacement,limit:37)
            let details = mine.group(name,"textformat")
            details.line(Self.shortText(item.variants.joined(separator:", "),limit:53),
                         enabled:false,hint:"→ " + name) {}
            details.addItem(.separator())
            details.line("Изменить…","pencil") { [weak self] in self?.editWord(item:item) }
            details.line("Удалить замену","trash") { [weak self] in
                guard let self else { return }
                if self.textRules.remove(item.id) { self.report("Замена удалена",symbol:"checkmark") }
                else { self.report("Не удалось удалить",symbol:"exclamationmark.triangle") }
            }
        }
        sub.addItem(.separator())
        sub.addItem(.sectionHeader(title:"Для всех моделей"))
        for option in TextRules.Option.allCases {
            if option == .questions {
                sub.addItem(.separator())
                sub.addItem(.sectionHeader(title:"Пунктуация"))
            }
            sub.line(option.title,selected:textRules.enabled(option),enabled:editable,hint:option.hint) { [weak self] in
                guard let self else { return }
                if !self.textRules.toggle(option) { self.report("Не удалось сохранить",symbol:"exclamationmark.triangle") }
            }
        }
        sub.addItem(.separator())
        let stock = sub.group("Встроенные слова","books.vertical")
        for (category, list) in [("Названия и сервисы",SmartLexicon.brands),("IT-термины",SmartLexicon.terms)] {
            let examples = stock.group(category,"list.bullet")
            examples.addItem(.sectionHeader(title:"Выберите для добавления варианта"))
            for rule in list.sorted(by:{ $0.replacement.localizedStandardCompare($1.replacement) == .orderedAscending }) {
                let sample = Self.shortText(rule.variants.prefix(3).joined(separator:", "),limit:40)
                examples.line(rule.replacement,enabled:editable,hint:sample) { [weak self] in
                    guard let self else { return }
                    let prior = self.textRules.items.first {
                        SmartLexicon.normalizedKey($0.replacement) == SmartLexicon.normalizedKey(rule.replacement)
                    }
                    self.editWord(item:prior,suggested:rule.replacement)
                }
            }
        }
    }

    private static func shortText(_ input:String,limit:Int) -> String {
        input.count <= limit ? input : String(input.prefix(limit-1)) + "…"
    }
}
