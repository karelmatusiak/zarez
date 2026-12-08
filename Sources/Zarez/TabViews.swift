import SwiftUI
import AppKit
import EventKit

// MARK: - Rychlé přidání

enum QuickAddPreview {
    static func describe(_ r: QuickAddResult, l: L10n) -> String {
        var parts: [String] = [l.t(r.kind == .event ? "quick.event" : "quick.reminder")]
        if let s = r.start {
            let date: String
            let cal = Calendar.current
            if cal.isDateInToday(s) { date = l.t("quick.today") }
            else if cal.isDateInTomorrow(s) { date = l.t("quick.tomorrow") }
            else { date = s.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(l.locale)) }
            var t = date
            if r.hasTime {
                t += " " + s.formatted(.dateTime.hour().minute().locale(l.locale))
                if let e = r.end { t += "–" + e.formatted(.dateTime.hour().minute().locale(l.locale)) }
            }
            parts.append(t)
        }
        if let list = r.listName { parts.append("@" + list) }
        if r.priority > 0 { parts.append("!") }
        return parts.joined(separator: " · ")
    }
}

struct QuickAddField: View {
    @EnvironmentObject var events: EventService
    @EnvironmentObject var model: NotchModel
    @EnvironmentObject var l: L10n
    @State private var text = ""
    @State private var forcedKind: QuickAddResult.Kind?

    private var parsed: QuickAddResult? {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        var r = QuickAddParser.parse(text)
        if let k = forcedKind { r.kind = k }
        return r
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill").foregroundStyle(.orange)
                TextField(l.t("quick.placeholder"), text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onSubmit(save)
                    .onChange(of: text) { _, new in if new.isEmpty { forcedKind = nil } }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.08)))

            if let r = parsed {
                HStack(spacing: 6) {
                    Button {
                        forcedKind = (r.kind == .event) ? .reminder : .event
                    } label: {
                        Image(systemName: r.kind == .event ? "calendar" : "checkmark.circle")
                    }
                    .buttonStyle(.plain)
                    .help(l.t("quick.toggleKind"))
                    Text("„\(r.title)“").fontWeight(.medium)
                    Text(QuickAddPreview.describe(r, l: l)).foregroundStyle(.gray)
                    Spacer()
                    Text("↩︎").foregroundStyle(.gray)
                }
                .font(.system(size: 10.5))
                .padding(.horizontal, 6)
                .lineLimit(1)
            }
        }
    }

    private func save() {
        guard let r = parsed else { return }
        do {
            try events.add(r)
            text = ""
            model.show(toast: l.t("quick.saved"))
        } catch {
            model.show(toast: l.t("quick.noAccess"), seconds: 3)
            events.requestAccess()
        }
    }
}

// MARK: - Úkoly (Připomínky)

struct TasksView: View {
    @EnvironmentObject var events: EventService
    @EnvironmentObject var l: L10n
    @AppStorage("showOverdue") private var showOverdue = true
    @State private var collapsed: Set<String> = []

    var body: some View {
        VStack(spacing: 6) {
            QuickAddField()
            if !events.remindersAccess {
                Spacer()
                Button(l.t("cal.grant")) { events.requestAccess() }
                Spacer()
            } else if events.overdue.isEmpty && events.today.isEmpty && events.upcoming.isEmpty {
                Spacer()
                Label(l.t("tasks.allDone"), systemImage: "sparkles").foregroundStyle(.gray)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if !events.overdue.isEmpty {
                            section("overdue", l.t("tasks.overdue"), events.overdue, color: .red, hidden: !showOverdue) {
                                Button { showOverdue.toggle() } label: {
                                    Image(systemName: showOverdue ? "eye" : "eye.slash")
                                }
                                .buttonStyle(.plain).help(l.t("tasks.toggleOverdue"))
                            }
                        }
                        section("today", l.t("tasks.today"), events.today, color: .orange)
                        section("upcoming", l.t("tasks.upcoming"), events.upcoming, color: .gray)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ id: String, _ title: String, _ items: [EKReminder], color: Color, hidden: Bool = false,
                         @ViewBuilder accessory: () -> some View = { EmptyView() }) -> some View {
        if !items.isEmpty {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.snappy) { if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) } }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(collapsed.contains(id) || hidden ? 0 : 90))
                            .font(.system(size: 9, weight: .bold))
                        Text("\(title) (\(items.count))").font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(color)
                }
                .buttonStyle(.plain)
                accessory().font(.system(size: 10)).foregroundStyle(.gray)
                Spacer()
            }
            .padding(.top, 4)
            if !collapsed.contains(id) && !hidden {
                ForEach(items, id: \.calendarItemIdentifier) { ReminderRow(reminder: $0) }
            }
        }
    }
}

struct ReminderRow: View {
    let reminder: EKReminder
    @EnvironmentObject var events: EventService
    @EnvironmentObject var l: L10n
    @State private var done = false
    @State private var burst = 0

    var body: some View {
        HStack(spacing: 8) {
            Button {
                guard !done else { return }
                done = true
                burst += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { events.complete(reminder) }
            } label: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(Color(nsColor: reminder.calendar?.color ?? .systemOrange))
                    .overlay(ConfettiBurst(trigger: burst))
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, -4)
            .help(l.t("cal.complete")).accessibilityLabel("\(l.t("cal.complete")): \(reminder.title ?? "")")

            Text(reminder.title ?? "")
                .font(.system(size: 12))
                .foregroundStyle(done ? .gray : .white)
                .lineLimit(1)
            if reminder.priority == 1 { Text("!").foregroundStyle(.red).font(.system(size: 12, weight: .bold)) }
            Spacer()
            if let d = EventService.due(reminder) {
                Text(dueText(d)).font(.system(size: 10)).foregroundStyle(.gray)
            }
        }
        .padding(.vertical, 2)
        .padding(.leading, 14)
        .opacity(done ? 0.6 : 1)
    }

    private func dueText(_ d: Date) -> String {
        let cal = Calendar.current
        let time = EventService.hasDueTime(reminder) ? " " + d.formatted(.dateTime.hour().minute().locale(l.locale)) : ""
        if cal.isDateInToday(d) { return time.isEmpty ? l.t("quick.today") : String(time.dropFirst()) }
        if cal.isDateInTomorrow(d) { return l.t("quick.tomorrow") + time }
        let base = d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(l.locale)) + time
        let wd = CzechCalendar.workdays(until: d)
        guard wd > 0 else { return base }
        let unit = l.isCzech ? CzechCalendar.plural(wd, "prac. den", "prac. dny", "prac. dní") : (wd == 1 ? "workday" : "workdays")
        return base + " · \(wd) \(unit)"
    }
}

/// Malé konfety při odškrtnutí úkolu.
struct ConfettiBurst: View {
    var trigger: Int
    @State private var animate = false
    private let colors: [Color] = [.orange, .pink, .yellow, .green, .blue, .purple]

    var body: some View {
        ZStack {
            ForEach(0..<14, id: \.self) { i in
                let angle = Double(i) / 14 * 2 * .pi
                let dist: CGFloat = animate ? CGFloat(18 + (i % 3) * 7) : 0
                Circle()
                    .fill(colors[i % colors.count])
                    .frame(width: 4, height: 4)
                    .offset(x: cos(angle) * dist, y: sin(angle) * dist)
                    .opacity(animate ? 0 : (trigger > 0 ? 1 : 0))
            }
        }
        .allowsHitTesting(false)
        .onChange(of: trigger) { _, _ in
            animate = false
            withAnimation(.easeOut(duration: 0.7)) { animate = true }
        }
    }
}

// MARK: - Schránka

struct ClipboardView: View {
    @EnvironmentObject var clipboard: ClipboardStore
    @EnvironmentObject var model: NotchModel
    @EnvironmentObject var l: L10n
    @State private var search = ""
    @State private var pinnedOnly = false
    @State private var selected: Set<UUID> = []

    private var filtered: [Clip] {
        let q = QuickAddParser.fold(search)
        return clipboard.clips
            .filter { !pinnedOnly || $0.pinned }
            .filter { q.isEmpty || QuickAddParser.fold($0.preview).contains(q) }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.gray)
                    TextField(l.t("clip.search"), text: $search).textFieldStyle(.plain)
                }
                .font(.system(size: 12))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08)))

                Picker(l.t("clip.filter"), selection: $pinnedOnly) {
                    Text(l.t("clip.recent")).tag(false)
                    Text(l.t("clip.pinned")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 170)

                if selected.count > 1 {
                    Button(l.t("clip.copyTogether", selected.count)) {
                        let items = clipboard.clips.filter { selected.contains($0.id) }
                        clipboard.copy(items)
                        selected = []
                        model.show(toast: l.t("clip.copied"))
                    }
                    .controlSize(.small)
                }
            }

            if filtered.isEmpty {
                Spacer()
                Text(l.t(clipboard.clips.isEmpty ? "clip.empty" : "clip.noMatch")).font(.caption).foregroundStyle(.gray)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(filtered.prefix(150)) { clip in
                            ClipRow(clip: clip, selected: selected.contains(clip.id)) { cmd in
                                if cmd {
                                    if selected.contains(clip.id) { selected.remove(clip.id) } else { selected.insert(clip.id) }
                                } else {
                                    selected = []
                                    model.close()
                                    if !clipboard.paste([clip]) { model.show(toast: l.t("clip.copied")) }
                                }
                            }
                        }
                    }
                }
            }
        }
        .onExitCommand { selected = [] }
    }
}

struct ClipRow: View {
    let clip: Clip
    let selected: Bool
    let onTap: (_ commandKey: Bool) -> Void
    @EnvironmentObject var clipboard: ClipboardStore
    @EnvironmentObject var l: L10n
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 18, height: 18)
            if clip.kind == .image, let img = clipboard.image(for: clip) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Text(clip.preview).font(.system(size: 12)).lineLimit(1)
                    .foregroundStyle(clip.kind == .link ? Color.cyan : .white)
            }
            Spacer(minLength: 6)
            Text(clip.date.formatted(.relative(presentation: .numeric, unitsStyle: .narrow).locale(l.locale)))
                .font(.system(size: 9.5)).foregroundStyle(.gray)
            Button { clipboard.togglePin(clip) } label: {
                Image(systemName: clip.pinned ? "pin.fill" : "pin").font(.system(size: 10))
                    .foregroundStyle(clip.pinned ? .orange : .gray)
                    .frame(width: 22, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, -5)
            .help(l.t(clip.pinned ? "clip.unpin" : "clip.pin")).accessibilityLabel(l.t(clip.pinned ? "clip.unpin" : "clip.pin"))
            .opacity(hover || clip.pinned ? 1 : 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.accentColor.opacity(0.45) : hover ? Color.white.opacity(0.08) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { onTap(NSEvent.modifierFlags.contains(.command)) }
        .contextMenu {
            Button(l.t("palette.copy")) { clipboard.copy([clip]) }
            Button(l.t(clip.pinned ? "clip.unpin" : "clip.pin")) { clipboard.togglePin(clip) }
            if clip.kind == .link, let s = clip.text, let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)) {
                Button(l.t("shelf.open")) { NSWorkspace.shared.open(u) }
            }
            Divider()
            Button(l.t("clip.delete"), role: .destructive) { clipboard.delete([clip.id]) }
        }
    }

    @ViewBuilder private var icon: some View {
        if let id = clip.appBundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
        } else {
            Image(systemName: clip.kind == .link ? "link" : clip.kind == .file ? "doc" : clip.kind == .image ? "photo" : "text.alignleft")
                .foregroundStyle(.gray)
        }
    }
}

// MARK: - Pomodoro / Focus

struct TimerView: View {
    @EnvironmentObject var pomodoro: PomodoroTimer
    @EnvironmentObject var events: EventService
    @EnvironmentObject var l: L10n

    private var color: Color { pomodoro.phase == .work ? .orange : .mint }

    var body: some View {
        HStack(spacing: 22) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 8)
                Circle().trim(from: 0, to: pomodoro.progress)
                    .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 1), value: pomodoro.progress)
                VStack(spacing: 2) {
                    Text(pomodoro.display).font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                    Text(l.t(pomodoro.phase == .work ? "timer.work" : "timer.rest")).font(.caption2).foregroundStyle(color)
                }
            }
            .frame(width: 130, height: 130)

            VStack(alignment: .leading, spacing: 10) {
                Menu {
                    Button(l.t("timer.noTask")) { pomodoro.task = nil }
                    let tasks = events.overdue + events.today + events.upcoming
                    if !tasks.isEmpty { Divider() }
                    ForEach(tasks.prefix(15), id: \.calendarItemIdentifier) { r in
                        Button(r.title ?? "") { pomodoro.task = r.title }
                    }
                } label: {
                    Label(pomodoro.task ?? l.t("timer.pickTask"), systemImage: "scope").lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .foregroundStyle(pomodoro.task == nil ? .gray : .white)

                HStack(spacing: 8) {
                    Button(l.t(pomodoro.isRunning ? "timer.pause" : "timer.start")) { pomodoro.toggle() }
                        .tint(color).buttonStyle(.borderedProminent)
                    Button(l.t("timer.reset")) { pomodoro.reset() }
                    Button(l.t("timer.skip")) { pomodoro.skip() }
                }
                Text(l.t("timer.sessions", pomodoro.completedToday)).font(.caption).foregroundStyle(.gray)
                ProjectClockRow().padding(.top, 2)
            }

            Spacer(minLength: 0)
            WeekChart(week: pomodoro.week, color: .orange).frame(width: 150, height: 110)
        }
        .padding(.leading, 12)
    }
}

/// Graf soustředění za posledních 7 dní.
struct WeekChart: View {
    let week: [(date: Date, count: Int)]
    let color: Color
    @EnvironmentObject var l: L10n

    var body: some View {
        let maxV = max(week.map(\.count).max() ?? 1, 1)
        VStack(alignment: .leading, spacing: 4) {
            Text(l.t("timer.week")).font(.caption2).foregroundStyle(.gray)
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(week, id: \.date) { d in
                    VStack(spacing: 3) {
                        if d.count > 0 { Text("\(d.count)").font(.system(size: 8)).foregroundStyle(.gray) }
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Calendar.current.isDateInToday(d.date) ? color : color.opacity(0.45))
                            .frame(width: 14, height: max(3, CGFloat(d.count) / CGFloat(maxV) * 60))
                        // Dvě písmena („po“, „út“ / „Mo“, „Tu“): jedno písmeno dá „S Č P S N P Ú“.
                        Text(d.date.formatted(.dateTime.weekday(.short).locale(l.locale)))
                            .font(.system(size: 9)).foregroundStyle(.gray).fixedSize().frame(width: 14)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

// MARK: - Police

struct ShelfView: View {
    @EnvironmentObject var shelf: ShelfStore
    @EnvironmentObject var zarek: ZarekBrain
    @EnvironmentObject var l: L10n
    @State private var targeted = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .foregroundStyle(targeted ? Color.accentColor : Color.white.opacity(0.25))
                .background(RoundedRectangle(cornerRadius: 16).fill(targeted ? Color.accentColor.opacity(0.12) : .clear))

            if shelf.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 26)).foregroundStyle(.gray)
                    Text(l.t("shelf.drop")).font(.headline)
                    Text(l.t("shelf.dropHint")).font(.caption).foregroundStyle(.gray)
                }
            } else {
                VStack(spacing: 4) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(shelf.items, id: \.self) { ShelfItemView(url: $0) }
                        }
                        .padding(.horizontal, 12)
                    }
                    HStack {
                        Spacer()
                        Button(l.t("shelf.clear")) { withAnimation { shelf.clear() } }
                            .buttonStyle(.plain).font(.caption).foregroundStyle(.gray)
                    }
                    .padding(.horizontal, 12)
                }
                .padding(.top, 10).padding(.bottom, 6)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            let accepted = shelf.handleDrop(providers)
            if accepted { zarek.fileSwallowed() }                      // Zářek ho „spolkne“
            return accepted
        }
        .onChange(of: targeted) { _, over in zarek.fileHover(over) }    // pusu dokořán, dokud soubor visí nad policí
        .onDisappear { zarek.fileHover(false) }
        .onAppear { shelf.prune() }
    }
}

struct ShelfItemView: View {
    let url: URL
    @EnvironmentObject var shelf: ShelfStore
    @EnvironmentObject var l: L10n
    @State private var hover = false

    /// Jméno s nenápadnými místy pro zalomení (před příponou, za podtržítkem a tečkou): řádek se pak zlomí
    /// tam, ne uprostřed přípony („…dm / g“). Příliš dlouhé jméno se zkrátí uprostřed a přípona zůstane.
    nonisolated static func displayName(_ name: String) -> String {
        let ns = name as NSString
        let ext = ns.pathExtension, stem = ns.deletingPathExtension
        let soft = "\u{200B}"
        let broken = stem.replacingOccurrences(of: "_", with: "_" + soft).replacingOccurrences(of: ".", with: "." + soft)
        return ext.isEmpty || stem.isEmpty ? broken : broken + soft + "." + ext
    }

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().frame(width: 52, height: 52)
                .overlay(alignment: .topTrailing) {
                    // Samo přidané ze Stažených souborů (po dni z police zase zmizí).
                    if shelf.isDownloaded(url) {
                        Image(systemName: "arrow.down.circle.fill").font(.system(size: 13))
                            .foregroundStyle(.white, Theme.success).offset(x: 4, y: -3)
                            .help(l.t("shelf.fromDownloads"))
                    }
                }
            Text(Self.displayName(url.lastPathComponent))
                .font(.caption2).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
                .frame(width: 76)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 10).fill(hover ? Color.white.opacity(0.1) : .clear))
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .contextMenu {
            Button(l.t("shelf.open")) { NSWorkspace.shared.open(url) }
            Button(l.t("shelf.reveal")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button(l.t("shelf.airdrop")) { NSSharingService(named: .sendViaAirDrop)?.perform(withItems: [url]) }
            Button(l.t("shelf.copyPath")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
            Divider()
            Button(l.t("shelf.remove"), role: .destructive) { withAnimation { shelf.remove(url) } }
        }
        .help(url.path)
    }
}

// MARK: - Poznámka

struct NoteView: View {
    @AppStorage("note") private var note = ""
    @EnvironmentObject var l: L10n

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $note)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.07)))
            if note.isEmpty {
                Text(l.t("note.placeholder")).foregroundStyle(.gray).padding(.horizontal, 12).padding(.vertical, 6)
                    .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - MHD (PID)

struct TransitView: View {
    @EnvironmentObject var transit: TransitService
    @EnvironmentObject var l: L10n

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "tram.fill").foregroundStyle(.red)
                Text(transit.stop?.name ?? transit.idosStop ?? l.t("pid.title")).font(.headline)
                if let m = transit.stop?.municipality, m != "Praha" { Text(m).font(.caption).foregroundStyle(.gray) }
                Spacer()
                if let u = transit.updated {
                    Text(u.formatted(.dateTime.hour().minute().second().locale(l.locale))).font(.caption2).foregroundStyle(.gray)
                }
                Button { AppDelegate.shared.openSettings(page: .places, scrollTo: "pid") } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.plain).foregroundStyle(.gray).help(l.t("pid.change")).accessibilityLabel(l.t("pid.change"))
            }
            .onAppear { transit.refreshIfStale() }
            if let lv = transit.leave {
                TimelineView(.periodic(from: .now, by: 15)) { ctx in
                    let min = Int((lv.leaveAt.timeIntervalSince(ctx.date) / 60).rounded(.up))
                    HStack(spacing: 6) {
                        Image(systemName: "figure.walk").foregroundStyle(.orange)
                        Text(min <= 0 ? l.t("leave.goNow", lv.line) : l.t("leave.inMin", min, lv.line))
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("→ \(lv.headsign)").font(.system(size: 11)).foregroundStyle(.gray).lineLimit(1)
                    }
                }
            }
            if transit.stop == nil, let idos = transit.idosStop {
                VStack(spacing: 8) {
                    Spacer()
                    Text(l.t("idos.text")).font(.callout).foregroundStyle(.gray).multilineTextAlignment(.center)
                    Button(l.t("idos.open", idos)) { if let u = TransitService.idosURL(idos) { NSWorkspace.shared.open(u) } }
                        .buttonStyle(.borderedProminent).tint(.red).controlSize(.regular)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
            switch transit.problem {
            case .noKey?: message(l.t("pid.noKey"), button: l.t("pid.setup")) { AppDelegate.shared.openSettings(page: .places, scrollTo: "pid") }
            case .noStop?: message(l.t("pid.noStop"), button: l.t("pid.pickStop")) { AppDelegate.shared.openSettings(page: .places, scrollTo: "pid") }
            case .badKey?: message(l.t("pid.badKey"), button: l.t("pid.setup")) { AppDelegate.shared.openSettings(page: .places, scrollTo: "pid") }
            case .network?: message(l.t("pid.network"), button: l.t("update.retry")) { transit.refresh() }
            case nil:
                if transit.departures.isEmpty {
                    Spacer(); Text(l.t("pid.none")).font(.caption).foregroundStyle(.gray).frame(maxWidth: .infinity); Spacer()
                } else {
                    TimelineView(.periodic(from: .now, by: 15)) { ctx in
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], spacing: 5) {
                            ForEach(transit.departures.prefix(8)) { DepartureRow(d: $0, now: ctx.date) }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            }
            if transit.stop?.isTransitous == true {
                HStack(spacing: 10) {
                    Spacer()
                    Button(l.t("pid.openIdos")) { if let s = transit.stop, let u = TransitService.idosURL(s.name) { NSWorkspace.shared.open(u) } }
                    Button(l.t("pid.attribution")) { NSWorkspace.shared.open(TransitService.sourcesURL) }
                }
                .buttonStyle(.plain).font(.system(size: 9.5)).foregroundStyle(.gray)
            }
        }
        .onAppear { transit.refresh() }
    }

    private func message(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Spacer()
            Text(text).font(.callout).foregroundStyle(.gray).multilineTextAlignment(.center)
            Button(button, action: action).controlSize(.small)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

struct DepartureRow: View {
    let d: TransitService.Departure
    let now: Date
    @EnvironmentObject var l: L10n

    var body: some View {
        let min = Int((d.time.timeIntervalSince(now) / 60).rounded(.down))
        HStack(spacing: 8) {
            Text(d.line)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(d.textColor)
                .frame(minWidth: 30).padding(.vertical, 3).padding(.horizontal, 4)
                .background(RoundedRectangle(cornerRadius: 5).fill(d.color))
            VStack(alignment: .leading, spacing: 0) {
                Text(d.headsign).font(.system(size: 12, weight: .medium)).lineLimit(1)
                HStack(spacing: 4) {
                    if !Calendar.current.isDate(d.time, inSameDayAs: now) {
                        Text(d.time.formatted(.dateTime.weekday(.abbreviated).locale(l.locale)))
                    }
                    Text(d.time.formatted(.dateTime.hour().minute().locale(l.locale)))
                    if d.realTime { Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(.green).help(l.t("pid.live")) }
                    if let p = d.platform, !p.isEmpty { Text("· \(l.t("pid.platform")) \(p)") }
                    if let dl = d.delayMinutes, dl > 0 { Text("+\(dl) min").foregroundStyle(.red) }
                }
                .font(.system(size: 9.5)).foregroundStyle(.gray)
            }
            Spacer(minLength: 4)
            Text(d.cancelled ? l.t("pid.cancelled") : min <= 0 ? l.t("meeting.now") : min >= 60 ? d.time.formatted(.dateTime.hour().minute().locale(l.locale)) : l.t("meeting.inMin", min))
                .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(min <= 2 ? .orange : .white)
        }
    }
}

// MARK: - Výstraha ČHMÚ

struct WarningLine: View {
    let warning: WeatherService.Warning
    let more: Int
    @EnvironmentObject var l: L10n

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(warning.color)
            Text(warning.event).foregroundStyle(warning.color)
            if let e = warning.expires {
                Text(l.t("chmi.until", e.formatted(.dateTime.weekday(.abbreviated).hour().locale(l.locale)))).foregroundStyle(.gray)
            }
            if more > 0 { Text("+\(more)").foregroundStyle(.gray) }
        }
        .font(.caption).lineLimit(1)
        .help([warning.area, warning.description, warning.instruction].filter { !$0.isEmpty }.joined(separator: "\n\n"))
        .onTapGesture { if let u = URL(string: "https://vystrahy-cr.chmi.cz/") { NSWorkspace.shared.open(u) } }
    }
}
