//
//  IntroModal.swift
//  Volspire
//
//  First-visit explainers, TikTok-style: the first time someone lands on a
//  section (Listings, Workspace, Marketplace) a centred
//  card pops over everything — dimmed backdrop, big glyph, title, a line of
//  context, "Got it". Dismissing it (button or backdrop) hides it for good on
//  this device, per id, under the same key the old inline IntroCard used
//  (`volspire:intro-dismissed:<id>`), so anyone who closed a card never sees
//  its modal.
//
//  Screens attach `.introModal(_:active:ready:)` (ready = their content has
//  loaded, so the tip never pops over skeletons); the one host lives at the root
//  (OverlaidRootView) above the tab bar and mini-player. One at a time: a
//  request while another shows is dropped and simply asks again next visit.
//
//  A spec with an `action` shows a button plus "Not now" instead of "Tap
//  anywhere to continue" (the push primer); either choice hides it for good.
//

import DesignSystem
import SwiftUI

struct IntroSpec: Identifiable, Equatable {
    let id: String
    let icon: LucideIcon.Name
    let title: String
    let message: String
    /// Button title; the handler is passed to `IntroModalCenter.present`.
    var action: String? = nil
}

/// Each section's first-visit explainer.
extension IntroSpec {
    /// Shown once before the system notification prompt, so the prompt
    /// arrives with a reason (and a "Not now" doesn't burn it).
    static let pushPrimer = IntroSpec(
        id: "push-primer", icon: .bell, title: "Turn on notifications",
        message: "Know when someone messages you, wants to collaborate, or comments on your music.",
        action: "Turn on"
    )
    static let listings = IntroSpec(
        id: "listings", icon: .megaphone, title: "Listings",
        message: "Open calls for collaborators. Post what you need, like a vocalist or a mix engineer, and artists respond to you directly."
    )
    static let workspace = IntroSpec(
        id: "workspace", icon: .folderOpen, title: "Your Workspace",
        message: "Where your projects live. Make a folder, invite collaborators, and keep stems, bounces and references in one place."
    )
    /// The free-packs slice gets its own copy (and id, so the full
    /// marketplace intro still shows once paid features launch).
    static var marketplace: IntroSpec {
        FeatureFlags.freePacksOnly
            ? IntroSpec(
                id: "marketplace-free-packs", icon: .store, title: "Marketplace",
                message: "Free sample packs from artists on Volspire. Grab loops, drum kits and presets, or share your own."
            )
            : IntroSpec(
                id: "marketplace", icon: .store, title: "Marketplace",
                message: "Beats, sample packs and services from artists on Volspire. License a beat, grab a pack, or book a mix."
            )
    }
}

@MainActor @Observable
final class IntroModalCenter {
    static let shared = IntroModalCenter()
    private(set) var current: IntroSpec?
    @ObservationIgnored private var onAction: (() -> Void)?

    static func key(_ id: String) -> String { "volspire:intro-dismissed:\(id)" }
    static func isDismissed(_ id: String) -> Bool {
        UserDefaults.standard.bool(forKey: key(id))
    }

    func present(_ spec: IntroSpec, onAction: (() -> Void)? = nil) {
        guard current == nil, !Self.isDismissed(spec.id) else { return }
        self.onAction = onAction
        withAnimation(.smooth(duration: 0.32)) { current = spec }
    }

    func dismiss() {
        guard let spec = current else { return }
        UserDefaults.standard.set(true, forKey: Self.key(spec.id))
        onAction = nil
        withAnimation(.smooth(duration: 0.22)) { current = nil }
    }

    /// The spec's button: dismiss, then run its handler.
    func runAction() {
        let action = onAction
        dismiss()
        action?()
    }
}

// MARK: - Trigger

private struct IntroModalTrigger: ViewModifier {
    let spec: IntroSpec
    let active: Bool
    /// The section's content has landed — the tip waits for it instead of
    /// popping over skeletons.
    let ready: Bool
    @Environment(\.isActiveRootTab) private var isActiveRootTab

    private var shouldShow: Bool { active && ready && isActiveRootTab }

    func body(content: Content) -> some View {
        content
            // A beat after the section settles, and only if it's still the
            // one on screen by then.
            .task(id: shouldShow) {
                guard shouldShow, !IntroModalCenter.isDismissed(spec.id) else { return }
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled, shouldShow else { return }
                IntroModalCenter.shared.present(spec)
            }
    }
}

extension View {
    /// Shows `spec` as a first-visit modal while `active` (and this root tab
    /// is on screen), once `ready` (its content has loaded), until it's been
    /// dismissed once.
    func introModal(_ spec: IntroSpec, active: Bool = true, ready: Bool) -> some View {
        modifier(IntroModalTrigger(spec: spec, active: active, ready: ready))
    }
}

// MARK: - Host

/// The full-screen dim behind popups and coach marks: a light blur under a
/// black wash, edge to edge. Keep it mounted and fade it with `.opacity` — a
/// material that unmounts blinks instead of fading.
struct DimBackdrop: View {
    /// Material strength (the blur's opacity).
    var blur: Double = 0.5
    /// Black wash on top.
    var dim: Double = 0.85

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).opacity(blur)
            Color.black.opacity(dim)
        }
        .ignoresSafeArea()
    }
}

/// The modal itself; mount once, above the app's chrome. Styled exactly like
/// the player's coach marks (FullScreenTapHint): a dark full-screen dim, a big
/// white glyph, an 18pt title and 16pt line in white — no card. A tap anywhere
/// dismisses it; a faint "Tap anywhere to continue" says so.
struct IntroModalHost: View {
    @State private var center = IntroModalCenter.shared
    /// The last tip shown — kept mounted so it fades out with the dim.
    @State private var shownSpec: IntroSpec?
    /// Taps are ignored for a beat after a tip appears, so a frantic or
    /// stray tap can't dismiss it before it's been read.
    @State private var locked = false

    /// How long a tip stays put before a tap can dismiss it.
    private static let minimumShow: Duration = .milliseconds(1200)

    private var visible: Bool { center.current != nil }

    // Dim and content are one layer faded by opacity, like the player's
    // coach marks — no insertion transition on the content, so it can never
    // be left behind (invisible) while the dim shows.
    var body: some View {
        ZStack {
            // Heavier blur than the coach marks: a tip is about the section
            // behind it, not the content, so it shouldn't compete.
            DimBackdrop(blur: 1, dim: 0.7)

            if let spec = center.current ?? shownSpec {
                content(spec)
                    .offset(y: visible ? 0 : 14)
                    .transition(.identity)
            }
        }
        .opacity(visible ? 1 : 0)
        .contentShape(.rect)
        .allowsHitTesting(visible)
        .onTapGesture { if !locked { center.dismiss() } }
        .onChange(of: center.current) { _, spec in
            if let spec { shownSpec = spec }
        }
        .task(id: center.current?.id) {
            guard center.current != nil else { return }
            locked = true
            try? await Task.sleep(for: Self.minimumShow)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { locked = false }
        }
    }

    private func content(_ spec: IntroSpec) -> some View {
        VStack(spacing: 22) {
            LucideIcon(spec.icon, size: 64)
                .foregroundStyle(.white)
                .frame(width: 120, height: 96)

            VStack(spacing: 6) {
                Text(spec.title)
                    .font(.appTitle3)
                    .foregroundStyle(.white)
                Text(spec.message)
                    .font(.appBody)
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)

            // "Tap anywhere" appears once the tip has had its moment; an
            // action tip's buttons show right away (they're deliberate taps).
            Group {
                if let action = spec.action {
                    VStack(spacing: 6) {
                        // White on the dark dim (the app's primary capsule is
                        // ink, which vanished here in light mode).
                        Button { center.runAction() } label: {
                            Text(action)
                                .font(.appSubheadlineSemibold)
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .frame(height: 48)
                                .background(.white, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Button { center.dismiss() } label: {
                            Text("Not now")
                                .font(.appSubheadlineMedium)
                                .foregroundStyle(.white.opacity(0.75))
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: 260)
                } else {
                    Text("Tap anywhere to continue")
                        .font(.appFootnote)
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
            .padding(.top, 6)
            .opacity(locked && spec.action == nil ? 0 : 1)
            .allowsHitTesting(!locked || spec.action != nil)
        }
        .padding(.horizontal, 32)
        .modifier(IntroAccessibility(hasAction: spec.action != nil))
    }
}

/// A plain tip reads as one dismiss button; an action tip keeps its button
/// separately reachable.
private struct IntroAccessibility: ViewModifier {
    let hasAction: Bool

    func body(content: Content) -> some View {
        if hasAction {
            content.accessibilityAddTraits(.isModal)
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits([.isModal, .isButton])
                .accessibilityHint("Dismisses this tip")
        }
    }
}

// MARK: - Explore walkthrough

/// The first-visit walkthrough (2026-12-18): no cards — the real app, with
/// everything but the one thing to touch softly blurred back (TourVeil).
///   0. Just signed up: a short welcome in the app's own look (TourGreeting).
///   1. Explore: the Spotlight card's play spot lit ("Tap to play") — it plays
///      the track and opens it full screen (TourHost, at the root).
///   2. The player: the comments bubble lit ("Swipe left for comments")
///      (CommentsSwipeHintHost, inside the player).
///   3. Comments open: the grabber lit ("Swipe down to close") — the real
///      pull-down closes the player (TourSwipeDownHost).
///   4–5. The app goes to the Meetups page, then the Board, each softly
///      blurred with a line on what it's for and "Next" (RootTabView
///      switches tabs with the step).
///   6. Still on the Board: "Welcome to Volspire" — its "Let's go" ends the
///      tour and opens their Profile.
///   6. "Welcome to Volspire": the end.
/// Once per device (`volspire:tour:explore`; FeatureFlags.tourEveryLaunch
/// for debug); Skip ends it at any step.
@MainActor @Observable
final class TourCenter {
    enum Step { case greeting, settle, tapTrack, swipeComments, swipeDown, meetups, board, welcome }
    enum Spot { case play, comments, grabber, meetupsTab, boardTab }

    static let shared = TourCenter()
    private static let doneKey = "volspire:tour:explore"

    private(set) var step: Step?
    /// Each lit element's frame (global), reported by `.tourAnchor(_:)`.
    var anchors: [Spot: CGRect] = [:]
    /// Set at the end of sign-up: the greeting plays first (their handle).
    var pendingGreeting: String?
    /// The handle the greeting shows.
    private(set) var greetingName: String?

    var isDone: Bool {
        #if DEBUG
        // FeatureFlags.tourEveryLaunch: every launch, for working on it.
        if FeatureFlags.tourEveryLaunch { return false }
        #endif
        return UserDefaults.standard.bool(forKey: Self.doneKey)
    }

    /// The greeting has played this launch (or never will).
    private var greeted = false

    private var greetingExpected: Bool {
        var debugEveryLaunch = false
        #if DEBUG
        debugEveryLaunch = FeatureFlags.tourEveryLaunch
        #endif
        return !greeted && (pendingGreeting != nil || debugEveryLaunch)
    }

    /// The end of sign-up (email or Apple / Google): this account gets the
    /// welcome and the walkthrough. A new account always does — even on a
    /// device where an earlier account already went through it.
    func newAccount(username: String) {
        UserDefaults.standard.set(false, forKey: Self.doneKey)
        pendingGreeting = username
        // Up now, before the app switches over: the main UI's very first
        // frame is the greeting (on the sign-up screens' own background), so
        // sign-up flows straight into it — Explore never shows in between.
        beginGreetingIfNeeded(fallbackName: username)
    }

    /// The app is up with a new account queued (or the debug flag): the
    /// greeting first. `fallbackName`: the signed-in handle, for debug.
    func beginGreetingIfNeeded(fallbackName: String?) {
        guard step == nil, !isDone, greetingExpected else { return }
        greeted = true
        greetingName = pendingGreeting ?? fallbackName
        pendingGreeting = nil
        step = .greeting
    }

    /// The greeting finished: Explore shows on its own for a few seconds
    /// (look, don't touch — `.settle`), then the first step.
    func greetingDone() {
        guard step == .greeting else { return }
        step = .settle
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard step == .settle else { return }
            step = nil
            startIfNeeded()
        }
    }

    /// Explore is up with something to play: start, once.
    func startIfNeeded() {
        // Only right after sign-up: the greeting has played (it starts this
        // after) — never for an account that was already there.
        guard step == nil, !isDone, greeted, !greetingExpected, anchors[.play] != nil else { return }
        // The tour is the player's intro: its own "swipe up" coach mark
        // doesn't follow it.
        FullScreenTapHint.markSeen()
        withAnimation(.smooth(duration: 0.35)) { step = .tapTrack }
    }

    /// The player opened full screen.
    func trackOpened() {
        guard step == .tapTrack else { return }
        step = .swipeComments
    }

    /// Comments opened: next, how to close the player.
    func commentsOpened() {
        guard step == .swipeComments else { return }
        withAnimation(.smooth(duration: 0.35)) { step = .swipeDown }
    }

    /// The player closed: the last step → the tabs; earlier, it ends the tour.
    func playerClosed() {
        switch step {
        case .swipeDown:
            // Once the card has docked.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                guard step == .swipeDown else { return }
                withAnimation(.smooth(duration: 0.35)) { step = .meetups }
            }
        case .swipeComments: finish()
        default: break
        }
    }

    /// "Next" on Meetups, then the Board.
    func next() {
        withAnimation(.smooth(duration: 0.35)) {
            switch step {
            case .meetups: step = .board
            case .board: step = .welcome
            default: break
            }
        }
    }

    /// Set by "Let's go": the root opens Profile as the tour ends.
    private(set) var opensProfile = false

    /// "Let's go" on the welcome: the end — on to their Profile.
    func letsGo() {
        opensProfile = true
        finish()
    }

    /// The root took the "open Profile" hand-off.
    func profileOpened() { opensProfile = false }

    /// The end, or Skip: done for good.
    func finish() {
        guard step != nil else { return }
        UserDefaults.standard.set(true, forKey: Self.doneKey)
        withAnimation(.smooth(duration: 0.3)) { step = nil }
    }
}

extension View {
    /// Marks this view as one of the walkthrough's lit elements (its frame, kept current).
    func tourAnchor(_ spot: TourCenter.Spot) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            TourCenter.shared.anchors[spot] = frame
        }
    }
}

/// The walkthrough's look, every step: the screen softly blurred and washed
/// in the base colour, easing in away from the lit element instead of a hard
/// spotlight; a title + line in the app's type beside it (centred when
/// nothing's lit); an optional button in the app's primary style; Skip
/// top-right. Follows the colour scheme it's in.
struct TourVeil: View {
    /// The lit element's frame (global); nil = nothing lit (the closing step).
    let lit: CGRect?
    let title: String
    let message: String
    /// The text sits above the lit element instead of below.
    var textAbove = false
    /// Touches go through to the app everywhere (a real gesture is the step,
    /// e.g. pulling the player down); only Skip takes taps.
    var passesTouches = false
    /// Taps reach the lit element through its cut-out (off: look, don't touch).
    var litTappable = true
    /// Blur strength (the material's opacity) and the base-colour wash on
    /// top. Explore's steps: a full blur; the player's: the coach marks'
    /// lighter blur (DimBackdrop's 0.5 / 0.85).
    var blur: Double = 1
    var wash: Double = 0.72
    /// A button under the text ("Next", "Let's go").
    var action: (title: String, run: () -> Void)?
    /// Skip shows (not on the closing step).
    var showsSkip = true
    /// Clear space between the text and the lit element.
    var textGap: CGFloat = 24
    /// Nothing lit: the text sits low on the screen (above the tab bar and
    /// mini player) instead of in the middle — the page stays the subject.
    var textLow = false

    var body: some View {
        let hole = (lit ?? .zero).insetBy(dx: -8, dy: -8)
        let radius = min(hole.height, hole.width) / 2
        ZStack {
            ZStack {
                Rectangle().fill(.ultraThinMaterial).opacity(blur)
                Color.vBase.opacity(wash)
            }
            .mask {
                ZStack {
                    Rectangle().fill(.black)
                    if lit != nil {
                        RoundedRectangle(cornerRadius: radius + 12, style: .continuous)
                            .fill(.black)
                            .frame(width: hole.width + 24, height: hole.height + 24)
                            .position(x: hole.midX, y: hole.midY)
                            .blur(radius: 34)
                            .blendMode(.destinationOut)
                    }
                }
                .compositingGroup()
            }
            .contentShape(TourCutout(hole: lit != nil && litTappable ? hole : .zero, radius: radius), eoFill: true)
            .onTapGesture {}
            .allowsHitTesting(!passesTouches)

            // Low text: the page fades out to the base colour behind it, so
            // the words sit on a clean ground and the page still shows above.
            if lit == nil && textLow {
                LinearGradient(stops: [
                    .init(color: Color.vBase.opacity(0), location: 0.4),
                    .init(color: Color.vBase.opacity(0.97), location: 0.62),
                    .init(color: Color.vBase, location: 1),
                ], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            }

            text
                .padding(.horizontal, ViewConst.screenPaddings)
                .modifier(TourTextPlacement(lit: lit == nil ? nil : hole, above: textAbove, gap: textGap, low: textLow))

            if showsSkip {
                Button { TourCenter.shared.finish() } label: {
                    Text("Skip")
                        .font(.appSubheadlineMedium)
                        .foregroundStyle(Color.vText2)
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.top, ViewConst.safeAreaInsets.top)
                .padding(.trailing, 8)
            }
        }
        .ignoresSafeArea()
    }

    private var text: some View {
        let centred = lit == nil && !textLow
        return VStack(alignment: centred ? .center : .leading, spacing: 4) {
            Text(title)
                .font(centred ? .appTitle2 : .appTitle3)
                .foregroundStyle(Color.vText)
            Text(message)
                .font(.appSubheadline)
                .foregroundStyle(Color.vText2)
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                Button { Haptics.impact(); action.run() } label: {
                    Text(action.title)
                        .font(.appSubheadlineSemibold)
                        .foregroundStyle(Color.vOnInverse)
                        .padding(.horizontal, 22)
                        .frame(height: 40)
                        .background(Color.vInverse, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 12)
            }
        }
        .multilineTextAlignment(centred ? .center : .leading)
        .frame(maxWidth: .infinity, alignment: centred ? .center : .leading)
    }
}

/// Where the veil's text goes: beside the lit element (below, or above), or
/// in the middle when nothing's lit.
private struct TourTextPlacement: ViewModifier {
    let lit: CGRect?
    let above: Bool
    let gap: CGFloat
    let low: Bool

    func body(content: Content) -> some View {
        if let lit {
            content
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: above ? .bottom : .top)
                .padding(above ? .bottom : .top, above ? UIScreen.size.height - lit.minY + gap : lit.maxY + gap)
        } else if low {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 170)
        } else {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The root host: the greeting, then the steps that happen outside the
/// player — Explore's Spotlight, the Meetups / Board tabs, the welcome.
struct TourHost: View {
    @State private var center = TourCenter.shared
    @Environment(SocialStore.self) private var social

    private var isPageStep: Bool { center.step == .meetups || center.step == .board }

    var body: some View {
        // The page steps (Meetups, the Board) show the page on its own first.
        TourReveal(key: center.step, enabled: isPageStep) { steps }
    }

    @ViewBuilder
    private var steps: some View {
        ZStack {
            switch center.step {
            case .greeting:
                TourGreeting(name: center.greetingName ?? social.myProfile?.username) { center.greetingDone() }
                    .transition(.opacity)
            case .settle:
                // Explore, untouchable for a moment, before the first step.
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture {}
                    .gesture(DragGesture(minimumDistance: 0))
                    .ignoresSafeArea()
            case .tapTrack:
                if let lit = center.anchors[.play] {
                    TourVeil(lit: lit, title: "Tap to play",
                             message: "It opens full screen. Swipe up for the next track.")
                        .transition(.opacity)
                }
            case .meetups:
                // On the Meetups page itself, lightly blurred so it shows.
                TourVeil(lit: nil, title: "Meetups",
                         message: "Curated sessions in NYC. RSVP, drop your tracks in the vault ahead of time, and meet your next collaborator in person.",
                         blur: 0.5, wash: 0.6,
                         action: ("Next", { center.next() }), textLow: true)
                    .transition(.opacity)
            case .board:
                TourVeil(lit: nil, title: "The Collab Board",
                         message: "Open calls from artists. Post what you need, like a vocalist or a mix, or answer someone's call. That's how collabs start.",
                         blur: 0.5, wash: 0.6,
                         action: ("Next", { center.next() }), textLow: true)
                    .transition(.opacity)
            case .welcome:
                // Over the Board (no tab change), the last word.
                TourVeil(lit: nil, title: "Welcome to Volspire",
                         message: "Find your people and make something together.",
                         action: ("Let's go", { center.letsGo() }), showsSkip: false)
                    .transition(.opacity)
            default:
                EmptyView()
            }
        }
        .animation(.smooth(duration: 0.35), value: center.step)
    }
}

/// Step 0, a new account's first moment, in the app's own look (its base
/// colour, its type, its accent): a soft accent glow blooms behind, two
/// ripples pulse out and a few sparks burst; the wordmark springs in, then
/// "You're in," and their handle rise in one after another (a shimmer sweeps
/// the handle); it holds, then lifts and blurs away onto Explore.
private struct TourGreeting: View {
    let name: String?
    let onDone: () -> Void
    @State private var shown = 0
    @State private var bloom = false
    @State private var shimmer = false
    @State private var leaving = false
    @State private var burstStart: Date?
    /// Plays once the launch splash has gone (it's mounted under it).
    @Environment(\.splashFinished) private var splashFinished

    var body: some View {
        ZStack {
            // The sign-up screens' canvas, so finishing sign-up flows straight
            // into this (base in light, their near-black in dark).
            Color.authCanvas.ignoresSafeArea()

            // The glow: orchid, very soft, breathing behind the words.
            Circle()
                .fill(RadialGradient(colors: [Color.volspireOrchid.opacity(0.32), Color.volspireOrchid.opacity(0)],
                                     center: .center, startRadius: 0, endRadius: 220))
                .frame(width: 440, height: 440)
                .scaleEffect(bloom ? 1 : 0.3)
                .opacity(bloom ? 1 : 0)

            // Two ripples out from the middle.
            ForEach(0 ..< 2, id: \.self) { i in
                Circle()
                    .strokeBorder(Color.volspireOrchid.opacity(0.35), lineWidth: 1.5)
                    .frame(width: 120, height: 120)
                    .scaleEffect(bloom ? 3.2 : 0.6)
                    .opacity(bloom ? 0 : 0.9)
                    .animation(.easeOut(duration: 1.6).delay(Double(i) * 0.35), value: bloom)
            }

            sparks

            VStack(spacing: 14) {
                VolspireWordmark(height: 26)
                    .foregroundStyle(Color.vText)
                    .scaleEffect(shown >= 1 ? 1 : 0.7)
                    .modifier(TourRise(on: shown >= 1))
                    .padding(.bottom, 18)
                Text(name == nil ? "Welcome to Volspire" : "You're in,")
                    .font(.appTitle3)
                    .foregroundStyle(Color.vText2)
                    .modifier(TourRise(on: shown >= 2))
                Text(name.map { "@\($0)" } ?? "You're in.")
                    .font(.geist(42, weight: .bold))
                    .foregroundStyle(Color.vText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    // One shimmer across the handle once it's in.
                    .overlay {
                        GeometryReader { geo in
                            LinearGradient(colors: [.clear, Color.volspireOrchid.opacity(0.85), .clear],
                                           startPoint: .leading, endPoint: .trailing)
                                .frame(width: geo.size.width * 0.45)
                                .offset(x: shimmer ? geo.size.width * 1.1 : -geo.size.width * 0.5)
                        }
                        .mask {
                            Text(name.map { "@\($0)" } ?? "You're in.")
                                .font(.geist(42, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                        }
                        .allowsHitTesting(false)
                    }
                    .scaleEffect(shown >= 3 ? 1 : 0.85)
                    .modifier(TourRise(on: shown >= 3))
            }
            .padding(.horizontal, 32)
        }
        .scaleEffect(leaving ? 1.06 : 1)
        .blur(radius: leaving ? 14 : 0)
        .opacity(leaving ? 0 : 1)
        .task(id: splashFinished) {
            guard splashFinished, shown == 0 else { return }
            withAnimation(.easeOut(duration: 1.2)) { bloom = true }
            burstStart = .now
            for i in 1 ... 3 {
                try? await Task.sleep(for: .milliseconds(i == 1 ? 120 : 240))
                withAnimation(.spring(duration: 0.6, bounce: 0.35)) { shown = i }
            }
            Haptics.success()
            withAnimation(.easeInOut(duration: 0.9).delay(0.15)) { shimmer = true }
            try? await Task.sleep(for: .seconds(1.7))
            withAnimation(.easeIn(duration: 0.45)) { leaving = true }
            try? await Task.sleep(for: .milliseconds(420))
            onDone()
        }
        .accessibilityElement(children: .combine)
    }

    /// A burst of small sparks (orchid and the ink) from the middle, once.
    private var sparks: some View {
        TimelineView(.animation) { context in
            Canvas { ctx, size in
                guard let start = burstStart else { return }
                let t = context.date.timeIntervalSince(start)
                guard t < 1.6 else { return }
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                for i in 0 ..< 28 {
                    let seed = Double(i)
                    let angle = seed * 2.39996
                    let speed = 150 + seed.truncatingRemainder(dividingBy: 5) * 40
                    let ease = 1 - pow(1 - min(t / 1.6, 1), 3)
                    let p = CGPoint(x: center.x + cos(angle) * speed * ease,
                                    y: center.y + sin(angle) * speed * ease)
                    let r = 2 + seed.truncatingRemainder(dividingBy: 3)
                    var dot = ctx
                    dot.opacity = max(0, 1 - t / 1.6)
                    dot.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                             with: .color(i.isMultiple(of: 3) ? Color.vText.opacity(0.6) : Color.volspireOrchid))
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Every step's lead-in: what it's about shows on its own first — plain,
/// untouchable — for a beat ("what am I looking at"), then `content` (the
/// veil and its words) fades in. Restarts whenever `key` changes.
struct TourReveal<Content: View>: View {
    let key: AnyHashable
    var enabled = true
    @ViewBuilder let content: () -> Content
    @State private var revealed = false

    static var delay: Duration { .milliseconds(1100) }

    var body: some View {
        ZStack {
            if enabled && !revealed {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture {}
                    .gesture(DragGesture(minimumDistance: 0))
                    .ignoresSafeArea()
            } else {
                content()
            }
        }
        .animation(.smooth(duration: 0.4), value: revealed)
        .task(id: key) {
            revealed = false
            guard enabled else { revealed = true; return }
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled else { return }
            revealed = true
        }
    }
}

/// Rises into place out of a soft blur.
private struct TourRise: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        content
            .opacity(on ? 1 : 0)
            .offset(y: on ? 0 : 16)
            .blur(radius: on ? 0 : 8)
    }
}

/// The whole screen minus a rounded hole (even-odd fill).
private struct TourCutout: Shape {
    let hole: CGRect
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path(CGRect(origin: .zero, size: UIScreen.size).union(rect))
        if hole != .zero { p.addRoundedRect(in: hole, cornerSize: CGSize(width: radius, height: radius)) }
        return p
    }
}

/// Step 3's host, inside the player: the grabber lit, and the real pull-down
/// (touches pass straight through) closes the player.
struct TourSwipeDownHost: View {
    /// The player is open.
    let active: Bool
    @State private var center = TourCenter.shared

    var body: some View {
        let lit = center.step == .swipeDown && active ? center.anchors[.grabber] : nil
        ZStack {
            if let lit {
                TourReveal(key: "swipeDown") {
                TourVeil(lit: lit, title: "Swipe down to close",
                         message: "The player tucks into the bar below. Tap it to come back.",
                         passesTouches: true, blur: 0.5, wash: 0.85)
                    // The player is always dark; the veil matches it.
                    .environment(\.colorScheme, .dark)
                }
                .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.35), value: lit != nil)
    }
}
