import Foundation

/// Rozpozná přirozenou češtinu (i angličtinu): „zubař příští úterý v 16“, „koupit mléko zítra“,
/// „připomeň mi zalít kytky v pátek ráno“, „porada 10-11 @Práce !“.
struct QuickAddResult: Equatable {
    enum Kind: String { case event, reminder }

    var title: String
    var kind: Kind
    var start: Date?
    var end: Date?
    var hasTime: Bool
    var priority: Int          // 0 = žádná, 1 = vysoká … (EventKit: 1 vysoká, 5 střední, 9 nízká)
    var listName: String?
    var explicitKind: Bool
}

enum QuickAddParser {

    // MARK: Slovníky (bez diakritiky, malými písmeny)

    private static let weekdays: [(String, Int)] = [ // Calendar weekday: 1 = neděle
        ("pondeli", 2), ("utery", 3), ("streda", 4), ("stredu", 4), ("ctvrtek", 5), ("patek", 6),
        ("sobota", 7), ("sobotu", 7), ("nedele", 1), ("nedeli", 1),
        ("monday", 2), ("tuesday", 3), ("wednesday", 4), ("thursday", 5), ("friday", 6), ("saturday", 7), ("sunday", 1),
        ("mon", 2), ("tue", 3), ("wed", 4), ("thu", 5), ("fri", 6), ("sat", 7), ("sun", 1),
    ]

    private static let months: [(String, Int)] = [
        ("ledna", 1), ("unora", 2), ("brezna", 3), ("dubna", 4), ("kvetna", 5), ("cervence", 7), ("cervna", 6),
        ("srpna", 8), ("zari", 9), ("rijna", 10), ("listopadu", 11), ("prosince", 12),
        ("january", 1), ("february", 2), ("march", 3), ("april", 4), ("may", 5), ("june", 6), ("july", 7),
        ("august", 8), ("september", 9), ("october", 10), ("november", 11), ("december", 12),
        ("jan", 1), ("feb", 2), ("mar", 3), ("apr", 4), ("jun", 6), ("jul", 7), ("aug", 8), ("sep", 9),
        ("sept", 9), ("oct", 10), ("nov", 11), ("dec", 12),
    ]

    private static let numberWords: [String: Int] = [
        "jeden": 1, "jednu": 1, "jedna": 1, "dva": 2, "dve": 2, "tri": 3, "ctyri": 4, "pet": 5, "sest": 6,
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
    ]

    private static let eventNouns: Set<String> = [
        "schuzka", "schuzku", "meeting", "sraz", "porada", "obed", "vecere", "snidane", "zubar", "zubare", "doktor",
        "lekar", "lekare", "koncert", "kino", "divadlo", "trenink", "hovor", "prezentace", "pohovor", "vylet", "let",
        "oslava", "narozeniny", "svatba", "konference", "webinar", "kurz", "lekce", "kadernik", "kadernice",
        "dentist", "doctor", "lunch", "dinner", "breakfast", "sync", "standup", "interview", "appointment",
        "party", "flight", "concert", "class", "workshop", "date", "coffee", "kava", "kafe",
    ]

    private static let taskVerbs: Set<String> = [
        "buy", "email", "send", "pay", "pick", "get", "finish", "write", "check", "book", "order", "water",
        "clean", "cancel", "renew", "submit", "review", "fix", "read", "print", "return", "prepare", "ask", "text", "call", "phone", "ring",
    ]

    private static let notInfinitives: Set<String> = ["koncert", "let", "start", "test", "sport", "vylet", "banket", "kurt"]

    // MARK: Parsování

    static func parse(_ input: String, now: Date = Date(), calendar cal: Calendar = .current) -> QuickAddResult {
        var text = Text(input)

        var kind: QuickAddResult.Kind?
        var priority = 0
        var listName: String?
        var durationMinutes: Int?
        var day: Date?               // začátek dne
        var hour: Int?, minute = 0
        var endHour: Int?, endMinute = 0
        var meridiem: String?
        var timeOfDay: String?
        var exact: Date?

        // Spouštěč připomínky
        if let m = text.match(#"^\s*(pripomen(te)? mi,?( ze)?( abych)?|pripomenout|nezapomen(te|out)?( na)?|remind me( to)?|todo:?|ukol:?)\s+"#) {
            kind = .reminder; text.consume(m.range)
        }
        // Událost výslovně
        if let m = text.match(#"^\s*(udalost|event):?\s+"#) { kind = .event; text.consume(m.range) }

        // Priorita: ! !! !!!
        if let m = text.match(#"(^|\s)(!{1,3})(?=\s|$)"#) {
            priority = [1: 5, 2: 1, 3: 1][m.group(2)!.count] ?? 1
            text.consume(m.range(2)!)
        }
        // Seznam / kalendář: @Práce
        if let m = text.match(#"(?:^|\s)@(\S+)"#) {
            listName = text.original(m.range(1)!)
            text.consume(m.range)
        }
        // Délka: na 2 hodiny / na hodinu / for 30 minutes / na pul hodiny
        if let m = text.match(#"\b(?:na|for)\s+(pul hodiny|half an hour|hodinu|an hour|(\d+(?:[.,]\d+)?|\w+)\s*(h|hod|hodin[uy]?|hours?|min|minut[uy]?|minutes?))\b"#) {
            let whole = m.group(1)!
            if whole.hasPrefix("pul") || whole.hasPrefix("half") { durationMinutes = 30 }
            else if whole == "hodinu" || whole == "an hour" { durationMinutes = 60 }
            else if let n = number(m.group(2)!) {
                durationMinutes = m.group(3)!.hasPrefix("m") ? Int(n) : Int(n * 60)
            }
            if durationMinutes != nil { text.consume(m.range) }
        }
        // Rozsah času: od 16 do 17 / v 10-11 / 9:30–10:15
        if let m = text.match(#"\b(?:(?:od|v|ve|from|at)\s+)(\d{1,2})(?:[:.](\d{2}))?\s*(?:-|–|do|az|to)\s*(\d{1,2})(?:[:.](\d{2}))?\b(?:\s*(?:h|hod|hodin)\b)?"#)
            ?? text.match(#"\b(\d{1,2})[:.](\d{2})\s*(?:-|–|do|az|to)\s*(\d{1,2})[:.](\d{2})\b"#)
            ?? text.match(#"(?:^|\s)([6-9]|1\d|2[0-3])()\s*(?:-|–)\s*([7-9]|1\d|2[0-3])()\b(?!\s*\.)"#) {
            hour = Int(m.group(1)!); minute = Int(m.group(2) ?? "0") ?? 0
            endHour = Int(m.group(3)!); endMinute = Int(m.group(4) ?? "0") ?? 0
            text.consume(m.range)
        }
        // Datum číslem: 15. 11. / 15.11.2026 / 15/11
        if let m = text.match(#"\b(\d{1,2})\.\s?(\d{1,2})\.(?:\s?(\d{4}))?"#) ?? text.match(#"\b(\d{1,2})/(\d{1,2})(?:/(\d{4}))?\b"#) {
            day = makeDate(day: Int(m.group(1)!)!, month: Int(m.group(2)!)!, year: m.group(3).flatMap { Int($0) }, now: now, cal: cal)
            if day != nil { text.consume(m.range) }
        }
        // Datum s měsícem slovem: 15. listopadu / 15 november / november 15th
        if day == nil {
            let monthAlt = months.map(\.0).joined(separator: "|")
            if let m = text.match(#"\b(\d{1,2})\.?\s+("# + monthAlt + #")\b(?:\s+(\d{4}))?"#) {
                let mo = months.first { $0.0 == m.group(2)! }!.1
                day = makeDate(day: Int(m.group(1)!)!, month: mo, year: m.group(3).flatMap { Int($0) }, now: now, cal: cal)
                if day != nil { text.consume(m.range) }
            } else if let m = text.match(#"\b("# + monthAlt + #")\s+(\d{1,2})(?:st|nd|rd|th)?\b(?:,?\s+(\d{4}))?"#) {
                let mo = months.first { $0.0 == m.group(1)! }!.1
                day = makeDate(day: Int(m.group(2)!)!, month: mo, year: m.group(3).flatMap { Int($0) }, now: now, cal: cal)
                if day != nil { text.consume(m.range) }
            }
        }
        // Pracovní dny: za 5 pracovních dní / in 3 business days
        if let m = text.match(#"\b(?:za|in)\s+(\d+|jeden|jednu|jedna|dva|dve|tri|ctyri|pet|sest|a|one|two|three|four|five)\s+(?:pracovni(?:ch|ho)?|prac\.?|business|working|work)\s*(?:dn[iuy]|den|days?)\b"#) {
            let n = Int(m.group(1)!) ?? numberWords[m.group(1)!] ?? 1
            day = CzechCalendar.adding(workdays: n, to: now, calendar: cal)
            text.consume(m.range)
        }
        // Relativně: za 3 dny / za hodinu / za 30 minut / in 2 weeks
        if let m = text.match(#"\b(?:za|in)\s+(?:(\d+|jeden|jednu|jedna|dva|dve|tri|ctyri|pet|sest|a|an|one|two|three|four|five)\s+)?(minut[uy]?|min|minutes?|hodin[uy]?|hod|hours?|dn[iy]|den|days?|tydn[uy]?|tyden|weeks?|mesic[eu]?|mesicu|months?)\b"#) {
            let n = m.group(1).map { Int($0) ?? numberWords[$0] ?? 1 } ?? 1
            let unit = m.group(2)!
            if unit.hasPrefix("min") { exact = cal.date(byAdding: .minute, value: n, to: now) }
            else if unit.hasPrefix("hod") || unit.hasPrefix("hour") { exact = cal.date(byAdding: .hour, value: n, to: now) }
            else if unit.hasPrefix("d") { day = cal.date(byAdding: .day, value: n, to: cal.startOfDay(for: now)) }
            else if unit.hasPrefix("t") || unit.hasPrefix("w") { day = cal.date(byAdding: .day, value: 7 * n, to: cal.startOfDay(for: now)) }
            else { day = cal.date(byAdding: .month, value: n, to: cal.startOfDay(for: now)) }
            text.consume(m.range)
        }
        // Dnes večer / tonight
        if let m = text.match(#"\b(dnes vecer|dneska vecer|tonight)\b"#) {
            day = cal.startOfDay(for: now); timeOfDay = "vecer"; text.consume(m.range)
        }
        if let m = text.match(#"\b(dnes|dneska|today)\b"#) { day = cal.startOfDay(for: now); text.consume(m.range) }
        if let m = text.match(#"\b(pozitri|day after tomorrow)\b"#) {
            day = cal.date(byAdding: .day, value: 2, to: cal.startOfDay(for: now)); text.consume(m.range)
        }
        if let m = text.match(#"\b(zitra|zejtra|tomorrow)\b"#) {
            day = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)); text.consume(m.range)
        }
        if let m = text.match(#"\b(pristi tyden|next week)\b"#) {
            day = nextWeekday(2, from: now, cal: cal, forceNextWeek: true); text.consume(m.range)
        }
        if let m = text.match(#"\b(o vikendu|na vikend|this weekend|on the weekend)\b"#) {
            let wd = cal.component(.weekday, from: now)
            day = (wd == 7 || wd == 1) ? cal.startOfDay(for: now) : nextWeekday(7, from: now, cal: cal, forceNextWeek: false)
            text.consume(m.range)
        }
        // Den v týdnu: v pátek / příští úterý / next tuesday
        let wdAlt = weekdays.map(\.0).joined(separator: "|")
        if let m = text.match(#"\b(?:(pristi|pristi tyden v|next|tento|tenhle|tuto|this|v|ve|on)\s+)?("# + wdAlt + #")\b"#) {
            let wd = weekdays.first { $0.0 == m.group(2)! }!.1
            let modifier = m.group(1) ?? ""
            day = nextWeekday(wd, from: now, cal: cal, forceNextWeek: modifier.hasPrefix("pristi") || modifier == "next")
            text.consume(m.range)
        }
        // Čas: 16:30 / 4pm / v 16 / ve 4 odpoledne
        if hour == nil {
            if let m = text.match(#"\b(?:(?:v|ve|at|o|kolem|around)\s+)?(\d{1,2})[:.](\d{2})\s*(am|pm)?\b"#) {
                hour = Int(m.group(1)!); minute = Int(m.group(2)!)!; meridiem = m.group(3); text.consume(m.range)
            } else if let m = text.match(#"\b(?:(?:v|ve|at|o|kolem|around)\s+)?(\d{1,2})\s*(am|pm)\b"#) {
                hour = Int(m.group(1)!); meridiem = m.group(2); text.consume(m.range)
            } else if let m = text.match(#"\b(?:v|ve|at|o|kolem|around)\s+(\d{1,2})(?:\s*(?:h|hod|hodin)\b)?(?!\s*(?:\.|dn|den|tyd|min|lid|kus|ks))"#) {
                hour = Int(m.group(1)!); text.consume(m.range)
            } else if let m = text.match(#"\b(\d{1,2})\s*(?:h|hod|hodin)\b"#) {
                hour = Int(m.group(1)!); text.consume(m.range)
            }
        }
        // Část dne
        if let m = text.match(#"\b(rano|dopoledne|(?:v |o )?poledne|odpoledne|vecer|v noci|o pulnoci|morning|afternoon|evening|night|noon|midnight|in the morning|in the evening)\b"#) {
            timeOfDay = timeOfDay ?? m.group(1)!.replacingOccurrences(of: "in the ", with: "")
            text.consume(m.range)
        }

        // MARK: Sestavení výsledku
        var start: Date?
        var hasTime = false

        if let e = exact {
            start = e; hasTime = true
        } else {
            if var h = hour, h <= 24, minute < 60 {
                h = adjust(hour: h, meridiem: meridiem, timeOfDay: timeOfDay)
                if var eh = endHour {
                    eh = adjust(hour: eh, meridiem: meridiem, timeOfDay: timeOfDay)
                    if eh < h && eh + 12 <= 23 { eh += 12 }
                    endHour = eh
                }
                hour = h
                hasTime = true
            } else if let tod = timeOfDay {
                hour = defaultHour(for: tod); hasTime = true
            }
            if hasTime, let h = hour {
                let base = day ?? cal.startOfDay(for: now)
                var s = cal.date(bySettingHour: h % 24, minute: minute, second: 0, of: base)!
                if day == nil && s <= now { s = cal.date(byAdding: .day, value: 1, to: s)! }
                start = s
            } else {
                start = day
            }
        }

        var end: Date?
        if let s = start, hasTime {
            if let eh = endHour {
                end = cal.date(bySettingHour: eh % 24, minute: endMinute, second: 0, of: s)
                if let e = end, e <= s { end = cal.date(byAdding: .day, value: 1, to: e) }
            } else {
                end = cal.date(byAdding: .minute, value: durationMinutes ?? 60, to: s)
            }
        }

        let title = text.remainingTitle()
        let words = fold(title).split(whereSeparator: { !$0.isLetter }).map(String.init)
        let isEventNoun = words.contains { eventNouns.contains($0) }
        let first = words.first ?? ""
        let looksLikeTask = taskVerbs.contains(first)
            || (first.count >= 4 && (first.hasSuffix("t") || first.hasSuffix("ct")) && !notInfinitives.contains(first) && !isEventNoun)

        let explicit = kind != nil
        let resolvedKind: QuickAddResult.Kind = kind
            ?? ((exact != nil && !isEventNoun) ? .reminder : nil)
            ?? ((isEventNoun && start != nil) || (hasTime && !looksLikeTask) || endHour != nil || durationMinutes != nil ? .event : .reminder)

        return QuickAddResult(title: title.isEmpty ? input.trimmingCharacters(in: .whitespaces) : title,
                              kind: resolvedKind, start: start, end: resolvedKind == .event ? end : nil,
                              hasTime: hasTime, priority: priority, listName: listName, explicitKind: explicit)
    }

    // MARK: Pomocné funkce

    private static func adjust(hour h: Int, meridiem: String?, timeOfDay: String?) -> Int {
        if meridiem == "pm" { return h < 12 ? h + 12 : h }
        if meridiem == "am" { return h == 12 ? 0 : h }
        switch timeOfDay {
        case "odpoledne", "afternoon", "vecer", "evening", "v noci", "night":
            return h < 12 ? h + 12 : h
        case "rano", "dopoledne", "morning":
            return h
        default:
            return (1...7).contains(h) ? h + 12 : h // „v 4“ ≈ 16:00
        }
    }

    private static func defaultHour(for tod: String) -> Int {
        switch tod {
        case "rano", "morning": return 8
        case "dopoledne": return 10
        case "poledne", "v poledne", "o poledne", "noon": return 12
        case "odpoledne", "afternoon": return 15
        case "vecer", "evening": return 19
        case "v noci", "night": return 22
        case "o pulnoci", "midnight": return 0
        default: return 9
        }
    }

    private static func number(_ s: String) -> Double? {
        Double(s.replacingOccurrences(of: ",", with: ".")) ?? numberWords[s].map(Double.init)
    }

    private static func makeDate(day: Int, month: Int, year: Int?, now: Date, cal: Calendar) -> Date? {
        guard (1...31).contains(day), (1...12).contains(month) else { return nil }
        let y = year ?? cal.component(.year, from: now)
        guard var d = cal.date(from: DateComponents(year: y, month: month, day: day)) else { return nil }
        if year == nil && d < cal.startOfDay(for: now) { d = cal.date(byAdding: .year, value: 1, to: d)! }
        return d
    }

    /// Nejbližší daný den v týdnu (bez dneška). `forceNextWeek` = „příští“: posune do dalšího týdne.
    private static func nextWeekday(_ wd: Int, from now: Date, cal: Calendar, forceNextWeek: Bool) -> Date {
        var c = Calendar(identifier: .iso8601); c.timeZone = cal.timeZone
        let today = c.startOfDay(for: now)
        let todayWd = c.component(.weekday, from: today)
        var diff = (wd - todayWd + 7) % 7
        if diff == 0 { diff = 7 }
        var d = c.date(byAdding: .day, value: diff, to: today)!
        if forceNextWeek && c.component(.weekOfYear, from: d) == c.component(.weekOfYear, from: today) {
            d = c.date(byAdding: .day, value: 7, to: d)!
        }
        return d
    }

    static func fold(_ s: String) -> String {
        String(s.map { ch -> Character in
            let f = String(ch).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "cs_CZ"))
            return f.count == 1 ? f.first! : ch
        })
    }

    // MARK: Text s „vyškrtáváním“ rozpoznaných částí

    struct Match {
        let result: Regex<AnyRegexOutput>.Match
        let folded: String
        var range: Range<String.Index> { result.range }
        func range(_ i: Int) -> Range<String.Index>? { result.output[i].range }
        func group(_ i: Int) -> String? { result.output[i].substring.map(String.init) }
    }

    private struct Text {
        var original: [Character]
        var folded: String

        init(_ s: String) {
            original = Array(s)
            folded = QuickAddParser.fold(s)
        }

        func match(_ pattern: String) -> Match? {
            guard let re = try? Regex(pattern), let m = try? re.firstMatch(in: folded) else { return nil }
            return Match(result: m, folded: folded)
        }

        private func offsets(_ r: Range<String.Index>) -> Range<Int> {
            folded.distance(from: folded.startIndex, to: r.lowerBound)..<folded.distance(from: folded.startIndex, to: r.upperBound)
        }

        func original(_ r: Range<String.Index>) -> String { String(original[offsets(r)]) }

        mutating func consume(_ r: Range<String.Index>) {
            let o = offsets(r)
            for i in o { original[i] = " " }
            var f = Array(folded)
            for i in o { f[i] = " " }
            folded = String(f)
        }

        func remainingTitle() -> String {
            var words = String(original).split(separator: " ").map(String.init)
            let dangling: Set<String> = ["v", "ve", "na", "o", "at", "on", "in", "od", "do", "a", "and", "s", "se", ",", "-", "–"]
            while let w = words.last, dangling.contains(QuickAddParser.fold(w)) { words.removeLast() }
            while let w = words.first, dangling.contains(QuickAddParser.fold(w)) && words.count > 1 { words.removeFirst() }
            var t = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,.-–"))
            if let f = t.first { t.replaceSubrange(t.startIndex...t.startIndex, with: String(f).uppercased()) }
            return t
        }
    }
}
