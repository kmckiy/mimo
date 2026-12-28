import Foundation

enum LexiconChecks {
    static func run(_ check: (Bool, String) -> Void) {
        let lexicon = SmartLexicon()
        let examples = [
            ("Открой чат, Джи Пейти. Найди видео на Ютубе и отправь ссылку в телеграм.",
             "Открой ChatGPT. Найди видео на YouTube и отправь ссылку в Telegram."),
            ("Открой чат, д Пт и найди ролик на Ютуб.", "Открой ChatGPT и найди ролик на YouTube."),
            ("ЧатГПТ, чат гпт, чат джипити, чат джи пи ти четыре, чат GPT!", "ChatGPT, ChatGPT, ChatGPT, ChatGPT четыре, ChatGPT!"),
            ("чат‑джи-пи-ти и чат  джи\tпити", "ChatGPT и ChatGPT"),
            ("В телеграме нашёл видео с ютуба про чат джи пи ти.", "В Telegram нашёл видео с YouTube про ChatGPT."),
            ("Напиши в телеграмм. Чат в телеграмме.", "Напиши в Telegram. Чат в Telegram."),
            ("Я обновил Дашборд и поменял Deadline. Нужен фидбак.", "Я обновил dashboard и поменял deadline. Нужен feedback."),
            ("Код ревью, фидбэк, пул-реквест и гит хаб.", "code review, feedback, pull request и GitHub."),
            ("Проверь full request в гитхабе.", "Проверь pull request в GitHub."),
            ("Посмотри воронку в пост хок. Постхог открылся.", "Посмотри воронку в PostHog. PostHog открылся."),
            ("Открой приложение мимо, кодекс от openai и чат GPT.", "Открой приложение mimo, Codex от OpenAI и ChatGPT."),
            ("Запусти ми мо приложение для диктовки.", "Запусти mimo приложение для диктовки."),
            ("Установи приложение на мак.", "Установи приложение на Mac."),
            ("👍 «ютуб» — телеграм-канал.\nГугл Плей!", "👍 «YouTube» — Telegram-канал.\nGoogle Play!"),
            ("Ссылка https://example.com/телеграм?name=ютуб и Telegram.", "Ссылка https://example.com/телеграм?name=ютуб и Telegram."),
            ("`чат гпт`, а здесь чат гпт.", "`чат гпт`, а здесь ChatGPT."),
        ]
        for (index, pair) in examples.enumerated() {
            let actual = lexicon.apply(pair.0)
            check(actual == pair.1, "lexicon example \(index) produced \(actual)")
            check(lexicon.apply(actual) == actual, "lexicon idempotence \(index)")
        }

        let unchanged = [
            "У меня много телеграмм. Вчера пришла телеграмма. В телеграммах был текст.",
            "Положи лук на стол, открой окно. Чат закрыт. Введи код. Купи мак.",
            "Я прошёл мимо микрофона, а потом прошёл мимо. Я и сим карту купил.",
            "Это уголовный кодекс. Поле красных маков. В пироге мак.",
            "Пост хок анализ. В исследовании метрики сравнили пост хок тестом Тьюки.",
            "Нужны метрики. Обсудим пост хок. Проверь, пожалуйста, full request и напиши мне в Telegram.",
            "Send the full request body. GithubTools, суперютуб, чат гптшный, my_telegram.",
            "@телеграм #ютуб name+телеграм@example.org example@ютуб.ru #фидбек",
            "youtube.com/чатгпт?q=телеграм example.рф/фидбэк tg://resolve?domain=телеграм",
            "const foo = 'ютуб';\n```swift\nlet name = \"телеграм\"\n```\n/opt/телеграм/ютуб swiftUI()",
            "чат. GPT, джи пи ти, чат\nGPT, чат! GPT.",
        ]
        for (index, value) in unchanged.enumerated() {
            check(lexicon.apply(value) == value, "lexicon protected case \(index)")
        }

        let custom = SmartLexicon(custom: [
            .init(replacement:"Мой чат", variants:["чат гпт"]),
            .init(replacement:"Бот", variants:["чат гпт для команды"]),
            .init(replacement:"Второй", variants:["первый"]),
            .init(replacement:"Третий", variants:["второй"]),
            .init(replacement:"Café", variants:["кафе"]),
            .init(replacement:"$1 + $2", variants:["переменные"]),
        ])
        check(custom.apply("Чат ГПТ для команды и ЧАТ ГПТ") == "Бот и Мой чат", "longest custom alias before built-in")
        check(custom.apply("первый, второй") == "Второй, Третий", "replacements are not processed recursively")
        check(custom.apply("кафе cafe\u{301} переменные") == "Café Café $1 + $2", "Unicode normalization and literal output")
        check(SmartLexicon.normalizedKey("  ЧАТ‑гпт  ") == "чат гпт", "normalize case space and hyphen")
        check(SmartLexicon(brands:false).apply("ютуб, фидбек") == "ютуб, feedback", "brands disabled")
        check(SmartLexicon(terms:false).apply("ютуб, фидбек") == "YouTube, фидбек", "terms disabled")
        check(SmartLexicon(contextual:false).apply("full request на гитхабе, воронку в пост хок") == "full request на GitHub, воронку в пост хок", "context rules disabled")
        check(SmartLexicon(brands:false,terms:false).apply("ютуб, фидбек") == "ютуб, фидбек", "no active rules")
    }
}
