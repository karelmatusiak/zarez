import Foundation

/// Hlídá složku Stažené soubory: nový dokončený soubor dá na polici a krátce ho ukáže v zavřeném výřezu.
///
/// Běží, jen když je to v nastavení zapnuté (macOS se poprvé zeptá na přístup ke složce). Nečte obsah souborů,
/// jen jejich jména, velikost a čas změny. Rozpracovaná stažení (.crdownload, .download, .part…) přeskočí
/// a soubor vezme, až se jeho velikost přestane měnit.
@MainActor
final class DownloadsWatcher {
    var onDownload: ([URL]) -> Void = { _ in }
    let folder: URL
    /// Je nová položka opravdu čerstvě stažená? (Ne přejmenovaná, přesunutá odjinud nebo vrácená z Koše.)
    var isDownload: (URL, Date) -> Bool = { DownloadsWatcher.looksDownloaded($0, now: $1) }

    private var source: DispatchSourceFileSystemObject?
    /// Co ve složce bylo už dřív (nebo už to bylo ohlášené) – to není novinka.
    private var known: Set<String> = []
    /// Nové položky, které se ještě můžou zapisovat: poslední velikost/čas změny a kdy jsme je tak viděli.
    private var pending: [String: (stamp: Stamp, since: Date)] = [:]
    private var scanWork: DispatchWorkItem?

    struct Stamp: Equatable {
        let size: Int64
        let modified: Date?
    }

    static var enabled: Bool { UserDefaults.standard.bool(forKey: "shelfDownloads") }
    /// Jak dlouho se nová položka nesmí měnit, než ji vezmeme za hotovou.
    static let settle: TimeInterval = 1.2
    static let partialExtensions: Set<String> = ["download", "crdownload", "part", "partial", "tmp", "opdownload", "filepart", "aria2"]
    /// Víc nových položek najednou není stahování, ale hromadná operace (rozbalení, přesun, ⌘Z) – neohlašuje se.
    static let maxPerScan = 12
    /// Jak staré smí být razítko stažení, aby šlo o „právě staženo“.
    static let freshness: TimeInterval = 15 * 60

    init(folder: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) {
        self.folder = folder
    }

    var isRunning: Bool { source != nil }

    func start() {
        guard source == nil else { return }
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        prime()
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .link], queue: .main)
        s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleScan(after: 0.5) } }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    func stop() {
        source?.cancel()
        source = nil
        scanWork?.cancel()
        pending = [:]
    }

    /// Zapamatovat si, co ve složce je teď (to se na polici nedává).
    func prime() {
        known = Set((Self.list(folder) ?? []).map(\.lastPathComponent))
        pending = [:]
    }

    private func scheduleScan(after delay: TimeInterval) {
        scanWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { _ = self?.scan() } }
        scanWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    /// Projde složku; hotové nové položky ohlásí. Vrací, jestli se má za chvíli podívat znovu (něco se ještě zapisuje).
    @discardableResult
    func scan(now: Date = Date()) -> Bool {
        // Složku se nepodařilo přečíst (odebraný přístup, odpojený disk): nic neměnit – jinak by se po obnovení
        // ohlásilo úplně všechno, co v ní je.
        guard let items = Self.list(folder) else { return false }
        let names = Set(items.map(\.lastPathComponent))
        // Smazané zapomenout – stejné jméno stažené znovu je zase novinka.
        known.formIntersection(names)
        pending = pending.filter { names.contains($0.key) }

        var ready: [URL] = []
        var waiting = false
        for url in items where !known.contains(url.lastPathComponent) && !Self.isPartial(url) {
            let name = url.lastPathComponent
            let stamp = Self.stamp(url)
            // Firefox drží pod konečným jménem prázdný soubor, dokud data tečou do „jméno.part“.
            if Self.isPlaceholder(url, stamp: stamp, siblings: names) { pending[name] = nil; continue }
            if let p = pending[name], p.stamp == stamp {
                if now.timeIntervalSince(p.since) >= Self.settle { ready.append(url) } else { waiting = true }
            } else {
                pending[name] = (stamp, now)
                waiting = true
            }
        }
        for url in ready {
            known.insert(url.lastPathComponent)
            pending[url.lastPathComponent] = nil
        }
        if waiting { scheduleScan(after: Self.settle) }
        // Jen opravdu stažené – a ne hromadně (rozbalený archiv, přesun, vrácení z Koše).
        let fresh = ready.filter { isDownload($0, now) }
        if !fresh.isEmpty, fresh.count <= Self.maxPerScan {
            onDownload(fresh.sorted { $0.lastPathComponent < $1.lastPathComponent })
        }
        return waiting
    }

    // MARK: - Pomocné

    /// nil = složku nejde přečíst.
    static func list(_ folder: URL) -> [URL]? {
        try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                                                     options: [.skipsHiddenFiles])
    }

    /// Prázdný soubor, vedle kterého leží rozpracované stažení téhož jména („film.mkv“ + „film.mkv.part“).
    static func isPlaceholder(_ url: URL, stamp: Stamp, siblings: Set<String>) -> Bool {
        let name = url.lastPathComponent
        return stamp.size == 0 && partialExtensions.contains { siblings.contains("\(name).\($0)") }
    }

    /// Prohlížeče dávají staženým souborům značku karantény s časem stažení („0083;69364a10;Safari;…“).
    /// Přejmenovaný starý soubor má razítko staré, soubor uložený nebo přesunutý odjinud ji nemá vůbec.
    static func looksDownloaded(_ url: URL, now: Date) -> Bool {
        guard let date = quarantineDate(url) else { return false }
        return abs(now.timeIntervalSince(date)) <= freshness
    }

    static func quarantineDate(_ url: URL) -> Date? {
        let name = "com.apple.quarantine"
        let size = getxattr(url.path, name, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard getxattr(url.path, name, &buffer, size, 0, 0) == size else { return nil }
        let fields = String(decoding: buffer, as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
        guard fields.count >= 2, let seconds = UInt64(fields[1], radix: 16), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    /// Rozpracované stažení (Safari .download, Chrome .crdownload, Firefox .part…) nebo dočasný soubor.
    static func isPartial(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name.hasPrefix(".") || name.hasPrefix("Unconfirmed ") || name.hasPrefix("~$")
            || partialExtensions.contains(url.pathExtension.lowercased())
    }

    /// Velikost a čas poslední změny (u složky počet položek – rozbalování ZIPu ji pořád mění).
    static func stamp(_ url: URL) -> Stamp {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
        if values?.isDirectory == true {
            let count = (try? FileManager.default.contentsOfDirectory(atPath: url.path).count) ?? 0
            return Stamp(size: Int64(count), modified: values?.contentModificationDate)
        }
        return Stamp(size: Int64(values?.fileSize ?? 0), modified: values?.contentModificationDate)
    }
}
