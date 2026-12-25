import AppKit
import Combine
import XCTest
@testable import Zarez

/// Vymyšlený přehrávač místo skutečné Hudby a Spotify: testy nikdy neposílají AppleScript skutečným aplikacím.
private final class FakePlayer {
    private let lock = NSLock()
    private var _playing = true
    private var _title = "Píseň"
    private var _scripts: [String] = []
    private var _onMain = false
    /// Jak dlouho trvá každý dotaz (pomalý nebo zaseknutý přehrávač).
    var delay: TimeInterval = 0

    var playing: Bool { lock.withLock { _playing } }
    var scripts: [String] { lock.withLock { _scripts } }
    var calledOnMainThread: Bool { lock.withLock { _onMain } }
    var queries: Int { scripts.filter { $0.contains("player state") }.count }
    func setTitle(_ t: String) { lock.withLock { _title = t } }

    func run(_ source: String) -> NSAppleEventDescriptor? {
        lock.withLock {
            _scripts.append(source)
            if Thread.isMainThread { _onMain = true }
        }
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        return lock.withLock {
            if source.contains("playpause") { _playing.toggle(); return NSAppleEventDescriptor.null() }
            if source.contains("player state") {
                let list = NSAppleEventDescriptor.list()
                let items: [NSAppleEventDescriptor] = [
                    NSAppleEventDescriptor(string: _playing ? "playing" : "paused"),
                    NSAppleEventDescriptor(string: _title),
                    NSAppleEventDescriptor(string: "Zpěvák"),
                    NSAppleEventDescriptor(string: "Album"),
                    NSAppleEventDescriptor(double: 200),
                    NSAppleEventDescriptor(double: 42),
                ]
                for (i, item) in items.enumerated() { list.insert(item, at: i + 1) }
                return list
            }
            if source.contains("artwork") {
                let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { r in
                    NSColor.systemPink.setFill(); r.fill(); return true
                }
                guard let tiff = image.tiffRepresentation else { return nil }
                return NSAppleEventDescriptor(descriptorType: DescType(0x5449_4646), data: tiff)   // 'TIFF'
            }
            return NSAppleEventDescriptor.null()
        }
    }
}

final class MediaControllerTests: XCTestCase {
    private func makeMedia(_ player: FakePlayer, running: Set<MediaController.Source> = [.music]) -> MediaController {
        MediaController(runScript: { player.run($0) }, isRunning: { running.contains($0) })
    }

    /// Točí hlavní běhovou smyčku, dokud podmínka neplatí (výsledky dotazů se zapisují na hlavním vlákně).
    @discardableResult
    private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return condition()
    }

    private func settle(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func testPollDoesNotBlockMainThread() {
        let player = FakePlayer()
        player.delay = 0.5
        let media = makeMedia(player)
        let started = Date()
        media.poll()
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.1, "dotaz na přehrávač nesmí zdržet hlavní vlákno")
        XCTAssertEqual(media.title, "", "výsledek přijde až po dotazu")
        XCTAssertTrue(waitUntil { media.title == "Píseň" })
        XCTAssertEqual(media.source, .music)
        XCTAssertTrue(media.isPlaying)
        XCTAssertEqual(media.artist, "Zpěvák")
        XCTAssertEqual(media.duration, 200)
        XCTAssertEqual(media.position, 42)
        XCTAssertTrue(waitUntil { media.artwork != nil }, "obal se načte na pozadí")
        XCTAssertFalse(player.calledOnMainThread, "AppleScript nikdy na hlavním vlákně")
    }

    func testPollsDoNotPileUpWhenPlayerIsSlow() {
        let player = FakePlayer()
        player.delay = 0.3
        let media = makeMedia(player)
        for _ in 0..<10 { media.poll() }
        XCTAssertTrue(waitUntil { media.title == "Píseň" })
        settle(1.2)
        // První dotaz + jeden poznamenaný po něm (a načtení obalu), ne deset dotazů ve frontě.
        XCTAssertEqual(player.queries, 2)
    }

    func testNothingIsAskedWhenNoPlayerRuns() {
        let player = FakePlayer()
        let media = makeMedia(player, running: [])
        media.poll()
        settle(0.3)
        XCTAssertNil(media.source)
        XCTAssertTrue(player.scripts.isEmpty, "neběžící přehrávač se nespouští ani neoslovuje")
        media.playPause()
        media.next()
        settle(0.3)
        XCTAssertTrue(player.scripts.isEmpty, "bez přehrávače se příkazy neposílají")
    }

    func testPlayPauseRespondsAtOnceAndIgnoresStaleState() {
        let player = FakePlayer()
        let media = makeMedia(player)
        media.poll()
        XCTAssertTrue(waitUntil { media.isPlaying })

        // Dotaz už běží (ještě se starým stavem „hraje“), když uživatel klikne na pauzu.
        player.delay = 0.3
        var seen: [Bool] = []
        let sub = media.$isPlaying.dropFirst().sink { seen.append($0) }
        defer { sub.cancel() }
        media.poll()
        media.playPause()
        XCTAssertFalse(media.isPlaying, "tlačítko reaguje hned")
        settle(1.5)
        XCTAssertFalse(media.isPlaying)
        XCTAssertFalse(player.playing, "příkaz došel do přehrávače")
        XCTAssertEqual(seen, [false], "starý výsledek dotazu tlačítko nepřepne zpátky")

        let command = player.scripts.first { $0.contains("playpause") } ?? ""
        XCTAssertTrue(command.hasPrefix(#"if application "Music" is running then"#), "příkaz přehrávač nespustí: \(command)")
        XCTAssertTrue(command.contains("with timeout of 2 seconds"))
        XCTAssertFalse(player.calledOnMainThread)
    }

    func testSeekMovesSliderAtOnce() {
        let player = FakePlayer()
        let media = makeMedia(player)
        media.poll()
        XCTAssertTrue(waitUntil { media.duration == 200 })
        player.delay = 0.2
        media.seek(to: 120.7)
        XCTAssertEqual(media.position, 120.7, "posuvník skočí hned")
        XCTAssertTrue(waitUntil { player.scripts.contains { $0.contains("set player position to 120") } })
    }

    func testNewTrackReplacesArtworkAndStopClearsIt() {
        let player = FakePlayer()
        let media = makeMedia(player)
        media.poll()
        XCTAssertTrue(waitUntil { media.artwork != nil })
        let artworkLoads = player.scripts.filter { $0.contains("artwork") }.count
        XCTAssertEqual(artworkLoads, 1)
        XCTAssertTrue(player.scripts.first { $0.contains("artwork") }?.hasPrefix(#"if application "Music" is running then"#) ?? false)

        player.setTitle("Další píseň")
        media.poll()
        XCTAssertTrue(waitUntil { media.title == "Další píseň" })
        XCTAssertTrue(waitUntil { player.scripts.filter { $0.contains("artwork") }.count == 2 }, "nová skladba = nový obal")

        let stopped = MediaController(runScript: { player.run($0) }, isRunning: { _ in false })
        stopped.poll()
        settle(0.2)
        XCTAssertNil(stopped.artwork)
        XCTAssertEqual(stopped.title, "")
    }

    func testRealAppleScriptRunsOffTheMainThread() {
        // Jen počítání, žádná aplikace se neoslovuje.
        let runner = AppleScriptRunner()
        let done = expectation(description: "skript doběhl")
        var results: [Double?] = []
        DispatchQueue(label: "test.applescript").async {
            XCTAssertFalse(Thread.isMainThread)
            results = [runner.run("return 6 * 7")?.doubleValue, runner.run("return 6 * 7")?.doubleValue]   // podruhé z mezipaměti
            XCTAssertNil(runner.run("error \"schválně\""), "chyba skriptu = nil")
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(results, [42, 42])
    }

    func testGuardedScriptNeverLaunchesThePlayer() {
        let script = MediaController.guarded(.spotify, "next track", timeout: 3)
        XCTAssertTrue(script.hasPrefix(#"if application "Spotify" is running then"#))
        XCTAssertTrue(script.contains("with timeout of 3 seconds"))
        XCTAssertTrue(script.contains(#"tell application "Spotify""#))
        XCTAssertTrue(script.contains("next track"))
        XCTAssertNotNil(NSAppleScript(source: script), "skript jde přeložit")
    }
}
