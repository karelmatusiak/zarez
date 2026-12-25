# Zářez 🇨🇿 / 🇬🇧

Dvojjazyčná (čeština + angličtina) aplikace pro macOS, která z výřezu (notch) v displeji MacBooku dělá užitečný ovládací panel. Inspirovaná projektem [Boring Notch](https://github.com/TheBoredTeam/boring.notch), napsaná od nuly ve SwiftUI.

*A bilingual (Czech + English) macOS app that turns the MacBook notch into a useful control panel. Inspired by Boring Notch, written from scratch in SwiftUI.*

## Funkce

| Funkce | Popis |
|---|---|
| Animovaný výřez | Najetím myší se výřez plynule rozbalí, po odjetí se zavře. Na Macu bez výřezu se zobrazí černá „pilulka“ uprostřed lišty (stále, nebo jen při aktivitě). |
| Volba displeje | S výřezem (jinak hlavní), vždy hlavní, nebo ten, kde je právě myš. |
| Živá aktivita | Zavřený výřez ukazuje, co se právě děje: obal alba a ekvalizér, zbývající čas časovače, odpočet schůzky a odchodu na spoj, stav agentů, mikrofon a kameru, běžící měření času. Jde vypnout – pak zůstanou jen žádosti agentů a krátká upozornění. |
| Přehrávač | Hudba (Apple Music) a Spotify: obal, název, posuvník, předchozí / play / další. |
| Kalendář | Den, datum, čas a k tomu **české jmeniny**, **státní svátky** (včetně Velikonoc) a počet dní do nejbližšího volna. |
| Svátky a narozeniny | Volitelně z Kontaktů: kdo má dnes nebo v příštím týdnu svátek či narozeniny. Kontakty neopouštějí Mac. |
| Počasí | Aktuální stav a výhled pro tvoje místo, k tomu **výstrahy ČHMÚ** pro tvou oblast. Podle počasí se obléká i Zářek. |
| Odjezdy | MHD, autobusy a vlaky z libovolné zastávky v ČR (jízdní řády CIS JŘ přes [Transitous](https://transitous.org), bez registrace; pro PID volitelně Golemio s vlastním bezplatným klíčem), se zpožděním, kde ho dopravci poskytují. |
| Kdy vyrazit | Odpočet do odchodu na zastávku podle toho, jak dlouho na ni jdeš; minutu předem se výřez otevře a pípne. |
| Police | Soubory přetažené na výřez se uloží na polici, odkud je jde zase vytáhnout. Je tu i AirDrop, Zobrazit ve Finderu a Kopírovat cestu. Volitelně na ni samo naskočí, co stáhneš do **Stažených souborů** (jen soubory opravdu stažené z internetu – pozná je podle značky karantény; rozpracovaná stažení přeskočí, z police po dni zase zmizí). |
| Poznámka | Rychlý zápisník přímo ve výřezu, který se automaticky ukládá. |
| Úkoly a kalendář | Připomínky a události z Applu (iCloud): po termínu / dnes / 7 dní, odškrtnutí s konfetami, tlačítko „Připojit“ u Meet/Teams/Zoom, odpočet schůzky v zavřeném výřezu. |
| Rychlé přidání česky | „zubař příští úterý v 16“, „koupit mléko zítra“, „porada 10-11 @Práce !!“, „připomeň mi zalít kytky v pátek ráno“. Rozumí i angličtině. Ladění: `.build/debug/Zarez --parse "…"` |
| Schránka | 500 posledních položek + připnuté, hesla se neukládají, vyloučené aplikace, „Kopírovat společně“ (⌘-klik), kliknutím rovnou vloží (⌥⌘V otevře schránku). |
| Časovač (pomodoro) | Soustředění a přestávky s výběrem úkolu a grafem za týden. Po skončení fáze se výřez sám otevře a zahraje zvuk; volitelně spouští zkratky (např. režim Soustředění). |
| Čas na projektech | Start/stop měření v záložce Časovač nebo v paletě („čas zarez“), v zavřeném výřezu běží čas. Souhrn za týden / měsíc (tvůj čas + čas agentů v projektu) jde zkopírovat do tabulky nebo uložit jako CSV – podklad pro fakturu. Když 15 minut nejsi u Macu, měření se zastaví k okamžiku odchodu (během hovoru s mikrofonem nebo kamerou ne). Po pádu nebo vypnutí Macu se čas dopočítá jen k poslední známé minutě. |
| Mikrofon a kamera | Když aplikace používá mikrofon nebo kameru, zavřený výřez ukáže kterou (macOS 14.2+ i jménem aplikace). ⌃⌥⌘M mikrofon ztlumí / zapne, jde to i tlačítkem v hlavičce výřezu. Nic se nenahrává. |
| Elektřina | Volitelně spotové ceny z denního trhu OTE přepočtené kurzem ČNB na Kč/kWh: nejlevnější blok (1–4 h) dnes a zítra, cena teď a připomínka, když nejlevnější blok začíná. Bez distribuce, poplatků a DPH. |
| Zásilky | Číslo zásilky vložené do palety nebo nastavení: Zásilkovna a Česká pošta se kontrolují samy (jednou za 30 min) a Zářez se ozve, až je zásilka k vyzvednutí, veze se nebo je doručená. PPL veřejné rozhraní nemá, u ní jen otevře stránku zásilky. Číslo se posílá jen přepravci. |
| Paleta ⌥⌘K | Přidat, najít (úkoly, schránka), spustit časovač, hudbu, přepnout jazyk, **spustit Claude Code v nedávném projektu** (nové okno Terminálu, nebo iTermu), **převést měnu podle kurzu ČNB** („250 eur“, „€99“, „1000 kč na usd“; Enter zkopíruje výsledek), sledovat zásilku (vložit číslo), ceny elektřiny („proud“), měřit čas („čas projekt“)… |
| Upozornění | Animace po připojení nabíječky, varování při 20 % baterie, baterie AirPods (L / R / pouzdro) po připojení. |
| Ekvalizér podle hudby | Volitelně skáče podle skutečného zvuku z Hudby / Spotify (macOS 14.2+, Core Audio process tap). |
| Limity agentů | Volitelná patička s limity Claude Code a Codex (5 h / týden) a **odhadem, kdy při současném tempu dojdou**; když to hrozí do půl hodiny, Zářez se ozve. |
| Záložky | Přepínání najetím myší, pořadí a viditelnost v Nastavení. |
| Jazyk | Čeština / English / podle systému. Přepíná se **za běhu**, bez restartu. |
| Aktualizace | Jednou denně kontrola nové verze. Nainstaluje se jedním klikem, nebo sama, když nejsi u Macu a agenti nic nedělají. Nová verze se nainstaluje, jen když je podepsaná stejným vývojářem (Developer ID) a sedí s kontrolním součtem v `update.json`. |

## Agenti ve výřezu

Volitelně (Nastavení → Agenti a limity → Agenti ve výřezu) Zářez sleduje Claude Code, Codex, Cursor a agenta v aplikaci Gemini (Antigravity): ukazuje, na čem agent pracuje, nabízí **Povolit / Vždy povolit / Zamítnout** přímo ve výřezu, oznámí dokončení a ukáže zaplnění kontextu. Tlačítkem 💬 otevřeš konverzaci relace a můžeš agentovi **odpovědět přímo z výřezu** (vložením do terminálu, nebo na pozadí přes `claude --resume` / `codex exec resume`). Zapnutí přidá háčky do `~/.claude/settings.json` (a `~/.codex/hooks.json`, `~/.cursor/hooks.json`, `~/.gemini/config/hooks.json`), které posílají události jen na `127.0.0.1:7841`. Každý háček se serveru prokazuje tajným klíčem z tohohle Macu, takže mu jiný místní program události nepodstrčí ani za tebe nic neschválí. Karta se žádostí ukazuje **celý příkaz** (dlouhý jde posouvat) a tlačítka Povolit se odemknou až chvíli po zobrazení, aby se nedala odkliknout omylem. Po aktualizaci Zářezu je potřeba už běžící relace agentů spustit znovu – do té doby se ptají v terminálu. U Cursoru a Gemini je vidět jen stav agenta (na čem pracuje, kdy se ptá, kdy skončil, co změnil), povolování a odpověď z výřezu zatím ne.

Když se Claude Code zeptá (AskUserQuestion) nebo navrhne plán (ExitPlanMode), odpovíš **přímo ve výřezu**: vybereš možnost (i víc najednou, nebo napíšeš vlastní odpověď), plán schválíš nebo pošleš připomínku. Terminál mezitím čeká nejvýš 5 minut, pak se zeptá sám; tlačítko „V terminálu“ ho pustí hned. U každé relace je vidět, **co agent změnil**: soubory s počtem přidaných a smazaných řádků a po klepnutí celý rozdíl (z dat, která Claude Code a Codex posílají v háčcích; nic se nečte z disku). Každé pondělí přijde **Zářkova týdenní karta**: kolik času agenti pracovali, kolik úkolů dokončili, řádky, příkazy a schválení; celá je v Nastavení → Zářek a jde uložit jako obrázek (bez názvů projektů). Souhrn se ukládá jen v tomhle Macu.

**Upozornění na telefon** (Nastavení → Agenti a limity, přes aplikaci [ntfy](https://ntfy.sh)): když agent čeká aspoň 20 s a ty máš Mac zamčený nebo dvě minuty nesáhneš na myš ani klávesnici, přijde na telefon zpráva jen se jménem agenta a projektu (bez otázky, příkazu i cesty). Téma se vygeneruje náhodně, jde zadat i vlastní server. **Stav GitHubu**: přes nainstalované `gh` (jeho přihlášení, Zářez si žádný token neukládá) ukazuje v záložce Agenti tvoje otevřené pull requesty s výsledkem CI a žádosti o kontrolu; když CI doběhne nebo přibude žádost, ozve se ve výřezu. Neúspěšné CI z GitHub Actions jde u PR jedním klikem spustit znovu (`gh run rerun --failed`). **Nasazení na Cloudflare Pages**: přes nainstalovaný `wrangler` (jeho přihlášení `wrangler login`, Zářez token nečte) ukazuje poslední nasazení každého projektu a ozve se, když selže; složku s wranglerem najde sám v nedávných projektech.

Tato část vychází z open-source projektu [Nosy Notch](https://github.com/ddkbs/nosynotch) od Davida Kubuse (MIT), viz [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Odpovídání na otázky, schvalování plánů, přehled změn a týdenní souhrn inspiroval projekt [Coucou](https://github.com/louis-cfm/coucou) od Louise Raillé (MIT); kód je napsaný nově podle dokumentace háčků Claude Code.

## Zářek

Netopýrek, který bydlí ve výřezu (Nastavení → Zářek). Visí pod otevřeným výřezem a kouká za myší. Když se k zavřenému výřezu blíží ukazatel, vykoukne, a při práci agenta ukazuje jeho stav očima: přemýšlí, píše, čeká na tebe, raduje se z hotové práce, lekne se chyby. Když se nic neděje, usne, s hudbou se pohupuje a s Macem se nabíjí. Hotová práce (úkol agenta, splněná připomínka, pomodoro) ho krmí: dostane energii a zkušenosti a s úrovní si odemyká oblečení. Je to bez výčitek, nikdy nehladoví ani nesmutní. Obléká se podle počasí (deštník, když má pršet, šála v mrazu, brýle na slunci) a svátků (Mikuláš, Vánoce, Silvestr, o Velikonocích pomlázka). Po spuštění zamává, po třech rychlých šťouchnutích se mu zatočí hlava a soubor přetažený na polici „spolkne“. Všechno zůstává jen v tomhle Macu.

Nálady, spánek a krmení vycházejí z Nosy Notch (MIT), kresba Zářka je vlastní.

## Sestavení a spuštění

Potřebuješ Xcode 16 nebo novější a macOS 14 nebo novější.

```bash
./build.sh
open "build.noindex/Zářez.app"
```

Při prvním spuštění se macOS zeptá na povolení ovládat aplikace Hudba / Spotify. Je potřeba pro zobrazení přehrávané skladby.

### Testy

```bash
swift test
```

Testy jsou v `Tests/ZarezTests`. Vše vykreslují mimo obrazovku, neotevírají okna a nesahají na tvoje nastavení, schránku ani mikrofon. Na GitHubu je po každém pushi spouští [automatická kontrola](.github/workflows/ci.yml).

- Bez internetu: testy, které volají skutečné služby (ČNB, OTE, dopravci…), se spustí jen s `ZAREZ_LIVE_TESTS=1`.
- Vykreslené obrazovky se ukládají do dočasné složky, jinam je pošle `ZAREZ_RENDER_DIR=/cesta`.
- Kontroly vydání potřebují `dist/Zarez-<verze>.dmg` (nebo `ZAREZ_TEST_DMG`) a nainstalovaný Zářez. Bez nich se přeskočí. `update.json` webu se kontroluje jen s `ZAREZ_WEB_DOWNLOADS=/cesta/ke/složce`.

## Struktura

Vše je v `Sources/Zarez`:

- `App.swift`: start aplikace, okno nad lištou, ikona v menu, propojení služeb
- `NotchModel.swift`, `NotchViews.swift`, `TabViews.swift`: stav výřezu (myš, tažení souborů) a jeho UI
- `Services.swift`: hudba, baterie, časovač, police · `EventService.swift`: kalendář a připomínky · `ClipboardStore.swift`: schránka
- `Palette.swift`, `QuickAddParser.swift`, `ExchangeRates.swift`: paleta ⌥⌘K, rychlé přidání, kurzy ČNB
- `WeatherService.swift`, `TransitService.swift`, `ElectricityPrices.swift`, `ParcelTracker.swift`: počasí a výstrahy, odjezdy, ceny elektřiny, zásilky
- `DownloadsWatcher.swift`, `MicCameraMonitor.swift`, `ProjectClock.swift`, `AudioSpectrum.swift`: stažené soubory, mikrofon a kamera, měření času, ekvalizér
- `Agents/`: místní server pro háčky (`EventServer`), instalace háčků (`HookInstaller`), relace, schvalování, otázky a plány, konverzace, GitHub, Cloudflare, týdenní souhrn
- `Mascot/`: Zářek – kresba, nálady, krmení, týdenní karta
- `UsageMonitor.swift`: limity Claude Code a Codex · `UpdateChecker.swift`, `UpdateInstaller.swift`: aktualizace
- `CzechCalendar.swift`: jmeniny a státní svátky · `L10n.swift`, `L10nFeatures.swift`: překlady CZ/EN
- `SettingsView.swift`, `SetupWizard.swift`, `WhatsNew.swift`: nastavení, průvodce a novinky verze

## Licence

Zářez je open source pod licencí **MIT**, viz [LICENSE](LICENSE). Převzaté a inspirované části jsou také pod licencí MIT a jejich autoři jsou uvedení v [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Obojí je i součástí aplikace (Nastavení → O aplikaci).

Z Boring Notch není převzatý žádný kód, jen nápad. Boring Notch je pod **GPL-3.0**: kdyby se do projektu jejich kód zkopíroval (např. `MediaRemote` adaptér), musel by být pod GPL-3.0 i celý Zářez a uvádět původní autory.

## Vydání nové verze

Jedním příkazem (verze + poznámky k vydání česky a anglicky):

```bash
./publish.sh 1.0.1 "Co je nového" "What's new"
```

Skript:
1. nastaví verzi v `Resources/Info.plist`,
2. sestaví univerzální aplikaci, podepíše ji (Developer ID) a nechá notarizovat (`release.sh`),
3. zkopíruje DMG a `update.json` do webu JinyUhel (`public/downloads/zarez/`), starý DMG smaže a upraví verzi a velikost v `src/lib/zarez.ts`,
4. **po potvrzení** udělá commit a push do větve `aplikace` a nasadí web na Cloudflare Pages,
5. ověří, že jinyuhel.cz nabízí novou verzi. Aplikace si ji pak do 24 hodin sama najde.

Volby: `--dry-run` (vše připraví, nic nezveřejní), `--yes` (bez potvrzení).
Web se hledá v `~/Documents/zálohy/JinyUhel`, pak v `~/Documents/JinyUhel` (jinak `WEB_REPO=…`); když chybí, naklonuje se z GitHubu.

Jednorázově potřeba: přihlášení k notarizaci (`xcrun notarytool store-credentials zarez-notary --apple-id … --team-id 5B9SH9Y572`) a ke Cloudflare (`pnpm exec wrangler login` ve složce webu).
