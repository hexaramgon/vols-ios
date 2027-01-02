//
//  CollapsingNavHeader.swift
//  Volspire
//
//  Shared always-on nav header: a leading glass back button + centred title
//  in a `safeAreaBar`, so content scrolls under it with the iOS 26 scroll-edge
//  effect (hero pages overlay it instead). Used across Settings,
//  Notification Settings, Analytics, Notifications, folder/listing details.
//
//  The bar is FULLY custom — the system navigation bar is hidden outright
//  (`.toolbar(.hidden)`), not just its background. Previously only the
//  background was hidden, which left the system bar mounted and participating
//  in safe-area/scroll-edge layout: after scroll-edge transitions its ~bar-
//  height safe-area contribution would intermittently re-apply on top of our
//  content inset, parking the page's content visibly lower (bit the short
//  Settings page, where every drag is a rubber-band). No system bar → nothing
//  to flip. Interactive swipe-back is restored by `enableSwipeBack()` — same
//  pattern as ConversationScreen, which has used a fully hidden bar all along.
//

import DesignSystem
import SwiftUI

private struct AppNavBar<Trailing: View>: ViewModifier {
    let title: String
    /// Optional second line under the title (e.g. the poster's @username).
    let subtitle: String?
    /// When true the bar background starts transparent (showing the page colour)
    /// and fades to solid as the user scrolls, like the profile / marketplace
    /// detail screens. Otherwise the bar is always solid.
    let collapsing: Bool
    /// When true the title/subtitle fade in with the bar instead of being always
    /// visible — for screens that already show the title in a hero block, so the
    /// nav title only appears once the hero scrolls away (App Store / X style).
    let fadeTitle: Bool
    /// The page runs up under the bar (a full-bleed hero): no page-coloured
    /// base layer and no content inset — the bar is see-through until it
    /// fades in on scroll.
    let overlaysContent: Bool
    /// The hero under an `overlaysContent` bar is always dark (cover art), so
    /// the controls stay dark-schemed until the bar fades in. False for a
    /// hero that themes with the app (the profile).
    let darkHero: Bool
    /// nil on a tab root (nothing to go back to): no back button.
    let onBack: (() -> Void)?
    /// Optional trailing bar item (e.g. an options "…" button) — what used to be
    /// a `ToolbarItem(placement: .topBarTrailing)`.
    let trailing: Trailing

    @State private var scrollY: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme

    private var barHeight: CGFloat { ViewConst.safeAreaInsets.top + ViewConst.headerBandHeight }

    private var barOpacity: Double {
        guard collapsing else { return 1 }
        // Over a full-bleed hero, wait until it's actually scrolling away
        // (the folder page's curve: 40 → 120pt); otherwise fade in quickly.
        let start: CGFloat = overlaysContent ? 40 : 8
        let end: CGFloat = overlaysContent ? 120 : 48
        return Double(min(1, max(0, (scrollY - start) / (end - start))))
    }

    private var titleOpacity: Double { fadeTitle ? barOpacity : 1 }

    @ViewBuilder
    func body(content: Content) -> some View {
        if overlaysContent {
            heroBody(content)
        } else {
            barBody(content)
        }
    }

    /// The standard page: the controls ride in a real `safeAreaBar`, so the
    /// content is laid out below them and scrolls under them with the
    /// system iOS 26 scroll-edge effect — no hand-made inset or backdrop.
    /// (The system nav bar stays hidden; see the file header.)
    private func barBody(_ content: Content) -> some View {
        content
            .contentMargins(.top, 8, for: .scrollContent)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in
                if collapsing || fadeTitle { scrollY = y }
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .safeAreaBar(edge: .top, spacing: 0) { controls }
            .background(Color.vBase.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .enableSwipeBack()
    }

    /// A full-bleed hero page: the content runs up under a see-through bar
    /// whose edge blur fades in once the hero scrolls away.
    private func heroBody(_ content: Content) -> some View {
        content
            .ignoresSafeArea(edges: .top)
            .background(Color.vBase.ignoresSafeArea())
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
                if collapsing { scrollY = y }
            }
            .toolbar(.hidden, for: .navigationBar)
            .overlay(alignment: .top) { heroBar }
            .enableSwipeBack()
    }

    private var heroBar: some View {
        ZStack(alignment: .bottom) {
            // Soft scroll-edge blur, kept mounted and faded (materials never
            // unmount) — the system effect can't reach under an overlay.
            ScrollEdgeBackdrop()
                .opacity(barOpacity)
            // Over the always-dark hero the controls stay dark-schemed until
            // the bar has faded in.
            controls
                .environment(\.colorScheme, darkHero && barOpacity < 0.5 ? .dark : colorScheme)
        }
        .frame(height: barHeight)
        .ignoresSafeArea(edges: .top)
    }

    /// The 44pt control row where the system bar used to draw its items:
    /// leading glass back button, absolutely-centred title, trailing glass
    /// buttons.
    private var controls: some View {
        ZStack {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if let onBack {
                        GlassBackButton(action: onBack)
                    }

                    Spacer(minLength: 0)

                    trailing
                        .environment(\.inGlassBar, true)
                }
                .padding(.horizontal, 16)
            }

            VStack(spacing: 1) {
                Text(title)
                    .font(subtitle == nil ? .appHeadline : .appCalloutSemibold)
                    .foregroundStyle(Color.vText)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.appCaption2Medium)
                        .foregroundStyle(Color.vText3)
                        .lineLimit(1)
                }
            }
            .opacity(titleOpacity)
            // Keep clear of the side controls, like the system bar did.
            .padding(.horizontal, 64)
        }
        .frame(height: 44)
        .padding(.top, ViewConst.headerTopPadding)
        .padding(.bottom, ViewConst.headerBottomPadding)
    }
}

extension View {
    /// Applies the app's standard always-on nav bar (leading glass back button +
    /// centred title) as a `safeAreaBar`: content sits below it and scrolls
    /// under it with the system scroll-edge effect.
    ///
    /// Pass `collapsing: true` to have the bar background start transparent
    /// (matching the page) and fade to solid on scroll. Pass `subtitle` for a
    /// second line, and `fadeTitle: true` to have the title appear only once the
    /// hero scrolls away (for screens that show the title in a hero block).
    func appNavBar(
        title: String,
        subtitle: String? = nil,
        collapsing: Bool = false,
        fadeTitle: Bool = false,
        overlaysContent: Bool = false,
        darkHero: Bool = true,
        onBack: (() -> Void)?
    ) -> some View {
        modifier(AppNavBar(
            title: title, subtitle: subtitle, collapsing: collapsing,
            fadeTitle: fadeTitle, overlaysContent: overlaysContent, darkHero: darkHero,
            onBack: onBack, trailing: EmptyView()
        ))
    }

    /// Variant with a trailing bar item (e.g. an options "…" button) — replaces
    /// what used to be attached as a `ToolbarItem(placement: .topBarTrailing)`.
    func appNavBar<Trailing: View>(
        title: String,
        subtitle: String? = nil,
        collapsing: Bool = false,
        fadeTitle: Bool = false,
        overlaysContent: Bool = false,
        darkHero: Bool = true,
        onBack: (() -> Void)?,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        modifier(AppNavBar(
            title: title, subtitle: subtitle, collapsing: collapsing,
            fadeTitle: fadeTitle, overlaysContent: overlaysContent, darkHero: darkHero,
            onBack: onBack, trailing: trailing()
        ))
    }
}
