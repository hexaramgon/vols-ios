//
//  BangWelcomeScreen.swift
//  Volspire
//
//  The unauthenticated root, in the look of the web's /about page. Nothing,
//  then one chip, then a burst that floods the screen orchid and burns back to
//  black, leaving the logo with a lattice of chips (and a few loose knobs and
//  faders) streaming out from behind it. The logo beats, and each beat sends a
//  ripple of bone through them. The last screen of the web page, ported from
//  its `big-bang-engine.ts`.
//
//  A finger on the screen swells the chips under it; a tap sets it off again.
//
//  Flat inks and no alpha, like the web: things leave by shrinking, never by
//  fading. Every frame is worked out from the clock, so nothing else animating
//  on the screen can jolt it. The same in light and dark.
//
//  `WelcomeScreen` is the earlier blue print; it takes the same arguments, so
//  LoginScreen can show either (its pictures have to go back into the app
//  first — see that file).
//

import DesignSystem
import SwiftUI

struct BangWelcomeScreen: View {
    let onCreateAccount: () -> Void
    let onSignIn: () -> Void
    /// Sign-in / register is coming up on this same background: the lattice
    /// flies past, the copy sinks away and the black eases into the page
    /// colour (all reversed on the way back).
    var departed = false

    @Environment(\.splashFinished) private var splashFinished
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// When the current bang goes off; nil until the splash has cleared.
    @State private var bangAt: Date?
    /// The first bang grows out of one chip; a replay collapses the lattice.
    @State private var isReplay = false
    @State private var finger: CGPoint?
    @State private var copyShown = false

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 18) {
                Spacer(minLength: 0)

                Text("An NYC platform to find other artists")
                    .font(.appCallout)
                    .foregroundStyle(BangInk.bone)
                    .multilineTextAlignment(.center)

                HStack(spacing: 10) {
                    Button(action: onCreateAccount) {
                        Text("Create account")
                            .font(.appCalloutSemibold)
                            .foregroundStyle(BangInk.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(Color(white: 1), in: Capsule())
                    }
                    Button(action: onSignIn) {
                        Text("Sign in")
                            .font(.appCalloutSemibold)
                            .foregroundStyle(Color(white: 1))
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(Color(white: 0.17), in: Capsule())
                    }
                }
                .buttonStyle(CardPress())
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(copyShown && !departed ? 1 : 0)
            .offset(y: departed ? 140 : (copyShown ? 0 : 10))
            .background {
                scene(bottomInset: geo.safeAreaInsets.bottom)
                    .scaleEffect(departed ? 1.7 : 1)
                    .opacity(departed ? 0 : 1)
                    .ignoresSafeArea()
            }
        }
        .background((departed ? Color.authCanvas : BangInk.ink).ignoresSafeArea())
        .allowsHitTesting(!departed)
        // Black in both themes, and in light the clock would be black on it.
        .statusBarHidden(!departed)
        // Stays mounted under sign-up, whose keyboard would resize it.
        .ignoresSafeArea(.keyboard)
        // Held until the splash has cleared; after a sign-out it plays at once.
        .onChange(of: splashFinished, initial: true) { _, finished in
            guard finished, bangAt == nil else { return }
            bangAt = .now + (reduceMotion ? 0 : BangScene.fuse)
        }
        .task(id: bangAt) {
            guard let bangAt else { return }
            if !reduceMotion {
                try? await Task.sleep(for: .seconds(max(0, bangAt.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                if !departed { Haptics.success() }
                try? await Task.sleep(for: .seconds(0.55))
                guard !Task.isCancelled else { return }
            }
            withAnimation(.smooth(duration: 0.6)) { copyShown = true }
        }
    }

    private func scene(bottomInset: CGFloat) -> some View {
        // Paused while sign-in / register is up: nothing of it shows then.
        TimelineView(.animation(minimumInterval: 1 / 60, paused: departed || reduceMotion || bangAt == nil)) { context in
            Canvas { ctx, size in
                guard let bangAt else { return }
                BangScene(
                    size: size, bottomInset: bottomInset, finger: finger, isReplay: isReplay,
                    // Reduce motion: settled, and between beats.
                    since: reduceMotion ? 30.6 : context.date.timeIntervalSince(bangAt)
                ).draw(in: &ctx)
            }
        }
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { finger = $0.location }
                .onEnded { drag in
                    finger = nil
                    if hypot(drag.translation.width, drag.translation.height) < 10 { replay() }
                }
        )
        .accessibilityElement()
        .accessibilityLabel("Volspire")
        .accessibilityAddTraits(.isImage)
    }

    private func replay() {
        guard !reduceMotion, let last = bangAt, Date.now.timeIntervalSince(last) > 2.4 else { return }
        isReplay = true
        bangAt = .now + BangScene.collapse
    }
}

// MARK: - Inks

private enum BangInk {
    static let ink = Color(red: 13 / 255, green: 13 / 255, blue: 13 / 255)
    static let orchid = Color.volspireOrchid
    static let bone = Color(red: 239 / 255, green: 234 / 255, blue: 219 / 255)
}

// MARK: - Scene

/// One frame of it, `since` seconds after the bang (negative before).
private struct BangScene {
    let size: CGSize
    let bottomInset: CGFloat
    let finger: CGPoint?
    let isReplay: Bool
    let since: Double

    /// From the splash clearing to the bang.
    static let fuse = 1.3
    /// How long a replay takes to fall in before it bursts.
    static let collapse = 0.5
    /// Seconds between heartbeats.
    private static let beat = 1.6

    private var center: CGPoint { CGPoint(x: size.width / 2, y: size.height * 0.43) }
    /// The burst's unit, and the distance to the farthest corner.
    private var big: Double { min(size.width * 0.64, 340) }
    private var reach: Double { hypot(size.width / 2, size.height - center.y) }
    private var logoSize: Double { min(size.width * 0.6, 300) }

    func draw(in ctx: inout GraphicsContext) {
        if since < 0, !isReplay { return drawSeed(in: &ctx) }

        // The shockwave: orchid floods the black, then black burns back out
        // through it from the middle.
        let flood = reach * 1.9 * easeOut(since / 0.6)
        let burn = since < 0.28 ? 0 : reach * 1.9 * easeOut((since - 0.28) / 0.8)
        let bursting = since >= 0 && since < 1.08
        if bursting {
            ctx.fill(starburst(flood, turn: since * 0.3), with: .color(BangInk.orchid))
            ctx.fill(starburst(burn, turn: -since * 0.4), with: .color(BangInk.ink))
            if since < 0.5 {
                ctx.fill(starburst(big * 0.9 * sin(.pi * (since / 0.5).squareRoot()), turn: -since),
                         with: .color(BangInk.bone))
            }
        }
        // Chips still out on the orchid are ink; the burn turns them.
        drawLattice(in: &ctx, inkBeyond: bursting ? burn * 0.8 : .infinity)
        drawLogo(in: &ctx)
    }

    /// The one chip: strays fall into it, it swells, shakes, then swallows
    /// itself.
    private func drawSeed(in ctx: inout GraphicsContext) {
        let life = clamp(1 + since / Self.fuse)
        var bone = Path()
        for i in 0 ..< 70 {
            let chip = Chip.all[(i * 7) % Chip.all.count]
            let u = clamp((life - 0.25 - chip.wait * 0.7) / 0.4)
            guard u > 0, u < 1 else { continue }
            let d = (1 - u * u * u) * big * chip.reach * 0.4
            let a = Double(i) * 2.399963 + u * 0.9
            let s = big * 0.045 * smooth(0, 0.25, u)
            add(chip.piece, to: &bone, angle: a, width: s, length: s * (1 + u * 2.5),
                at: CGPoint(x: center.x + cos(a) * d, y: center.y + sin(a) * d))
        }
        let gone = clamp((life - 0.86) / 0.14)
        let s = big * 0.15 * easeOut(life * 2.2) * (1 + life * 0.5) * (1 - gone * gone * gone)
            * (1 + 0.12 * sin(life * life * 60))
        let shake = life * life * life * big * 0.03
        add(0, to: &bone, angle: -.pi / 2, width: s, length: s,
            at: CGPoint(x: center.x + sin(since * 91) * shake, y: center.y + cos(since * 77) * shake))
        ctx.fill(bone, with: .color(BangInk.bone))
    }

    /// The lattice: thrown out by the bang, then streaming out for good in
    /// rings that each sit a fixed ratio wider than the last.
    private func drawLattice(in ctx: inout GraphicsContext, inkBeyond: Double) {
        let fallen = since < 0 ? pow(clamp(1 + since / Self.collapse), 3) : 0
        let fast = since < 0 ? fallen : exp(-since * 2.6)
        let clear = logoSize * 0.46
        let front = clear * 0.6 + beatPhase * reach * 1.25
        let inner = big * 0.2
        let copyY = size.height - bottomInset - 72
        var orchid = Path(), bone = Path(), ink = Path()

        for chip in Chip.all {
            let settle = since < 0 ? 1 : smooth(0.35 + chip.wait, 1.5 + chip.wait, since)
            let u = (chip.phase + (since + 100) * 0.02).truncatingRemainder(dividingBy: 1)
            let r = inner * pow(reach * 1.2 / inner, u)
            let flight = chip.reach * big * 0.55 * (1 - exp(-max(0, since) * 5))
            let d = mix(flight, r, settle) * (1 - fallen)
            let a = chip.angle + since * 0.02 + settle * u * 0.7
            let p = CGPoint(x: center.x + cos(a) * d, y: center.y + sin(a) * d)

            let lit = since < 1.6 ? 0 : 1 - smooth(0, reach * 0.11, abs(d - front))
            // Room for the logo, and for the line and the buttons.
            let copy = smooth(0.9, 1.4, hypot((p.x - center.x) / 230, (p.y - copyY) / 100))
            let rest = r * 0.05 * (1 + lit * 0.8) * smooth(clear, clear * 1.7, r)
            var s = mix(big * 0.06 * (0.5 + chip.reach * 0.4), rest, settle) * (1 - fallen * 0.6)
            // Cleared off the copy by the time it fades in.
            s *= mix(1, copy, since < 0 ? 1 : smooth(0.2, 0.6, since))
            if let finger { s *= 1 + 1.4 * (1 - smooth(0, 110, hypot(p.x - finger.x, p.y - finger.y))) }
            let long = s * (1 + fast * 5)
            guard s > 0.4, p.x > -long, p.y > -long, p.x < size.width + long, p.y < size.height + long else { continue }

            let width = s * (1 - fast * 0.45)
            if d > inkBeyond { add(chip.piece, to: &ink, angle: a, width: width, length: long, at: p) }
            else if lit > 0.35 { add(chip.piece, to: &bone, angle: a, width: width, length: long, at: p) }
            else { add(chip.piece, to: &orchid, angle: a, width: width, length: long, at: p) }
        }
        ctx.fill(ink, with: .color(BangInk.ink))
        ctx.fill(orchid, with: .color(BangInk.orchid))
        ctx.fill(bone, with: .color(BangInk.bone))
    }

    private func drawLogo(in ctx: inout GraphicsContext) {
        var scale: Double
        if since < 0 {
            scale = 1 - pow(clamp(1 + since / Self.collapse), 3)
        } else {
            // Overshoots, then sits.
            let t = clamp((since - 0.4) / 0.6) - 1
            scale = t <= -1 ? 0 : 1 + 2.2 * t * t * t + 1.2 * t * t
        }
        if since > 1.6 { scale *= 1 + 0.09 * smooth(0, 0.16, beatPhase) * (1 - smooth(0.16, 0.45, beatPhase)) }
        guard scale > 0.01 else { return }
        let unit = logoSize * scale / Self.markBounds.width
        let place = CGAffineTransform(translationX: center.x, y: center.y)
            .scaledBy(x: unit, y: unit)
            .translatedBy(x: -Self.markBounds.midX, y: -Self.markBounds.midY)
        ctx.fill(VolspireLogo.bodyAndArrow.applying(place), with: .color(BangInk.bone), style: FillStyle(eoFill: true))
        ctx.fill(VolspireLogo.wand.applying(place), with: .color(BangInk.bone))
    }

    private static let markBounds = VolspireLogo.bodyAndArrow.boundingRect.union(VolspireLogo.wand.boundingRect)

    /// 0...1 through the current heartbeat.
    private var beatPhase: Double {
        max(0, since).truncatingRemainder(dividingBy: Self.beat) / Self.beat
    }

    private func starburst(_ radius: Double, turn: Double) -> Path {
        var path = Path()
        guard radius > 0 else { return path }
        path.addLines(Chip.spikes.enumerated().map { i, k in
            let a = Double(i) / Double(Chip.spikes.count) * 2 * .pi + turn
            return CGPoint(x: center.x + cos(a) * radius * k, y: center.y + sin(a) * radius * k)
        })
        path.closeSubpath()
        return path
    }
}

/// Adds a piece with its long side along `angle`.
private func add(_ piece: Int, to path: inout Path, angle: Double, width: Double, length: Double, at p: CGPoint) {
    let dx = cos(angle), dy = sin(angle)
    path.addPath(Chip.pieces[piece], transform: CGAffineTransform(
        a: dy * width, b: -dx * width, c: dx * length, d: dy * length, tx: p.x, ty: p.y
    ))
}

// MARK: - Splash

/// What's behind the logo on the splash: the settled lattice on black, streaming
/// out from behind the logo as it opens, then rushing off past the edges.
struct SplashField: View {
    /// Seconds since it came on screen.
    let clock: Double
    /// The logo tile's size: the lattice keeps clear of it.
    let logoSize: Double
    /// 0...1: how far the chips are into rushing off.
    let leaving: Double

    /// A still frame between beats, for Reduce Motion.
    static let settled = 30.6
    private static let beat = 1.6

    /// The logo's scale: one push a beat, sending a ripple of bone out.
    static func heartbeat(at clock: Double) -> Double {
        let phase = clock.truncatingRemainder(dividingBy: beat) / beat
        return 1 + 0.07 * smooth(0, 0.16, phase) * (1 - smooth(0.16, 0.45, phase))
    }

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(BangInk.ink))
            if leaving < 1 { drawLattice(in: &ctx, size: size) }
        }
    }

    private func drawLattice(in ctx: inout GraphicsContext, size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let reach = hypot(center.x, center.y)
        let rush = leaving * leaving
        let arrived = easeOut(clock / 0.9)
        let fast = exp(-clock * 5)
        let clear = logoSize * 0.46
        let inner = clear * 0.4
        let front = clear * 0.6 + clock.truncatingRemainder(dividingBy: Self.beat) / Self.beat * reach * 1.25
        var orchid = Path(), bone = Path()
        for chip in Chip.all {
            let u = (chip.phase + clock * 0.03).truncatingRemainder(dividingBy: 1)
            let r = inner * pow(reach * 1.2 / inner, u)
            let d = r * arrived + rush * reach * 1.3
            let a = chip.angle + clock * 0.02 + u * 0.7
            let p = CGPoint(x: center.x + cos(a) * d, y: center.y + sin(a) * d)
            let lit = 1 - smooth(0, reach * 0.11, abs(d - front))
            let s = r * 0.05 * arrived * (1 + lit * 0.8) * smooth(clear, clear * 1.7, d)
            let long = s * (1 + fast * 3 + rush * 5)
            guard s > 0.4, p.x > -long, p.y > -long, p.x < size.width + long, p.y < size.height + long else { continue }
            // Chips and knobs only: a loose fader this size reads as a cross.
            let piece = chip.piece == 2 ? 0 : chip.piece
            if lit > 0.35 { add(piece, to: &bone, angle: a, width: s, length: long, at: p) }
            else { add(piece, to: &orchid, angle: a, width: s, length: long, at: p) }
        }
        ctx.fill(orchid, with: .color(BangInk.orchid))
        ctx.fill(bone, with: .color(BangInk.bone))
    }
}

// MARK: - Cast

private struct Chip {
    let angle: Double
    let phase: Double
    /// Index into `pieces`.
    let piece: Int
    /// How far the bang throws it.
    let reach: Double
    let wait: Double

    private static let rings = 13
    private static let perRing = 36

    /// Seeded, so it's the same every time.
    static let all: [Chip] = {
        var random = SeededRandom(state: 7)
        return (0 ..< rings * perRing).map { i in
            let ring = i / perRing
            return Chip(
                angle: (Double(i % perRing) + (ring.isMultiple(of: 2) ? 0 : 0.5)) / Double(perRing) * 2 * .pi,
                phase: Double(ring) / Double(rings),
                // About one in eight is a loose knob or fader.
                piece: random.next() < 0.12 ? 1 + Int(random.next() * 2) : 0,
                reach: 1.8 + random.next() * 2.6,
                wait: random.next() * 0.5
            )
        }
    }()

    /// The burst's jagged edge.
    static let spikes: [Double] = {
        var random = SeededRandom(state: 21)
        return (0 ..< 120).map { $0.isMultiple(of: 2) ? 0.86 + random.next() * 0.5 : 0.62 + random.next() * 0.2 }
    }()

    /// The pieces, about one unit across: a chip (a soft square on its
    /// corner), a knob and a fader.
    static let pieces: [Path] = [
        Path(roundedRect: CGRect(x: -0.37, y: -0.37, width: 0.74, height: 0.74), cornerRadius: 0.13)
            .applying(CGAffineTransform(rotationAngle: .pi / 4)),
        Path(ellipseIn: CGRect(x: -0.4, y: -0.4, width: 0.8, height: 0.8))
            .subtracting(Path(CGRect(x: -0.06, y: -0.34, width: 0.12, height: 0.29))),
        Path(CGRect(x: -0.05, y: -0.5, width: 0.1, height: 1))
            .union(Path(CGRect(x: -0.22, y: -0.2, width: 0.44, height: 0.17))),
    ]
}

private struct SeededRandom {
    var state: UInt32

    /// 0..<1 (mulberry32, as on the web).
    mutating func next() -> Double {
        state &+= 0x6D2B_79F5
        var t = (state ^ (state >> 15)) &* (1 | state)
        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
        return Double(t ^ (t >> 14)) / 4_294_967_296
    }
}

private func clamp(_ v: Double) -> Double { min(1, max(0, v)) }
private func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
private func easeOut(_ t: Double) -> Double { 1 - pow(1 - clamp(t), 3) }
private func smooth(_ a: Double, _ b: Double, _ v: Double) -> Double {
    let t = clamp((v - a) / (b - a))
    return t * t * (3 - 2 * t)
}

#Preview {
    BangWelcomeScreen(onCreateAccount: {}, onSignIn: {})
}
