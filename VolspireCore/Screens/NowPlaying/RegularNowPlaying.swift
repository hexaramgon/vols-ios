//
//  RegularNowPlaying.swift
//  Volspire
//
//

import DesignSystem
import MediaLibrary
import Player
import Kingfisher
import SharedUtilities
import SwiftUI

struct RegularNowPlaying: View {
    @Environment(PlayerController.self) var model
    var expanded: Bool
    var size: CGSize
    /// The Comments button → comment input morph.
    var composerNamespace: Namespace.ID
    /// Active panel (0 = main, 1 = comments). Owned by ExpandableNowPlaying so the
    /// dismiss pan gesture can drive left/right swipes between panels.
    @Binding var selectedPanel: Int
    /// Reflects whether the comments list is scrolled to the top — drives the
    /// "only dismiss from the top" behaviour in the parent's pan gesture.
    @Binding var commentsAtTop: Bool
    /// Live gesture values (pager offset, comments scroll lock).
    let drag: PlayerDragState
    /// Full-screen mode + the feed swipe.
    let stage: PlayerStageModel

    /// Keeps the expanded content mounted through the dismiss animation so the
    /// whole view fades out together with the docking artwork (instead of
    /// snapping away) — then unmounts once the collapse has finished.
    @State private var renderContent: Bool = false
    /// The expanded content's own fade (in on expand, out on collapse) — owned
    /// here so the unmount can wait for the fade-out to actually finish.
    @State private var contentShown: Bool = false
    /// Shared comments state: the list (in the pager) and the input bar (in the
    /// controls, morphed from the Comments button) read the same model.
    @State private var commentsModel = NowPlayingCommentsModel()
    /// Drives the album cover's settle-in entrance on expand (see artworkOrVisualizer).
    @State private var coverEntranceDone = false
    /// The View pill's Visualizer / Video / Cover sheet.
    @State var showViewModes = false

    var body: some View {
        VStack(spacing: 0) {
            if renderContent, isWorkspaceFile {
                // A workspace file gets its own player: zoomed scrolling
                // waveform, comments on it, minimal controls (FilePlayerView).
                FilePlayerView(model: commentsModel, drag: drag, size: size)
                    .transition(.opacity)
            } else if renderContent {
                // ONE tree for tracks: artwork ⇄ comments
                // pager, then the controls. Files used to render a completely
                // different branch (comments-only, `commentsOpen: true` hardcoded),
                // so stepping between a folder's track and its file swapped the
                // whole subtree — PlayerControls lost its identity and its measured
                // transport height, the bottom bar jumped between the action row and
                // the composer, and the pager fought the forced panel. What a file
                // lacks is CONTENT (no info strip), not a different player.
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        mainPanel
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                            // Darkens the whole screen behind the comments as
                            // they slide in: the list is white text, and over
                            // a pale cover's colours it was hard to read.
                            // Pinned to the screen (it doesn't slide with the
                            // artwork) and under the comments + the controls.
                            .overlay(alignment: .top) {
                                CommentsScrim(drag: drag, panel: selectedPanel)
                                    .frame(width: UIScreen.size.width, height: UIScreen.size.height)
                                    .modifier(ScreenPinned(drag: drag, panel: selectedPanel))
                                    .allowsHitTesting(false)
                            }

                        NowPlayingCommentsPanel(
                            model: commentsModel,
                            onClose: { withAnimation(.smooth(duration: 0.32)) { selectedPanel = 0 } },
                            atTop: $commentsAtTop,
                            scrollLocked: drag.commentsScrollLocked,
                            isActive: selectedPanel == 1
                        )
                            .padding(.top, ViewConst.safeAreaInsets.top)
                            .padding(.bottom, 6)
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                    .modifier(PagerOffsetEffect(drag: drag, panel: selectedPanel, width: geo.size.width))
                }
                .frame(height: selectedPanel == 1 ? expandedCommentsHeight : mainContentHeight)
                .transition(.identity)

                PlayerControls(
                    onComment: {
                        withAnimation(.smooth(duration: 0.32)) {
                            selectedPanel = selectedPanel == 1 ? 0 : 1
                        }
                    },
                    commentsModel: commentsModel,
                    composerNamespace: composerNamespace,
                    commentsOpen: selectedPanel == 1,
                    minimized: minimized,
                    onTitleDrop: { stage.fullScreenTitleDrop = $0 }
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(.move(edge: .bottom))
                    // Above the stage: the feed's next cover slides up from
                    // below and must pass under the title + scrubber.
                    .zIndex(1)
            }
        }
        // The card's own coordinates — what `cardTopAligned` measures against.
        .coordinateSpace(.named(PlayerCardSpace.name))
        // Grabber: only in full-screen mode, where a pull down from the top
        // is the one drag that dismisses (others page tracks) — it marks
        // that spot.
        .overlay(alignment: .top) {
            Capsule()
                .fill(.white.opacity(0.45))
                .frame(width: 36, height: 5)
                .padding(.top, ViewConst.safeAreaInsets.top + 6)
                .opacity(stageFullScreen ? 1 : 0)
                .animation(.easeInOut(duration: 0.3), value: stageFullScreen)
                .allowsHitTesting(false)
                // The walkthrough's last step lights the top (grabber + header).
                .background {
                    Color.clear
                        .frame(width: 150, height: 40)
                        .padding(.top, ViewConst.safeAreaInsets.top + 6)
                        .tourAnchor(.grabber)
                }
        }
        .opacity(contentShown ? 1 : 0)
        .allowsHitTesting(expanded)
        // Text shadows only while a video plays — elsewhere the type sits on
        // the calm album tint and needs no halo.
        .environment(\.playerOverlayShadowsEnabled, model.display.isVideoTrack)
        .overlay(alignment: .top) { offlineIndicator }
        .animation(.easeInOut(duration: 0.25), value: commentsModel.loadFailed)
        // Reset the slider to the artwork only when the track changes from the
        // one whose comments you opened — a plain collapse/expand keeps comments
        // where you left them.
        .onChange(of: model.state.currentMediaID?.value) { _, _ in
            if selectedPanel != 0 {
                withAnimation(.smooth(duration: 0.32)) { selectedPanel = 0 }
            }
        }
        .onChange(of: expanded) { _, isExpanded in
            if isExpanded {
                // Mount within the expand animation so the controls slide up and
                // the whole view fades in together.
                withAnimation(.playerExpandAnimation) {
                    renderContent = true
                    contentShown = true
                }
            } else {
                // Keep the content mounted through the collapse so it fades out
                // with the card, then unmount when that fade has finished.
                withAnimation(.playerExpandAnimation) {
                    contentShown = false
                } completion: {
                    if !expanded {
                        renderContent = false
                        // The cover's entrance replays on the next expansion.
                        coverEntranceDone = false
                    }
                }
            }
        }
        .onAppear {
            if expanded {
                renderContent = true
                contentShown = true
            }
        }
    }
}

private extension RegularNowPlaying {
    /// Offline indicator — shown when the comments fetch got no response (same
    /// "couldn't get a response" signal the Home page uses).
    @ViewBuilder
    var offlineIndicator: some View {
        if expanded, commentsModel.loadFailed {
            HStack(spacing: 6) {
                LucideIcon(.triangleAlert, .xs)
                Text("No connection").font(.appCaptionMedium)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.top, ViewConst.safeAreaInsets.top + 8)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    enum Const {
        static let horizontalPadding: CGFloat = 32
    }

    /// Full-screen mode: the controls are tucked away.
    var minimized: Bool { stage.controlsMinimized }

    /// The stage keeps its full-screen layout (also behind comments opened
    /// from full-screen mode).
    var stageFullScreen: Bool { stage.stageFullScreen }

    /// Artwork square dimension (same as before).
    var artworkSize: CGFloat {
        size.width - Const.horizontalPadding * 2
    }

    /// Gap below the artwork before the info strip.
    var artworkVerticalPadding: CGFloat {
        size.height < 700 ? 8 : 16
    }

    /// A workspace file isn't a real track: no description, credits, playlist or
    /// workspace actions apply. The strip is hidden rather than removed, and this
    /// height is unconditional — a file and a track then lay out IDENTICALLY, so
    /// stepping between them in a folder queue moves nothing on screen.
    var isWorkspaceFile: Bool { model.currentFileId != nil }

    /// Info-strip thumbnail height — mirrors `NowPlayingInfoStrip.thumbSize`
    /// (the strip is sized to its square thumbnail).
    var infoStripHeight: CGFloat {
        round(size.width * 0.3)
    }

    /// Top inset above the artwork. Kept tight (the cover was widened via a
    /// smaller `horizontalPadding`, and this shrank by the same amount) so the
    /// artwork grows *upward* into this space without moving anything below it —
    /// `mainContentHeight` is unchanged.
    var artworkTopInset: CGFloat {
        ViewConst.safeAreaInsets.top + (size.height < 700 ? 2 : 24)
    }

    /// Natural height of the main panel: top inset + artwork + the gap +
    /// the info strip. The pager hugs this so the controls fill whatever's left
    /// instead of leaving a fixed gap in the middle.
    var mainContentHeight: CGFloat {
        artworkTopInset + artworkSize + artworkVerticalPadding + infoStripHeight
    }

    /// When comments are open the box grows to take the controls' empty space,
    /// reserving just enough for the (compacted) transport + input row at the
    /// bottom. Uses the full screen height (the player ignores the safe area, so
    /// `size` here is only the safe-area box). Never shrinks below the normal box.
    var expandedCommentsHeight: CGFloat {
        max(mainContentHeight, UIScreen.size.height - 320)
    }


    /// How far the cover drops in full-screen mode: from its usual spot to
    /// the middle of the space between the status bar and the minimized
    /// controls (title + scrubber, ~150pt above the home indicator). Full-bleed
    /// content (portrait video, the visualizer) has nothing to move.
    var fullScreenCoverOffset: CGFloat {
        if isVideo && model.isPortraitVideo { return 0 }
        if !model.display.isVideoTrack && model.showVisualizer && model.visualizerAvailable { return 0 }
        let screen = UIScreen.size.height
        let controlsTop = screen - ViewConst.safeAreaInsets.bottom - 150
        let targetCenter = (ViewConst.safeAreaInsets.top + controlsTop) / 2
        // A landscape/square video's box is a full-width square here.
        let boxHeight = isVideo ? size.width : artworkSize
        let currentCenter = artworkTopInset + boxHeight / 2
        return max(targetCenter - currentCenter, 0)
    }

    /// `fullScreenCoverOffset` for an album cover (a square `artworkSize`
    /// box) — where the feed's neighbour covers sit, since that's where the
    /// stage puts them once they land.
    var albumFullScreenOffset: CGFloat {
        let controlsTop = UIScreen.size.height - ViewConst.safeAreaInsets.bottom - 150
        let targetCenter = (ViewConst.safeAreaInsets.top + controlsTop) / 2
        return max(targetCenter - (artworkTopInset + artworkSize / 2), 0)
    }

    /// `fullScreenCoverOffset` for a landscape/square video's full-width box.
    var videoFullScreenOffset: CGFloat {
        let controlsTop = UIScreen.size.height - ViewConst.safeAreaInsets.bottom - 150
        let targetCenter = (ViewConst.safeAreaInsets.top + controlsTop) / 2
        return max(targetCenter - (artworkTopInset + size.width / 2), 0)
    }

    /// How far the info strip drops in full-screen mode: exactly as far as the
    /// title glides down, so the strip (description + Save / Playlist, which
    /// stay visible) keeps the same gap above the title as in the normal layout.
    var fullScreenStripOffset: CGFloat {
        // A landscape/square video's box grows to a full-width square here,
        // which already pushes the strip down by the difference.
        let growth = isVideo && !model.isPortraitVideo ? size.width - artworkSize : 0
        return max(stage.fullScreenTitleDrop - growth, 0)
    }

    /// The video is actually on screen: a player AND a loaded clip. Until
    /// then the track lays out and draws as its cover (with a spinner) — the
    /// same cover view the feed swiped in, so nothing remounts or blinks, and
    /// a clip that never loads still shows its cover.
    var isVideo: Bool {
        guard case .videoPlayer = model.display.artwork else { return false }
        return model.videoReady
    }

    /// Availability lives on the model (shared with the full-bleed layer in
    /// ExpandableNowPlaying).
    var canShowVisualizer: Bool {
        model.visualizerAvailable
    }

    /// The web hero's View pill: a borderless glass capsule (icon-only on
    /// phones, 20pt glyph @ 0.64) showing the current view, opening a
    /// Visualizer / Video / Cover choice sheet with a check on the active item. Video
    /// is listed but disabled — the menu only shows for audio tracks (the
    /// visualizer is unavailable on video tracks, which always play video).
    var visualizerToggleButton: some View {
        Button { showViewModes = true } label: {
            LucideIcon(model.showVisualizer ? .sparkles : .image, .lg)
                .foregroundStyle(.white.opacity(0.64))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(.black.opacity(0.4), in: Capsule())
                .background(.ultraThinMaterial, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("View: \(model.showVisualizer ? "Visualizer" : "Cover")")
        .sheet(isPresented: $showViewModes) {
            ChoiceSheet(
                title: "View",
                subtitle: "What plays behind the track",
                icon: .eye,
                choices: [
                    SheetChoice(icon: .sparkles, title: "Visualizer", selected: model.showVisualizer) {
                        withAnimation(.smooth(duration: 0.3)) { model.showVisualizer = true }
                    },
                    SheetChoice(icon: .video, title: "Video", subtitle: "Only for video tracks", disabled: true) {},
                    SheetChoice(icon: .image, title: "Cover", selected: !model.showVisualizer) {
                        withAnimation(.smooth(duration: 0.3)) { model.showVisualizer = false }
                    },
                ],
                alwaysDark: true
            )
        }
    }

    /// The cover / video / visualizer slot: a pager of covers keyed by track
    /// (see FeedCoverPager) — in the normal layout it's just the playing
    /// track's page; in full-screen mode the drag brings in its neighbours.
    var artworkOrVisualizer: some View {
        FeedCoverPager(
            stage: stage,
            model: model,
            side: artworkSize,
            fullWidth: size.width,
            fullScreen: stageFullScreen,
            cornerRadius: expanded ? 10 : 7,
            albumOffset: stageFullScreen ? albumFullScreenOffset : 0,
            videoOffset: stageFullScreen ? videoFullScreenOffset : 0,
            panelDrag: drag,
            panel: selectedPanel
        )
        // A track change is a clean cut (normal layout) or a slide (full
        // screen) — never a crossfade, which ghosted one cover / video over
        // another.
        // Entrance: the cover settles in a beat after the card expands, with a
        // gentle scale. Once per expansion (reset on collapse).
        .scaleEffect(coverEntranceDone ? 1 : 0.92)
        .opacity(coverEntranceDone ? 1 : 0)
        .onAppear {
            guard !coverEntranceDone else { return }
            withAnimation(.smooth(duration: 0.4).delay(0.12)) { coverEntranceDone = true }
        }
    }

    @ViewBuilder
    func artwork(_ art: Artwork, cornerRadius: CGFloat? = nil) -> some View {
        ArtworkView(
            art,
            cornerRadius: cornerRadius ?? (expanded ? 10 : 7),
            background: Color(.palette.playerCard.artworkBackground),
            videoAspectFit: true,
            loadingPlaceholder: true,
            side: artworkSize
        )
        // Static shadow — the cover doesn't resize or change on play/pause for now.
        .shadow(
            color: Color(.sRGBLinear, white: 0, opacity: 0.33),
            radius: 8,
            y: 10
        )
    }

    /// Artwork/visualizer (with the like/save/comment row) + the info strip.
    /// Crossfaded with the comments panel via the comment button.
    var mainPanel: some View {
        // spacing 0 so the panel's height is exactly artwork + the explicit
        // bottom padding + info strip (keeps `mainContentHeight` accurate).
        VStack(spacing: 0) {
            artworkOrVisualizer
                // The comment playback is at, floating over the top of the
                // artwork — in full-screen mode too, at the same spot (it
                // doesn't ride down with the cover). Steps aside while the
                // feed pages to another track.
                .overlay(alignment: .topTrailing) {
                    LiveCommentToast(model: commentsModel) {
                        withAnimation(.smooth(duration: 0.32)) { selectedPanel = 1 }
                    }
                    .padding(.horizontal, Const.horizontalPadding + 12)
                    .padding(.top, 12)
                    // Same spot in both modes — it doesn't follow the cover down.
                    .modifier(FeedPagingFade(stage: stage))
                }
                .overlay(alignment: .bottomTrailing) {
                    if canShowVisualizer {
                        visualizerToggleButton
                            // Inside the centered square's bottom-right corner
                            // (the square is inset `horizontalPadding` per side).
                            .padding(.trailing, Const.horizontalPadding + 10)
                            .padding(.bottom, 10)
                            // Hides with the rest of the controls in immersive
                            // mode (tap anywhere restores them).
                            .opacity(stageFullScreen ? 0 : 1)
                            .allowsHitTesting(!stageFullScreen)
                    }
                }
                .padding(.bottom, artworkVerticalPadding)

            NowPlayingInfoStrip()
                // Align the About + buttons with the title, scrubber and the
                // rest of the player content (same inset everywhere).
                .padding(.horizontal, ViewConst.playerCardPaddings)
                // Steps aside while the feed pages: it describes the playing
                // track, so it returns once the swipe has landed.
                .modifier(FeedPagingFade(stage: stage))
                // Stays in full-screen mode, riding down with the cover to sit
                // just above the minimized controls.
                .offset(y: stageFullScreen ? fullScreenStripOffset : 0)
                // Hidden for workspace files — which have no description,
                // playlist or save actions. Faded, never unmounted: keeping it
                // in the layout is what makes a file and a track occupy exactly
                // the same space.
                .opacity(isWorkspaceFile ? 0 : 1)
                // Invisible must also mean untappable — otherwise the About sheet
                // opens from blank space.
                .allowsHitTesting(!isWorkspaceFile)
        }
        // A little below the safe-area edge so the cover doesn't hug the notch and
        // the stack reads more vertically centred (kept in sync with mainContentHeight).
        .padding(.top, artworkTopInset)
    }

}

// MARK: - Feed pager

/// The cover slot as a vertical pager. Each page is one TRACK's view (keyed by
/// its id), placed `slot` pages from the centre and shifted by the feed drag.
/// Landing a swipe re-centres on the page that slid in — the same view, at the
/// same spot — so a track change never rebuilds or reloads a cover. Only the
/// playing track's page can show its video / leave room for the visualizer;
/// any other page (or a video still loading) shows the cover.
private struct FeedCoverPager: View {
    let stage: PlayerStageModel
    let model: PlayerController
    let side: CGFloat
    let fullWidth: CGFloat
    let fullScreen: Bool
    let cornerRadius: CGFloat
    /// Full-screen drop for an album square / a full-width video box.
    let albumOffset: CGFloat
    let videoOffset: CGFloat
    /// The artwork ⇄ comments pager this slot rides in (see `ScreenPinned`).
    let panelDrag: PlayerDragState
    let panel: Int

    private struct Page: Identifiable {
        let id: MediaID
        let slot: Int
    }

    /// Next / Previous (normal layout): the track being left, fading out
    /// while the new one fades in — a very quick crossfade, not a hard cut.
    @State private var outgoing: MediaID?
    /// The centre page actually on screen. It trails the real anchor by the
    /// one update `onChange` needs, so a skip's first frame still shows the
    /// OLD track (never the new page at full strength before its fade).
    @State private var shownAnchor: MediaID?
    @State private var outgoingOpacity: Double = 0
    @State private var incomingOpacity: Double = 1
    private static let skipFade: Double = 0.15

    var body: some View {
        let liveAnchor = stage.feedAnchor(current: model.state.currentMediaID)
        // Full screen pages by the live anchor (swipes); the normal layout by
        // the shown one (button skips crossfade).
        let anchor = fullScreen ? liveAnchor : (shownAnchor ?? liveAnchor)
        let drag = stage.feedDragY
        let page = stage.pageHeight
        let shown = pages(anchor: anchor, drag: drag)
        let paging = fullScreen && (drag != 0 || stage.feedCommitting || stage.anchorOverride != nil)
        ZStack(alignment: .top) {
            // Page backgrounds: full screens, sliding whole.
            ZStack(alignment: .top) {
                if let outgoing, outgoing != anchor {
                    pagePlate(outgoing)
                        .opacity(outgoingOpacity)
                }
                ForEach(shown) { p in
                    pagePlate(p.id)
                        .opacity(p.slot == 0 ? incomingOpacity : 1)
                        .offset(y: CGFloat(p.slot) * page + drag)
                        .transition(.identity)
                }
            }
            // Each plate is a full screen, so the row of them is lifted to the
            // top of the player card (see `cardTopAligned`).
            .cardTopAligned()
            .allowsHitTesting(false)
            // The backgrounds belong to the SCREEN, not to the artwork
            // panel: they stay put while the panel slides away to show the
            // comments. Riding with it, the full-screen background left with
            // the cover and uncovered the player's lighter colour wash — a
            // vertical seam of two different colours crossing the screen.
            .modifier(ScreenPinned(drag: panelDrag, panel: panel))
            // Page pictures (cover / first frame / video box).
            ZStack(alignment: .top) {
                if let outgoing, outgoing != anchor {
                    pageView(outgoing)
                        .opacity(outgoingOpacity)
                        .allowsHitTesting(false)
                }
                ForEach(shown) { p in
                    pageView(p.id)
                        .opacity(p.slot == 0 ? incomingOpacity : 1)
                        .offset(y: CGFloat(p.slot) * page + drag)
                        // Never fades: two tracks' pictures are never on screen
                        // in the same spot at once.
                        .transition(.identity)
                }
            }
            // While the feed moves, the pictures stop above the title and
            // scrubber: an incoming cover rose THROUGH that area first — a
            // bright cover (white lights, sky) flashed past the corner under
            // the time. It now appears from behind the title line instead.
            // (A landed cover sits well above this line — never cut.)
            .mask(alignment: .top) { pictureMask(paging: paging) }
        }
        .frame(maxWidth: .infinity)
        .frame(height: boxHeight(anchor), alignment: .top)
        // Full screen: a shade pinned to the SCREEN's bottom (not the pages),
        // on the whole time. An incoming page shows its bright top first,
        // right under the title + scrubber — a pale band; the shade keeps
        // that area dark. It's constant across swipes: toggled per swipe it
        // visibly darkened, then lightened, the bottom third every time.
        // (It comes and goes only with full-screen mode itself.)
        .overlay(alignment: .top) {
            let shaded = fullScreen
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.55),
                    .init(color: .black.opacity(0.55), location: 0.76),
                    .init(color: .black.opacity(0.82), location: 0.86),
                    .init(color: .black.opacity(0.85), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(width: UIScreen.size.width, height: UIScreen.size.height)
            .cardTopAligned()
            .opacity(shaded ? 1 : 0)
            // With the controls tucking away / coming back.
            .animation(.easeInOut(duration: 0.3), value: shaded)
            .allowsHitTesting(false)
            // Part of the screen's background too (see the plates above).
            .modifier(ScreenPinned(drag: panelDrag, panel: panel))
        }
        .onChange(of: liveAnchor, initial: true) { old, new in
            let previous = shownAnchor ?? old
            shownAnchor = new
            // Only a button skip in the normal layout — full-screen swipes
            // slide their pages instead.
            guard !fullScreen, stage.feedDragY == 0, !stage.feedCommitting,
                  let previous, let new, previous != new else { return }
            // Leaving a VIDEO: its live video is already gone (torn down on
            // the skip) and its page could only show the clip's first frame,
            // not where it was — so cut straight to the new track. Fading the
            // new one up from nothing read as a blank gap.
            guard model.videoPoster(for: previous) == nil,
                  model.meta(for: previous)?.audioURL.map(model.playsVideo) != true else {
                outgoing = nil
                incomingOpacity = 1
                return
            }
            outgoing = previous
            outgoingOpacity = 1
            incomingOpacity = 0
            withAnimation(.easeOut(duration: Self.skipFade)) {
                outgoingOpacity = 0
                incomingOpacity = 1
            } completion: {
                outgoing = nil
            }
        }
    }

    /// The centre page, plus its neighbours while the feed is moving.
    private func pages(anchor: MediaID?, drag: CGFloat) -> [Page] {
        guard let anchor else { return [] }
        var result = [Page(id: anchor, slot: 0)]
        guard drag != 0 || stage.feedCommitting else { return result }
        let next = model.neighborID(of: anchor, 1)
        let previous = model.neighborID(of: anchor, -1)
        if let next, let previous, next == previous, next != anchor {
            // Two-track queue: the one neighbour sits on the side being dragged to.
            result.append(Page(id: next, slot: drag < 0 ? 1 : -1))
            return result
        }
        if let next, next != anchor { result.append(Page(id: next, slot: 1)) }
        if let previous, previous != anchor, previous != next { result.append(Page(id: previous, slot: -1)) }
        return result
    }

    // MARK: Page content

    private enum Content: Hashable {
        case cover(loading: Bool)
        case video
        case fullBleed   // portrait video / visualizer, drawn behind the player

        /// What the page's view IDENTITY follows: the kind of content, not
        /// the cover's loading flag. Keying on the flag made a track becoming
        /// current (cover → cover-loading) crossfade the cover with an
        /// identical copy of itself — both half-transparent mid-fade, the
        /// visible dim "flash" at every track switch.
        var kind: Int {
            switch self {
            case .cover: 0
            case .video: 1
            case .fullBleed: 2
            }
        }
    }

    private func content(for id: MediaID) -> Content {
        let isCurrent = id == model.state.currentMediaID
            && model.nowPlayingMeta?.audioURL == model.meta(for: id)?.audioURL
        guard isCurrent else { return .cover(loading: false) }
        if case .videoPlayer = model.display.artwork, model.videoReady {
            return model.isPortraitVideo ? .fullBleed : .video
        }
        if !model.display.isVideoTrack, model.showVisualizer, model.visualizerAvailable { return .fullBleed }
        // Spinner only while the video is actually on its way (playing, not
        // ready yet). A STOPPED video track — a one-track release that ended
        // (stop() tears its player down) — also has no video player, and
        // showed an endless spinner that read as stuck loading, worst in
        // full screen where the play button is hidden.
        return .cover(loading: model.display.isVideoTrack && model.state.isPlaying)
    }

    private func boxHeight(_ anchor: MediaID?) -> CGFloat {
        guard let anchor, case .video = content(for: anchor) else { return side }
        return fullScreen ? fullWidth : side
    }

    /// The playing track's page crossfades cover → video once the clip is
    /// actually playing. The cover stays MOUNTED (already loaded) underneath
    /// the whole time — only its opacity changes — so leaving a video reveals
    /// it at once.
    ///
    /// Full-screen mode pages like a Reels feed: every page that slides is a
    /// FULL screen (`plate`), never a small cover square crossing an empty
    /// backdrop. A video track's plate is its first frame, laid out exactly
    /// like the playing video, held until the real video is drawing.
    private func pageView(_ id: MediaID) -> some View {
        let content = content(for: id)
        let showsCover = content.kind == 0
        let poster = model.videoPoster(for: id)
        let plateOn = plateWanted(id, content, poster: poster)
        // A video track never shows its album cover where the video goes:
        // its first frame stands in (portrait: the full-screen plate;
        // landscape: in the video box) until the real video draws.
        // Kept under the arriving video too, so it fades in over the same
        // picture (not over an empty box).
        let posterInBox = (showsCover || content == .video) && poster.map { !$0.isPortrait } == true
        // A video track NEVER shows its album cover (not even while its
        // first frame loads) — only its first frame, then the video.
        let videoTrack = model.showsVideo(for: id)
        let coverVisible = showsCover && !videoTrack && !posterInBox && !(plateOn && poster?.isPortrait == true)
        return ZStack(alignment: .top) {
            // Cover ⇄ video is a hard swap, never a crossfade.
            cover(id, loading: content == .cover(loading: true))
                .opacity(coverVisible ? 1 : 0)

            // Nothing to show yet (first frame still loading): just the
            // spinner, in the cover's spot.
            if videoTrack, poster == nil, content == .cover(loading: true) {
                ProgressView().tint(.white)
                    .frame(width: side, height: side)
                    .frame(maxWidth: .infinity)
                    .offset(y: albumOffset)
            }

            if posterInBox, let poster {
                Image(uiImage: poster.image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .frame(height: fullScreen ? fullWidth : side)
                    .offset(y: videoOffset)
            }

            if content == .video {
                video
                    // Appears in one cut, over its first frame or the cover:
                    // by the time it draws, the clip has moved on from that
                    // first frame, so blending the two showed a doubled,
                    // ghosted picture. (Never animates its layout either.)
                    .transition(.identity)
                    .zIndex(1)
            }
        }
    }

    /// The screen area the page pictures may draw in: everything, or — while
    /// the feed moves — only above the title area, with a soft edge.
    private func pictureMask(paging: Bool) -> some View {
        let screen = UIScreen.size
        let solid = screen.height * 0.66
        let feather: CGFloat = 36
        return VStack(spacing: 0) {
            Color.black.frame(height: paging ? solid : screen.height * 2)
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: feather)
            Color.clear
        }
        .frame(width: screen.width * 2, height: screen.height * 3, alignment: .top)
        .cardTopAligned()
    }

    /// A page's full-screen background (see `plate`), shown per `plateWanted`.
    private func pagePlate(_ id: MediaID) -> some View {
        let content = content(for: id)
        let poster = model.videoPoster(for: id)
        let plateOn = plateWanted(id, content, poster: poster)
        return Color.clear
            .frame(height: 1)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .top) {
            plate(id, poster: poster)
                .opacity(plateOn ? 1 : 0)
                // On: instant for a video's first frame; a quick fade for the
                // blurred-cover plate as a drag starts. Off: a beat after the
                // live video is drawing underneath, then a short fade between
                // two copies of the same picture.
                .animation(
                    plateOn
                        ? (poster?.isPortrait == true ? nil : .easeOut(duration: 0.18))
                        // Off: a video's first frame cuts straight to the live
                        // video (already drawing underneath) — a crossfade
                        // ghosted the two; a cover plate fades out.
                        : (poster?.isPortrait == true ? nil : .easeOut(duration: 0.2)),
                    value: plateOn
                )
                .allowsHitTesting(false)
        }
    }

    /// Whether `id`'s page shows its full-screen plate.
    private func plateWanted(_ id: MediaID, _ content: Content, poster: PlayerController.VideoPoster?) -> Bool {
        // A portrait video (or the visualizer) is its own full-screen layer.
        if content == .fullBleed { return false }
        // A portrait video's first frame, in either layout, until it plays.
        if poster?.isPortrait == true { return true }
        // Full screen: EVERY page is its own full-screen background, the
        // playing one included, for as long as full screen lasts. Nothing is
        // swapped when a swipe lands (lifting a page onto the player's mesh
        // was a visible change, every swipe), and every page has the same
        // dark top edge (see `plate`), so the edge sliding up through the
        // title / scrubber area is dark — it was the page's bright top, the
        // flash at the bottom on every swipe.
        return fullScreen
    }

    /// A page's full-screen background. Portrait video: its first frame, in
    /// the playing video's exact layout (full width, top-aligned, soft bottom
    /// edge, same scrims) so the hand-off to the live video is invisible.
    /// Anything else: the cover, blurred and dimmed, behind the square.
    private func plate(_ id: MediaID, poster: PlayerController.VideoPoster?) -> some View {
        let screen = UIScreen.size
        return ZStack(alignment: .top) {
            if let poster, poster.isPortrait {
                let h = min(screen.width * poster.image.size.height / poster.image.size.width, screen.height)
                Color.black
                Image(uiImage: poster.image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: screen.width, height: h)
                    .clipped()
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black, location: max(0, 1 - 36 / h)),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                LinearGradient(
                    stops: [.init(color: .black.opacity(0.5), location: 0), .init(color: .clear, location: 0.18)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                // Bottom shade: the same one the playing video gets in this layout.
                if fullScreen {
                    LinearGradient(
                        stops: [.init(color: .clear, location: 0.72), .init(color: .black.opacity(0.45), location: 1)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black.opacity(0.6), location: 0.3),
                            .init(color: .black.opacity(0.88), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: screen.height * 0.4)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                }
            } else if model.showsVideo(for: id) {
                // A video track whose first frame hasn't loaded: plain black,
                // never its album cover.
                Color.black
            } else if let palette = model.palette(for: id) {
                // The track's own player background.
                NowPlayingWash(colors: palette.colors, meshColors: palette.mesh)
                    .onAppear { PerfProbe.shared.mark("feedPage.wash", model.meta(for: id)?.title ?? "?") } // PERF-PROBE (temporary)
                pageTopEdge
            } else {
                // Colours not extracted yet (a very fast swipe): the cover,
                // blurred.
                let meta = model.meta(for: id)
                Color.black
                ArtworkView(.placeholder(meta?.artwork, name: meta?.title), cornerRadius: 0, fadeIn: false, side: 160)
                    .frame(width: screen.height, height: screen.height)
                    .frame(width: screen.width, height: screen.height)
                    .clipped()
                    .blur(radius: 40, opaque: true)
                    // Again AFTER the blur: it spreads the picture past its
                    // frame, and that soft rim showed as a bright band
                    // above the page's dark top edge on every swipe that
                    // outran the colours.
                    .clipped()
                    .overlay(Color.black.opacity(0.35))
                    .onAppear { PerfProbe.shared.mark("feedPage.BLURRED-COVER fallback", meta?.title ?? "?") } // PERF-PROBE (temporary)
                pageTopEdge
            }
        }
        .frame(width: screen.width, height: screen.height, alignment: .top)
    }

    /// A page's dark top edge (full screen). It rides with the page, so as a
    /// page slides up into view its leading edge — the part that crosses the
    /// title and scrubber first — is dark instead of the cover's bright
    /// colours. Same depth as a portrait video's top scrim.
    private var pageTopEdge: some View {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0.6), location: 0),
                .init(color: .black.opacity(0.25), location: 0.12),
                .init(color: .clear, location: 0.3),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func cover(_ id: MediaID, loading: Bool) -> some View {
        let meta = model.meta(for: id)
        return artworkView(.placeholder(meta?.artwork, name: meta?.title), corner: cornerRadius)
            // The cover's drop shadow, cast by a plain rounded plate BEHIND
            // it rather than by the picture itself. A shadow on the picture
            // has no outline to go by, so the render server redrew the whole
            // cover offscreen and blurred it on every frame the player
            // animated (the full-screen toggle moves the cover). A flat
            // plate's shadow is computed from its shape — no offscreen pass.
            // Same look: the opaque cover hides the plate.
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(.palette.playerCard.artworkBackground))
                    .shadow(color: Color(.sRGBLinear, white: 0, opacity: 0.33), radius: 8, y: 10)
            }
            .frame(width: side, height: side)
            .overlay { if loading { ProgressView().tint(.white) } }
            .frame(maxWidth: .infinity)
            .offset(y: albumOffset)
    }

    private var video: some View {
        // The video keeps a shadow of its own outline (it's drawn at its
        // native aspect, not as a square).
        artworkView(model.display.artwork, corner: fullScreen ? 0 : cornerRadius)
            .shadow(color: Color(.sRGBLinear, white: 0, opacity: 0.33), radius: 8, y: 10)
            .frame(maxWidth: .infinity)
            .frame(height: fullScreen ? fullWidth : side)
            .offset(y: videoOffset)
    }

    private func artworkView(_ art: Artwork, corner: CGFloat) -> some View {
        ArtworkView(
            art,
            cornerRadius: corner,
            background: Color(.palette.playerCard.artworkBackground),
            videoAspectFit: true,
            loadingPlaceholder: true,
            fadeIn: false,
            side: side
        )
    }
}

enum PlayerCardSpace {
    static let name = "playerCard"
}

private extension View {
    /// Lifts a view from wherever it sits in the player card to the card's
    /// TOP edge — how the full-screen page backgrounds, the bottom shade and
    /// the picture cut-off (all screen-sized, all living in the cover slot)
    /// cover the whole screen.
    ///
    /// The position is read during layout, every frame. It used to be
    /// measured into a `@State` and applied as an offset: that value arrived
    /// a frame late and, set inside a running animation, was itself animated
    /// — so on a swipe the pages trailed up to ~28pt low for a moment, and
    /// the strip above the incoming page showed whatever was behind it (the
    /// bright band at the top of a page).
    func cardTopAligned() -> some View {
        visualEffect { content, proxy in
            content.offset(y: -proxy.frame(in: .named(PlayerCardSpace.name)).minY)
        }
    }
}

/// Black that fades in with the comments panel (0 on the artwork → its full
/// strength on the comments), following the live swipe.
private struct CommentsScrim: View {
    let drag: PlayerDragState
    let panel: Int

    var body: some View {
        Color.black.opacity(0.5 * commentsProgress(panel: panel, drag: drag))
    }
}

/// Keeps its content still on screen while the artwork ⇄ comments pager it
/// sits in slides sideways: the exact opposite of `PagerOffsetEffect`'s
/// offset. Reads the live drag here so only this host re-renders.
private struct ScreenPinned: ViewModifier {
    let drag: PlayerDragState
    let panel: Int

    func body(content: Content) -> some View {
        ScreenPinnedHost(drag: drag, panel: panel, content: content)
    }
}

private struct ScreenPinnedHost<Content: View>: View {
    let drag: PlayerDragState
    let panel: Int
    let content: Content

    var body: some View {
        content.offset(x: CGFloat(panel) * UIScreen.size.width - drag.pageDragX)
    }
}

/// Fades its content out while the feed pages (drag, slide, or landed ahead
/// of playback), back in once playback has caught up. Reads the per-frame
/// drag here so only this host re-renders.
private struct FeedPagingFade: ViewModifier {
    let stage: PlayerStageModel

    func body(content: Content) -> some View {
        FeedPagingFadeHost(stage: stage, content: content)
    }
}

private struct FeedPagingFadeHost<Content: View>: View {
    let stage: PlayerStageModel
    let content: Content

    var body: some View {
        // A blocked drag (nothing to page to) only rubber-bands — not paging.
        let dragging = stage.feedDragY != 0 && !stage.feedDragBlocked
        let paging = dragging || stage.feedCommitting || stage.anchorOverride != nil
        content
            .opacity(paging ? 0 : 1)
            .animation(.easeOut(duration: 0.18), value: paging)
    }
}

extension RegularNowPlaying {
    /// The expanded cover's side (the player spans the screen width) — what
    /// the feed's preloading sizes its cached covers to.
    static var coverSide: CGFloat {
        UIScreen.size.width - Const.horizontalPadding * 2
    }
}

#Preview {
    @Previewable @State var dependencies = Dependencies.stub
    @Previewable @State var playerController = PlayerController.stub

    RegularNowPlaying(
        expanded: true,
        size: UIScreen.size,
        composerNamespace: Namespace().wrappedValue,
        selectedPanel: .constant(0),
        commentsAtTop: .constant(true),
        drag: PlayerDragState(),
        stage: PlayerStageModel()
    )
    .onAppear {
        playerController.mediaState = dependencies.mediaState
        playerController.player = dependencies.mediaPlayer
    }
    .background {
        ColorfulBackground(
            colors: playerController.colors
        )
        .overlay(Color(UIColor(white: 0.4, alpha: 0.5)))
    }
    .ignoresSafeArea()
    .environment(playerController)
}

