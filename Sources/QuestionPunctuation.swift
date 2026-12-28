import Foundation

/// Adjust question endings and repair a narrow class of merged sentences.
/// Compute offsets on a length-preserving mask, then edit from right to left.
enum QuestionPunctuation {
    // Keep quotes, code, addresses, links and common abbreviations opaque.
    private static let protected = expression(
        #"```[\s\S]*?(?:```|\z)|`[^`\r\n]*(?:`|$)|«[^»]*»|“[^”]*”|„[^“]*“|「[^」]*」|『[^』]*』|‘[^’]*’"#
        + #"|"[^"\r\n]*"|(?<![\p{L}\d])'[^'\r\n]*'"#
        + #"|(?:\b(?:https?://|www\.)|(?<![\w.%+\-])[\w.%+\-]+@[\w.\-]+\.)[^\s<>"«»。！？]*[^\s<>"«».,!;:。！？)]"#
        + #"|\b(?:ул|г|просп|пер|д|кв|стр|корп|им|напр|рис|т\.\s?[ек]|e\.g|i\.e|mr|mrs|dr)\.(?=\s+\S)"#
    )
    private static let ends = expression(#"[.?!…]+(?=\s|$)|[。？！]+|[\r\n]+|\z"#)
    private static let leading = expression(#"^\s*(?:[—–-]\s*)?"#)
    private static let trailing = expression(#"\s+$"#)
    private static let command = expression(#"(?:[,.:—-]?\s+|^)вопросительный\s+знак[.?]?\s*\z"#)
    private static let literal = expression(
        #"(?:^|\s)(?:это|такое|слово|фраза|символ|нужен|пропал|появился|забыл|написал|поставил[аи]?|поставить"#
        + #"|поставь|убери|удали|добавь|означает|называется|ставим|ставится|вижу|стоит ли|конце стоит)\s*$"#
    )
    private static let intro = expression(
        #"^(?:(?:привет|здравствуй(?:те)?|добрый (?:день|вечер)|доброе утро|кстати|слушай(?:те)?|пожалуйста"#
        + #"|извините|ну|chatgpt|hi|hello|hey|by the way|excuse me|please)[, ]+"#
        + #"|смотри(?:те)?,\s+(?=как (?:мы можем|можно|нам лучше)\b)"#
        + #"|(?:скажи(?:те)?|подскажи(?:те)?)(?: мне)?(?:,? пожалуйста)?,?\s+|(?:а|и|но|so|and|but)\s+){1,4}"#
    )
    private static let statement = expression(
        #"^(?:как (?:только|будто|всегда|обычно|правило|известно|раз|минимум|максимум|хорошо|здорово|приятно|ни|видно|и"#
        + #"|я (?:уже |это )?(?:говорил[аи]?|понимаю|думал[аи]?|обещал[аи]?|писал[аи]?|сказал[аи]?)"#
        + #"|мне кажется|мы (?:знаем|договорились|видим))|что (?:касается|ж|и|за прекрасн\w*)"#
        + #"|\p{L}+[-‑](?:то|нибудь|либо)|(?:какая|какой|какое|какие) (?:прекрасн|хорош|замечательн|красив)\w*"#
        + #"|(?:вряд|едва|мало|то|чуть|навряд|не знаю|не уверен[аы]?|я|мы|интересно|проверь(?:те)?|узна[йю]"#
        + #"|знаю|если|вопрос|думаю|посмотри(?:те)?)|(?:кто|что|где|когда|куда|какой|сколько) (?:бы ни|ни)"#
        + #"|(?:ты можешь|вы можете) (?:просто|сам[аи]?|не|лишь|теперь))\b"#
    )
    private static let particle = expression(#"^(?:[\p{L}\d-]+\s+){1,3}ли,?\s+\S"#)
    // A model sometimes joins two utterances ("Я отправил файл, когда будет готов отчёт.").
    // Only split a completed action and a distinct forward-looking question.
    // Verbs of knowledge/speech are deliberately excluded ("Я знаю, когда ...").
    private static let merged = expression(
        #"^\s*(?:(?:я|мы|он|она|они)\h+)?(?:(?:вчера|уже|только\h+что|сегодня)\h+)?"#
        + #"(?:обновил|отправил|открыл|получил|загрузил|добавил|закрыл|проверил|настроил|сделал|поменял|залил|скачал|исправил|закончил|подключил|оплатил|выгрузил|установил|выложил|запустил|создал|посмотрел)[аи]?\b"#
        + #"[^,;:\r\n]{0,130}?(,\h+)((?:а\h+)?(?:когда\h+(?:будет|будут|можно|появится|выйдет|сможем)|во\h+сколько\h+(?:будет|начн[её]тся)|можешь|можете|сможешь|сможете|что\h+дальше|где\h+(?:теперь|можно)|как\h+(?:теперь|мне|нам)|почему\h+(?:он|она|оно|это|они))\b[^,;:\r\n]*)\s*$"#
    )
    private static let tailQuestion = expression(
        #"^(?:а\s+)?(?:это\s+(?:что|зачем|когда|где)|(?:[\p{L}\d-]+\s+){1,5}это\s+(?:что|как))$"#
    )
    private static let comparison = expression(#"^а [\p{L}\d.-]+(?: [\p{L}\d.-]+)? не (?:лучше|проще|быстрее|удобнее|точнее|дешевле)$"#)
    private static let direct = expression(
        #"^(?:почему|зачем|отчего|разве|неужели|насколько|поч[её]м|каков[аоы]?|сможешь|сможете|можешь|можете"#
        + #"|(?:ты|вы) (?:можешь|можете|сможешь|сможете)|(?:ты |вы )?не (?:мог|могла|могли) бы"#
        + #"|что (?:будет|произойд[её]т|случится), если"#
        + #"|как (?:думаешь|думаете|ты думаешь|вы думаете|узнать|проверить|понять|сделать)|можно (?:мне|нам|уточнить|спросить))\b"#
    )
    private static let questionWord = expression(
        #"^(?:(?:в|во|к|ко|на|по|с|со|из|от|до|за|для|у|о|об|про|через|при|без|из-за)\s+)?"#
        + #"(?:как|где|когда|куда|откуда|кто|кого|кому|кем|ком|что|ч[её]м|чего|чему|сколько|скольких|скольким"#
        + #"|како[йем]|какая|какие|какую|каки[мх]|какими|какого|какому|чей|чья|чь[еиёю])\b"#
    )
    private static let auxiliary = #"(?:am|is|are|was|were|do|does|did|can|could|will|would|shall|should|have|has|had|might|may)"#
    private static let english = expression(
        #"^(?:(?:who|what|when|where|why|which|how)(?:['’](?:s|re|d)|\s+"#
        + #"(?:(?:much|many|long|often|far|soon|old|time|day|version)\s+)?(?:"# + auxiliary + #"|happened|works|knows|owns|wants|needs))"#
        + #"|how (?:many|much) [\p{L}\d-]+ "# + auxiliary
        + #"|"# + auxiliary + #"(?:n['’]t)?\s+(?:i|you|we|they|he|she|it|this|that|there|these|those|the|my|your|our|anyone|somebody|chatgpt|youtube|telegram))\b"#
    )

    private static func expression(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }

    private static func matches(_ pattern: NSRegularExpression, _ s: String) -> Bool {
        pattern.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func isQuestion(_ original: String) -> Bool {
        let phrase = original.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let s = intro.stringByReplacingMatches(in: phrase, range: NSRange(phrase.startIndex..., in: phrase), withTemplate: "")
        guard !s.isEmpty, !matches(statement, s) else { return false }
        if matches(tailQuestion, s) || matches(english, s) || matches(particle, s) || matches(direct, s) || matches(comparison, phrase) { return true }
        if s.hasPrefix("можно "), phrase.contains("а можно ") { return true }
        // A clause before a comma is often a condition, e.g. «Когда закончу, позвоню».
        guard !s.contains(","), !s.contains(" — "), !s.contains(": ") else { return false }
        return matches(questionWord, s)
    }

    static func apply(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let source = text as NSString
        let all = NSRange(location: 0, length: source.length)
        let mask = NSMutableString(string: text)
        // Mask UTF-16 units, not Swift Characters. Even emoji keep exactly the same offsets.
        for span in protected.matches(in: text, range: all).reversed() {
            mask.replaceCharacters(in: span.range, with: String(repeating: "¤", count: span.range.length))
        }
        let shadow = mask as String
        let result = NSMutableString(string: text)
        var limit = source.length + 1
        if let spoken = command.firstMatch(in: shadow, range: all) {
            let prefix = mask.substring(to: spoken.range.location)
            if !matches(literal, prefix) {
                let tail = source.substring(from: spoken.range.location)
                let spaces = tail.reversed().prefix(while: \.isWhitespace).reversed()
                result.replaceCharacters(in: spoken.range, with: (prefix.last == "?" ? "" : "?") + String(spaces))
                limit = spoken.range.location
            }
        }
        var start = 0
        var edits = [(NSRange,String)]()
        for mark in ends.matches(in: shadow, range: all) {
            let stop = mark.range.location
            defer { start = NSMaxRange(mark.range) }
            guard stop > start, stop < limit else { continue }
            let end = mask.substring(with: mark.range)
            guard end == "." || end.isEmpty || end == "?" || end.first?.isNewline == true else { continue }
            let range = NSRange(location: start, length: stop - start)
            let raw = mask.substring(with: range)
            let spaces = trailing.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw))?.range.length ?? 0
            let sentence = leading.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "")
            if end != ".", sentence.trimmingCharacters(in: .whitespacesAndNewlines).last == "¤" { continue }
            var split = false
            if let parts = merged.firstMatch(in:raw,range:NSRange(location:0,length:(raw as NSString).length)) {
                let separator = parts.range(at:1)
                let offset = start + separator.location
                let first = source.substring(with:NSRange(location: start + parts.range(at:2).location, length:1))
                edits.append((NSRange(location:offset,length:separator.length + 1), ". " + first.uppercased()))
                split = true
            }
            if end != "?" && (split || isQuestion(sentence)) {
                edits.append((NSRange(location: end == "." ? stop : stop - spaces, length: end == "." ? 1 : 0),"?"))
            }
        }
        for (range,value) in edits.reversed() { result.replaceCharacters(in:range,with:value) }
        return result as String
    }
}
