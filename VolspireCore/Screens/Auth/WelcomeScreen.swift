//
//  WelcomeScreen.swift
//  Volspire
//
//  The unauthenticated root, done as a two-colour print. A flat field of the
//  brand blue (the splash's own colour, so the splash simply clears into it)
//  carries the lockup, the line and the two ways in; above them, running off
//  the top of the screen, the two artists from the web's /about page as a
//  single engraving — line-screened, grained and printed in two inks, deep
//  blue and paper cream — fading down into the field. Each
//  artist is the web's 6-frame "boil" loop under a very slow drift; both run
//  off the clock (not a repeating animation), so nothing else animating on
//  the screen can jolt them.
//
//  The prints are pre-rendered assets (`welcome-print-*`, a light and a dark
//  variant each, made once with Core Image from the web's photos), not
//  engraved on the phone — engraving 12 frames at launch made the photos pop
//  in a beat after the screen. Android ships the same files.
//
//  Parked: `BangWelcomeScreen` is the welcome screen now. The prints are out
//  of the app (they were a fifth of its size) and kept in
//  `docs/parked/welcome-prints`; to show this screen again, move them back
//  into `Main/Assets.xcassets`.
//
//  Dark is the same print in navy and pale blue.
//
//  Sign-in and register are both pushed from here and cross-link to each other.
//

import DesignSystem
import SwiftUI

struct WelcomeScreen: View {
    let onCreateAccount: () -> Void
    let onSignIn: () -> Void
    /// Sign-in / register is coming up on this same background: the print
    /// slides off to the left, the lockup and buttons sink away, and in light
    /// the blue eases into the page colour (all reversed on the way back).
    var departed = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.splashFinished) private var splashFinished
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var shown = false
    /// When the drift began — its scale is worked out from the time since.
    @State private var driftStart = Date.now

    private var inks: WelcomeInks { WelcomeInks(dark: colorScheme == .dark) }

    var body: some View {
        let inks = inks

        GeometryReader { geo in
            VStack(spacing: 0) {
                // Runs up under the status bar, so it's that much taller.
                engraving(height: geo.size.height * 0.62 + geo.safeAreaInsets.top)
                    .offset(x: departed ? -geo.size.width : 0)
                    .opacity(departed ? 0.4 : 1)

                Spacer(minLength: 0)

                VStack(spacing: 0) {
                    VolspireWordmark(height: 44)
                        .foregroundStyle(inks.type)

                    HStack(spacing: 10) {
                        Button(action: onCreateAccount) {
                            Text("Create account")
                                .font(.appCalloutSemibold)
                                .foregroundStyle(inks.field)
                                .frame(maxWidth: .infinity)
                                .frame(height: 50)
                                .background(inks.type, in: Capsule())
                        }
                        Button(action: onSignIn) {
                            Text("Sign in")
                                .font(.appCalloutSemibold)
                                .foregroundStyle(inks.type)
                                .frame(maxWidth: .infinity)
                                .frame(height: 50)
                                .background(inks.type.opacity(0.14), in: Capsule())
                        }
                    }
                    .buttonStyle(CardPress())
                    .padding(.top, 32)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
                .frame(maxWidth: 440)
                .opacity(shown && !departed ? 1 : 0)
                .offset(y: departed ? 140 : (shown ? 0 : 10))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background((departed ? Color.authCanvas : inks.field).ignoresSafeArea())
        .allowsHitTesting(!departed)
        // No fields here, so the keyboard is never this screen's business —
        // but it stays mounted under sign-up, and without this the keyboard
        // there shrank its layout (the print resized and moved).
        .ignoresSafeArea(.keyboard)
        // Held until the splash (the same blue) has cleared, so the print is
        // seen settling in; after a sign-out it plays at once.
        .onChange(of: splashFinished, initial: true) { _, finished in
            guard finished, !shown else { return }
            withAnimation(.smooth(duration: 0.9).delay(0.1)) { shown = true }
        }
    }

    /// The two engravings side by side, the right one feathered over the
    /// left so they read as one print, fading down into the field.
    private func engraving(height: CGFloat) -> some View {
        GeometryReader { geo in
            let half = geo.size.width / 2
            let overlap: CGFloat = 56
            let plateWidth = half + overlap / 2

            ZStack(alignment: .topLeading) {
                plate(WelcomeInks.loops[0], width: plateWidth, height: geo.size.height, anchor: .topTrailing)

                plate(WelcomeInks.loops[1], width: plateWidth, height: geo.size.height, anchor: .topLeading)
                        .mask(
                            LinearGradient(
                                stops: [.init(color: .clear, location: 0),
                                        .init(color: .black, location: overlap / plateWidth)],
                                startPoint: .leading, endPoint: .trailing
                            )
                        )
                        .offset(x: half - overlap / 2)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .mask(
                // The print fades down into the field.
                LinearGradient(
                    stops: [.init(color: .black, location: 0.7), .init(color: .clear, location: 1)],
                    startPoint: .top, endPoint: .bottom
                )
            )
        }
        .frame(height: height)
        .opacity(shown ? 1 : 0)
        .offset(y: shown ? 0 : -24)
        .ignoresSafeArea(edges: .top)
        .accessibilityHidden(true)
    }

    /// One artist's loop at the clips' own rate (≈7.7 fps), with the slow
    /// drift: in to 106% and back over 48s, a smooth cosine, computed from the
    /// clock each tick. Reduce motion: the first frame, still.
    private func plate(_ frames: [String], width: CGFloat, height: CGFloat, anchor: UnitPoint) -> some View {
        // Paused while sign-in / register is up: the print is off-screen then,
        // and the loop shouldn't keep redrawing under the forms.
        TimelineView(.animation(minimumInterval: WelcomeInks.frameStep, paused: departed || reduceMotion)) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            let index = reduceMotion ? 0 : Int(now / WelcomeInks.frameStep) % frames.count
            let elapsed = context.date.timeIntervalSince(driftStart)
            let drift = reduceMotion ? 1 : 1 + 0.03 * (1 - cos(elapsed * 2 * .pi / 48))
            // The asset's light / dark variant follows the theme by itself.
            Image(frames[index])
                .resizable()
                .scaledToFill()
                .scaleEffect(drift, anchor: anchor)
                .frame(width: width, height: height)
                .clipped()
        }
    }
}

// MARK: - Inks

/// The screen's colours for a theme. (The print's inks are baked into the
/// `welcome-print-*` assets: deep blue #0634A0 / paper #F2EBDA in light,
/// navy #06102A / pale blue #96B8FF in dark.)
private struct WelcomeInks: Sendable {
    let dark: Bool

    /// Each artist's 6-frame loop.
    static let loops = ["a", "b"].map { artist in (0 ..< 6).map { "welcome-print-\(artist)-\($0)" } }
    /// The clips' frame rate (≈7.7 fps).
    static let frameStep = 36.0 / 277.0

    /// The flat field — in light, exactly the splash's blue.
    var field: Color {
        dark ? Color.authNight
             : Color(red: 0 / 255, green: 107 / 255, blue: 252 / 255)
    }

    /// The type and the buttons: cream on the blue in light; in dark, the
    /// app's own text colour, so it matches every page after this one.
    var type: Color { dark ? Color.vText : paper }

    /// Paper: the print's light ink.
    var paper: Color {
        dark ? Color(red: 150 / 255, green: 184 / 255, blue: 255 / 255)
             : Color(red: 242 / 255, green: 235 / 255, blue: 218 / 255)
    }
}

// MARK: - Splash handoff

extension EnvironmentValues {
    /// True once the launch splash has finished its exit and been removed —
    /// set by `AppView`. Defaults to true (previews, and anywhere the splash
    /// never ran).
    @Entry var splashFinished = true
}

/// The Volspire spear mark on its own (no tile) — the same vector artwork
/// the splash draws. Ink by default, so it follows light / dark mode.
struct VolspireAppMark: View {
    var size: CGFloat
    var color: Color = .vText

    var body: some View {
        ZStack {
            VolspirePartShape(base: VolspireLogo.bodyAndArrow, pivot: .zero, dx: 0, dy: 0,
                              scale: 1, logoSize: size)
            VolspirePartShape(base: VolspireLogo.wand, pivot: .zero, dx: 0, dy: 0,
                              scale: 1, logoSize: size)
        }
        .foregroundStyle(color)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

#Preview("Light") {
    WelcomeScreen(onCreateAccount: {}, onSignIn: {})
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    WelcomeScreen(onCreateAccount: {}, onSignIn: {})
        .preferredColorScheme(.dark)
}
