import Foundation

enum RecoveryAgreementChecks {
    static func run(_ check: (Bool, String) -> Void) {
        let cases: [(String, String, Bool, String)] = [
            ("Спасибо!", " спасибо. ", true, "case and final punctuation"),
            ("\tДа,   конечно!", "да,\u{a0}Конечно…\n", true, "whitespace"),
            ("«Добрый вечер!»", "добрый вечер", true, "balanced outside quotes"),
            ("“До завтра”!", "до завтра.", true, "punctuation outside quotes"),
            ("Всё хорошо", "ВСЕ\u{308} ХОРОШО.", true, "canonical combining mark"),
            ("I don’t know!", "i DON'T know", true, "typographic apostrophe"),
            ("Rock ’n’ roll", "rock 'n' roll.", true, "apostrophe typography"),
            ("Кто‑то позвонит", "кто-то позвонит.", true, "nonbreaking hyphen"),
            ("Завтра −5 °C", "завтра -5 °c.", true, "same minus sign"),
            ("Ровно 12,5 %", "ровно 12,5 %!", true, "matching numeric amount"),
            ("OK", "ok.", true, "one short word"),
            ("", "", false, "no candidate"),
            ("Да", "  ", false, "missing second candidate"),
            ("…", "!", false, "punctuation only"),
            ("123", "123", false, "digits only"),
            ("−25%", "−25%", false, "numeric expression without words"),
            ("🙂", "🙂", false, "emoji alone"),
            ("[BLANK_AUDIO]", "[blank_audio]", false, "audio placeholder"),
            ("<unk>", "<unk>", false, "unknown token"),
            ("Не отправляй", "отправляй", false, "lost negation"),
            ("Нет, подожди", "Подожди", false, "missing first word"),
            ("Да", "нет", false, "opposite answers"),
            ("Всё", "все", false, "meaningful Russian diacritic"),
            ("Жду", "жду жду", false, "repeated word"),
            ("Ты или я", "Я или ты", false, "word order"),
            ("Казнить, нельзя помиловать", "Казнить нельзя, помиловать", false, "internal comma"),
            ("Да, нет", "Да нет", false, "internal punctuation"),
            ("We'll go", "Well go", false, "missing apostrophe"),
            ("Don't go", "Do go", false, "English negation"),
            ("Dogs’", "dogs", false, "unpaired apostrophe"),
            ("re-sign", "resign", false, "hyphen changes meaning"),
            ("всё-таки", "всё таки", false, "hyphen is not whitespace"),
            ("-5 градусов", "5 градусов", false, "leading minus"),
            ("Цена +10", "цена 10", false, "plus sign"),
            ("Номер 050", "Номер 50", false, "leading zero"),
            ("Цена 12,50", "Цена 1250", false, "decimal comma"),
            ("Сумма .5 евро", "Сумма 5 евро", false, "decimal point"),
            ("В 10:30", "В 1030", false, "time separator"),
            ("Разница 10%", "Разница 10", false, "percent"),
            ("Ровно два", "Ровно 2", false, "number words"),
            ("Код 12 34", "Код 1234", false, "number grouping"),
            ("На C++", "На C", false, "technical symbol"),
            ("@name", "#name", false, "handle versus tag"),
            ("Чат ГПТ", "ChatGPT", false, "no dictionary before agreement"),
            ("кот", "кoт", false, "confusable Latin o"),
            ("один", "од\u{200b}ин", false, "invisible separator"),
            ("Да\u{0000}", "Да\u{0000}", false, "control character")
        ]
        for (tiny, parakeet, expected, label) in cases {
            check(RecoveryAgreement.accepts(tiny:tiny, parakeet:parakeet) == expected &&
                  RecoveryAgreement.accepts(tiny:parakeet, parakeet:tiny) == expected,
                  "recovery agreement: " + label)
        }
    }
}
