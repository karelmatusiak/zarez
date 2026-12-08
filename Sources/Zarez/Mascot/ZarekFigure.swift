import SwiftUI

// Zářek – the little bat who lives in the MacBook notch. He really hangs head-down (feet grip y = 0, ears and hats point
// at the floor, the pompom and the scarf's end dangle), but his FACE is drawn upright for the viewer, as a cartoon creature
// turns its face to you, so every expression reads exactly as drawn. One Canvas per view; all motion is a function of `time`.

// MARK: - Public API

enum ZarekMood: String, CaseIterable {
    case idle, sleepy, sleeping, waking, working, typing, sweating, dizzy, needsYou, happy, shocked, exhausted, grooving
    case giggle, charging
    /// waving: hello when the app starts · hungry: a file is dragged to the shelf · munching: he has just swallowed it
    case waving, hungry, munching
    /// In the closed notch these change only at blink edges (and when `look` changes), so they can redraw on
    /// `TimelineView(ZarekBlinkSchedule())`; the other moods move by themselves and want 20–30 fps (grooving: 15 is plenty).
    var isCalmInNotch: Bool { [.idle, .sleepy, .typing, .sweating, .exhausted, .charging].contains(self) }

    /// The mood as VoiceOver reads it, in the app's own language (Zářez L10n, keys `zarek.mood.<case>`).
    var localizedName: String { L10n.shared.t("zarek.mood.\(rawValue)") }
}

/// Wardrobe. Hats sit on the crown – at the bottom, since he hangs head-down – and are slipping off it; the bow tie comes
/// with a shirt-front on his tummy, the bow is tied round his left ear (the right one has his notch).
enum ZarekAccessory: String, CaseIterable, Identifiable {
    case none, headphones, glasses, bow, bowTie, scarf, beanie, partyHat, crown, halo
    var id: String { rawValue }
    /// Worn under his chin (on the upside-down crown), where the typing keyboard goes: with these it moves beside his cheek.
    fileprivate var underChin: Bool { [.headphones, .beanie, .partyHat, .crown, .halo].contains(self) }
}

/// Dressed by the situation, on top of the wardrobe: the weather (umbrella, sunglasses, a winter scarf) and Czech holidays
/// (Mikuláš's mitre and crozier, a Christmas hat, a party hat with a sparkler on New Year's Eve, an Easter pomlázka).
struct ZarekOutfit: Equatable {
    enum Hat: String { case mitre, santa, party }
    enum Held: String { case umbrella, crozier, sparkler, pomlazka }
    var hat: Hat?
    var held: Held?
    var sunglasses = false
    var scarf = false
    static let none = ZarekOutfit()

    /// What's left of the wardrobe item: a situational hat takes the head (the party hat simply is one), sunglasses
    /// replace glasses, the winter scarf takes the neck from the bow tie.
    func resolve(_ item: ZarekAccessory) -> ZarekAccessory {
        if hat == .party { return .partyHat }
        if hat != nil, [.headphones, .beanie, .partyHat, .crown, .halo].contains(item) { return .none }
        if sunglasses, item == .glasses { return .none }
        if scarf, item == .bowTie { return .none }
        return item
    }
}

/// Fur colours. `night` is near-black fur whose rim light, inner ears and blush take the agent `tint`.
enum ZarekColor: String, CaseIterable, Identifiable {
    case dusk, night, cocoa, lavender, peach, snow
    var id: String { rawValue }
}

/// The whole bat, hanging head-down by its feet from the TOP edge of its box; scales uniformly into any frame (top-aligned).
/// Don't clip it: at 46 × 58 pt the toe claws hook ≤ 1.5 pt over the edge, wing tips and extras swing ≤ 3 pt past the sides,
/// a hat dangles ≤ 6 pt below. Only his head and body take clicks (a pet) – never that overflow or the empty corners.
/// `look` is animatable: smooth the pointer with `.animation(.spring, value: look)` on the figure.
struct ZarekFigure: View, Animatable {
    var mood: ZarekMood
    var look: CGSize = .zero            // pointer direction: width -1…1, height -0.2 (slightly up) … 1 (far below)
    var accessory: ZarekAccessory = .none
    var outfit: ZarekOutfit = .none     // weather and holidays, over the wardrobe
    var color: ZarekColor = .dusk
    var tint: Color                     // accent of the active agent; used sparingly
    /// Seconds: pass `context.date.timeIntervalSinceReferenceDate`, the clock his blinks and `ZarekBlinkSchedule` run on.
    /// Every animation is a pure function of it, so the same time always renders the same frame.
    var time: TimeInterval
    static let designSize = figureBox
    @Environment(\.zarekFlightProgress) private var flight
    nonisolated var animatableData: CGSize.AnimatableData { get { look.animatableData } set { look.animatableData = newValue } }

    init(mood: ZarekMood, look: CGSize = .zero, accessory: ZarekAccessory = .none, outfit: ZarekOutfit = .none,
         color: ZarekColor = .dusk, tint: Color, time: TimeInterval) {
        self.mood = mood; self.look = look; self.accessory = accessory; self.outfit = outfit; self.color = color
        self.tint = tint; self.time = time
    }

    var body: some View {
        let worn = outfit.resolve(accessory)
        // A held prop goes away while he sleeps in his cocoon, types (claws on the keys) or flies into the notch.
        let holds = outfit.held != nil && mood != .sleeping && mood != .typing && flight > 0.9
        let pose = ZarekPose(mood, t: time, look: look, flight: flight, sideBoard: worn.underChin || outfit.hat != nil,
                             holding: holds)
        let painter = ZarekPainter(p: pose, pal: ZarekPalette(color, tint: tint), mood: mood, accessory: worn,
                                   outfit: outfit, holds: holds, tint: tint, t: time, flight: flight)
        ZarekCanvas(design: figureBox, margin: 14, top: true, hit: ZarekHitShape()) { painter.draw(&$0) }
            .accessibilityElement(children: .ignore).accessibilityLabel("Zářek").accessibilityValue(mood.localizedName)
    }
}

/// Only the eyes, peeking out of the closed black notch. Designed for 30 × 18 pt on pure black; nothing leaves the frame.
/// `look` is animatable here too.
struct ZarekNotchEyes: View, Animatable {
    var mood: ZarekMood
    var look: CGSize = .zero
    var tint: Color
    /// Seconds on the same clock as the figure: `context.date.timeIntervalSinceReferenceDate`.
    var time: TimeInterval
    /// Sunny: the eyes peek out from behind dark lenses.
    var sunglasses = false
    nonisolated var animatableData: CGSize.AnimatableData { get { look.animatableData } set { look.animatableData = newValue } }
    var body: some View {
        let painter = ZarekNotchPainter(mood: mood, look: look, tint: tint, t: time, sunglasses: sunglasses)
        ZarekCanvas(design: CGSize(width: 30, height: 18), margin: 0, top: false, hit: Rectangle()) { painter.draw(&$0) }
            .clipped()
            .accessibilityElement(children: .ignore).accessibilityLabel("Zářek").accessibilityValue(mood.localizedName)
    }
}

/// Deterministic blinking: a 0.15 s blink at a hashed moment of every 4.4 s slot, a quick double blink in ~22 % of them.
enum ZarekTime {
    private static let slot = 4.4, length = 0.15
    private static func starts(slot n: Double, seed: Double) -> [Double] {
        let first = n * slot + 0.35 + hash(n + seed * 17.17) * 3.2
        return hash(n * 1.618 + seed + 5.2) > 0.78 ? [first, first + 0.34] : [first]
    }
    static func isBlinking(_ t: TimeInterval, seed: Double = 0) -> Bool {
        starts(slot: floor(t / slot), seed: seed).contains { t >= $0 && t < $0 + length }
    }
    /// The first moment after `t` at which `isBlinking` flips (a hair past the edge, so it already reads the new state).
    static func nextBlinkEdge(after t: TimeInterval, seed: Double = 0) -> TimeInterval {
        var n = floor(t / slot)
        while true {
            if let e = starts(slot: n, seed: seed).flatMap({ [$0, $0 + length] }).first(where: { $0 > t }) { return e + 0.0005 }
            n += 1
        }
    }
}

/// TimelineSchedule that fires only at blink edges – for the calm moods in the notch (`ZarekMood.isCalmInNotch`).
/// Its edges are computed on `date.timeIntervalSince(epoch)`, so pass exactly that as `time` – with the default epoch,
/// `context.date.timeIntervalSinceReferenceDate`. On any other clock the redraws miss the blinks and the eyes stick shut.
struct ZarekBlinkSchedule: TimelineSchedule {
    var epoch = Date(timeIntervalSinceReferenceDate: 0)
    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var next = startDate
        return AnyIterator { [epoch] in
            defer { next = epoch.addingTimeInterval(ZarekTime.nextBlinkEdge(after: next.timeIntervalSince(epoch))) }
            return next
        }
    }
}

private struct ZarekFlightKey: EnvironmentKey { static let defaultValue: Double = 1 }
extension EnvironmentValues {
    /// 1 = hanging, 0 = flown up into the notch. Set by `ZarekFlight`; the figure folds its wings and flutters with it.
    var zarekFlightProgress: Double { get { self[ZarekFlightKey.self] } set { self[ZarekFlightKey.self] = newValue } }
}

/// Transition helper: progress 1 = hanging, 0 = flown up into the notch (invisible). Closing, the wings fold (1 → 0.62), then
/// he flutters up into the black edge, clipped there and darkening; opening plays it backwards, an overshoot > 1 is a bungee.
/// The lift (1.3 × the frame height) also covers a hat dangling 6 pt below the frame and the stretch of the flight, so by
/// p ≈ 0.05 nothing of him is left under the edge.
struct ZarekFlight: ViewModifier, Animatable {
    var progress: Double
    nonisolated var animatableData: Double { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        let p = progress, rise = smooth((0.62 - p) / 0.62), sx = 1 - 0.2 * rise, sy = 1 + 0.08 * rise
        content
            .environment(\.zarekFlightProgress, p)
            .visualEffect { v, g in v.scaleEffect(x: sx, y: sy, anchor: .top).offset(y: -g.size.height * 1.3 * rise) }
            .clipShape(ZarekBelowEdge(active: p < 0.999))   // while flying, nothing shows above the edge
            .opacity(p <= 0.001 ? 0 : 1)
    }
}

/// Everything below the top edge (sideways and downwards it never clips); inactive, it clips nothing at all.
private struct ZarekBelowEdge: Shape {
    var active: Bool
    func path(in r: CGRect) -> Path { Path(r.insetBy(dx: -500, dy: -500).offsetBy(dx: 0, dy: active ? 500 : 0)) }
}

extension AnyTransition {
    static var zarekFlight: AnyTransition { .modifier(active: ZarekFlight(progress: 0), identity: ZarekFlight(progress: 1)) }
}

// MARK: - Helpers

private let figureBox = CGSize(width: 56, height: 70)
private func fract(_ x: Double) -> Double { x - floor(x) }
private func hash(_ x: Double) -> Double { fract(sin(x * 91.3458 + 47.853) * 43_758.5453) }
private func clamp01(_ x: Double) -> Double { max(0, min(1, x)) }
private func smooth(_ x: Double) -> Double { let c = clamp01(x); return c * c * (3 - 2 * c) }
/// 0 → 1 → 0 over `len` s, once per `period` at a hashed moment (ear flicks).
private func pulse(_ t: Double, period: Double, len: Double, seed: Double) -> Double {
    let n = floor(t / period), u = (t - n * period - 0.3 - hash(n + seed) * (period - len - 0.6)) / len
    return u > 0 && u < 1 ? sin(u * .pi) : 0
}
/// The pointer, clamped; looking up (negative height) is amplified so the small upward range still shows.
private func clampLook(_ l: CGSize) -> CGSize {
    let h = max(-0.2, min(1, l.height))
    return CGSize(width: max(-1, min(1, l.width)), height: h < 0 ? h * 2.5 : h)
}
private func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
private func polar(_ c: CGPoint, _ deg: Double, _ r: CGFloat) -> CGPoint {
    pt(c.x + cos(deg * .pi / 180) * r, c.y + sin(deg * .pi / 180) * r)
}
private func mix(_ a: CGPoint, _ b: CGPoint, _ k: CGFloat) -> CGPoint { pt(a.x + (b.x - a.x) * k, a.y + (b.y - a.y) * k) }
private func box(_ c: CGPoint, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h) }
private func oval(_ c: CGPoint, _ w: CGFloat, _ h: CGFloat) -> Path { Path(ellipseIn: box(c, w, h)) }
private func rounded(_ r: CGRect, _ radius: CGFloat) -> Path { Path(roundedRect: r, cornerRadius: radius) }
private func rot(_ deg: Double, about c: CGPoint) -> CGAffineTransform {
    CGAffineTransform(translationX: c.x, y: c.y).rotated(by: deg * .pi / 180).translatedBy(x: -c.x, y: -c.y)
}
private func poly(_ p: [CGPoint], closed: Bool = true) -> Path { Path { $0.addLines(p); if closed { $0.closeSubpath() } } }
/// Continues `path` (now at `a`) with the quad curve a → b bending towards c, with a "zářez" bitten out of it: the curve is
/// split at u0 and u1 (de Casteljau) and a V dips in between, its apex pulled `k` of the way towards `p`.
private func notched(_ path: inout Path, _ a: CGPoint, _ c: CGPoint, _ b: CGPoint, _ u0: CGFloat, _ u1: CGFloat,
                     toward p: CGPoint, by k: CGFloat) {
    func at(_ u: CGFloat) -> CGPoint { mix(mix(a, c, u), mix(c, b, u), u) }
    path.addQuadCurve(to: at(u0), control: mix(a, c, u0))
    path.addLine(to: mix(mix(at(u0), at(u1), 0.5), p, k)); path.addLine(to: at(u1))
    path.addQuadCurve(to: b, control: mix(c, b, u1))
}
private func seg(_ a: CGPoint, _ b: CGPoint) -> Path { poly([a, b], closed: false) }
/// A quadratic curve a → b bending towards c; with `back`, closed by a second curve b → a bending towards it.
private func arc(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, back c2: CGPoint? = nil) -> Path {
    var path = Path(); path.move(to: a); path.addQuadCurve(to: b, control: c)
    if let c2 { path.addQuadCurve(to: a, control: c2); path.closeSubpath() }
    return path
}
private func hex(_ v: UInt32) -> Color {
    Color(red: Double(v >> 16 & 0xFF) / 255, green: Double(v >> 8 & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
}
private func line(_ w: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round) }
private let ink = hex(0x291C33), claw = hex(0xF4ECDF), sides: [CGFloat] = [-1, 1]

/// Fill + dark outline: reads on light and dark backgrounds alike.
private func sticker(_ c: inout GraphicsContext, _ path: Path, _ fill: Color, _ stroke: Color = ink, lw: CGFloat = 0.9) {
    c.fill(path, with: .color(fill)); c.stroke(path, with: .color(stroke), style: line(lw))
}
/// Draws inside `clip` only (stripes, knit, sheen).
private func inside(_ c: GraphicsContext, _ clip: Path, _ draw: (inout GraphicsContext) -> Void) {
    var k = c; k.clip(to: clip); draw(&k)
}
/// A pale curved claw pointing at `deg` (y down), its base centred on `o`; `bend` ±1 curls it to either side.
private func clawPath(_ o: CGPoint, _ deg: Double, _ s: CGFloat, bend: CGFloat = 1) -> Path {
    let u = polar(.zero, deg, s), n = CGPoint(x: -u.y * bend, y: u.x * bend)
    func q(_ a: CGFloat, _ b: CGFloat) -> CGPoint { pt(o.x + u.x * a + n.x * b, o.y + u.y * a + n.y * b) }
    var c = Path(); c.move(to: q(0, -0.85))
    c.addQuadCurve(to: q(2.4, 0.55), control: q(1.7, -0.8)); c.addQuadCurve(to: q(0, 0.85), control: q(1.2, 0.5))
    c.closeSubpath(); return c
}

/// Fits a design box into whatever frame it gets (keeping the aspect ratio); drawings may overflow it by `margin`.
/// The drawing itself never takes clicks, only `hit` inside the frame does – so the overflow can't steal the panel's clicks.
private struct ZarekCanvas<Hit: Shape>: View {
    let design: CGSize, margin: CGFloat, top: Bool, hit: Hit
    let paint: (inout GraphicsContext) -> Void
    var body: some View {
        GeometryReader { geo in
            let s = max(0.001, min(geo.size.width / design.width, geo.size.height / design.height)), m = margin * s
            let ox = (geo.size.width - design.width * s) / 2, oy = top ? 0 : (geo.size.height - design.height * s) / 2
            Canvas { ctx, _ in ctx.translateBy(x: m + ox, y: m + oy); ctx.scaleBy(x: s, y: s); paint(&ctx) }
                .frame(width: geo.size.width + 2 * m, height: geo.size.height + 2 * m).offset(x: -m, y: -m)
                .allowsHitTesting(false)
        }
        .contentShape(hit)
    }
}

/// Where a click pets him: his body and head with a little slack, not the empty corners of his frame.
private struct ZarekHitShape: Shape {
    func path(in r: CGRect) -> Path {
        let s = min(r.width / figureBox.width, r.height / figureBox.height)
        var p = Path(ellipseIn: CGRect(x: 14, y: -1, width: 28, height: 35))                 // feet and body
        p.addEllipse(in: CGRect(x: 7, y: 24.5, width: 42, height: 37))                        // head and ear roots
        return p.applying(CGAffineTransform(translationX: r.minX + (r.width - figureBox.width * s) / 2, y: r.minY)
            .scaledBy(x: s, y: s))
    }
}

// MARK: - Palettes

private struct ZarekPalette {
    var fur, shade, belly, muzzle, membrane, bone, innerEar, line, face, pupil, nose, blush, halo: Color
    var dark = false
    init(_ color: ZarekColor, tint: Color) {
        let c: [UInt32]   // fur, shade, belly, muzzle, wing membrane, finger bones, inner ear, ink, nose, blush
        switch color {
        case .dusk: c = [0x94809C, 0x756380, 0xA995AE, 0xF0E4E1, 0x614D73, 0x8A77A0, 0xF2A1B0, 0x291C33, 0x543854, 0xFF809E]
        case .night: c = [0x2B2633, 0x1C1A21, 0x37313F, 0x4F4759, 0x1A171E, 0x4A4356, 0x000000, 0xF0E8F7, 0x9E8FA8, 0x000000]
        case .cocoa: c = [0x8C6147, 0x704A36, 0xA57D60, 0xF2DCC6, 0x5A3829, 0x82604C, 0xF5A38F, 0x2B1A12, 0x4D2B1F, 0xFF8585]
        case .lavender: c = [0xB8A6E0, 0x9C8ACC, 0xC9BBEB, 0xF7F2FD, 0x826EB8, 0xA898D8, 0xFAB3CC, 0x332452, 0x664785, 0xFF85AD]
        case .peach: c = [0xF5AD8C, 0xE08F6E, 0xF8BFA1, 0xFFF0E5, 0xCC755E, 0xE69C82, 0xEB7A85, 0x4A211A, 0x8C4038, 0xFF7380]
        case .snow: c = [0xF5F2F7, 0xD9D4E3, 0xFBF9FC, 0xFFFFFF, 0xCCC2DE, 0xE4DEEE, 0xFAB3C4, 0x3D334D, 0x8C6B85, 0xFF8CA8]
        }
        fur = hex(c[0]); shade = hex(c[1]); belly = hex(c[2]); muzzle = hex(c[3]); membrane = hex(c[4]); bone = hex(c[5])
        innerEar = hex(c[6]); line = hex(c[7]); face = line; pupil = line; nose = hex(c[8]); blush = hex(c[9])
        halo = .white.opacity(0.14)                          // a faint light rim: the outline survives near-black wallpapers
        if color == .night {  // near-black fur: the agent's colour becomes rim light, inner ears and blush
            dark = true; innerEar = tint; blush = tint; line = tint.opacity(0.95); halo = tint.opacity(0.24); pupil = hex(0x1A141F)
        }
    }
}

// MARK: - Pose

private enum EyeKind { case open, shut, arc, squeeze, spiral }      // shut ‿, arc ∩ (happy), squeeze > <
private enum MouthKind { case cat, smile, grin, o, yawn, wavy, grimace, scream, bleh, hmm, laugh, focus, sing, chew }

private struct WingPose {
    var open = 0.0, wrap = 0.0               // open: 0 folded cloak … 1 spread fan · wrap: the cloak closes in front
    var angle = -40.0, spread = 64.0         // fan: arm direction from the shoulder (0 out, -90 up the body), finger spread
    var length: CGFloat = 19, front = false  // front: drawn over the head (the sleeping cocoon)
    static func fan(_ angle: Double, _ spread: Double, _ length: CGFloat = 19, open: Double = 1) -> WingPose {
        WingPose(open: open, angle: angle, spread: spread, length: length)
    }
}

/// Everything that changes with mood and time, computed once per frame.
private struct ZarekPose {
    var sway = 0.0, stretch: CGFloat = 1, widen: CGFloat = 1         // sway: degrees about the grip point
    var headDX: CGFloat = 0, headDY: CGFloat = 0, headTilt = 0.0
    var wingL = WingPose(), wingR = WingPose(), frontAlpha = 1.0     // frontAlpha: the cocoon's front copy fading in flight
    var earL = 32.0, earR = 32.0, earLen: CGFloat = 1
    var eyes = EyeKind.open, wink: (EyeKind, CGFloat)? = nil     // wink: the right eye's own kind and lid
    var look = CGSize.zero, lid: CGFloat = 0, lidCurve: CGFloat = 0.16, droop: CGFloat = 0     // lidCurve 0: a flat lid
    var eyeScale: CGFloat = 1, pupil: CGFloat = 1, sparkle = false
    var brows = 1.0, browLift: CGFloat = 0, browTilt: CGFloat = 0, browArch: CGFloat = 0.6, browAsym: CGFloat = 0
    var mouth = MouthKind.cat, open: CGFloat = 0.5
    var blush = 0.45, puff = false, cheeks: CGFloat = 0       // cheeks: full of food (munching)

    private mutating func wings(_ w: WingPose) { wingL = w; wingR = w }
    private mutating func ears(_ l: Double, _ r: Double? = nil) { earL = l; earR = r ?? l }

    /// `blinkAt` lets the notch freeze a calm mood (t = 0) while still blinking on the real clock; `sideBoard`: typing
    /// looks at a keyboard beside his left cheek (a hat is under his chin); `holding`: his right wing holds a prop
    /// (umbrella, crozier, sparkler, pomlázka), so whatever that wing did moves to the left one.
    init(_ mood: ZarekMood, t: Double, look: CGSize, flight: Double = 1, blinkAt: Double? = nil, sideBoard: Bool = false,
         holding: Bool = false) {
        let lk = clampLook(look), br = sin(t * 2.0)
        self.look = lk
        sway = sin(t * 1.25) * 3; stretch = 1 + 0.012 * br; headTilt = lk.width * 4
        wingL.wrap = 0.04 + 0.05 * br; wingR.wrap = wingL.wrap
        earL += 15 * pulse(t, period: 6.1, len: 0.34, seed: 1); earR += 15 * pulse(t, period: 7.3, len: 0.34, seed: 2)
        switch mood {
        case .idle: brows = 0
        case .sleepy:   // dozing off: heavy round lids, a slack little "o", the head slowly sinking – and a yawn every 7 s
            let ph = fract(t / 7) * 7, y = ph < 2 ? sin(ph / 2 * .pi) : 0, n = fract(t / 4.4)
            let nod = n < 0.8 ? smooth(n / 0.8) : 1 - smooth((n - 0.8) / 0.2)
            sway = sin(t * 0.75) * 2.2; headDY = 0.2 + 1.6 * nod; blush = 0.3; mouth = y > 0.15 ? .yawn : .o
            open = y > 0.15 ? y : 0.08; lid = 0.5 + 0.44 * y; lidCurve = 0.3; brows = 0; ears(8 + 18 * y - 3 * nod)
            self.look = CGSize(width: lk.width * 0.5, height: lk.height * 0.4 + 0.45)
            if lid > 0.8 { eyes = .shut }                                              // squeezed shut, never hollow "O O"
            wingL.open = 0.4 * y; wingR.open = wingL.open
        case .sleeping:
            let b = sin(t * 1.15); brows = 0; blush = 0.6
            sway = sin(t * 0.55) * 1.2; stretch = 1 + 0.02 * b; widen = 1 + 0.012 * b
            wings(WingPose(wrap: 1, front: true)); ears(12); headTilt = 4; eyes = .shut; mouth = .o; open = 0.2 + 0.12 * b
        case .waking:
            let s = sin(t * 2.2)
            stretch = 1.03 + 0.02 * abs(sin(t * 3.4)); sway = sin(t * 1.4) * 1.6; wingR = .fan(-2 + 3 * s, 72, 19.5)
            wingL = .fan(-42 + 4 * s, 60, 19.5); eyes = .arc; wink = (.open, 0.42); browLift = 2; browArch = 1; browAsym = -0.8
            mouth = .yawn; open = 0.75 + 0.2 * s; ears(56); earLen = 1.05; blush = 0.6
        case .working:
            self.look = CGSize(width: 0.6 * sin(t * 0.8), height: -0.8 + 0.12 * sin(t * 1.3))
            browAsym = 1.5; browLift = 0.4; mouth = .hmm; headTilt = 9 + 2 * sin(t * 0.8); sway = sin(t * 1.0) * 1.8
            wingR.open = 0.3 + 0.08 * sin(t * 2.2); wingR.angle = -70; ears(40 + 5 * sin(t * 0.8), 28)
        case .typing:   // eyes on the keyboard: under his chin, or beside his left cheek when a hat is in the way
            self.look = sideBoard ? CGSize(width: -0.8 + 0.12 * sin(t * 1.7), height: 0.7)
                                  : CGSize(width: 0.35 * sin(t * 1.7), height: 0.95)
            headDY = 0.8; sway = sin(t * 1.1); if sideBoard { headTilt = 5 }
            lid = 0.12; browLift = -0.3; browTilt = -0.5; mouth = .focus; ears(38 + 2 * sin(t * 15), 38 - 2 * sin(t * 15))
        case .sweating:
            self.look = CGSize(width: 0.5 * tanh(3 * sin(t * 1.5)), height: 0.2)
            pupil = 0.78; browTilt = 1.7; browLift = 0.8; mouth = .grimace; ears(10); sway = sin(t * 1.4) * 1.8; headDY = -0.8
            wingL.wrap = 0.58 + 0.06 * sin(t * 4); wingR.wrap = 0.58 + 0.06 * sin(t * 4 + 1); blush = 0.2     // clutching
        case .dizzy:
            let w = t * 1.9
            sway = sin(w) * 7 + sin(t * 2.9) * 2; widen = 0.93 + 0.07 * cos(t * 3); headTilt = 7 * sin(w + 0.5)
            headDX = 1.2 * sin(w + 1); eyes = .spiral; mouth = .wavy; browAsym = 0.9 * sin(t * 2); browTilt = 0.6
            ears(30 + 16 * sin(w - 1), 30 - 16 * sin(w - 1))
            wingL = .fan(-20 + 22 * sin(w - 0.6), 46, 17, open: 0.85); wingR = .fan(-20 - 22 * sin(w - 0.6), 46, 17, open: 0.85)
        case .needsYou:
            eyeScale = 1.12; pupil = 1.1; sparkle = true; self.look = CGSize(width: lk.width * 0.7, height: lk.height * 0.5)
            browLift = 2.0; browArch = 1; mouth = .o; open = 0.55; ears(62 + 4 * sin(t * 4), 62 + 4 * sin(t * 4 + 1))
            wingR = .fan(-32 + 28 * sin(t * 8.6), 58, 18.5); stretch = 1 + 0.03 * abs(sin(t * 4.3))     // waving: over here!
        case .happy:
            let b = sin(t * 6.3)
            eyes = .arc; mouth = .grin; browLift = 2.2; browArch = 1.1; blush = 0.85
            wings(.fan(-14 + 19 * sin(t * 10.5), 62, 18.5))                                  // flaps – never crossing
            stretch = 1 + 0.04 * b; widen = 1 - 0.018 * b; ears(44 + 10 * sin(t * 6.3 + 1)); sway = sin(t * 2.2) * 2.5
        case .shocked:
            eyeScale = 1.2; pupil = 0.42; self.look = .zero; browLift = 3.2; browTilt = 0.8; browArch = 1.3
            mouth = .scream; ears(64); earLen = 1.12; puff = true; wings(.fan(-6, 70, 18.5))
            sway = 0.85 * sin(t * 48) + 0.5 * sin(t * 61); stretch = 1.03       // trembling – his feet keep their grip
        case .exhausted:
            lid = 0.68; lidCurve = 0; droop = 1.6; self.look = CGSize(width: lk.width * 0.3, height: 0.75)
            browLift = -1.0; browTilt = 1.2; mouth = .bleh; blush = 0.1; ears(4)
            wingL.wrap = -0.25; wingR.wrap = -0.25; stretch = 1.05; widen = 0.96; headDY = 0.8; sway = sin(t * 0.9) * 2.4
        case .grooving:   // blissed out: eyes shut, a smile that pops open on every beat, the head bobbing at 114 BPM
            let b = t * 1.9 * .pi
            sway = sin(b / 2) * 4.5; headDY = 1.1 * abs(sin(b)); headTilt = 5 * sin(b / 2)
            eyes = .shut; mouth = .sing; open = smooth((abs(sin(b)) - 0.6) / 0.35); browLift = 0.8; browArch = 0.9
            wingL = .fan(-34, 60, 18, open: 0.1 + 0.5 * max(0, sin(b / 2)))                // a wing pops out on alternate beats
            wingR = .fan(-34, 60, 18, open: 0.1 + 0.5 * max(0, -sin(b / 2)))
            ears(34 + 8 * sin(b - 0.6), 34 - 8 * sin(b - 0.6)); stretch = 1 + 0.015 * abs(sin(b))
        case .giggle:
            eyes = .squeeze; mouth = .laugh; blush = 1; browLift = 1.4; browTilt = 0.6; browArch = 0.8
            sway = sin(t * 8) * 2.6; widen = 1 + 0.015 * sin(t * 16); headTilt = 6 * sin(t * 8 + 0.6)     // squirming
            wingL.wrap = 0.38 + 0.1 * sin(t * 8); wingR.wrap = 0.38 - 0.1 * sin(t * 8)                     // hugs himself
            ears(40 + 8 * sin(t * 8), 40 + 8 * sin(t * 8 + 2))
        case .charging:
            eyeScale = 1.08; pupil = 1.1; sparkle = true; self.look = CGSize(width: 0.55, height: -0.15)
            mouth = .smile; blush = 0.7; browLift = 1.5; browArch = 1; wings(.fan(-56 + 3 * sin(t * 2.6), 50, 19.5))  // "power!"
            ears(50 + 5 * sin(t * 2.6), 50 + 5 * sin(t * 2.6 + 1.5)); sway = sin(t * 1.4) * 2
        case .waving:   // hello! one wing high up, waving hard, a big smile and a little head tilt
            let w = sin(t * 9.5)
            eyes = .arc; mouth = .grin; blush = 0.8; browLift = 2; browArch = 1.1
            wingR = .fan(-48 + 34 * w, 62, 20); wingL.wrap = 0.12
            ears(56 + 6 * sin(t * 9.5 + 1), 48); headTilt = -6 + 3 * w; sway = sin(t * 2.4) * 2; stretch = 1 + 0.02 * abs(w)
        case .hungry:   // a file is on its way: mouth wide open, huge shining eyes, both wings reaching for it
            eyeScale = 1.14; pupil = 1.15; sparkle = true; self.look = CGSize(width: lk.width * 0.6, height: -0.2)
            browLift = 2.4; browArch = 1.2; mouth = .yawn; open = 0.85 + 0.12 * sin(t * 6); blush = 0.6
            ears(58 + 4 * sin(t * 5)); stretch = 1.03 + 0.015 * sin(t * 6); headDY = -0.8
            wings(.fan(-50 + 7 * sin(t * 7), 56, 18.5, open: 0.75))
        case .munching: // gulp – cheeks full, chewing happily with his eyes shut
            let ch = abs(sin(t * 7.5))
            eyes = .arc; mouth = .chew; open = ch; cheeks = 1; blush = 1; browLift = 1; browArch = 0.9
            widen = 1.02 + 0.02 * ch; headDY = 0.5 * ch; ears(42 + 6 * ch); sway = sin(t * 3) * 1.4
            wingL.wrap = 0.3; wingR.wrap = 0.3                                            // hugging his full tummy
        }
        if holding, mood != .sleeping {
            if [.needsYou, .waving].contains(mood) { wingL = wingR }                    // waves with the other wing
            wingR = .fan(6 + 3 * sin(t * 1.3), 34, 17, open: 0.92)                       // holding it out to the side
        }
        if eyes == .open, mood != .shocked, ZarekTime.isBlinking(blinkAt ?? t) { eyes = .shut; wink = nil }

        if flight < 0.999 {   // flight: the wings fold, then he flutters up into the notch (and drops out, unfolding, back)
            let fold = smooth((1 - flight) / 0.38), rise = clamp01((0.62 - flight) / 0.62)
            func fly(_ w: inout WingPose) {
                w.open = w.open * (1 - fold) + smooth(rise * 3) * (0.45 + 0.4 * sin(flight * 40))     // flap, flap
                w.angle += (-50 - w.angle) * fold; w.spread += (60 - w.spread) * fold; w.length += (17 - w.length) * fold
                w.wrap += (0.7 - w.wrap) * fold * (1 - rise); w.front = w.front && fold < 0.95
            }
            fly(&wingL); fly(&wingR); frontAlpha = 1 - smooth((fold - 0.5) / 0.45)   // the cocoon dissolves, no pop
            earL += (12 - earL) * fold; earR += (12 - earR) * fold; sway *= 1 - fold; stretch *= 1 + 0.08 * rise
        } else if flight > 1 {
            stretch *= 1 + (flight - 1) * 0.6                                                 // spring overshoot = bungee
        }
    }
}

// MARK: - Face parts and glyphs (shared by the figure and the notch)

private struct EyeInk { var white, pupil, lid, line: Color; var outline: Color? }

private func drawEye(_ c: inout GraphicsContext, _ o: CGPoint, side: CGFloat, p: ZarekPose, ink e: EyeInk,
                     w w0: CGFloat, h h0: CGFloat, lw: CGFloat, t: Double) {
    let w = w0 * p.eyeScale, h = h0 * p.eyeScale, style = line(lw * 1.1)
    var kind = p.eyes, lidK = p.lid
    if side > 0, let wink = p.wink { (kind, lidK) = wink }
    func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(o.x + x * w, o.y + y * h) }
    switch kind {
    case .open, .spiral:
        let r = box(o, w, kind == .spiral ? w : h), eye = Path(ellipseIn: r)
        c.fill(eye, with: .color(e.white))
        var inner = c; inner.clip(to: eye)
        if kind == .spiral {
            inner.stroke(poly((0...36).map { i -> CGPoint in
                let f = Double(i) / 36, a = f * 3.6 * .pi + t * 4 * side
                return pt(o.x + cos(a) * w * 0.44 * f, o.y + sin(a) * w * 0.44 * f)
            }, closed: false), with: .color(e.pupil), style: line(lw * 0.85))
        } else {                                              // a big glossy pupil with two catchlights
            let pw = w * 0.6 * p.pupil, ph = min(h * 0.9, pw * 1.1), hl = max(1.1, pw * (p.sparkle ? 0.46 : 0.4))
            let pc = pt(o.x + p.look.width * (w - pw) * 0.48, o.y + min(1, p.look.height) * (h - ph) * 0.45)
            inner.fill(oval(pc, pw, ph), with: .color(e.pupil))
            inner.fill(oval(pt(pc.x + pw * 0.2, pc.y - ph * 0.22), hl, hl), with: .color(.white))
            inner.fill(oval(pt(pc.x - pw * 0.24, pc.y + ph * 0.24), hl * 0.5, hl * 0.5), with: .color(.white.opacity(0.9)))
        }
        if lidK > 0.01 {                                      // heavy lids; tired ones droop at the outer corner
            let y = r.minY + h * lidK, d = p.droop, yl = y + (side < 0 ? d : -0.3 * d), yr = y + (side > 0 ? d : -0.3 * d)
            let ctl = pt(o.x, (yl + yr) / 2 + h * p.lidCurve)
            var lid = poly([pt(r.minX - 1, yl), pt(r.minX - 1, r.minY - 1), pt(r.maxX + 1, r.minY - 1), pt(r.maxX + 1, yr)],
                           closed: false)
            lid.addQuadCurve(to: pt(r.minX - 1, yl), control: ctl)
            inner.fill(lid, with: .color(e.lid))
            inner.stroke(arc(pt(r.minX, yl), ctl, pt(r.maxX, yr)), with: .color(e.line), style: style)
        }
        if let ol = e.outline { c.stroke(eye, with: .color(ol), lineWidth: lw * 0.75) }
    case .shut: c.stroke(arc(q(-0.46, 0), q(0, 0.42), q(0.46, 0)), with: .color(e.line), style: style)
    case .arc: c.stroke(arc(q(-0.46, 0.16), q(0, -0.46), q(0.46, 0.16)), with: .color(e.line), style: style)
    case .squeeze: c.stroke(poly([q(side * 0.36, -0.32), q(-side * 0.34, 0), q(side * 0.36, 0.32)], closed: false),
                            with: .color(e.line), style: style)      // > on the left eye, < on the right
    }
}

/// `ceiling`: the brows sink as far as needed for no stroke to rise above it (the notch's top edge would cut them off).
private func drawBrows(_ c: inout GraphicsContext, _ l: CGPoint, _ r: CGPoint, top: CGFloat, p: ZarekPose,
                       color: Color, lw: CGFloat, ceiling: CGFloat = -.infinity) {
    guard p.brows > 0 else { return }                         // calm faces have no brows at all
    var brows = Path()
    for side in sides {
        let o = side < 0 ? l : r, y = top - p.browLift - (side < 0 ? p.browAsym : -p.browAsym * 0.6)
        let a = pt(o.x - side * 2.5, y - p.browTilt), b = pt(o.x + side * 2.9, y + p.browTilt * 0.45)
        brows.addPath(arc(a, pt((a.x + b.x) / 2, (a.y + b.y) / 2 - p.browArch), b))
    }
    let sink = max(0, ceiling + lw / 2 - brows.boundingRect.minY)
    c.stroke(brows.offsetBy(dx: 0, dy: sink), with: .color(color), style: line(lw))
}

private func heart(_ c: CGPoint, _ s: CGFloat) -> Path {
    func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(c.x + x * s, c.y + y * s) }
    var h = Path(); h.move(to: q(0, 0.42))
    h.addCurve(to: q(-0.5, -0.1), control1: q(-0.18, 0.26), control2: q(-0.5, 0.12))
    h.addCurve(to: q(0, -0.22), control1: q(-0.5, -0.48), control2: q(-0.06, -0.46))
    h.addCurve(to: q(0.5, -0.1), control1: q(0.06, -0.46), control2: q(0.5, -0.48))
    h.addCurve(to: q(0, 0.42), control1: q(0.5, 0.12), control2: q(0.18, 0.26)); h.closeSubpath(); return h
}
/// A fluffy pompom of radius ≈ `r`: a ball with a scalloped, slightly uneven edge (even scallops look like a flower).
private func fluff(_ o: CGPoint, _ r: CGFloat) -> Path {
    var f = Path(); f.move(to: polar(o, 0, r * 0.86))
    for i in 0..<10 {
        let bulge = polar(o, Double(i) * 36 + 18, r * (i % 2 == 0 ? 1.28 : 1.16))
        f.addQuadCurve(to: polar(o, Double(i + 1) * 36, r * 0.86), control: bulge)
    }
    f.closeSubpath(); return f
}
private func zigzagZ(_ c: CGPoint, _ s: CGFloat) -> Path {
    poly([(-1, -1), (1, -1), (-1, 1), (1, 1)].map { pt(c.x + $0 * s / 2, c.y + $1 * s / 2) }, closed: false)
}
private func bolt(_ c: CGPoint, _ s: CGFloat) -> Path {
    let v: [(CGFloat, CGFloat)] = [(0.18, -0.5), (-0.26, 0.06), (-0.02, 0.06), (-0.16, 0.5), (0.28, -0.08), (0.04, -0.08)]
    return poly(v.map { pt(c.x + $0 * s, c.y + $1 * s) })
}
private func note(_ o: CGPoint, _ s: CGFloat) -> Path {
    func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(o.x + x * s, o.y + y * s) }
    var n = oval(q(-1.6, 3.4), 4.2 * s, 3.2 * s); n.addRect(box(q(0.55, -0.4), 1.3 * s, 7.6 * s))
    n.addPath(arc(q(0, -4.2), q(3.7, -3.1), q(3.6, -0.8), back: q(1.8, -2))); return n
}
/// "!" – a rounded bar whose top is centred on `o`, over a dot.
private func bang(_ o: CGPoint, _ w: CGFloat) -> Path {
    var b = rounded(CGRect(x: o.x - w / 2, y: o.y, width: w, height: w * 2.5), w / 2)
    b.addEllipse(in: CGRect(x: o.x - w / 2, y: o.y + w * 2.95, width: w, height: w)); return b
}
private func drop(_ c: CGPoint, _ w: CGFloat, _ h: CGFloat) -> Path {
    func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(c.x + x * w, c.y + y * h) }
    var d = arc(q(0, -0.5), q(0.5, -0.1), q(0.5, 0.15)); d.addQuadCurve(to: q(-0.5, 0.15), control: q(0, 0.62))
    d.addQuadCurve(to: q(0, -0.5), control: q(-0.5, -0.1)); return d
}

// MARK: - Figure painter

private struct ZarekPainter {
    let p: ZarekPose, pal: ZarekPalette, mood: ZarekMood, accessory: ZarekAccessory
    var outfit = ZarekOutfit.none, holds = false
    let tint: Color, t: Double, flight: Double
    private let hc = CGPoint(x: 28, y: 42.5)                                 // head centre
    private static let lw: CGFloat = 1.25
    private var outline: StrokeStyle { line(Self.lw) }
    /// The face turns a little towards where Zářek looks.
    private var shift: CGSize { CGSize(width: p.look.width * 1.5, height: max(-1, min(1, p.look.height)) * 0.9) }
    private struct Part { var shape: Path; var detail = Path(); var thumb = Path() }
    /// Accessory layers, back to front: behind the ears, on the tummy, behind the head, round the neck (under the face), top.
    private enum Layer { case back, body, neck, collar, top }

    func draw(_ ctx: inout GraphicsContext) {
        let rise = clamp01((0.62 - flight) / 0.62), fx = smooth((flight - 0.55) / 0.4)   // fx: extras fade early in flight
        if rise > 0 { ctx.addFilter(.colorMultiply(Color(white: 1 - 0.55 * rise))) }       // melting into the black edge
        if mood == .charging, fx > 0 {
            let k = 0.32 * fx * (0.85 + 0.15 * sin(t * 2.6)), gold = hex(0xFFD85A)
            let g = Gradient(colors: [gold.opacity(k), gold.opacity(0)])
            ctx.fill(oval(pt(28, 36), 64, 64), with: .radialGradient(g, center: pt(28, 36), startRadius: 0, endRadius: 32))
        }
        ctx.concatenate(CGAffineTransform(translationX: 28, y: 1.5).rotated(by: p.sway * .pi / 180)
            .scaledBy(x: p.widen, y: p.stretch).translatedBy(x: -28, y: -1.5))
        let ht = rot(p.headTilt, about: hc).concatenating(CGAffineTransform(translationX: p.headDX, y: p.headDY))
        let head = headShape().applying(ht), body = bodyShape()
        var hctx = ctx; hctx.concatenate(ht)
        var legs = Path(), feet = Path(), toes = Path()                       // short legs, little feet gripping the edge
        for s in sides {
            let x = 28 + s * 3.9, r = CGSize(width: 1.8, height: 1.8)
            legs.addRoundedRect(in: CGRect(x: x - 1.8, y: 3, width: 3.6, height: 6.2), cornerSize: r)
            feet.addRoundedRect(in: CGRect(x: x - 3.2, y: 0.9, width: 6.4, height: 3.6), cornerSize: r)
            for k in [-1.0, 0, 1] { toes.addPath(clawPath(pt(x + CGFloat(k) * 1.8, 1.9), -90 + k * 14, 1.05, bend: s)) }
        }
        let wl = wing(p.wingL, side: -1), wr = wing(p.wingR, side: 1), el = ear(-1, ht), er = ear(1, ht)
        let wings = [(p.wingL, wl), (p.wingR, wr)], behind = wings.filter { !$0.0.front || p.frontAlpha < 1 }
        var rim = Path()      // 1. one faint light halo behind the whole silhouette: a rim on dark wallpapers (tint on night)
        for s in [wl.shape, wr.shape, el.shape, er.shape, legs, feet, body, head] { rim.addPath(s) }
        ctx.stroke(rim, with: .color(pal.halo), style: line(Self.lw + 2.2))
        // 2. Back to front: spread wings behind the body, folded ones wrapped in front of it.
        for (w, part) in wings where w.open >= 0.5 && !w.front { drawWing(&ctx, part) }
        drawAccessory(.back, ctx, hctx, ht)
        for e in [el, er] {
            ctx.fill(e.shape, with: .color(pal.fur)); inside(ctx, e.shape) { $0.fill(e.detail, with: .color(pal.innerEar)) }
            ctx.stroke(e.shape, with: .color(pal.line), style: outline)
        }
        ctx.fill(legs, with: .color(pal.fur)); ctx.stroke(legs, with: .color(pal.line), style: outline)
        ctx.fill(feet, with: .color(pal.shade)); ctx.stroke(feet, with: .color(pal.line), style: outline)
        sticker(&ctx, toes, claw, pal.line, lw: 0.45)                         // pale toes hooked over the edge: he holds on
        ctx.fill(body, with: .color(pal.fur))
        inside(ctx, body) { $0.fill(oval(pt(28, 21.5), 11, 12.5), with: .color(pal.belly)) }
        ctx.stroke(body, with: .color(pal.line), style: outline)
        drawAccessory(.body, ctx, hctx, ht)
        for (w, part) in behind where w.open < 0.5 { drawWing(&ctx, part) }
        drawAccessory(.neck, ctx, hctx, ht)
        ctx.fill(head, with: .color(pal.fur))
        inside(hctx, headShape()) { $0.fill(oval(pt(22, 33), 16, 7), with: .color(.white.opacity(pal.dark ? 0.06 : 0.16))) }
        ctx.stroke(head, with: .color(pal.line), style: outline)
        drawAccessory(.collar, ctx, hctx, ht)
        if holds { drawHeld(&ctx) }                                           // in his wing, under the gripping thumb
        if mood != .typing {                                                  // (typing: the claws are down on the keys)
            for (_, part) in behind { sticker(&ctx, part.thumb, claw, pal.line, lw: 0.55) }   // thumbs by the cheeks
        }
        drawFace(&hctx)
        drawAccessory(.top, ctx, hctx, ht)
        var front = ctx; front.opacity = p.frontAlpha                        // the sleeping cocoon, wrapped over his neck
        for (w, part) in wings where w.front { drawWing(&front, part); sticker(&front, part.thumb, claw, pal.line, lw: 0.55) }
        drawExtras(&ctx, fade: fx)
    }

    // MARK: Body parts
    private func headShape() -> Path {
        guard p.puff else { return oval(hc, 35.2, 30.4) }
        return poly((0..<44).map { i in                                       // fur standing on end: a soft zigzag rim
            let a = Double(i) / 44 * 2 * .pi, k: CGFloat = i % 2 == 0 ? 1.08 : 0.98
            return pt(hc.x + cos(a) * 17.6 * k, hc.y + sin(a) * 15.2 * k)
        })
    }

    private func bodyShape() -> Path {
        let k: CGFloat = p.puff ? 1.12 : 1
        var b = Path(); b.move(to: pt(28, 7.4))
        b.addCurve(to: pt(28 + 11 * k, 20), control1: pt(28 + 7.6 * k, 7.4), control2: pt(28 + 11 * k, 13))
        b.addCurve(to: pt(28, 31.5), control1: pt(28 + 11 * k, 27), control2: pt(28 + 6.4 * k, 31.5))
        b.addCurve(to: pt(28 - 11 * k, 20), control1: pt(28 - 6.4 * k, 31.5), control2: pt(28 - 11 * k, 27))
        b.addCurve(to: pt(28, 7.4), control1: pt(28 - 11 * k, 13), control2: pt(28 - 7.6 * k, 7.4)); b.closeSubpath(); return b
    }

    /// One wing: a folded cloak hugging the body or a spread fan of three fingers, blended by `open`. Points (right wing,
    /// shoulder at the origin, up = -y): control, wrist, control, tip 0, scallop, tip 1, scallop, tip 2, control, root,
    /// control. Folded, the wrist sits by the cheek and three finger tips poke out of the outer edge (the classic wrapped
    /// hanging bat); spread, the fingers fan out from the shoulder.
    private func wingPoints(_ w: WingPose) -> [CGPoint] {
        let k = CGFloat(w.wrap), o = CGPoint.zero, L = w.length, a = w.angle, s = w.spread
        let cloak = [pt(2.2, 1.9), pt(3.8, 2.4), pt(6.0, -1.4), pt(7.2, -5.4), pt(3.8, -9.4), pt(5.2, -13.0),
                     pt(1.4, -16.4), pt(2.0, -20.4), pt(0.4, -23.6), pt(-3.8 - 7.4 * k, -23.4), pt(-5.2 - 8.6 * k, -11)]
        let wr = polar(o, a + 9, L * 0.5), t0 = polar(o, a, L), t1 = polar(o, a - s * 0.5, L * 0.86)
        let t2 = polar(o, a - s, L * 0.68), rt = polar(o, a - s - 14, L * 0.22)
        func sc(_ x: CGPoint, _ y: CGPoint) -> CGPoint { mix(mix(x, y, 0.5), o, 0.3) }
        let fan = [polar(o, a + 16, L * 0.25), wr, mix(wr, t0, 0.5), t0, sc(t0, t1), t1, sc(t1, t2), t2,
                   sc(t2, rt), rt, mix(rt, o, 0.5)]
        let m = CGFloat(smooth(w.open))
        return zip(cloak, fan).map { mix($0, $1, m) }
    }

    private func wing(_ w: WingPose, side: CGFloat) -> Part {
        let q = wingPoints(w)
        var m = Path(); m.move(to: .zero)
        for i in stride(from: 0, to: 10, by: 2) { m.addQuadCurve(to: q[i + 1], control: q[i]) }
        m.addQuadCurve(to: .zero, control: q[10]); m.closeSubpath()
        let tf = CGAffineTransform(translationX: 28 + side * 9.5, y: 28.5).scaledBy(x: side, y: 1)
        let ribs = poly([mix(q[1], q[5], 0.94), q[1], mix(q[1], q[7], 0.94)], closed: false)
        let thumb = clawPath(q[1], 62 + (w.angle + 4) * smooth(w.open), 0.9)
        return Part(shape: m.applying(tf), detail: ribs.applying(tf), thumb: thumb.applying(tf))
    }

    private func drawWing(_ c: inout GraphicsContext, _ w: Part) {
        c.fill(w.shape, with: .color(pal.membrane)); c.stroke(w.detail, with: .color(pal.bone), style: line(0.8))
        c.stroke(w.shape, with: .color(pal.line), style: outline)
    }

    /// An ear's own frame: its root under the head (its top), the blade hanging along +y, splayed outwards.
    private func earFrame(_ side: CGFloat, _ ht: CGAffineTransform) -> CGAffineTransform {
        CGAffineTransform(translationX: hc.x + side * 10.8 - shift.width * 0.4, y: hc.y + 8.4).scaledBy(x: side, y: 1)
            .rotated(by: -(side < 0 ? p.earL : p.earR) * .pi / 180).concatenating(ht)
    }

    /// The right ear (the viewer's) carries his signature: a "zářez", a little V notch bitten out of its outer edge.
    private func ear(_ side: CGFloat, _ ht: CGAffineTransform) -> Part {
        let l = 14.5 * p.earLen, tf = earFrame(side, ht), tip = pt(1.54, l), c = pt(8.14, l * 0.4), root = pt(5.5, -1)
        var shape = arc(pt(-5.5, 0), pt(-4.4, l * 0.62), tip)
        var inner = arc(pt(-2.86, l * 0.18), pt(-2.2, l * 0.62), pt(1.32, 0.8 * l))
        if side > 0 { notched(&shape, tip, c, root, 0.38, 0.6, toward: pt(0, l * 0.47), by: 0.44) }
        else { shape.addQuadCurve(to: root, control: c) }
        shape.closeSubpath()
        inner.addQuadCurve(to: pt(3.3, l * 0.12), control: pt(5.06, l * 0.42)); inner.closeSubpath()
        return Part(shape: shape.applying(tf), detail: inner.applying(tf))
    }

    // MARK: Face
    private func drawFace(_ c: inout GraphicsContext) {
        let fc = pt(hc.x + shift.width, hc.y + shift.height), le = pt(fc.x - 7, fc.y - 3), re = pt(fc.x + 7, fc.y - 3)
        if p.cheeks > 0 {                                                     // full cheeks bulge past his face
            for s in sides {
                let o = pt(fc.x + s * 13.2, fc.y + 3.8), w = 11 * p.cheeks, h = 9 * p.cheeks
                c.fill(oval(o, w, h), with: .color(pal.fur))
                c.stroke(arc(pt(o.x, o.y - h / 2), pt(o.x + s * w * 0.72, o.y), pt(o.x, o.y + h / 2)),
                         with: .color(pal.line), style: line(0.9))
            }
        }
        c.fill(oval(pt(fc.x, fc.y + 5.2), 15, 8.8), with: .color(pal.muzzle))
        let blush = pal.blush.opacity(p.blush * (pal.dark ? 0.5 : 0.75))
        for s in sides { c.fill(oval(pt(fc.x + s * 11.4, fc.y + 4), 5.2, 3), with: .color(blush)) }
        let e = EyeInk(white: .white, pupil: pal.pupil, lid: pal.fur, line: pal.face, outline: pal.dark ? nil : pal.line)
        for (o, s) in [(le, CGFloat(-1)), (re, 1)] { drawEye(&c, o, side: s, p: p, ink: e, w: 7.8, h: 9.2, lw: Self.lw, t: t) }
        drawBrows(&c, le, re, top: fc.y - 5 - 4.6 * p.eyeScale, p: p, color: pal.face.opacity(p.brows), lw: 1.4)
        let nose = arc(pt(fc.x - 1.3, fc.y + 2.3), pt(fc.x, fc.y + 2.3), pt(fc.x + 1.3, fc.y + 2.3), back: pt(fc.x, fc.y + 4.3))
        c.fill(nose, with: .color(pal.nose))
        drawMouth(&c, pt(fc.x, fc.y + 5.7))
    }

    private func drawMouth(_ c: inout GraphicsContext, _ m: CGPoint) {
        let tongue = hex(0xF27389), cavity = pal.dark ? hex(0x0D0A0F) : pal.face
        func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(m.x + x, m.y + y) }
        func fang(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat = 1) {
            sticker(&c, poly([q(x - 0.85 * s, y), q(x + 0.85 * s, y), q(x, y + 1.9 * s)]), .white, pal.face, lw: 0.55)
        }
        func filled(_ path: Path, tongueAt tp: CGPoint? = nil, tw: CGFloat = 5, th: CGFloat = 3) {
            c.fill(path, with: .color(cavity))
            if let tp { inside(c, path) { $0.fill(oval(tp, tw, th), with: .color(tongue)) } }
            c.stroke(path, with: .color(pal.face), style: line(0.9))
        }
        func stroked(_ path: Path) { c.stroke(path, with: .color(pal.face), style: line(1.2)) }
        switch p.mouth {
        case .cat:                                                            // ω with a fang
            var s = arc(q(-3.1, -0.7), q(-1.6, 1.7), q(0, -0.3)); s.addQuadCurve(to: q(3.1, -0.7), control: q(1.6, 1.7))
            stroked(s); fang(1.65, 0.55)
        case .smile: stroked(arc(q(-3.4, -0.9), q(0, 2.8), q(3.4, -0.9))); fang(1.8, 0.75)
        case .grin, .laugh:
            let hw: CGFloat = p.mouth == .laugh ? 4.6 : 4.1
            filled(arc(q(-hw, -1.3), q(0, -0.4), q(hw, -1.3), back: q(0, 6.4)), tongueAt: q(0, 3.2)); fang(1.9, -1, 0.9)
        case .sing:                                                           // a smile that pops open on the beat
            filled(arc(q(-3.5, -0.9), q(0, 0.8), q(3.5, -0.9), back: q(0, 1.8 + 4.6 * p.open)), tongueAt: q(0, 1.5 + 1.8 * p.open),
                   tw: 3.8, th: 2.2)
        case .o: filled(oval(q(0, 0.6), 2.8 * (0.6 + p.open), 3 * (0.6 + p.open)))
        case .yawn: filled(oval(q(0, 1.2 + p.open), 4.6, 2.6 + 4 * p.open), tongueAt: q(0, 1.7 + 3 * p.open), tw: 3.6, th: 2.2)
        case .wavy, .hmm:
            let hmm = p.mouth == .hmm, hw: CGFloat = hmm ? 2.2 : 3.6
            stroked(poly((0...12).map { i in
                let f = CGFloat(i) / 12; return q((hmm ? 1.6 : 0) - hw + hw * 2 * f, sin(f * .pi * (hmm ? 2 : 4)) * 0.9)
            }, closed: false))
        case .grimace:                                                        // nervous teeth
            let r = box(q(0, 0.6), 7.6, 3.6)
            var teeth = seg(pt(r.minX + 0.6, r.midY), pt(r.maxX - 0.6, r.midY))
            for x in [r.minX + 2.5, r.midX, r.maxX - 2.5] { teeth.addPath(seg(pt(x, r.minY + 0.3), pt(x, r.maxY - 0.3))) }
            sticker(&c, rounded(r, 1.6), .white, pal.face, lw: 1.0); c.stroke(teeth, with: .color(pal.face), lineWidth: 0.6)
        case .scream:
            filled(oval(q(0, 1.6), 6.6, 6), tongueAt: q(0, 3.6), tw: 4, th: 2.4); fang(-1.7, -0.9, 0.9); fang(1.7, -0.9, 0.9)
        case .bleh:                                                           // tongue hanging out
            filled(arc(q(-3, 0), q(0, 0), q(3, 0), back: q(0, 1.6)))
            var tg = seg(q(-1.5, 0.6), q(1.7, 0.6)); tg.addCurve(to: q(-1.5, 0.6), control1: q(2.1, 4.8), control2: q(-1.9, 4.8))
            sticker(&c, tg, tongue, pal.face, lw: 0.8)
        case .focus:                                                          // concentrating: tongue in the corner
            stroked(arc(q(-2.6, -0.2), q(0, 1.4), q(2.4, -0.4))); sticker(&c, oval(q(2.6, 0.6), 2, 2), tongue, pal.face, lw: 0.7)
        case .chew:                                                           // chewing: a little mouth popping open and shut
            if p.open > 0.55 { filled(oval(q(0, 0.9), 3.2, 1.2 + 1.6 * p.open)) }
            else { stroked(arc(q(-2.2, 0.2), q(0, 1.4 - p.open), q(2.2, 0.2))) }
        }
    }

    // MARK: Accessories
    private func drawAccessory(_ layer: Layer, _ c0: GraphicsContext, _ h0: GraphicsContext, _ ht: CGAffineTransform) {
        var c = c0, h = h0
        func q(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { pt(hc.x + dx, hc.y + dy) }      // relative to the head centre
        /// A hat slipping off his upside-down crown towards the viewer's right, drawn by `draw` in its own frame – (0, 0) =
        /// the middle of its rim, +y = towards the floor – and handed its rim: a curve of half-width `w` sagging by `sag`.
        func hat(tilt: Double, depth: CGFloat, rim w: CGFloat, sag: CGFloat, _ draw: (inout GraphicsContext, Path) -> Void) {
            var k = h; k.concatenate(CGAffineTransform(translationX: hc.x + 3, y: hc.y + depth).rotated(by: tilt * .pi / 180))
            draw(&k, arc(pt(-w, 0), pt(0, sag), pt(w, 0)))
        }
        func stripes(_ shape: Path, across: Bool, colors: [Color]) {
            inside(c, shape) { s in
                for i in 0..<10 {
                    let k = CGFloat(i), r = across ? box(pt(14.6 + k * 3.2, 26), 3.2, 16) : box(pt(47, 29.7 + k * 3.3), 18, 3.3)
                    s.fill(Path(r), with: .color(colors[i % colors.count]))
                }
            }
            c.stroke(shape, with: .color(ink), style: line(0.9))
        }
        /// The loose end: behind his head, past his cheek, lagging behind the sway.
        func scarfEnd(_ colors: [Color]) {
            let sw = p.sway * 0.3, a = pt(45.4 - sw, 51), b = pt(50.4 - sw, 50)
            var fringe = Path()
            for i in 0..<3 { let f = mix(a, b, 0.2 + CGFloat(i) * 0.3); fringe.addPath(seg(f, pt(f.x - sw * 0.4, f.y + 2.8))) }
            c.stroke(fringe, with: .color(ink), style: line(2.2)); c.stroke(fringe, with: .color(colors[0]), style: line(0.9))
            stripes(poly([pt(41, 29), pt(46, 28.4), b, a]), across: false, colors: colors)
        }
        /// The scarf wound round his neck.
        func scarfBand(_ colors: [Color]) {
            var band = arc(pt(13.8, 32.2), pt(28, 24.2), pt(42.2, 32.2))
            band.addLine(to: pt(41.4, 27.4)); band.addQuadCurve(to: pt(14.6, 27.4), control: pt(28, 19.4)); band.closeSubpath()
            stripes(band, across: true, colors: colors)
        }
        let hockey = [hex(0xF7F5F0), hex(0xD92933), hex(0x1A4594)]           // white / red / blue, a hockey-fan scarf
        let knit = [hex(0xF4EEE2), hex(0xC4373B), hex(0xC4373B)]             // a cosy cream-and-red winter scarf
        if outfit.scarf, accessory != .scarf, layer == .neck { scarfEnd(knit) }
        if outfit.scarf, accessory != .scarf, layer == .collar { scarfBand(knit) }
        if layer == .top {
            switch outfit.hat {
            case .mitre?:              // Mikuláš: a white bishop's mitre with gold bands and a cross, slipping off his crown
                hat(tilt: -14, depth: 10, rim: 10.4, sag: 3.6) { k, rim in
                    var m = rim
                    for v in [pt(10, 9.4), pt(0.8, 19.4), pt(-9.4, 9.4)] { m.addLine(to: v) }
                    m.closeSubpath()
                    k.fill(m, with: .color(hex(0xFBF8F1)))
                    inside(k, m) { g in
                        g.stroke(arc(pt(-10, 1.6), pt(0, 5.4), pt(10, 1.6)), with: .color(hex(0xE7B43C)), lineWidth: 2.4)
                        g.stroke(seg(pt(0.4, 3), pt(0.8, 20)), with: .color(hex(0xE7B43C)), lineWidth: 2.4)
                    }
                    k.stroke(m, with: .color(ink), style: line(0.9))
                    sticker(&k, Self.cross(pt(0.6, 11.2), 5.2), hex(0xD8333D), lw: 0.6)
                }
            case .santa?:              // Christmas: a red hat with a white fur brim, its floppy tip lagging, a pompom on the end
                hat(tilt: -22, depth: 9.6, rim: 12, sag: 5) { k, rim in
                    let lag = CGFloat(sin(t * 1.25 - 0.6)) * 1.4
                    let tip = pt(7.4 + lag, 18.4)
                    var cone = Path(); cone.move(to: pt(-11, 3.2))
                    cone.addCurve(to: tip, control1: pt(-8, 14), control2: pt(1, 19))
                    cone.addQuadCurve(to: pt(11, 3.2), control: pt(9.6, 10)); cone.closeSubpath()
                    sticker(&k, cone, hex(0xD62B36))
                    var brim = rim
                    brim.addLine(to: pt(12.4, 4.6)); brim.addQuadCurve(to: pt(-12.4, 4.6), control: pt(0, 10.6)); brim.closeSubpath()
                    sticker(&k, brim, hex(0xFBF8F1))
                    sticker(&k, fluff(tip, 3.2), .white)
                }
            default: break
            }
            if outfit.sunglasses {     // cool shades, right over his eyes, with a glint
                let fc = q(shift.width, shift.height - 3.4)
                var lenses = Path()
                for s in sides { lenses.addRoundedRect(in: box(pt(fc.x + s * 7, fc.y), 11.6, 9.4), cornerSize: CGSize(width: 4.2, height: 4.6)) }
                h.fill(lenses, with: .color(hex(0x1C1822)))
                var glint = Path()
                for s in sides { glint.addPath(seg(pt(fc.x + s * 7 - 3.2, fc.y - 1.6), pt(fc.x + s * 7 - 0.6, fc.y - 3.4))) }
                h.stroke(glint, with: .color(.white.opacity(0.75)), style: line(1))
                lenses.addPath(arc(pt(fc.x - 1.3, fc.y - 1.2), pt(fc.x, fc.y - 2.4), pt(fc.x + 1.3, fc.y - 1.2)))
                h.stroke(lenses, with: .color(pal.dark ? hex(0xD9D1E6) : hex(0x14111A)), lineWidth: 1.3)
            }
        }
        switch (accessory, layer) {
        case (.glasses, .top):
            let fc = q(shift.width, shift.height - 3)
            var g = oval(pt(fc.x - 7, fc.y), 10.6, 10.6); g.addEllipse(in: box(pt(fc.x + 7, fc.y), 10.6, 10.6))
            h.fill(g, with: .color(.white.opacity(0.14)))
            g.addPath(arc(pt(fc.x - 1.7, fc.y - 0.6), pt(fc.x, fc.y - 2), pt(fc.x + 1.7, fc.y - 0.6)))
            h.stroke(g, with: .color(pal.dark ? hex(0xD9D1E6) : hex(0x1F1A24)), lineWidth: 1.15)
        case (.headphones, .back):     // a thin band over his crown (below him), mostly hidden behind his head and ears
            var band = Path(); band.move(to: q(-17.8, 2))
            band.addCurve(to: q(17.8, 2), control1: q(-17.4, 21.6), control2: q(17.4, 21.6))
            h.stroke(band, with: .color(ink), style: line(1.6)); h.stroke(band, with: .color(hex(0xD8D3DE)), style: line(0.6))
        case (.headphones, .top):      // big white over-ear cups on his cheeks carry the read, with a tint light
            for s in sides {
                sticker(&h, rounded(box(q(s * 18.3, 0.5), 7, 12.4), 3.2), hex(0xF3F0EB))
                h.fill(oval(q(s * 19.3, -2.8), 1.9, 1.9), with: .color(tint))
            }
        case (.bow, .neck):            // a pink hair bow tied round the blade of his left ear (the notched one stays bare)
            var e = c; e.concatenate(earFrame(-1, ht))
            let k = pt(1.3, 8.6 * p.earLen)
            var b = Path()
            for s in sides { let o = pt(k.x + s * 4.3, k.y); b.addPath(oval(o, 7.6, 6).applying(rot(Double(s) * 14, about: o))) }
            sticker(&e, b, hex(0xFF6699)); sticker(&e, oval(k, 3.6, 4.4), hex(0xE04073))
        case (.bowTie, .body):         // dressed up: a white shirt-front on his tummy, rounded towards his feet, two studs …
            var bib = Path(); bib.move(to: pt(22.4, 30.6)); bib.addLine(to: pt(23.2, 19.8))
            bib.addQuadCurve(to: pt(32.8, 19.8), control: pt(28, 12.2)); bib.addLine(to: pt(33.6, 30.6)); bib.closeSubpath()
            var studs = oval(pt(28, 18.8), 1.4, 1.4); studs.addEllipse(in: box(pt(28, 21.6), 1.4, 1.4))
            sticker(&c, bib, hex(0xF7F4EF), pal.line); c.fill(studs, with: .color(pal.line))
        case (.bowTie, .collar):       // … and a deep red bow tie with flared ends at its base, just above where his head begins
            var b = Path()
            for s in sides { b.addPath(poly([pt(28 + s, 24.5), pt(28 + s * 6.2, 22.4), pt(28 + s * 6.2, 28.4), pt(28 + s, 26.3)])) }
            sticker(&c, b, hex(0xC42B45), pal.line); sticker(&c, rounded(box(pt(28, 25.4), 3.4, 3.8), 1.2), hex(0x931C33), pal.line)
        case (.scarf, .neck):          // the loose end of a Czech hockey-fan scarf
            scarfEnd(hockey)
        case (.scarf, .collar):        // the scarf itself, wound round his neck
            scarfBand(hockey)
        case (.beanie, .top):          // a red knitted "kulich" sliding off his upside-down crown, a fluffy pompom on a cord
            hat(tilt: -20, depth: 9.6, rim: 12.4, sag: 5) { k, rim in
                var dome = Path(), cuff = rim, ribs = Path()
                dome.move(to: pt(-11.2, 3.4)); dome.addCurve(to: pt(11.2, 3.4), control1: pt(-10.4, 18), control2: pt(10.4, 18))
                cuff.addLine(to: pt(12, 4.2)); cuff.addQuadCurve(to: pt(-12, 4.2), control: pt(0, 9.2)); cuff.closeSubpath()
                let a = (20 - p.headTilt - 1.7 * p.sway) * .pi / 180, tip = pt(0, 14.3)      // the cord hangs plumb, lagging
                let pom = pt(tip.x - sin(a) * 2.8, tip.y + cos(a) * 2.8)
                k.stroke(seg(tip, pom), with: .color(ink), style: line(1.3))
                sticker(&k, dome, hex(0xD23B3B))
                inside(k, dome) { $0.stroke(arc(pt(-12, 8.6), pt(0, 14), pt(12, 8.6)), with: .color(.white), lineWidth: 2.6) }
                sticker(&k, cuff, hex(0xB02A2E))
                if hypot(k.transform.a, k.transform.b) > 1 {                  // knit ribs only where they don't turn to mush
                    for i in -5...5 { ribs.addPath(seg(pt(CGFloat(i) * 2.3, -1), pt(CGFloat(i) * 2.3, 10))) }
                    inside(k, cuff) { $0.stroke(ribs, with: .color(ink.opacity(0.3)), lineWidth: 0.6) }
                }
                sticker(&k, fluff(pom, 3.8), .white)
            }
        case (.partyHat, .top):        // a party cone slipping off his crown
            hat(tilt: -18, depth: 11.2, rim: 8.8, sag: 3.6) { k, rim in
                var cone = rim; cone.addLine(to: pt(1.8, 14.8)); cone.closeSubpath()
                inside(k, cone) { s in
                    s.fill(cone, with: .color(hex(0x40B8CC)))
                    for i in 0..<3 { s.fill(Path(box(pt(0, 4.8 + CGFloat(i) * 4.4), 24, 2.3)), with: .color(hex(0xFFD14D))) }
                }
                k.stroke(cone, with: .color(ink), style: line(0.9)); sticker(&k, oval(pt(1.8, 15.2), 5.6, 5.6), hex(0xFF739E))
            }
        case (.crown, .top):           // a gold crown slipping off his (upside-down) crown, its points to the floor
            hat(tilt: -16, depth: 11.2, rim: 8.2, sag: 3.2) { k, rim in
                var cr = rim
                let tips = [pt(-8.8, 11.4), pt(0, 13.2), pt(8.8, 11.4)]
                for v in [tips[2], pt(4.4, 6.6), tips[1], pt(-4.4, 6.6), tips[0]] { cr.addLine(to: v) }
                cr.closeSubpath(); k.fill(cr, with: .color(hex(0xFAC740)))
                inside(k, cr) { $0.fill(arc(pt(-10, 2.9), pt(0, 6.1), pt(10, 2.9), back: pt(0, -4)), with: .color(hex(0xDE9E26))) }
                k.stroke(cr, with: .color(ink), style: line(0.9))
                for v in tips { sticker(&k, oval(v, 2.9, 2.9), hex(0xFAC740), lw: 0.75) }
                sticker(&k, oval(pt(0, 3.4), 3.2, 3.2), hex(0xE6334D), lw: 0.7)
            }
        case (.halo, .top):            // above the head – which is below it
            let r = oval(q(0, 21.6 + 0.8 * sin(t * 1.8)), 21, 5.6)
            h.stroke(r, with: .color(hex(0xCC8F14)), lineWidth: 2.6); h.stroke(r, with: .color(hex(0xFFE173)), lineWidth: 1.4)
        default: break
        }
    }

    /// A small Greek cross of size `s` centred on `c`.
    private static func cross(_ c: CGPoint, _ s: CGFloat) -> Path {
        let a = s / 2, b = s / 6.5
        return poly([(-b, -a), (b, -a), (b, -b), (a, -b), (a, b), (b, b), (b, a), (-b, a), (-b, b), (-a, b), (-a, -b), (-b, -b)]
            .map { pt(c.x + $0, c.y + $1) })
    }

    // MARK: Held props
    /// What his right wing holds, gripped at the wrist (the thumb claw is drawn over it afterwards).
    private func drawHeld(_ c: inout GraphicsContext) {
        guard let held = outfit.held else { return }
        let wrist = wingPoints(p.wingR)[1].applying(CGAffineTransform(translationX: 28 + 9.5, y: 28.5))
        var k = c
        k.concatenate(CGAffineTransform(translationX: wrist.x, y: wrist.y))
        switch held {
        case .umbrella:            // a yellow umbrella held up beside him, leaning over; drops run off its edges
            k.concatenate(CGAffineTransform(rotationAngle: (-12 + 2 * sin(t * 1.3)) * .pi / 180))
            let top = pt(0, -17)
            var hook = seg(pt(0, -17), pt(0, 2)); hook.addQuadCurve(to: pt(-3.2, 2.2), control: pt(-0.4, 4.6))
            k.stroke(hook, with: .color(ink), style: line(2.4)); k.stroke(hook, with: .color(hex(0x6B4E3D)), style: line(1.2))
            let l = pt(-12.5, top.y + 2.6), r = pt(12.5, top.y + 2.6), apex = pt(0, top.y - 9.4)
            let m1 = pt(4.2, top.y + 2.6), m2 = pt(-4.2, top.y + 2.6)
            var dome = Path(); dome.move(to: l)
            dome.addQuadCurve(to: apex, control: pt(-12, top.y - 9))
            dome.addQuadCurve(to: r, control: pt(12, top.y - 9))
            dome.addQuadCurve(to: m1, control: pt(8.4, top.y + 0.2))
            dome.addQuadCurve(to: m2, control: pt(0, top.y + 0.2))
            dome.addQuadCurve(to: l, control: pt(-8.4, top.y + 0.2)); dome.closeSubpath()
            k.fill(dome, with: .color(hex(0xFFC93C)))
            inside(k, dome) { g in
                var mid = Path(); mid.move(to: apex); mid.addQuadCurve(to: m1, control: pt(3.6, top.y - 3))
                mid.addLine(to: m2); mid.addQuadCurve(to: apex, control: pt(-3.6, top.y - 3)); mid.closeSubpath()
                g.fill(mid, with: .color(hex(0xF29A2E)))
            }
            k.stroke(dome, with: .color(ink), style: line(0.9))
            k.stroke(seg(apex, pt(0, apex.y - 2.2)), with: .color(ink), style: line(1.4))
            var drops = k
            for (i, o) in [l, r, m2].enumerated() {
                let ph = fract(t / 1.3 + Double(i) * 0.37)
                drops.opacity = min(1, ph / 0.1, (1 - ph) / 0.3)
                sticker(&drops, drop(pt(o.x, o.y + 1.6 + CGFloat(ph) * 9), 2.2, 3.4), hex(0x8FD4FF), lw: 0.55)
            }
        case .crozier:             // Mikuláš's golden crozier, standing up beside him, its crook curling outwards
            k.concatenate(CGAffineTransform(rotationAngle: (-4 + 1.5 * sin(t * 1.1)) * .pi / 180))
            var staff = seg(pt(0, 4), pt(0, -20))
            staff.addCurve(to: pt(5.6, -21.4), control1: pt(0, -24.6), control2: pt(4.8, -25.4))
            staff.addQuadCurve(to: pt(3.4, -17.6), control: pt(6.6, -17.4))
            k.stroke(staff, with: .color(ink), style: line(3.1)); k.stroke(staff, with: .color(hex(0xF2C04A)), style: line(1.7))
            sticker(&k, oval(pt(0, -12), 3, 2.2), hex(0xE6A92E), lw: 0.6)
        case .sparkler:            // New Year's Eve: a fizzing sparkler held up and out
            k.concatenate(CGAffineTransform(rotationAngle: (-38 + 4 * sin(t * 2.1)) * .pi / 180))
            let tip = pt(0, -15)
            k.stroke(seg(pt(0, 2), tip), with: .color(ink), style: line(1.9))
            k.stroke(seg(pt(0, 2), tip), with: .color(hex(0xB9B2AA)), style: line(0.8))
            let glow = Gradient(colors: [hex(0xFFE58A).opacity(0.75), hex(0xFFE58A).opacity(0)])
            k.fill(oval(tip, 13, 13), with: .radialGradient(glow, center: tip, startRadius: 0, endRadius: 6.5))
            var rays = Path()
            for i in 0..<11 {
                let a = Double(i) * 32.7 + t * 40, n = hash(Double(i) * 3.1 + floor(t * 14))
                rays.addPath(seg(polar(tip, a, 1.2), polar(tip, a, 3 + 4 * CGFloat(n))))
            }
            k.stroke(rays, with: .color(.white), style: line(0.7))
            k.stroke(rays, with: .color(hex(0xFFD45C).opacity(0.8)), style: line(0.35))
        case .pomlazka:            // Easter Monday: a braided willow pomlázka with ribbons, swishing back and forth
            k.concatenate(CGAffineTransform(rotationAngle: (34 + 9 * sin(t * 2.4)) * .pi / 180))
            let len: CGFloat = 24
            func braid(_ phase: Double) -> Path {
                poly((0...28).map { i -> CGPoint in
                    let f = CGFloat(i) / 28
                    return pt(f * len, sin(Double(f) * 6 * .pi + phase) * 1.15 * (1 - 0.35 * f))
                }, closed: false)
            }
            for ph in [0.0, .pi] {
                k.stroke(braid(ph), with: .color(ink), style: line(2.7))
                k.stroke(braid(ph), with: .color(ph == 0 ? hex(0xD7B16A) : hex(0xA27C40)), style: line(1.4))
            }
            let end = pt(len, 0)
            for (i, color) in [hex(0xE84855), hex(0xFFC93C), hex(0x3D8BEB)].enumerated() {
                let a = Double(i - 1) * 24 + 12 * sin(t * 6 + Double(i))
                let tail = polar(end, a, 9.4), midP = polar(end, a + 14 * sin(t * 7 + Double(i)), 5)
                var ribbon = Path(); ribbon.move(to: end); ribbon.addQuadCurve(to: tail, control: midP)
                k.stroke(ribbon, with: .color(ink), style: line(2.4)); k.stroke(ribbon, with: .color(color), style: line(1.3))
            }
            sticker(&k, oval(pt(0.6, 0), 3.6, 3), hex(0xE84855), lw: 0.6)                // a ribbon wrapped round the handle
        }
    }

    // MARK: Extras
    /// Fades a looping particle in at the start of its life and out at the end.
    private func fade(_ ph: Double, in a: Double = 0.12, out b: Double = 0.4) -> Double { min(1, ph / a, (1 - ph) / b) }
    private func drawExtras(_ c: inout GraphicsContext, fade fx: Double) {
        guard fx > 0 else { return }
        c.opacity = fx
        var f = c
        switch mood {
        case .sleeping:
            for i in 0..<3 {
                let ph = fract(t / 2.6 + Double(i) / 3), z = zigzagZ(pt(41 + ph * 8 + sin(ph * 6), 34 - ph * 24), 2.6 + 2.8 * ph)
                f.opacity = fx * fade(ph, in: 0.15)
                f.stroke(z, with: .color(ink), style: line(2.4)); f.stroke(z, with: .color(.white), style: line(1.0))
            }
        case .giggle:
            for i in 0..<3 {
                let ph = fract(t / 1.6 + Double(i) / 3), hx: CGFloat = [9, 47, 51][i] + sin(ph * 7 + Double(i)) * 1.5
                f.opacity = fx * fade(ph, in: 0.1, out: 0.35)
                sticker(&f, heart(pt(hx, 32 - ph * 22 - CGFloat(i / 2) * 6), 4.6 + ph * 1.6), hex(0xFF6B94))
            }
        case .grooving:
            for (i, s) in sides.enumerated() {
                let ph = fract(t * 0.95 + Double(i) / 2)
                f.opacity = fx * fade(ph); sticker(&f, note(pt(28 - s * (18 + ph * 4), 36 - ph * 26), 1), .white, lw: 0.85)
            }
        case .sweating:
            let ph = fract(t / 1.5)
            f.opacity = fx * fade(ph, in: 0.01, out: 0.25)
            sticker(&f, drop(pt(45 + p.headDX, 32 + ph * 8), 4.4, 7), hex(0x8FD4FF), lw: 0.8)
        case .exhausted:   // a long sigh: a little white puff drifts out of the corner of his mouth
            let ph = fract(t / 3.4), g = CGFloat(0.65 + 0.35 * ph), m = pt(hc.x - 4.4 - 3.4 * g, hc.y + p.headDY + 7.4 + 2 * g)
            var puff = Path()
            for (x, y, r) in [(1.9, 0.2, 1.5), (-0.6, 0.9, 2.1), (-3.2, 0, 1.7)] as [(CGFloat, CGFloat, CGFloat)] {
                puff.addEllipse(in: box(pt(m.x + x * g, m.y + y * g), 2 * r * g, 2 * r * g)) }
            f.opacity = fx * fade(ph, in: 0.1, out: 0.45)
            f.stroke(puff, with: .color(ink), lineWidth: 1.7); f.fill(puff, with: .color(.white))
        case .dizzy:   // stars circling his head: past the cheeks, under the chin, (dimmer) behind – clear of the ear blades
            for i in 0..<3 {
                let a = t * 2.2 + Double(i) * 2.094, back = CGFloat(max(0, -sin(a))), r = 3.4 - 0.9 * back
                let o = pt(hc.x + p.headDX + cos(a) * 23.5, hc.y + 1.5 + sin(a) * 17)
                let star = poly((0..<8).map { polar(o, t * 90 + Double($0) * 45, $0 % 2 == 0 ? r : r * 0.42) })
                f.opacity = fx * Double(1 - 0.5 * back); sticker(&f, star, hex(0xFFDB59), lw: 0.8)
            }
        case .needsYou: sticker(&c, bang(pt(9, 10 - abs(sin(t * 4.1)) * 1.6), 3), tint)
        case .working:                                                        // thinking dots in the agent's colour
            for i in 0..<3 {
                let d = 2.4 + CGFloat(i) * 0.6
                f.opacity = fx * (fract(t / 1.4 - Double(i) * 0.22) < 0.55 ? 1 : 0.35)
                sticker(&f, oval(pt(46.5 + CGFloat(i) * 3.4, 30.5 - CGFloat(i) * 4.4), d, d), tint, lw: 0.75)
            }
        case .typing:   // a tiny keyboard – under his chin, or beside his left cheek when a hat is there; his wing claws tap
            let side = accessory.underChin, n = side ? 4 : 6, w = CGFloat(n) * 3 + 2
            var k = c, keys = Path()
            k.concatenate(side ? CGAffineTransform(translationX: 8.4, y: 55.2).rotated(by: 0.21)
                               : CGAffineTransform(translationX: 28, y: 60.8))
            for i in 0..<2 * n {
                keys.addPath(rounded(box(pt(CGFloat(i % n) * 3 - w / 2 + 2.5, CGFloat(i / n) * 2 - 1), 2.3, 1.4), 0.4))
            }
            sticker(&k, rounded(box(.zero, w, 5.2), 1.5), hex(0xEFEBF3)); k.fill(keys, with: .color(hex(0xB8B0C2)))
            for (i, s) in sides.enumerated() {   // each claw rests its tip on the keys; the one pressing lights its key up
                let down = sin(t * 15 + Double(i) * .pi) > 0.1, x = s * (w / 2 - 5.4)
                if down { k.fill(rounded(box(pt(x, 1), 3.2, 1.8), 0.5), with: .color(tint)) }
                sticker(&k, clawPath(pt(x + s * 1.4, down ? -3 : -4.4), 90 + Double(s) * 28, 1.5, bend: s), claw, pal.line, lw: 0.6)
            }
        case .shocked:  // manga shock marks beside the head
            var m = Path()
            for a in [-30.0, -10, 10] { for d in [a, 180 - a] { m.addPath(seg(polar(hc, d, 20.6), polar(hc, d, 24.4))) } }
            c.stroke(m, with: .color(ink), style: line(2.6)); c.stroke(m, with: .color(.white), style: line(1.1))
        case .charging: sticker(&c, bolt(pt(50.5, 37), 13 * (1 + 0.06 * sin(t * 4))), hex(0xFFD43F))
        case .hungry:     // a drop of drool at the corner of his open mouth
            let ph = fract(t / 1.6), m = pt(hc.x + shift.width + 3.6, hc.y + shift.height + 9 + CGFloat(ph) * 3)
            f.opacity = fx * fade(ph, in: 0.2, out: 0.3)
            sticker(&f, drop(m, 2.2, 3.2), .white, lw: 0.6)
        case .munching:   // crumbs of whatever he just swallowed
            for i in 0..<3 {
                let ph = fract(t / 1.2 + Double(i) / 3), x = hc.x + shift.width + [-5.0, 1.0, 6.0][i] + sin(ph * 5) * 0.6
                f.opacity = fx * fade(ph, in: 0.1, out: 0.35)
                sticker(&f, oval(pt(x, hc.y + 13 + CGFloat(ph) * 7), 1.6, 1.3), hex(0xEFE3C8), lw: 0.5)
            }
        default: break
        }
    }
}

// MARK: - Notch painter

private struct ZarekNotchPainter {
    let mood: ZarekMood, look: CGSize, tint: Color, t: Double
    var sunglasses = false

    func draw(_ ctx: inout GraphicsContext) {
        // The figure's own expression – frozen at t = 0 for the calm moods, which then change only when he blinks.
        var p = ZarekPose(mood, t: mood.isCalmInNotch ? 0 : t, look: look, blinkAt: t)
        p.browLift *= 0.55; p.eyeScale = min(p.eyeScale, 1.14); p.droop *= 0.8; if mood == .happy { p.brows = 0 }  // it bobs
        if mood == .exhausted { p.lid = 0.75; p.droop = 0 }              // flat, done-for lids (sleepy's are round, browless)
        let lk = clampLook(look), still = mood == .sleeping || mood == .shocked, white = hex(0xECE8E2)
        let fang = ![.sleepy, .sleeping, .working, .typing, .dizzy, .shocked, .exhausted].contains(mood)
        let bob = mood == .happy ? -abs(sin(t * 6)) * 0.9 : mood == .waking ? -abs(sin(t * 5)) * 0.8
            : mood == .grooving ? abs(sin(t * 0.95 * .pi)) * 0.4 : 0       // grooving: half tempo – music plays for hours
        let jig = mood == .shocked ? 0.45 * sin(t * 48) : mood == .giggle ? 0.4 * sin(t * 8) : mood == .dizzy ? 0.6 * sin(2 * t) : 0
        let rock = mood == .grooving ? 0.35 * sin(t * 0.475 * .pi) : 0        // grooving: his head tilts with the bob
        let c = pt(15 + (still ? 0 : lk.width * 1.5) + jig, 8.4 + (still ? 0.3 : lk.height * 0.7 - 0.2) + bob)
        let le = pt(c.x - 5.7, c.y + rock), re = pt(c.x + 5.7, c.y - rock), ox = 15 + (still ? 0 : lk.width * 0.6)
        var ears = Path()   // the barest hint of ears hanging past the eyes, with a hairline of the agent's colour
        for s in sides {
            let tip = pt(ox + s * 13.3, 17.4), bend = pt(ox + s * 14.6, 11), top = pt(ox + s * 13.6, 6.8)
            ears.move(to: pt(ox + s * 9.2, 9.4)); ears.addQuadCurve(to: tip, control: pt(ox + s * 9.6, 14.6))
            if s > 0 { notched(&ears, tip, bend, top, 0.3, 0.6, toward: pt(ox + 11.2, 12.2), by: 0.5) }   // his notch
            else { ears.addQuadCurve(to: top, control: bend) }
            ears.closeSubpath()
        }
        ctx.fill(ears, with: .color(hex(0x141117))); ctx.stroke(ears, with: .color(tint.opacity(0.22)), lineWidth: 0.5)
        let fangPath = poly([pt(c.x + 0.6, c.y + 5.6), pt(c.x + 2.2, c.y + 5.6), pt(c.x + 1.4, c.y + 7.4)])
        if fang { ctx.fill(fangPath, with: .color(.white.opacity(0.35))) }
        if mood == .exhausted { ctx.fill(oval(pt(c.x + 0.6, c.y + 6.5), 2.2, 1.7), with: .color(hex(0xF27389))) }  // "bleh"
        let e = EyeInk(white: white, pupil: hex(0x17121C), lid: .black, line: white, outline: nil)
        for (o, s) in [(le, CGFloat(-1)), (re, 1)] { drawEye(&ctx, o, side: s, p: p, ink: e, w: 7.4, h: 8.6, lw: 1.15, t: t) }
        drawBrows(&ctx, le, re, top: c.y - 1.4 - 4.3 * p.eyeScale, p: p, color: white.opacity(0.6 * p.brows), lw: 1, ceiling: 0.8)
        if sunglasses {   // on black, dark lenses show as a light rim with a glint
            var lenses = Path()
            for o in [le, re] { lenses.addRoundedRect(in: box(o, 9.2, 9.6), cornerSize: CGSize(width: 3.2, height: 3.6)) }
            ctx.fill(lenses, with: .color(hex(0x0B0A0E)))
            lenses.addPath(seg(pt(le.x + 4.6, le.y - 1.6), pt(re.x - 4.6, re.y - 1.6)))
            ctx.stroke(lenses, with: .color(white.opacity(0.55)), lineWidth: 0.7)
            var glint = Path()
            for o in [le, re] { glint.addPath(seg(pt(o.x - 2.6, o.y - 0.8), pt(o.x - 0.6, o.y - 2.4))) }
            ctx.stroke(glint, with: .color(.white.opacity(0.8)), style: line(0.7))
        }
        var f = ctx
        switch mood {
        case .sleeping:
            for i in 0..<2 {
                let ph = fract(t / 2.4 + Double(i) / 2)
                f.opacity = 0.75 * min(1, ph / 0.15, (1 - ph) / 0.4)
                f.stroke(zigzagZ(pt(25.6 + ph * 2, 6.6 - ph * 4.4), 2.2 + ph * 1.4), with: .color(.white), style: line(0.9))
            }
        case .giggle:     // (the glyphs right of the eyes keep clear of them and of the frame, wherever he looks)
            let ph = fract(t / 1.5); f.opacity = min(1, ph / 0.1, (1 - ph) / 0.4)
            f.fill(heart(pt(28 + sin(ph * 6) * 0.3, 12.5 - ph * 8), 3.06), with: .color(hex(0xFF7399)))
        case .grooving:   // every 3 s one note drifts up beside the eyes, on alternating sides
            let n = floor(t / 3), ph = (t - n * 3) / 1.8
            f.opacity = ph < 1 ? 0.85 * min(1, ph / 0.15, (1 - ph) / 0.4) : 0
            f.fill(note(pt(Int(n) % 2 == 0 ? 1.9 : 28.15, 13 - ph * 7), 0.46), with: .color(.white))
        case .needsYou: ctx.fill(bang(pt(27.9, 3.4 - abs(sin(t * 4.1)) * 0.9), 1.7), with: .color(tint))
        case .charging: ctx.fill(bolt(pt(28.2, 8.6), 6.1), with: .color(hex(0xFFD64D)))
        case .working:
            for i in 0..<3 {
                f.opacity = fract(t / 1.4 - Double(i) * 0.22) < 0.55 ? 1 : 0.3
                f.fill(oval(pt(12.6 + CGFloat(i) * 2.4, 16.3), 1.5, 1.5), with: .color(tint))
            }
        case .typing:   // a row of tiny keys over a space bar, one key lit in the agent's colour (static, so it stays calm)
            var keys = rounded(box(pt(15, 16.6), 5.2, 0.85), 0.3)
            for i in [0, 1, 2, 4] as [CGFloat] { keys.addPath(rounded(box(pt(11.4 + i * 1.8, 15.1), 1.35, 1), 0.3)) }
            ctx.fill(keys, with: .color(.white.opacity(0.4)))
            ctx.fill(rounded(box(pt(16.8, 15.1), 1.35, 1), 0.3), with: .color(tint))
        case .sweating: ctx.fill(drop(pt(28.3, 6.4), 2.6, 3.8), with: .color(hex(0x8FD4FF)))
        case .waving:     // a little wing waving hello beside his eyes
            var w = f
            w.concatenate(CGAffineTransform(translationX: 26.9, y: 15.4).rotated(by: (-6 + 20 * sin(t * 9.5)) * .pi / 180).scaledBy(x: 0.74, y: 0.74))
            var wing = Path(); wing.move(to: .zero)
            wing.addQuadCurve(to: pt(-1.2, -7.4), control: pt(-1.6, -3.4))
            wing.addQuadCurve(to: pt(0.8, -5.2), control: pt(0, -5.6))
            wing.addQuadCurve(to: pt(2.4, -6.4), control: pt(1.6, -5))
            wing.addQuadCurve(to: pt(3, -3.4), control: pt(2.4, -4.2))
            wing.addQuadCurve(to: .zero, control: pt(2.2, -1)); wing.closeSubpath()
            w.fill(wing, with: .color(hex(0x5E4E73))); w.stroke(wing, with: .color(white.opacity(0.7)), lineWidth: 0.6)
        case .shocked:
            var l = Path()
            for s in sides { l.addPath(seg(pt(15 + 11 * s, 3.6), pt(15 + 13.2 * s, 1.8))) }
            for s in sides { l.addPath(seg(pt(15 + 11.6 * s, 7.4), pt(15 + 14 * s, 7))) }
            ctx.stroke(l, with: .color(.white.opacity(0.7)), style: line(0.9))
        default: break
        }
    }
}
