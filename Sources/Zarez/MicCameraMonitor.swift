import AppKit
import SwiftUI
import CoreAudio
import CoreMediaIO

/// Kdo tě zrovna poslouchá: aplikace, které používají mikrofon, a jestli je zapnutá kamera.
/// Zkratka ⌃⌥⌘M mikrofon ztlumí (nebo zase zapne) – i když ho žádná aplikace zrovna nepoužívá.
///
/// Nic nenahrává ani nečte zvuk: ptá se jen Core Audio a Core Media IO, které zařízení běží a které procesy
/// čtou vstup (to druhé umí macOS 14.2+). Na změny čeká přes systémová oznámení; dokud něco běží,
/// seznam aplikací obnovuje jednou za pár sekund.
@MainActor
final class MicCameraMonitor: ObservableObject {
    struct User: Equatable, Identifiable {
        let pid: pid_t
        let name: String
        let bundleID: String?
        var id: pid_t { pid }

        var icon: NSImage? {
            NSRunningApplication(processIdentifier: pid)?.icon
                ?? bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
                    .map { NSWorkspace.shared.icon(forFile: $0.path) }
        }
    }

    @Published private(set) var micInUse = false
    @Published private(set) var cameraInUse = false
    @Published private(set) var users: [User] = []
    @Published private(set) var muted = false

    var active: Bool { micInUse || cameraInUse }
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "micCamera") }

    private var audioListeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var cameraListeners: [(CMIOObjectID, CMIOObjectPropertyAddress, CMIOObjectPropertyListenerBlock)] = []
    private var timer: Timer?
    private var refreshWork: DispatchWorkItem?
    private(set) var running = false

    func start() {
        guard !running else { return }
        running = true
        installListeners()
        refresh()
    }

    func stop() {
        running = false
        removeListeners()
        timer?.invalidate()
        timer = nil
        micInUse = false
        cameraInUse = false
        users = []
    }

    #if ZAREZ_DEV
    /// Jen pro vývojové testy vykreslení (do vydání se nedostane).
    func setPreview(mic: Bool, camera: Bool, users: [User], muted: Bool) {
        micInUse = mic
        cameraInUse = camera
        self.users = users
        self.muted = muted
    }
    #endif

    /// Ztlumit/zapnout mikrofon: výchozí vstup i každý další, který právě běží (hovor přes AirPods nebo USB
    /// mikrofon, i když výchozí je vestavěný). Vrací nový stav (nil = žádné zařízení ztlumit nejde).
    @discardableResult
    func toggleMute() -> Bool? {
        let devices = Self.muteTargets()
        guard !devices.isEmpty else { return nil }
        let target = !devices.allSatisfy(Self.isMuted)
        var changed = false
        for device in devices { changed = Self.setMuted(device, target) || changed }
        guard changed else { return nil }
        muted = devices.allSatisfy(Self.isMuted)
        return muted
    }

    /// Vstupy, kterých se ztlumení týká: výchozí a všechny právě běžící – jen ty, které ztlumit jdou.
    nonisolated static func muteTargets() -> [AudioObjectID] {
        var out: [AudioObjectID] = []
        let fallback = defaultInputDevice()
        for device in [fallback] + inputDevices().filter(isRunningSomewhere)
        where device != kAudioObjectUnknown && !out.contains(device) && canMute(device) {
            out.append(device)
        }
        return out
    }

    nonisolated static func canMute(_ device: AudioObjectID) -> Bool {
        !elements(device, kAudioDevicePropertyMute).isEmpty || !elements(device, kAudioDevicePropertyVolumeScalar).isEmpty
    }

    // MARK: - Obnova stavu

    private func scheduleRefresh() {
        refreshWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        refreshWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    func refresh() {
        guard running else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        var mic = false
        var list: [User] = []
        if #available(macOS 14.2, *) {
            let pids = Self.inputProcesses().filter { $0 != me }
            mic = !pids.isEmpty
            for pid in pids {
                if let u = Self.user(for: pid), !list.contains(where: { $0.pid == u.pid }) { list.append(u) }
            }
        } else {
            mic = Self.inputDevices().contains(where: Self.isRunningSomewhere)
        }
        let camera = Self.cameraDevices().contains(where: Self.cameraRunning)
        let targets = Self.muteTargets()
        let isMuted = !targets.isEmpty && targets.allSatisfy(Self.isMuted)

        if micInUse != mic { micInUse = mic }
        if cameraInUse != camera { cameraInUse = camera }
        if users != list { users = list }
        if muted != isMuted { muted = isMuted }

        // Dokud něco běží, aplikace se můžou střídat – jednou za 3 s se podívat znovu.
        if mic || camera {
            if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
                timer?.tolerance = 1
            }
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    // MARK: - Oznámení o změnách

    private func installListeners() {
        removeListeners()
        let system = AudioObjectID(kAudioObjectSystemObject)
        listen(system, kAudioHardwarePropertyDevices)
        listen(system, kAudioHardwarePropertyDefaultInputDevice)
        // Kdo právě čte vstup: zařízení, které už hraje (sluchátka s hudbou), při začátku hovoru nic neoznámí –
        // změnu hlásí jen samotný proces.
        if #available(macOS 14.2, *) {
            listen(system, kAudioHardwarePropertyProcessObjectList)
            for process in Self.objectList(system, kAudioHardwarePropertyProcessObjectList) {
                listen(process, kAudioProcessPropertyIsRunningInput)
            }
        }
        for device in Self.inputDevices() {
            listen(device, kAudioDevicePropertyDeviceIsRunningSomewhere)
            listen(device, kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput)
            listen(device, kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput)
        }
        var devicesAddress = Self.cmioAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        let cameraBlock: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.installListeners(); self?.scheduleRefresh() }
        }
        if CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &devicesAddress, .main, cameraBlock) == noErr {
            cameraListeners.append((CMIOObjectID(kCMIOObjectSystemObject), devicesAddress, cameraBlock))
        }
        for camera in Self.cameraDevices() {
            var address = Self.cmioAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
            let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in MainActor.assumeIsolated { self?.scheduleRefresh() } }
            if CMIOObjectAddPropertyListenerBlock(camera, &address, .main, block) == noErr {
                cameraListeners.append((camera, address, block))
            }
        }
    }

    private func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(object, &address) else { return }
        let devicesChanged = selector == kAudioHardwarePropertyDevices || selector == kAudioHardwarePropertyProcessObjectList
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                // Nové zařízení (třeba sluchátka s mikrofonem) – poslouchat i to.
                if devicesChanged { self?.installListeners() }
                self?.scheduleRefresh()
            }
        }
        if AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr {
            audioListeners.append((object, address, block))
        }
    }

    private func removeListeners() {
        for (object, address, block) in audioListeners {
            var a = address
            AudioObjectRemovePropertyListenerBlock(object, &a, .main, block)
        }
        for (object, address, block) in cameraListeners {
            var a = address
            CMIOObjectRemovePropertyListenerBlock(object, &a, .main, block)
        }
        audioListeners = []
        cameraListeners = []
    }

    // MARK: - Core Audio

    nonisolated static func address(_ selector: AudioObjectPropertySelector,
                                    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                    element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    nonisolated static func defaultInputDevice() -> AudioObjectID {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var a = address(kAudioHardwarePropertyDefaultInputDevice)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id)
        return status == noErr ? id : AudioObjectID(kAudioObjectUnknown)
    }

    nonisolated static func objectList(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var a = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// Zařízení se vstupem (mikrofony), bez vlastního soukromého zařízení ekvalizéru.
    nonisolated static func inputDevices() -> [AudioObjectID] {
        objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices).filter { device in
            var a = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &a, 0, nil, &size) == noErr, size > 0 else { return false }
            return name(of: device) != "Zarez Equalizer"
        }
    }

    nonisolated static func name(of device: AudioObjectID) -> String? {
        var a = address(kAudioObjectPropertyName)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    nonisolated static func uint32(_ object: AudioObjectID, _ a: AudioObjectPropertyAddress) -> UInt32? {
        var a = a
        guard AudioObjectHasProperty(object, &a) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    nonisolated static func isRunningSomewhere(_ device: AudioObjectID) -> Bool {
        (uint32(device, address(kAudioDevicePropertyDeviceIsRunningSomewhere)) ?? 0) != 0
    }

    /// Procesy, které právě čtou zvukový vstup (macOS 14.2+).
    @available(macOS 14.2, *)
    nonisolated static func inputProcesses() -> [pid_t] {
        objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList).compactMap { process in
            guard (uint32(process, address(kAudioProcessPropertyIsRunningInput)) ?? 0) != 0 else { return nil }
            var a = address(kAudioProcessPropertyPID)
            var pid: pid_t = -1
            var size = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(process, &a, 0, nil, &size, &pid) == noErr, pid > 0 else { return nil }
            return pid
        }
    }

    // MARK: Ztlumení

    /// Prvky, na kterých jde měnit hlasitost/ztlumení vstupu (hlavní, nebo jednotlivé kanály).
    nonisolated static func elements(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectPropertyElement] {
        [kAudioObjectPropertyElementMain, 1, 2].filter { element in
            var a = address(selector, scope: kAudioDevicePropertyScopeInput, element: element)
            guard AudioObjectHasProperty(device, &a) else { return false }
            var settable: DarwinBoolean = false
            return AudioObjectIsPropertySettable(device, &a, &settable) == noErr && settable.boolValue
        }
    }

    nonisolated static func volume(_ device: AudioObjectID) -> Float32? {
        for element in [kAudioObjectPropertyElementMain, 1] {
            var a = address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: element)
            guard AudioObjectHasProperty(device, &a) else { continue }
            var value: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(device, &a, 0, nil, &size, &value) == noErr { return value }
        }
        return nil
    }

    /// Čte se ze stejných prvků, do kterých `setMuted` zapisuje (hlavní, nebo jednotlivé kanály) – jinak by
    /// zařízení ztlumené po kanálech vypadalo jako zapnuté a nešlo by znovu zapnout.
    nonisolated static func isMuted(_ device: AudioObjectID) -> Bool {
        let muteElements = elements(device, kAudioDevicePropertyMute)
        if !muteElements.isEmpty {
            return muteElements.allSatisfy { element in
                (uint32(device, address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput, element: element)) ?? 0) != 0
            }
        }
        return (volume(device) ?? 1) <= 0.001
    }

    /// Ztlumí přes vlastnost „mute“; když ji zařízení nemá (vestavěný mikrofon), stáhne hlasitost vstupu na nulu
    /// a původní si zapamatuje.
    nonisolated static func setMuted(_ device: AudioObjectID, _ mute: Bool) -> Bool {
        let muteElements = elements(device, kAudioDevicePropertyMute)
        if !muteElements.isEmpty {
            var value: UInt32 = mute ? 1 : 0
            var ok = false
            for element in muteElements {
                var a = address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeInput, element: element)
                ok = AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr || ok
            }
            return ok
        }
        let volumeElements = elements(device, kAudioDevicePropertyVolumeScalar)
        guard !volumeElements.isEmpty else { return false }
        var value: Float32
        // Původní hlasitost si pamatuje každé zařízení zvlášť (dřív jeden společný klíč).
        let key = "micVolumeBeforeMute." + (name(of: device) ?? "")
        if mute {
            if let current = volume(device), current > 0.001 { UserDefaults.standard.set(current, forKey: key) }
            value = 0
        } else {
            let own = UserDefaults.standard.float(forKey: key)
            let saved = own > 0.001 ? own : UserDefaults.standard.float(forKey: "micVolumeBeforeMute")
            value = saved > 0.001 ? saved : 0.75
        }
        var ok = false
        for element in volumeElements {
            var a = address(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeInput, element: element)
            ok = AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr || ok
        }
        return ok
    }

    // MARK: - Kamera (Core Media IO)

    nonisolated static func cmioAddress(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: selector,
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    nonisolated static func cameraDevices() -> [CMIOObjectID] {
        var a = cmioAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        var size: UInt32 = 0
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        guard CMIOObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &a, 0, nil, size, &used, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    nonisolated static func cameraRunning(_ device: CMIOObjectID) -> Bool {
        var a = cmioAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
        var value: UInt32 = 0
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(device, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value) == noErr else { return false }
        return value != 0
    }

    // MARK: - Proces → aplikace

    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    /// Kdo za procesem stojí (Safari za WebKit GPU procesem). Systémová funkce bez veřejné hlavičky – když chybí, nevadí.
    private static let responsible: ResponsibleFn? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibleFn.self)
    }()

    nonisolated static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let ppid = info.kp_eproc.e_ppid
        return ppid > 1 ? ppid : nil
    }

    /// Aplikace s oknem, která proces spustila (pomocné procesy prohlížečů a WebKitu → prohlížeč).
    static func user(for pid: pid_t) -> User? {
        var candidates: [pid_t] = []
        if let r = responsible?(pid), r > 0 { candidates.append(r) }
        candidates.append(pid)
        var p = pid
        for _ in 0..<4 {
            guard let up = parent(of: p) else { break }
            candidates.append(up)
            p = up
        }
        for c in candidates {
            if let app = NSRunningApplication(processIdentifier: c), app.activationPolicy == .regular {
                return User(pid: c, name: app.localizedName ?? app.bundleIdentifier ?? "?", bundleID: app.bundleIdentifier)
            }
        }
        // Bez okna (služba, příkaz v terminálu): aspoň jméno procesu.
        if let app = NSRunningApplication(processIdentifier: pid), let name = app.localizedName {
            return User(pid: pid, name: name, bundleID: app.bundleIdentifier)
        }
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return User(pid: pid, name: String(cString: buffer), bundleID: nil)
    }
}

// MARK: - Zavřený výřez

/// Vlevo: mikrofon (oranžový, ztlumený červeně přeškrtnutý) a kamera.
struct MicLeading: View {
    @ObservedObject var mic: MicCameraMonitor
    @EnvironmentObject var l: L10n

    var body: some View {
        HStack(spacing: 4) {
            if mic.micInUse || mic.muted && mic.cameraInUse {
                Image(systemName: mic.muted ? "mic.slash.fill" : "mic.fill")
                    .foregroundStyle(mic.muted ? Theme.danger : Theme.amber)
            }
            if mic.cameraInUse {
                Image(systemName: "video.fill").foregroundStyle(Theme.success)
            }
        }
        .font(.system(size: 11.5, weight: .semibold))
        .help(Self.help(mic, l))
    }

    /// „Mikrofon používá Zoom, Safari · Kamera zapnutá“
    static func help(_ mic: MicCameraMonitor, _ l: L10n) -> String {
        var parts: [String] = []
        if mic.micInUse {
            let names = mic.users.map(\.name)
            parts.append(names.isEmpty ? l.t("mic.inUse") : l.t("mic.usedBy", names.joined(separator: ", ")))
        }
        if mic.cameraInUse { parts.append(l.t("mic.camera")) }
        if mic.muted { parts.append(l.t("mic.muted")) }
        parts.append(l.t("mic.hint"))
        return parts.joined(separator: " · ")
    }
}

/// Vpravo: ikona aplikace, která mikrofon používá (+ počet dalších).
struct MicTrailing: View {
    @ObservedObject var mic: MicCameraMonitor

    var body: some View {
        HStack(spacing: 2) {
            if let first = mic.users.first, let icon = first.icon {
                Image(nsImage: icon).resizable().frame(width: 16, height: 16)
            } else if let first = mic.users.first {
                Text(String(first.name.prefix(6))).font(.system(size: 10, weight: .semibold)).foregroundStyle(.gray)
            }
            if mic.users.count > 1 {
                Text("+\(mic.users.count - 1)").font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(.gray)
            }
        }
        .fixedSize()
    }
}
