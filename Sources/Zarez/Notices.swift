// Část převzata z Nosy Notch (https://github.com/ddkbs/nosynotch), Notices.swift a Views/NoticeView.swift
// Copyright (c) 2026 David Kubus · MIT License · upraveno pro Zářez
import AppKit
import SwiftUI
import IOBluetooth

/// Krátké systémové chvilky, které zavřený výřez ukáže na pár sekund: nabíječka, slabá baterie, sluchátka.
enum Notice: Equatable {
    case charging(percent: Int)
    case lowBattery(percent: Int)
    case device(name: String, symbol: String, batteries: [Battery])
    /// Nově stažené soubory (na polici).
    case download(names: [String], path: String)
    /// Mikrofon ztlumený / zapnutý (zkratkou).
    case mic(muted: Bool)
    /// Začíná nejlevnější blok elektřiny (cena v Kč/kWh nebo €/MWh).
    case power(price: String)
    /// Změna stavu zásilky („k vyzvednutí“, „doručeno“).
    case parcel(name: String, state: String)

    struct Battery: Equatable, Hashable {
        let label: String
        let percent: Int
    }

    var seconds: TimeInterval {
        switch self {
        case .charging, .device, .download, .mic: return 4
        case .lowBattery, .power, .parcel: return 6
        }
    }
}

// MARK: - Sluchátka přes Bluetooth

/// Připojení sluchátek: název, ikona a baterie (AirPods hlásí levé / pravé / pouzdro).
@MainActor
final class HeadphoneMonitor: NSObject {
    var onNotice: ((Notice) -> Void)?
    private var notification: IOBluetoothUserNotification?
    private var startedAt = Date()

    static var enabled: Bool { UserDefaults.standard.bool(forKey: "headphoneNotices") }

    func start() {
        guard notification == nil, Self.enabled else { return }
        startedAt = Date()
        notification = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(connected(_:device:)))
    }

    func stop() {
        notification?.unregister()
        notification = nil
    }

    @objc private func connected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        // Registrace nahlásí všechna už připojená zařízení – to není novinka.
        guard Date().timeIntervalSince(startedAt) > 3, Self.enabled else { return }
        guard device.deviceClassMajor == UInt32(kBluetoothDeviceClassMajorAudio) else { return }
        let name = device.name ?? "Headphones"
        // Úrovně baterie dorazí chvilku po připojení.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                self?.onNotice?(.device(name: name, symbol: Self.symbol(for: name), batteries: Self.batteries(of: device)))
            }
        }
    }

    static func symbol(for name: String) -> String {
        let n = name.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("beats") { return "beats.headphones" }
        return "headphones"
    }

    /// IOBluetooth zná baterii AirPods, ale nedokumentuje ji – ptáme se opatrně.
    static func batteries(of device: IOBluetoothDevice) -> [Notice.Battery] {
        let keys = [("L", "batteryPercentLeft"), ("R", "batteryPercentRight"), ("C", "batteryPercentCase"),
                    ("", "batteryPercentSingle")]
        return keys.compactMap { label, key in
            guard device.responds(to: NSSelectorFromString(key)),
                  let value = (device.value(forKey: key) as? NSNumber)?.intValue, value > 0, value <= 100 else { return nil }
            return Notice.Battery(label: label, percent: value)
        }
    }
}

// MARK: - Zobrazení v zavřeném výřezu

struct NoticeLeading: View {
    let notice: Notice

    var body: some View {
        switch notice {
        case .charging(let p):
            ChargingIcon(percent: p).frame(width: 26, height: 12)
        case .lowBattery(let p):
            BatteryGlyph(percent: p, charging: false).frame(width: 24, height: 11)
                .symbolEffect(.pulse, options: .repeating)
        case .device(_, let symbol, _):
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
        case .download:
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.success)
        case .mic(let muted):
            Image(systemName: muted ? "mic.slash.fill" : "mic.fill").font(.system(size: 13, weight: .medium))
                .foregroundStyle(muted ? Theme.danger : .white)
        case .power:
            Image(systemName: "bolt.fill").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.amber)
        case .parcel:
            Image(systemName: "shippingbox.fill").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.amber)
        }
    }
}

struct NoticeTrailing: View {
    let notice: Notice
    @EnvironmentObject var l: L10n

    var body: some View {
        Group {
            switch notice {
            case .charging(let p):
                Text("\(p) %").foregroundStyle(Theme.success)
            case .lowBattery(let p):
                Text("\(p) %").foregroundStyle(Theme.danger)
            case .device(_, _, let batteries):
                if batteries.isEmpty {
                    Image(systemName: "checkmark").foregroundStyle(Theme.success)
                } else {
                    HStack(spacing: 6) {
                        ForEach(batteries, id: \.self) { b in
                            HStack(spacing: 2) {
                                if !b.label.isEmpty {
                                    Text(b.label).foregroundStyle(.gray).font(.system(size: 9, weight: .bold))
                                }
                                Text("\(b.percent)").foregroundStyle(b.percent <= 20 ? Theme.danger : .white)
                            }
                        }
                    }
                }
            case .download(let names, let path):
                HStack(spacing: 3) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 16, height: 16)
                    if names.count > 1 { Text("+\(names.count - 1)").foregroundStyle(.gray) }
                }
            case .mic(let muted):
                Text(l.t(muted ? "mic.offShort" : "mic.onShort")).foregroundStyle(muted ? Theme.danger : Theme.success)
            case .power(let price):
                Text(price).foregroundStyle(Theme.amber)
            case .parcel(_, let state):
                Text(state).foregroundStyle(Theme.amber)
            }
        }
        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
        .fixedSize()
        .help(help)
    }

    private var help: String {
        switch notice {
        case .charging: return l.t("notice.charging")
        case .lowBattery: return l.t("notice.low")
        case .device(let name, _, _): return name
        case .download(let names, _): return l.t("shelf.downloaded", names.joined(separator: ", "))
        case .mic(let muted): return l.t(muted ? "mic.muted" : "mic.unmuted")
        case .power: return l.t("power.cheapNow")
        case .parcel(let name, let state): return "\(name): \(state)"
        }
    }
}

/// Malá baterie s úrovní nabití.
struct BatteryGlyph: View {
    let percent: Int
    var charging: Bool

    private var color: Color {
        if charging { return Theme.success }
        return percent <= 20 ? Theme.danger : (percent <= 35 ? Theme.amber : .white.opacity(0.85))
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            HStack(spacing: 1) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: h * 0.28).stroke(.white.opacity(0.5), lineWidth: 1)
                    RoundedRectangle(cornerRadius: h * 0.18)
                        .fill(color)
                        .frame(width: max(1.5, (w * 0.9 - 4) * CGFloat(min(100, max(0, percent))) / 100))
                        .padding(2)
                }
                .frame(width: w * 0.9)
                RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.5)).frame(width: w * 0.06, height: h * 0.4)
            }
        }
    }
}

/// Po připojení nabíječky se baterie naplní na svou úroveň a blikne blesk.
struct ChargingIcon: View {
    let percent: Int
    @State private var filled = false

    var body: some View {
        ZStack {
            BatteryGlyph(percent: filled ? percent : 0, charging: true)
            Image(systemName: "bolt.fill")
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.7), radius: 1)
                .scaleEffect(filled ? 1 : 0.3)
                .offset(x: -1)
        }
        .onAppear { withAnimation(.easeOut(duration: 0.9).delay(0.15)) { filled = true } }
    }
}
