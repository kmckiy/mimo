import Foundation

/// Local, literal corrections shared by every transcription engine. Matching is
/// done against original tokens only. A replacement is never fed back as input.
struct SmartLexicon: Sendable {
    struct Rule: Sendable {
        let replacement: String
        let variants: [String]
    }

    private static func rule(_ spelling: String, _ aliases: String) -> Rule {
        Rule(replacement: spelling, variants: aliases.split(separator: "|").map(String.init))
    }

    static let brands: [Rule] = [
        rule("ChatGPT", "чатгпт|чат гпт|чат gpt|chat gpt|chat g p t|чат g p t|чат г п т|чат джипити|чатджипити|чат джи пити|чат джи пи ти|чат джипи ти|чат джи пейти|чат, джи пейти|чат, GPT|чат, джи пи ти|чат, джи пити|чат, джипити"),
        rule("YouTube", "you tube|ютуб|ютуба|ютубу|ютубе|ютубом|ютьюб|ютьюба|ютьюбу|ютьюбе|ютьюбом|ю туб|ютюб|ютюбе|ютюба"),
        rule("Telegram", "телеграм|телеграма|телеграму|телеграме|телеграмом"),
        rule("GitHub", "git hub|гитхаб|гитхабе|гитхаба|гитхабу|гитхабом|гит хаб|гит хабе|гит хаба"),
        rule("GitLab", "git lab|гитлаб|гитлабе|гитлаба|гит лаб|гит лабе"),
        rule("PostHog", "post hog|постхог|постхоге|постхога|пост хог|пост хоге|пост хога"),
        rule("mimo", "mimo"),
        rule("OpenAI", "open ai|опен аи|опен эй ай|опенэйай|оупен эй ай"),
        rule("WhatsApp", "whats app|ватсап|ватсапе|ватсапа|вотсап|вотсапе|вотсапа"),
        rule("Instagram", "инстаграм|инстаграме|инстаграма|инстаграму"),
        rule("TikTok", "tik tok|тикток|тиктоке|тиктока|тик ток|тик токе"),
        rule("Discord", "дискорд|дискорде|дискорда"),
        rule("LinkedIn", "линкедин|линкедине|линкедина"),
        rule("Google", "гугл|гугле|гугла|гуглу|гуглом"),
        rule("Google Play", "гугл плей|гугл плэй|google плей"),
        rule("Google Meet", "гугл мит|гугл мите"),
        rule("App Store", "appstore|апп стор|эп стор|эпп стор|апстор|эпстор|апсторе|эпсторе"),
        rule("Apple", "эппл|эпл"),
        rule("Apple Pay", "эппл пей|эпл пэй|эпл пей|эппл пэй"),
        rule("iPhone", "айфон|айфоне|айфона|айфону|айфоном"),
        rule("iPad", "айпад|айпаде|айпада|айпэд|айпэде|айпэда"),
        rule("MacBook", "mac book|макбук|макбуке|макбука|макбуку|макбуком"),
        rule("macOS", "mac os|мак ос|макос|мак о эс"),
        rule("iOS", "айос|ай ос|ай о эс"),
        rule("Android", "андроид|андроиде|андроида"),
        rule("Xcode", "икскод|икскоде|икс код"),
        rule("SwiftUI", "swift ui|свифт юай|свифт ю ай"),
        rule("VS Code", "vscode|ви эс код"), rule("Visual Studio Code", "вижуал студио код"),
        rule("Notion", "ноушен|ноушене|ноушн|ноушне"),
        rule("Jira", "джира|джире|джиру|джиры"),
        rule("Figma", "фигма|фигме|фигму|фигмы"),
        rule("Slack", "слэк|слэке|слак|слаке"),
        rule("Trello", "трелло"), rule("Docker", "докер|докере|докера"),
        rule("Kubernetes", "кубернетес|кубернетис"), rule("TypeScript", "тайпскрипт|тайп скрипт"),
        rule("JavaScript", "джаваскрипт|джава скрипт|жаваскрипт"),
        rule("PostgreSQL", "постгрес|постгресе|постгрес кью эль"),
        rule("Firebase", "файрбейс|фаербейс"), rule("Cloudflare", "клаудфлер|клаудфлэр"),
        rule("Codex", "codex"),
        rule("Whisper", "виспер|виспере|уиспер|виспера"),
        rule("Parakeet", "паракит|пэракит|параките"),
        rule("TinyASR", "тайни эй эс ар|тайни аср|тайни ас эр|tiny asr|тайни asr"),
        rule("GigaAM", "гига ам|гигаам|гига эй эм|гига am"),
        rule("Gemini", "джемини|джеминай"),
        rule("Claude Code", "клод код|клауд код|клод code"),
    ]

    static let terms: [Rule] = [
        rule("feedback", "фидбек|фидбэк|фидбак|фидбека|фидбэка|фидбеке|фидбэке|фид бек|фид бэк"),
        rule("dashboard", "дашборд|дешборд|дэшборд|дашборде|дашборда|дашборду|даш борд|дэш борд"),
        rule("deadline", "дедлайн|дэдлайн|дед лайн|дедлайна|дедлайну|дедлайне"),
        rule("pull request", "pullrequest|пулреквест|пуллреквест|пул реквест|пулл реквест|пул риквест|пул реквеста|пул реквесте|пул request"),
        rule("merge request", "мердж реквест|мёрдж реквест|мерж реквест|мерджреквест"),
        rule("code review", "код ревью|кодревью|код ревю"),
        rule("frontend", "фронтенд|фронтэнд|фронт енд|фронт энд"),
        rule("backend", "бэкенд|бекенд|бэкэнд|бэк энд|бек енд"),
        rule("deploy", "деплой|диплой"), rule("commit", "коммит|комит"),
        rule("bug fix", "багфикс|баг фикс"), rule("roadmap", "роадмап|роудмап|роуд мап"),
        rule("backlog", "бэклог|беклог"), rule("onboarding", "онбординг|онбординга"),
        rule("webhook", "вебхук|веб хук"), rule("endpoint", "эндпоинт|эндпойнт"),
        rule("screenshot", "скриншот"), rule("workflow", "воркфлоу|ворк флоу"),
        rule("API", "эй пи ай|апи|эйпиай"), rule("SDK", "эс ди кей|эс ди кэй"),
        rule("UI", "ю ай|юай"), rule("UX", "ю икс|юикс"),
        rule("JSON", "json"), rule("SQL", "эс кью эл|эс кью эль"),
        rule("HTML", "эйч ти эм эл"), rule("CSS", "си эс эс"),
        rule("URL", "ю ар эл|ю ар эль"), rule("VPN", "впн|ви пи эн"),
        rule("Wi-Fi", "вайфай|вай фай|wifi"), rule("eSIM", "есим|исим"),
    ]

    private enum Context: Sendable {
        case analytics, development, dictation, assistant, computer, messenger, codex, engines
    }
    private struct Entry: Sendable {
        let spelling: String
        let custom: Bool
        let context: Context?
    }
    private struct Node: Sendable {
        var next: [String: Int] = [:]
        var entry: Entry?
    }
    private var nodes = [Node()]

    init(custom: [Rule] = [], brands: Bool = true, terms: Bool = true, contextual: Bool = true) {
        for rule in custom {
            add(rule, custom: true)
        }
        // Correct capitalization too. An explicit alias in another rule wins.
        for rule in custom where rule.replacement.rangeOfCharacter(from: .alphanumerics) != nil {
            add(Rule(replacement: rule.replacement, variants: [rule.replacement]), custom: true)
        }
        if brands {
            for rule in Self.brands { add(rule) }
            if contextual {
                add(Self.rule("TinyASR", "тайни|tiny"), context: .engines)
                add(Self.rule("PostHog", "пост хок|постхок|пост хоке|пост хока|post hoc"), context: .analytics)
                add(Self.rule("mimo", "мимо|ми мо"), context: .dictation)
                add(Self.rule("ChatGPT", "чат, д пт|чат д пт"), context: .assistant)
                add(Self.rule("Mac", "мак|маке|мака"), context: .computer)
                add(Self.rule("Codex", "кодекс|кодексе|кодексу"), context: .codex)
                add(Self.rule("Telegram", "телеграмм|телеграмме|телеграмма|телеграммом"), context: .messenger)
            }
        }
        if terms {
            for rule in Self.terms { add(rule) }
            if contextual { add(Self.rule("pull request", "full request|фул реквест"), context: .development) }
        }
    }

    private mutating func add(_ rule: Rule, custom: Bool = false, context: Context? = nil) {
        let spelling = rule.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spelling.isEmpty else { return }
        let entry = Entry(spelling: spelling, custom: custom, context: context)
        var variants = rule.variants
        if !custom && context == nil { variants.append(spelling) }
        for variant in variants {
            let tokens = Self.tokens(variant as NSString)
            guard !tokens.isEmpty, tokens.allSatisfy({ !$0.key.isEmpty }) else { continue }
            var index = 0
            for token in tokens {
                if let child = nodes[index].next[token.key] {
                    index = child
                } else {
                    let child = nodes.count
                    nodes[index].next[token.key] = child
                    nodes.append(Node())
                    index = child
                }
            }
            if nodes[index].entry == nil { nodes[index].entry = entry }
        }
    }

    private struct Token {
        let key: String
        let range: NSRange
    }

    // URLs, handles, mail, paths, code and identifiers are opaque barriers.
    // Other punctuation is a token and can only be consumed by an explicit alias.
    private static let scanner = try! NSRegularExpression(pattern: #"""
    (?ix)
    (
       ```[\s\S]*?(?:```|\z) | ~~~[\s\S]*?(?:~~~|\z) | `[^`\r\n]*(?:`|$)
     | (?:[a-z][a-z0-9+.-]*://|www\.|mailto:)[^\s<>«»]+
     | [\p{L}\p{M}\p{N}_.%+\-]+@[\p{L}\p{N}.\-]+
     | [@\x23][\p{L}\p{M}\p{N}_\-]+
     | (?:[\p{L}\p{M}\p{N}_\-]+\.)+[\p{L}][\p{L}\p{M}\p{N}_\-]+(?::[0-9]+)?(?:[/?\x23][^\s<>«»]*)?
     | (?:[~.]?/|--)[\p{L}\p{N}_./\-]+
     | [\p{L}_][\p{L}\p{M}\p{N}_]*\([^()\n]*\)
     | (?m:^[\t ]*(?:let|var|const|func|def|class|import)\h+[^\n]*[=({;][^\n]*)
    )
    | [\p{L}\p{M}\p{N}_]+ | [^\h\-\u2010\u2011]
    """#)

    private static func tokens(_ text: NSString) -> [Token] {
        let input = text as String
        return scanner.matches(in: input, range: NSRange(location: 0, length: text.length)).map { match in
            let key = match.range(at: 1).location == NSNotFound
                ? text.substring(with: match.range).precomposedStringWithCanonicalMapping.lowercased()
                : ""
            return Token(key: key, range: match.range)
        }
    }

    static func validVariant(_ input:String) -> Bool {
        let parts = tokens(input as NSString)
        return !parts.isEmpty && !parts.contains { $0.key.isEmpty }
    }

    static func normalizedKey(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
            .split(whereSeparator: { $0.isWhitespace || "-‐‑".contains($0) }).joined(separator: " ")
    }

    private static func allows(_ context: Context, in input: [Token], from start: Int, to end: Int) -> Bool {
        var nearby: [String] = []
        let terminators: Set<String> = [".","!","?","\n","\r","…",";"]
        for i in stride(from: start - 1, through: max(0, start - 10), by: -1) {
            if terminators.contains(input[i].key) { break }
            nearby.append(input[i].key)
        }
        for i in end..<min(input.count, end + 10) {
            if terminators.contains(input[i].key) { break }
            nearby.append(input[i].key)
        }
        let before = start > 0 ? input[start - 1].key : ""
        let after = end < input.count ? input[end].key : ""
        func has(_ words: Set<String>) -> Bool { nearby.contains(where: words.contains) }
        switch context {
        case .engines:
            return has(["parakeet","whisper","паракит","виспер","диктовка","диктовки","распознавание","распознавания","модель","модели","моделей"])
                && !has(["house","tinyurl","little"])
        case .analytics:
            if has(["тест","тесты","статистика","сравнение","сравнения","гипотеза","критерий","ошибка","эффект","тьюки","тестирование","исследование","статистический","fallacy","test","analysis","anova","ergo"]) || after == "анализ" { return false }
            return has(["аналитика","аналитику","аналитики","аналитике","метрики","метрику","воронка","воронку","воронки","ивенты","дашборд","dashboard","событие","события","конверсия","конверсию","трекинг","tracking","analytics","events","funnel"])
        case .development:
            return has(["код","кода","коде","кодом","гитхаб","гитхабе","github","git","гитлаб","gitlab","репозиторий","репозитории","репозитория","ветка","ветку","ветке","коммит","коммиты","commit","merge","review","ревью","мердж","смержи","репо","repository","branch","code","pull","разработчик"])
        case .dictation:
            return ["приложение","приложении","программу","утилиту","запусти","открой","установи","обнови"].contains(before)
                || (before == "в" && has(["диктовка","диктовку","диктовки","диктовке","микрофон","распознавания","голосового","транскрипции"]))
                || (after == "приложение" && has(["диктовки","запусти","установи"]))
        case .messenger:
            if has(["много","несколько","десяток","получил","прислали","пришла","срочная","почта","почте","почтальон","телеграф"]) { return false }
            if before == "в" && ["телеграмм","телеграмме"].contains(input[start].key) { return true }
            return ["в","из","через","открой","запусти"].contains(before)
                && has(["открой","запусти","пиши","напиши","написать","скинь","отправь","сообщение","ссылку","бот","чат","канал","перешли","приложение"])
        case .codex:
            return has(["openai","репозиторий","github","гитхаб","разработки","программирования","промпт","агент","xcode"])
                && !has(["уголовный","гражданский","налоговый","трудовой","административный","этики"])
        case .assistant:
            return has(["открой","спроси","запусти","спросить","нейросеть","openai"])
        case .computer:
            return has(["macos","ноутбук","apple","макос","макбук","macbook","приложение","установи","установить","установка","скачай","обнови","браузер","компьютер","компьютере"])
                && !has(["булочку","булочки","поле","цветок","семена","пирог","кондитерский"])
        }
    }

    func apply(_ text: String) -> String {
        guard !text.isEmpty, !nodes[0].next.isEmpty else { return text }
        let original = text as NSString
        let input = Self.tokens(original)
        var output = ""
        var cursor = 0, i = 0
        while i < input.count {
            var node = 0, j = i
            var best: (entry: Entry, end: Int)?
            while j < input.count, let child = nodes[node].next[input[j].key] {
                node = child
                j += 1
                guard let entry = nodes[node].entry else { continue }
                if best?.entry.custom == true && !entry.custom { continue }
                if let context = entry.context, !Self.allows(context, in: input, from: i, to: j) { continue }
                best = (entry, j)
            }
            guard let match = best else { i += 1; continue }
            let start = input[i].range.location
            let end = NSMaxRange(input[match.end - 1].range)
            output += original.substring(with: NSRange(location: cursor, length: start - cursor))
            output += match.entry.spelling
            cursor = end
            i = match.end
        }
        guard cursor != 0 else { return text }
        output += original.substring(from: cursor)
        return output
    }
}
