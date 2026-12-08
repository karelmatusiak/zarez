import Foundation

/// Český kalendář: jmeniny a státní svátky.
enum CzechCalendar {

    // Jmeniny podle občanského kalendáře, index = den v měsíci - 1.
    private static let nameDays: [[String]] = [
        // Leden
        ["", "Karina", "Radmila", "Diana", "Dalimil", "Kašpar, Melichar, Baltazar", "Vilma", "Čestmír", "Vladan", "Břetislav",
         "Bohdana", "Pravoslav", "Edita", "Radovan", "Alice", "Ctirad", "Drahoslav", "Vladislav", "Doubravka", "Ilona",
         "Běla", "Slavomír", "Zdeněk", "Milena", "Miloš", "Zora", "Ingrid", "Otýlie", "Zdislava", "Robin", "Marika"],
        // Únor
        ["Hynek", "Nela", "Blažej", "Jarmila", "Dobromila", "Vanda", "Veronika", "Milada", "Apolena", "Mojmír",
         "Božena", "Slavěna", "Věnceslav", "Valentýn", "Jiřina", "Ljuba", "Miloslava", "Gizela", "Patrik", "Oldřich",
         "Lenka", "Petr", "Svatopluk", "Matěj", "Liliana", "Dorota", "Alexandr", "Lumír", "Horymír"],
        // Březen
        ["Bedřich", "Anežka", "Kamil", "Stela", "Kazimír", "Miroslav", "Tomáš", "Gabriela", "Františka", "Viktorie",
         "Anděla", "Řehoř", "Růžena", "Rút, Matylda", "Ida", "Elena, Herbert", "Vlastimil", "Eduard", "Josef", "Světlana",
         "Radek", "Leona", "Ivona", "Gabriel", "Marián", "Emanuel", "Dita", "Soňa", "Taťána", "Arnošt", "Kvido"],
        // Duben
        ["Hugo", "Erika", "Richard", "Ivana", "Miroslava", "Vendula", "Heřman, Hermína", "Ema", "Dušan", "Darja",
         "Izabela", "Julius", "Aleš", "Vincenc", "Anastázie", "Irena", "Rudolf", "Valérie", "Rostislav", "Marcela",
         "Alexandra", "Evženie", "Vojtěch", "Jiří", "Marek", "Oto", "Jaroslav", "Vlastislav", "Robert", "Blahoslav"],
        // Květen
        ["", "Zikmund", "Alexej", "Květoslav", "Klaudie", "Radoslav", "Stanislav", "", "Ctibor", "Blažena",
         "Svatava", "Pankrác", "Servác", "Bonifác", "Žofie", "Přemysl", "Aneta", "Nataša", "Ivo", "Zbyšek",
         "Monika", "Emil", "Vladimír", "Jana", "Viola", "Filip", "Valdemar", "Vilém", "Maxmilián", "Ferdinand", "Kamila"],
        // Červen
        ["Laura", "Jarmil", "Tamara", "Dalibor", "Dobroslav", "Norbert", "Iveta, Slavoj", "Medard", "Stanislava", "Gita",
         "Bruno", "Antonie", "Antonín", "Roland", "Vít", "Zbyněk", "Adolf", "Milan", "Leoš", "Květa",
         "Alois", "Pavla", "Zdeňka", "Jan", "Ivan", "Adriana", "Ladislav", "Lubomír", "Petr, Pavel", "Šárka"],
        // Červenec
        ["Jaroslava", "Patricie", "Radomír", "Prokop", "Cyril, Metoděj", "", "Bohuslava", "Nora", "Drahoslava", "Libuše, Amálie",
         "Olga", "Bořek", "Markéta", "Karolína", "Jindřich", "Luboš", "Martina", "Drahomíra", "Čeněk", "Ilja",
         "Vítězslav", "Magdaléna", "Libor", "Kristýna", "Jakub", "Anna", "Věroslav", "Viktor", "Marta", "Bořivoj", "Ignác"],
        // Srpen
        ["Oskar", "Gustav", "Miluše", "Dominik", "Kristián", "Oldřiška", "Lada", "Soběslav", "Roman", "Vavřinec",
         "Zuzana", "Klára", "Alena", "Alan", "Hana", "Jáchym", "Petra", "Helena", "Ludvík", "Bernard",
         "Johana", "Bohuslav", "Sandra", "Bartoloměj", "Radim", "Luděk", "Otakar", "Augustýn", "Evelína", "Vladěna", "Pavlína"],
        // Září
        ["Linda, Samuel", "Adéla", "Bronislav", "Jindřiška", "Boris", "Boleslav", "Regína", "Mariana", "Daniela", "Irma",
         "Denisa", "Marie", "Lubor", "Radka", "Jolana", "Ludmila", "Naděžda", "Kryštof", "Zita", "Oleg",
         "Matouš", "Darina", "Berta", "Jaromír", "Zlata", "Andrea", "Jonáš", "Václav", "Michal", "Jeroným"],
        // Říjen
        ["Igor", "Olivie, Oliver", "Bohumil", "František", "Eliška", "Hanuš", "Justýna", "Věra", "Štefan, Sára", "Marina",
         "Andrej", "Marcel", "Renáta", "Agáta", "Tereza", "Havel", "Hedvika", "Lukáš", "Michaela", "Vendelín",
         "Brigita", "Sabina", "Teodor", "Nina", "Beáta", "Erik", "Šarlota, Zoe", "", "Silvie", "Tadeáš", "Štěpánka"],
        // Listopad
        ["Felix", "", "Hubert", "Karel", "Miriam", "Liběna", "Saskie", "Bohumír", "Bohdan", "Evžen",
         "Martin", "Benedikt", "Tibor", "Sáva", "Leopold", "Otmar", "Mahulena", "Romana", "Alžběta", "Nikola",
         "Albert", "Cecílie", "Klement", "Emílie", "Kateřina", "Artur", "Xenie", "René", "Zina", "Ondřej"],
        // Prosinec
        ["Iva", "Blanka", "Svatoslav", "Barbora", "Jitka", "Mikuláš", "Ambrož, Benjamín", "Květoslava", "Vratislav", "Julie",
         "Dana", "Simona", "Lucie", "Lýdie", "Radana, Radan", "Albína", "Daniel", "Miloslav", "Ester", "Dagmar",
         "Natálie", "Šimon", "Vlasta", "Adam, Eva", "", "Štěpán", "Žaneta", "Bohumila", "Judita", "David", "Silvestr"],
    ]

    struct Holiday {
        let date: Date
        let cs: String
        let en: String
    }

    static func nameDay(for date: Date, calendar: Calendar = .current) -> String? {
        let c = calendar.dateComponents([.month, .day], from: date)
        guard let m = c.month, let d = c.day, nameDays.indices.contains(m - 1),
              nameDays[m - 1].indices.contains(d - 1) else { return nil }
        let name = nameDays[m - 1][d - 1]
        return name.isEmpty ? nil : name
    }

    /// Velikonoční neděle (anonymní gregoriánský algoritmus).
    static func easterSunday(year: Int, calendar: Calendar = .current) -> Date? {
        let a = year % 19, b = year / 100, c = year % 100
        let d = b / 4, e = b % 4, f = (b + 8) / 25, g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4, k = c % 4
        let l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let month = (h + l - 7 * m + 114) / 31
        let day = ((h + l - 7 * m + 114) % 31) + 1
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    static func holidays(year: Int, calendar: Calendar = .current) -> [Holiday] {
        func d(_ m: Int, _ day: Int) -> Date { calendar.date(from: DateComponents(year: year, month: m, day: day))! }
        var list: [Holiday] = [
            Holiday(date: d(1, 1), cs: "Nový rok", en: "New Year's Day"),
            Holiday(date: d(5, 1), cs: "Svátek práce", en: "Labour Day"),
            Holiday(date: d(5, 8), cs: "Den vítězství", en: "Victory Day"),
            Holiday(date: d(7, 5), cs: "Cyril a Metoděj", en: "Saints Cyril & Methodius"),
            Holiday(date: d(7, 6), cs: "Upálení mistra Jana Husa", en: "Jan Hus Day"),
            Holiday(date: d(9, 28), cs: "Den české státnosti", en: "Czech Statehood Day"),
            Holiday(date: d(10, 28), cs: "Vznik Československa", en: "Independent Czechoslovak State Day"),
            Holiday(date: d(11, 17), cs: "Den boje za svobodu a demokracii", en: "Struggle for Freedom and Democracy Day"),
            Holiday(date: d(12, 24), cs: "Štědrý den", en: "Christmas Eve"),
            Holiday(date: d(12, 25), cs: "1. svátek vánoční", en: "Christmas Day"),
            Holiday(date: d(12, 26), cs: "2. svátek vánoční", en: "St. Stephen's Day"),
        ]
        if let easter = easterSunday(year: year, calendar: calendar) {
            if let friday = calendar.date(byAdding: .day, value: -2, to: easter) {
                list.append(Holiday(date: friday, cs: "Velký pátek", en: "Good Friday"))
            }
            if let monday = calendar.date(byAdding: .day, value: 1, to: easter) {
                list.append(Holiday(date: monday, cs: "Velikonoční pondělí", en: "Easter Monday"))
            }
        }
        return list.sorted { $0.date < $1.date }
    }

    static func holiday(on date: Date, calendar: Calendar = .current) -> Holiday? {
        let year = calendar.component(.year, from: date)
        return holidays(year: year, calendar: calendar).first { calendar.isDate($0.date, inSameDayAs: date) }
    }

    // MARK: Pracovní dny (bez víkendů a státních svátků)

    static func isWorkday(_ date: Date, calendar: Calendar = .current) -> Bool {
        let wd = calendar.component(.weekday, from: date)
        return wd != 1 && wd != 7 && holiday(on: date, calendar: calendar) == nil
    }

    /// Počet pracovních dní od zítřka do `date` včetně.
    static func workdays(until date: Date, from now: Date = Date(), calendar: Calendar = .current) -> Int {
        var d = calendar.startOfDay(for: now)
        let end = calendar.startOfDay(for: date)
        var n = 0
        while d < end {
            d = calendar.date(byAdding: .day, value: 1, to: d)!
            if isWorkday(d, calendar: calendar) { n += 1 }
            if n > 400 { break }
        }
        return n
    }

    /// Přičte n pracovních dní.
    static func adding(workdays n: Int, to date: Date, calendar: Calendar = .current) -> Date {
        var d = calendar.startOfDay(for: date)
        var left = n
        while left > 0 {
            d = calendar.date(byAdding: .day, value: 1, to: d)!
            if isWorkday(d, calendar: calendar) { left -= 1 }
        }
        return d
    }

    /// Česká plurálová forma: 1 den, 2–4 dny, 5+ dní.
    static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        n == 1 ? one : (2...4).contains(n) ? few : many
    }

    /// Nejbližší svátek po daném dni (bez dneška).
    static func nextHoliday(after date: Date, calendar: Calendar = .current) -> Holiday? {
        let start = calendar.startOfDay(for: date)
        let year = calendar.component(.year, from: date)
        return (holidays(year: year, calendar: calendar) + holidays(year: year + 1, calendar: calendar))
            .first { $0.date > start }
    }
}
