import CryptoKit
import Foundation
import Security

/// Instalace nové verze bez ručního stahování: stáhne DMG z update.json, ověří ho a nahradí běžící aplikaci.
///
/// Bezpečnost nestojí na webu, ale na podpisu: nová aplikace se nainstaluje, jen když je podepsaná stejným
/// vývojářem (Developer ID, stejné Team ID) jako ta, která právě běží, má stejné bundle ID a vyšší verzi.
/// Když update.json uvádí SHA-256, musí sedět i ten. DMG se připojí skrytě (bez okna Finderu).
enum UpdateInstaller {
    enum Failure: LocalizedError, Equatable {
        case notReplaceable
        case unsigned
        case download
        case checksum
        case mount
        case noApp
        case signature(String)
        case version
        case copy(String)

        var errorDescription: String? {
            switch self {
            case .notReplaceable: return "app location is not writable"
            case .unsigned: return "running app has no Developer ID signature"
            case .download: return "download failed"
            case .checksum: return "checksum mismatch"
            case .mount: return "could not open the disk image"
            case .noApp: return "no Zářez in the disk image"
            case .signature(let s): return "signature check failed: \(s)"
            case .version: return "unexpected version"
            case .copy(let s): return "install failed: \(s)"
            }
        }
    }

    // MARK: - Kde aplikace běží

    /// Balíček, který jde nahradit: ne z připojeného DMG, ne přemístěný systémem (App Translocation), se zápisem.
    static func replaceableBundle(_ url: URL = Bundle.main.bundleURL) -> URL? {
        let path = url.standardizedFileURL.path
        guard url.pathExtension == "app", !path.contains("/AppTranslocation/"), !path.hasPrefix("/Volumes/") else { return nil }
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: url.deletingLastPathComponent().path), fm.isWritableFile(atPath: path) else { return nil }
        return url
    }

    // MARK: - Podpis

    /// Požadavek, který musí nová verze splnit: návrhový požadavek běžící aplikace (identifier + Team ID).
    /// Bez Developer ID (ad-hoc podpis) se automaticky neinstaluje nic.
    static func currentRequirement() throws -> SecRequirement {
        var me: SecCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me else { throw Failure.unsigned }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(me, [], &staticCode) == errSecSuccess, let staticCode else { throw Failure.unsigned }
        guard teamID(of: staticCode) != nil else { throw Failure.unsigned }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess, let requirement else {
            throw Failure.unsigned
        }
        return requirement
    }

    /// Požadavek pro dané Team ID a bundle ID (pro testy a kontrolu).
    static func requirement(bundleID: String, teamID: String) throws -> SecRequirement {
        let text = "identifier \"\(bundleID)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw Failure.signature("requirement")
        }
        return requirement
    }

    static func teamID(of code: SecStaticCode) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Úplná kontrola podpisu všech architektur a vnořeného kódu proti požadavku.
    static func verify(app: URL, requirement: SecRequirement, bundleID: String, version: String) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw Failure.signature("unreadable")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &error)
        guard status == errSecSuccess else {
            let message = error?.takeRetainedValue().localizedDescription ?? "status \(status)"
            throw Failure.signature(message)
        }
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
        guard info?["CFBundleIdentifier"] as? String == bundleID,
              info?["CFBundleShortVersionString"] as? String == version else { throw Failure.version }
    }

    // MARK: - Stažení a DMG

    static func cacheDirectory() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cz.zarez.app/Update", isDirectory: true)
    }

    /// Stáhne DMG do mezipaměti (stará stažení smaže) a ověří SHA-256, pokud ho update.json uvádí.
    static func download(_ url: URL, version: String, sha256: String?) async throws -> URL {
        guard url.scheme == "https" else { throw Failure.download }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.setValue("Zarez/\(UpdateChecker.currentVersion)", forHTTPHeaderField: "User-Agent")
        let (temp, response) = try await URLSession.shared.download(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.download }
        let fm = FileManager.default
        let dir = cacheDirectory()
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dmg = dir.appendingPathComponent("Zarez-\(version).dmg")
        try fm.moveItem(at: temp, to: dmg)
        if let expected = sha256?.lowercased(), !expected.isEmpty {
            guard try Self.sha256(of: dmg) == expected else {
                try? fm.removeItem(at: dmg)
                throw Failure.checksum
            }
        }
        return dmg
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Připojí DMG jen pro čtení a bez okna Finderu; vrátí místo připojení.
    static func mount(_ dmg: URL) throws -> URL {
        let point = FileManager.default.temporaryDirectory.appendingPathComponent("zarez-update-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: point, withIntermediateDirectories: true)
        guard run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-quiet",
                                       "-mountpoint", point.path, dmg.path]) == 0 else {
            try? FileManager.default.removeItem(at: point)
            throw Failure.mount
        }
        return point
    }

    static func detach(_ point: URL) {
        if run("/usr/bin/hdiutil", ["detach", "-quiet", point.path]) != 0 {
            _ = run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", point.path])
        }
        try? FileManager.default.removeItem(at: point)
    }

    /// Aplikace s naším bundle ID v kořeni DMG.
    static func findApp(in point: URL, bundleID: String) throws -> URL {
        let items = (try? FileManager.default.contentsOfDirectory(at: point, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.pathExtension == "app" {
            let info = NSDictionary(contentsOf: item.appendingPathComponent("Contents/Info.plist"))
            if info?["CFBundleIdentifier"] as? String == bundleID { return item }
        }
        throw Failure.noApp
    }

    /// Ověří aplikaci uvnitř DMG (při přípravě, ještě před instalací).
    static func check(dmg: URL, requirement: SecRequirement, bundleID: String, version: String) throws {
        let point = try mount(dmg)
        defer { detach(point) }
        try verify(app: try findApp(in: point, bundleID: bundleID), requirement: requirement, bundleID: bundleID, version: version)
    }

    // MARK: - Instalace

    /// Zkopíruje aplikaci z DMG vedle cíle, ověří právě tu kopii a vymění ji za běžící balíček.
    static func install(dmg: URL, over target: URL, requirement: SecRequirement, bundleID: String, version: String) throws {
        let fm = FileManager.default
        let point = try mount(dmg)
        defer { detach(point) }
        let source = try findApp(in: point, bundleID: bundleID)
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? fm.removeItem(at: staging) }
        let staged = staging.appendingPathComponent(target.lastPathComponent)
        guard run("/usr/bin/ditto", [source.path, staged.path]) == 0 else { throw Failure.copy("ditto") }
        try verify(app: staged, requirement: requirement, bundleID: bundleID, version: version)
        do {
            _ = try fm.replaceItemAt(target, withItemAt: staged, backupItemName: nil, options: [])
        } catch {
            throw Failure.copy(error.localizedDescription)
        }
    }

    /// Stáhnout a ověřit novou verzi (mimo hlavní vlákno); vrátí cestu ke staženému DMG.
    static func prepare(url: URL, version: String, sha256: String?, bundleID: String) async throws -> URL {
        let requirement = try currentRequirement()
        let dmg = try await download(url, version: version, sha256: sha256)
        try check(dmg: dmg, requirement: requirement, bundleID: bundleID, version: version)
        return dmg
    }

    /// Vyměnit běžící aplikaci za ověřenou novou (mimo hlavní vlákno).
    static func installPrepared(dmg: URL, over target: URL, bundleID: String, version: String) async throws {
        try install(dmg: dmg, over: target, requirement: try currentRequirement(), bundleID: bundleID, version: version)
    }

    /// Po ukončení téhle instance spustí nainstalovanou aplikaci znovu (malý shell počká, až proces skončí).
    static func relaunch(_ app: URL, pid: Int32 = ProcessInfo.processInfo.processIdentifier) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \(pid) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"", app.path]
        try? p.run()
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
