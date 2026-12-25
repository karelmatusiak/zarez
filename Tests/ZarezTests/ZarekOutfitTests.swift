import XCTest
import SwiftUI
import AppKit
@testable import Zarez

/// Vykreslené obrázky k prohlédnutí: ZAREZ_RENDER_DIR, jinak dočasná složka (viz TestEnv.renders).
private let out = TestEnv.renders("ZarekOutfitTests")

@MainActor
private func png<V: View>(_ view: V, _ name: String, scale: CGFloat = 2) throws {
    let r = ImageRenderer(content: view.environment(\.colorScheme, .dark))
    r.scale = scale
    let cg = try XCTUnwrap(r.cgImage)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
        .write(to: out.appendingPathComponent("\(name).png"))
}

final class ZarekOutfitLogicTests: XCTestCase {
    private func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 10) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    func testHolidays() {
        func o(_ date: Date) -> ZarekOutfit { ZarekBrain.outfit(at: date, temperature: nil, code: nil, isDay: nil, rainSoon: false) }
        XCTAssertEqual(o(day(2026, 12, 5)).hat, .mitre)
        XCTAssertEqual(o(day(2026, 12, 6)).held, .crozier)
        XCTAssertNil(o(day(2026, 12, 7)).hat)
        XCTAssertEqual(o(day(2026, 12, 24)).hat, .santa)
        XCTAssertEqual(o(day(2026, 12, 26)).hat, .santa)
        XCTAssertEqual(o(day(2026, 12, 31, 20)).held, .sparkler)
        XCTAssertEqual(o(day(2027, 1, 1, 9)).hat, .party)
        XCTAssertNil(o(day(2027, 1, 1, 15)).hat, "Nový rok odpoledne: už zase bez kloboučku")
        XCTAssertEqual(o(day(2027, 3, 29)).held, .pomlazka, "Velikonoční pondělí 2027")
        XCTAssertEqual(o(day(2027, 3, 28)).held, .pomlazka, "Velikonoční neděle 2027")
        XCTAssertNil(o(day(2027, 3, 30)).held)
    }

    func testWeather() {
        let rain = ZarekBrain.outfit(at: day(2026, 11, 18), temperature: 8, code: 61, isDay: true, rainSoon: true)
        XCTAssertEqual(rain.held, .umbrella)
        XCTAssertFalse(rain.sunglasses)
        let snow = ZarekBrain.outfit(at: day(2026, 11, 18), temperature: -2, code: 73, isDay: true, rainSoon: true)
        XCTAssertNil(snow.held, "ve sněhu bez deštníku")
        XCTAssertTrue(snow.scarf)
        let sunny = ZarekBrain.outfit(at: day(2026, 11, 18), temperature: 14, code: 0, isDay: true, rainSoon: false)
        XCTAssertTrue(sunny.sunglasses)
        XCTAssertFalse(ZarekBrain.outfit(at: day(2026, 11, 18, 22), temperature: 14, code: 0, isDay: false, rainSoon: false).sunglasses)
        let rainyEaster = ZarekBrain.outfit(at: day(2027, 3, 29), temperature: 9, code: 63, isDay: true, rainSoon: true)
        XCTAssertEqual(rainyEaster.held, .pomlazka, "svátek má přednost před deštníkem")
    }

    func testResolveWardrobe() {
        XCTAssertEqual(ZarekOutfit(hat: .mitre).resolve(.beanie), .none)
        XCTAssertEqual(ZarekOutfit(hat: .mitre).resolve(.bow), .bow)
        XCTAssertEqual(ZarekOutfit(hat: .party).resolve(.crown), .partyHat)
        XCTAssertEqual(ZarekOutfit(sunglasses: true).resolve(.glasses), .none)
        XCTAssertEqual(ZarekOutfit(scarf: true).resolve(.bowTie), .none)
        XCTAssertEqual(ZarekOutfit(scarf: true).resolve(.scarf), .scarf)
    }

    func testThreeQuickPokes() {
        let t0 = day(2026, 11, 18)      // pevné datum: počítají se jen rozestupy, na dnešku nezáleží
        var taps = ZarekBrain.recentTaps([], now: t0)
        taps = ZarekBrain.recentTaps(taps, now: t0.addingTimeInterval(0.5))
        XCTAssertEqual(ZarekBrain.recentTaps(taps, now: t0.addingTimeInterval(1.0)).count, 3)
        XCTAssertEqual(ZarekBrain.recentTaps(taps, now: t0.addingTimeInterval(2.4)).count, 1, "pomalá šťouchnutí se nesčítají")
    }
}

final class ZarekOutfitRenderTests: XCTestCase {
    private struct Cell: View {
        let label: String
        let figure: ZarekFigure
        var body: some View {
            VStack(spacing: 4) {
                ZStack(alignment: .top) {
                    Color(white: 0.12)
                    UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(.black).frame(height: 12)
                    figure.frame(width: 92, height: 115).padding(.top, 9)
                }
                .frame(width: 150, height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    @MainActor
    func testRenderOutfitsAndMoods() throws {
        // Jazyk je sdílený s ostatními testy a ukládá se do UserDefaults testovacího procesu: po testu vrátit původní.
        let jazyk = L10n.shared.language, ulozeny = UserDefaults.standard.object(forKey: "language")
        defer {
            L10n.shared.language = jazyk
            UserDefaults.standard.set(ulozeny, forKey: "language")
        }
        L10n.shared.language = .cs
        let t = 1000.3
        func f(_ mood: ZarekMood, _ outfit: ZarekOutfit = .none, _ acc: ZarekAccessory = .none, color: ZarekColor = .dusk,
               t time: Double = t) -> ZarekFigure {
            ZarekFigure(mood: mood, look: CGSize(width: 0.2, height: 0.3), accessory: acc, outfit: outfit, color: color,
                        tint: Color(red: 1, green: 0.78, blue: 0.42), time: time)
        }
        let rows: [[(String, ZarekFigure)]] = [
            [("deštník", f(.idle, ZarekOutfit(held: .umbrella))), ("brýle", f(.idle, ZarekOutfit(sunglasses: true))),
             ("šála (mráz)", f(.idle, ZarekOutfit(scarf: true))), ("Mikuláš", f(.idle, ZarekOutfit(hat: .mitre, held: .crozier))),
             ("Vánoce", f(.idle, ZarekOutfit(hat: .santa))), ("Silvestr", f(.idle, ZarekOutfit(hat: .party, held: .sparkler))),
             ("Velikonoce", f(.idle, ZarekOutfit(held: .pomlazka)))],
            [("radost + deštník", f(.happy, ZarekOutfit(held: .umbrella))), ("čeká + prskavka", f(.needsYou, ZarekOutfit(hat: .party, held: .sparkler))),
             ("mává + pomlázka", f(.waving, ZarekOutfit(held: .pomlazka))), ("píše + deštník", f(.typing, ZarekOutfit(held: .umbrella))),
             ("spí + Vánoce", f(.sleeping, ZarekOutfit(hat: .santa))), ("mráz + déšť", f(.idle, ZarekOutfit(held: .umbrella, scarf: true))),
             ("noc + Mikuláš", f(.happy, ZarekOutfit(hat: .mitre, held: .crozier), color: .night))],
            [("mává", f(.waving)), ("mává (jinak)", f(.waving, t: 1000.62)), ("hlad", f(.hungry)), ("žvýká", f(.munching)),
             ("žvýká (jinak)", f(.munching, t: 1000.42)), ("točí se mu hlava", f(.dizzy)),
             ("kulich → mitra", f(.idle, ZarekOutfit(hat: .mitre, held: .crozier), .beanie))],
        ]
        let sheet = VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 12) { ForEach(Array(row.enumerated()), id: \.offset) { _, c in Cell(label: c.0, figure: c.1) } }
            }
            HStack(spacing: 14) {
                ForEach(Array([("mává", ZarekMood.waving, false, 1000.3), ("mává", .waving, false, 1000.5),
                               ("brýle", .idle, true, 1000.3), ("brýle + radost", .happy, true, 1000.3)].enumerated()),
                        id: \.offset) { _, n in
                    VStack(spacing: 4) {
                        ZarekNotchEyes(mood: n.1, look: .zero, tint: .orange, time: n.3, sunglasses: n.2)
                            .frame(width: 120, height: 72).background(Color.black)
                        Text("výřez: \(n.0)").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                    }
                }
            }
        }
        .padding(20).background(Color(white: 0.06))
        try png(sheet, "zarek-outfits")
    }
}
