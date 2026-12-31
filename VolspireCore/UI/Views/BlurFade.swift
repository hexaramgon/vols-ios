//
//  BlurFade.swift
//  Volspire
//
//  The signup's motion language, shared: fade + drift + a little blur (and
//  optional scale), so a screen seems to settle into its next state rather
//  than swap. `blurFade` is the transition (signup questions, notices);
//  `blurArrive` is the same move as a staggered entrance — pieces settle in
//  one after another, lower orders first, when `arrived` flips true (the
//  portfolio profile assembling itself). Both stay still with Reduce Motion.
//

import SwiftUI

/// Moved from RegisterScreen (unchanged).
struct BlurFadeModifier: ViewModifier {
    let opacity: Double
    let blur: CGFloat
    let y: CGFloat
    let scale: CGFloat

    func body(content: Content) -> some View {
        content
            .opacity(opacity)
            .blur(radius: blur)
            .scaleEffect(scale)
            .offset(y: y)
    }
}

extension AnyTransition {
    static func blurFade(y: CGFloat, scale: CGFloat = 1) -> AnyTransition {
        .modifier(
            active: BlurFadeModifier(opacity: 0, blur: 8, y: y, scale: scale),
            identity: BlurFadeModifier(opacity: 1, blur: 0, y: 0, scale: 1)
        )
    }
}

extension EnvironmentValues {
    /// False for the first moment of a screen that assembles itself, then
    /// true: views marked `blurArrive` settle in, staggered by order. True by
    /// default, so the modifier does nothing anywhere else.
    @Entry var blurArrived = true

    /// This session reached the app by signing in (not by launching already
    /// signed in) — set by AppView. The board plays its entrance only then.
    @Entry var freshSignIn = false
}

private struct BlurArrive: ViewModifier {
    @Environment(\.blurArrived) private var arrived
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let order: Int
    let y: CGFloat
    let scale: CGFloat
    let step: Double
    let response: Double

    func body(content: Content) -> some View {
        let shown = arrived || reduceMotion
        content
            .modifier(BlurFadeModifier(opacity: shown ? 1 : 0, blur: shown ? 0 : 8,
                                       y: shown ? 0 : y, scale: shown ? 1 : scale))
            .animation(
                .spring(response: response, dampingFraction: 0.86).delay(0.05 + Double(order) * step),
                value: shown
            )
    }
}

/// A chat bubble's entrance (a thread's first open): it slides in from its
/// own side — yours from the right, theirs from the left — growing a touch
/// from its tail corner, newest first, quick, no blur. Driven by
/// `blurArrived` like `blurArrive`; still with Reduce Motion.
private struct BubbleArrive: ViewModifier {
    @Environment(\.blurArrived) private var arrived
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let order: Int
    /// nil = centred (a date divider): fades in place.
    let fromMe: Bool?

    func body(content: Content) -> some View {
        let shown = arrived || reduceMotion
        let side: CGFloat = fromMe == nil ? 0 : (fromMe == true ? 22 : -22)
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || fromMe == nil ? 1 : 0.92,
                         anchor: fromMe == true ? .bottomTrailing : .bottomLeading)
            .offset(x: shown ? 0 : side)
            .animation(
                .spring(response: 0.34, dampingFraction: 0.82).delay(Double(order) * 0.025),
                value: shown
            )
    }
}

/// How fast a `blurArrive` entrance runs.
struct BlurArrivePace {
    let step: Double
    let response: Double

    /// The profile: unhurried, piece by piece.
    static let relaxed = BlurArrivePace(step: 0.07, response: 0.6)
    /// Lists (inbox, board): rows tumble in fast.
    static let quick = BlurArrivePace(step: 0.03, response: 0.38)
    /// A chat thread's first open: bubbles snap up almost together.
    static let snappy = BlurArrivePace(step: 0.016, response: 0.28)
}

extension View {
    /// Joins the staggered settle-in (see `blurArrived`); lower orders first.
    /// `step`: seconds between one order and the next; `response`: each
    /// piece's spring. Defaults are the profile's unhurried pace; lists pass
    /// `.quick`.
    func blurArrive(_ order: Int, y: CGFloat = 18, scale: CGFloat = 0.97,
                    pace: BlurArrivePace = .relaxed) -> some View {
        modifier(BlurArrive(order: order, y: y, scale: scale, step: pace.step, response: pace.response))
    }

    /// A chat bubble's first-open entrance (see `BubbleArrive`); `order` 0 =
    /// newest; `fromMe` nil for a centred divider (fades in place).
    func bubbleArrive(_ order: Int, fromMe: Bool?) -> some View {
        modifier(BubbleArrive(order: order, fromMe: fromMe))
    }

    /// Cards settle as they scroll into view: soft, slightly small and
    /// blurred at the edges, full and sharp once in.
    func settlesOnScroll() -> some View {
        scrollTransition(.animated(.smooth(duration: 0.4))) { content, phase in
            content
                .opacity(phase.isIdentity ? 1 : 0.35)
                .blur(radius: phase.isIdentity ? 0 : 5)
                .scaleEffect(phase.isIdentity ? 1 : 0.94)
        }
    }
}
