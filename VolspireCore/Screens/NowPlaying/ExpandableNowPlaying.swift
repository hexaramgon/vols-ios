//
//  ExpandableNowPlaying.swift
//  Volspire
//
//

import AVFoundation
import DesignSystem
import SwiftUI
import Visualizer

struct ExpandableNowPlaying: View {
    @Binding var expanded: Bool
    var collapsedFrame: CGRect
    @Environment(PlayerController.self) var model
    /// Which expanded panel is showing (0 = main, 1 = comments). Lifted here so the
    /// dismiss pan gesture can also drive left/right panel swipes.
    @State private var selectedPanel: Int = 0
    /// Whether the visible comments list is scrolled to the top — when comments are
    /// showing, a downward drag only dismisses from the top (otherwise it scrolls).
    @State private var commentsAtTop: Bool = true
    /// The card has fully expanded (square screen corners). Written only when
    /// it flips — the progress behind it animates every frame.
    @State private var isFullyExpanded = false
    /// Per-frame gesture values, read only by the modifiers that apply them.
    @State private var drag = PlayerDragState()
    /// Full-screen mode + the feed swipe.
    @State private var stage = PlayerStageModel()
    @Environment(\.scenePhase) private var scenePhase
    /// Settings → "Low Power Visualizer": renders the visualizer at the lean
    /// 1.25× profile. Live — flipping it while watching rebuilds on the spot.
    @AppStorage(SettingsKeys.visualizerLowPower) private var visualizerLowPower = false
    /// The Comments button → comment input morph.
    @Namespace private var composerNamespace
    /// The one-time "tap to go full screen" coach mark (FullScreenTapHint),
    /// then its second step in full-screen mode ("swipe up for the next track").
    /// The app's own scheme (the file player follows it).
    @Environment(\.colorScheme) private var appColorScheme
    @State private var showTapHint = false
    @State private var showSwipeHint = false
    /// When the current track began playing — the hint lands 1.2s after it.
    @State private var playbackStartedAt: Date?
    /// The swipe-only player's tap feedback: the play / pause glyph that pops
    /// in the middle (PlayPauseFlash). A new event per tap.
    @State private var playPauseFlash: PlayPauseFlash.Event?
    /// The track's "…" options, opened by holding anywhere on the open player.
    @State private var showTrackOptions = false

    /// When the coach mark may appear: open on the main panel, controls showing.
    /// Keys off `expanded` (the open animation is covered by the task's delay)
    /// — `isFullyExpanded` doesn't reliably flip on device.
    private var tapHintWindow: Bool {
        !FeatureFlags.swipeOnlyPlayer && fullScreenAvailable && !stage.controlsMinimized && model.state.isPlaying
    }

    /// Swipe-only player: the "swipe up for the next track" hint comes
    /// first (there's no tap step — a tap plays / pauses), once, the first
    /// time the open player is on a playing track.
    private var swipeHintWindow: Bool {
        FeatureFlags.swipeOnlyPlayer && feedSwipeEnabled && model.state.isPlaying
    }

    /// Swipe-only player: full-screen mode whenever a track (not a workspace
    /// file) is up.
    private var swipeOnlyWanted: Bool {
        FeatureFlags.swipeOnlyPlayer && model.currentFileId == nil
    }

    var body: some View {
        expandableNowPlaying
            // The collapsed player's height — the mini-player's usual 56pt, or
            // the minimized tab bar's (it sits in the bar's row then).
            .environment(\.miniPlayerHeight, collapsedFrame.height)
            // "Swipe left for comments" (once): the first time the player
            // moves to another track — any way — while open on the artwork.
            // The walkthrough's last step: pull the player down (IntroModal.swift).
            .overlay { TourSwipeDownHost(active: expanded) }
            .modifier(CommentsSwipeHintHost(
                trackId: model.state.currentMediaID?.value,
                eligible: expanded && selectedPanel == 0 && !commentsLocked,
                blocked: showTapHint || showSwipeHint,
                dragPanels: { drag.pageDragX = $0 },
                settlePanels: { open in
                    withAnimation(.smooth(duration: 0.32)) {
                        if open { selectedPanel = 1 }
                        drag.pageDragX = 0
                    }
                }
            ))
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                drag.keyboardUp = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                drag.keyboardUp = false
            }
            .onChange(of: expanded) {
                // The walkthrough: opening the player is step 1 done;
                // closing it (before swiping to comments) ends the tour.
                if expanded, model.currentFileId == nil {
                    TourCenter.shared.trackOpened()
                } else if !expanded {
                    TourCenter.shared.playerClosed()
                }
                if expanded {
                    // A workspace file opens straight onto its comments.
                    if commentsLocked { selectedPanel = 1 }
                    stage.playerWillExpand(fullScreen: swipeOnlyWanted && !commentsLocked)
                    withAnimation(.playerExpandAnimation) { drag.expandTrack = 1 }
                } else {
                    withAnimation(.playerExpandAnimation) { drag.expandTrack = 0 }
                }
            }
            // Workspace files live on the comments panel (locked there);
            // stepping from a file back to a track returns to the artwork.
            .onChange(of: commentsLocked) { _, locked in
                let panel = locked ? 1 : 0
                guard selectedPanel != panel else { return }
                if expanded {
                    withAnimation(.smooth(duration: 0.32)) { selectedPanel = panel }
                } else {
                    selectedPanel = panel
                }
            }
            // Full-screen (swipe) mode is a feed: the page you're on loops
            // until you swipe away, instead of moving on by itself when the
            // track ends. Only while the app is in front — in the background
            // or on the lock screen the queue plays through as usual.
            .onChange(of: expanded && stage.stageFullScreen && scenePhase == .active, initial: true) { _, loops in
                model.player?.loopsCurrentTrack = loops
            }
            .onChange(of: model.state.currentMediaID?.value) { _, _ in
                stage.trackDidChange(to: model.state.currentMediaID)
                playbackStartedAt = model.state.isPlaying ? .now : nil
            }
            .onChange(of: model.state.isPlaying) { _, playing in
                if playing, playbackStartedAt == nil { playbackStartedAt = .now }
            }
            .overlay {
                if showTapHint {
                    FullScreenTapHintOverlay {
                        FullScreenTapHint.markSeen()
                        withAnimation(.easeOut(duration: 0.2)) { showTapHint = false }
                        onPlayerTap()
                        // Step two once the controls have tucked away.
                        Task {
                            try? await Task.sleep(for: .seconds(0.7))
                            guard feedSwipeEnabled else { return }
                            withAnimation(.easeOut(duration: 0.25)) { showSwipeHint = true }
                        }
                    }
                    .transition(.opacity)
                }
                if showSwipeHint {
                    // Its swipe drives the real feed: the next track rides
                    // the finger, and a full swipe moves to it.
                    FullScreenSwipeHintOverlay(
                        onDrag: { stage.dragFeed($0, height: UIScreen.size.height, controller: model) },
                        onRelease: { projected in
                            let height = UIScreen.size.height
                            stage.settleFeed(projected: max(projected, -height), height: height, controller: model)
                            // A real swipe ends the hint even with no next
                            // track to move to (the feed just springs back).
                            if projected < -height * 0.18 {
                                withAnimation(.easeOut(duration: 0.2)) { showSwipeHint = false }
                            }
                        }
                    )
                    .transition(.opacity)
                }
            }
            // Leaving full-screen / the player takes step two with it.
            .onChange(of: feedSwipeEnabled) { _, on in
                if !on, showSwipeHint { withAnimation(.easeOut(duration: 0.2)) { showSwipeHint = false } }
            }
            // A beat after the player settles open; gone if it closes first.
            .task(id: tapHintWindow) {
                guard tapHintWindow else {
                    if showTapHint { withAnimation(.easeOut(duration: 0.2)) { showTapHint = false } }
                    return
                }
                guard FullScreenTapHint.shouldShow else { return }
                // 1.2s after the track started playing; if it's been playing
                // longer, just a beat for the player to finish opening.
                let elapsed = playbackStartedAt.map { Date.now.timeIntervalSince($0) } ?? 0
                try? await Task.sleep(for: .seconds(max(0.4, 1.2 - elapsed)))
                guard !Task.isCancelled, tapHintWindow, FullScreenTapHint.shouldShow else { return }
                withAnimation(.easeOut(duration: 0.25)) { showTapHint = true }
            }
            // Swipe-only: a file ↔ track change while open flips the mode
            // (files keep their own player).
            .onChange(of: swipeOnlyWanted) { _, want in
                guard FeatureFlags.swipeOnlyPlayer else { return }
                stage.setSwipeOnly(want, commentsOpen: selectedPanel == 1)
            }
            .task(id: swipeHintWindow) {
                guard swipeHintWindow, FullScreenTapHint.shouldShow else { return }
                let elapsed = playbackStartedAt.map { Date.now.timeIntervalSince($0) } ?? 0
                try? await Task.sleep(for: .seconds(max(0.6, 1.2 - elapsed)))
                guard !Task.isCancelled, swipeHintWindow, FullScreenTapHint.shouldShow else { return }
                FullScreenTapHint.markSeen()
                withAnimation(.easeOut(duration: 0.25)) { showSwipeHint = true }
            }
            .onChange(of: selectedPanel) { _, panel in
                if panel == 1 { stage.commentsDidOpen() } else { stage.commentsDidClose() }
                // Comments opened (swipe or the bubble): the walkthrough's last step.
                if panel == 1 { TourCenter.shared.commentsOpened() }
            }
            .onPreferenceChange(NowPlayingExpandProgressPreferenceKey.self) { [$isFullyExpanded] value in
                let full = value >= 1
                if $isFullyExpanded.wrappedValue != full { $isFullyExpanded.wrappedValue = full }
            }
    }
}

private extension ExpandableNowPlaying {
    /// The video's height at full screen width and its own aspect ratio
    /// (capped to the screen).
    var fittedVideoHeight: CGFloat {
        let screen = UIScreen.size
        guard let a = model.videoAspect, a.width > 0, a.height > 0 else { return screen.height }
        return min(screen.width * a.height / a.width, screen.height)
    }

    /// Full-bleed portrait video + legibility scrims + the comments blur.
    func portraitVideoBackdrop(avPlayer: AVPlayer) -> some View {
        immersiveBackdrop {
            // The clip at its true ratio, full width and pinned to the top (no
            // letterbox above it) — the same in both modes, so toggling
            // full-screen never zooms it. Fill gravity in a box of the video's
            // own ratio = no crop.
            let videoHeight = fittedVideoHeight
            PlayerVideoView(player: avPlayer, gravity: .resizeAspectFill)
                .frame(width: UIScreen.size.width, height: videoHeight)
                // Soft bottom edge: the clip fades into the backdrop over its
                // last ~36pt instead of ending on a hard line.
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: max(0, 1 - 36 / videoHeight)),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .frame(width: UIScreen.size.width, height: UIScreen.size.height, alignment: .top)
                // Solid black below the clip (Reels-style), not the colour
                // mesh: the mesh changes colour after a track switch, which
                // showed as the area under the video fading in late.
                // The black runs on past the top and bottom of the screen:
                // during a feed swipe this layer travels one frame ahead of
                // the pager's pages, so on a fast swipe a gap opened between
                // the video's page and the next one (up to ~100pt), and the
                // player's light colour wash showed through it as a band.
                // The extra black fills that gap; at rest it's off screen.
                .background(Color.black.padding(.vertical, -UIScreen.size.height * 0.4))
        }
    }

    /// Full-bleed immersive content (portrait video / visualizer) + legibility
    /// scrims + the comments blur. In full-screen mode the bottom shade swaps
    /// for a lighter one (just enough to keep the title + scrubber legible).
    /// The always-on scrims are solid-colour gradients, not materials: a blur
    /// over playing video re-renders its whole region every frame. Only the
    /// comments blur is a material, and only while comments are open.
    /// NOTE: nothing in here uses `.ignoresSafeArea()` — the callers pin this
    /// backdrop to a fixed `UIScreen.size` frame, so children fill the screen by
    /// proposal alone. Safe-area expansion is POSITIONAL: it re-resolves as the
    /// player card is dragged down (the top inset drains over the first ~59pt of
    /// drag), which changed the video's bounds mid-gesture and made the
    /// aspect-fill crop visibly shift/jump. Fixed proposal → fixed crop.
    func immersiveBackdrop(@ViewBuilder content: () -> some View) -> some View {
        let fullScreen = stage.stageFullScreen
        return ZStack {
            content()
            // Top scrim (status bar / offline pill) — full-height gradient using
            // stop locations so it always reaches the screen edges (a fixed-height
            // frame can overflow on shorter devices and expose the background).
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.5), location: 0),
                    .init(color: .clear, location: 0.18),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            // Bottom shade behind the title, scrubber and transport: the bottom
            // 40% of the screen, darkening toward the edge. Bottom-aligned in a
            // full-screen flexible frame so it always reaches the very bottom.
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.6), location: 0.3),
                    .init(color: .black.opacity(0.88), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .opacity(fullScreen ? 0 : 1)
            .frame(height: UIScreen.size.height * 0.4)
            .frame(maxHeight: .infinity, alignment: .bottom)
            // Full-screen mode: a small, subtle shade across just the bottom.
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.72),
                    .init(color: .black.opacity(0.45), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .opacity(fullScreen ? 1 : 0)
            CommentsDimLayer(drag: drag, panel: selectedPanel)
        }
    }

    /// Nothing locks the player to its comments any more: a workspace file
    /// gets its own player (FilePlayerView) with the list in a sheet.
    var commentsLocked: Bool { false }

    /// Full-screen mode can be toggled right now: expanded, on the artwork
    /// panel (never while reading comments) — any track.
    var fullScreenAvailable: Bool {
        // Not for a workspace file: its player is a waveform you scrub and
        // comment on, nothing to go immersive over.
        expanded && selectedPanel == 0 && model.currentFileId == nil
    }

    /// Full-screen mode is on: vertical drags page tracks instead of dismissing
    /// (the two would fight); swipe-to-dismiss returns with the controls.
    var feedSwipeEnabled: Bool {
        stage.controlsMinimized && fullScreenAvailable
    }

    /// A tap on empty space toggles full-screen mode — or, in the swipe-only
    /// player, plays / pauses. Taps on actual controls are consumed by them
    /// and never reach this.
    func onPlayerTap() {
        guard fullScreenAvailable else { return }
        if FeatureFlags.swipeOnlyPlayer {
            // The glyph for what the tap does: pausing shows ⏸, resuming ▶.
            // The flash first, the work after: it shows on this frame
            // whatever starting / stopping the audio costs.
            let pausing = model.state.isPlaying
            playPauseFlash = .init(id: (playPauseFlash?.id ?? 0) + 1, pausing: pausing)
            Task { @MainActor in model.onPlayPause() }
            return
        }
        // No scrubber redraws while the controls animate (see `holdProgress`).
        model.holdProgress(for: 0.36)
        stage.toggleFullScreen()
    }

    /// Holding anywhere on the open player (not over the comments, nor a
    /// workspace file) opens the track's "…" options.
    func onPlayerHold() {
        guard fullScreenAvailable else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showTrackOptions = true
    }

    /// The card's own shape (NowPlayingBackground's) for a workspace file;
    /// for anything else a rect far larger than the view, so nothing clips.
    @ViewBuilder
    var fileCardMask: some View {
        if model.currentFileId != nil {
            RoundedRectangle(cornerRadius: expanded ? (isFullyExpanded ? 0 : UIScreen.deviceCornerRadius)
                                                    : collapsedFrame.height / 2,
                             style: .continuous)
        } else {
            Rectangle().padding(-4000)
        }
    }

    var expandableNowPlaying: some View {
        GeometryReader {
            let size = $0.size
            ZStack(alignment: .top) {
                NowPlayingBackground(
                    colors: model.colors,
                    meshColors: model.meshColors,
                    expanded: expanded,
                    isFullExpanded: isFullyExpanded,
                    plain: model.currentFileId != nil
                )
                // Black over the colour wash while the feed is moving, so the
                // wash can never show between two sliding pages.
                FeedGapFloor(stage: stage)
                // Portrait video → fill the whole player TikTok/Reels-style, behind
                // the controls. Scrims keep the top (status bar) and bottom (transport)
                // legible; a blur fades in as the comments panel slides over it.
                if model.isPortraitVideo, let avPlayer = model.videoAVPlayer {
                    // Layout-neutral wrapper: the backdrop is pinned to a fixed
                    // full-screen frame below, and a fixed-size ZStack child
                    // forces the COLLAPSED card that wide too (the mini player
                    // rendered past its 8pt margins whenever a video was
                    // playing). An overlay draws without contributing to layout.
                    Color.clear
                        .overlay {
                            portraitVideoBackdrop(avPlayer: avPlayer)
                                // The feed swipe drags the video itself (the
                                // controls stay put), fading as it leaves.
                                .modifier(FeedStageEffect(stage: stage))
                                // Hidden until the clip is actually drawing.
                                // A hard cut both ways: arriving, the first-
                                // frame plate above it covers the switch;
                                // leaving, it must be gone before the next
                                // track's picture shows (never both at once).
                                .opacity(model.videoReady ? 1 : 0)
                                .fullBleedLayer(isFullyExpanded: isFullyExpanded)
                                .opacity(expanded ? 1 : 0)
                                .animation(.playerExpandAnimation, value: expanded)
                        }
                        .allowsHitTesting(false)
                }
                // Fullscreen visualizer → same full-bleed treatment as portrait
                // video: behind the controls, with the identical scrims,
                // comments blur, and full-screen mode. Mounted only while
                // expanded so it costs nothing when docked.
                if expanded, model.showVisualizer, model.visualizerAvailable {
                    // Same layout-neutral overlay wrapper as the portrait video —
                    // while the removal transition runs during a collapse, the
                    // fixed frame would otherwise widen the shrinking card.
                    Color.clear
                        .overlay {
                            immersiveBackdrop {
                                // Brightness/saturation mute ≈ the web player's dark
                                // vignette, applied in the composite shader for free.
                                MetalVisualizer(
                                    audioTap: model.visualizerTap,
                                    quality: visualizerLowPower ? .lowPower : .standard,
                                    brightness: 0.75,
                                    saturation: 0.85
                                )
                            }
                            .fullBleedLayer(isFullyExpanded: isFullyExpanded)
                        }
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
                CompactNowPlaying(expanded: $expanded)
                    .opacity(expanded ? 0 : 1)

                RegularNowPlaying(
                    expanded: expanded,
                    size: size,
                    composerNamespace: composerNamespace,
                    selectedPanel: $selectedPanel,
                    commentsAtTop: $commentsAtTop,
                    drag: drag,
                    stage: stage
                )
                // The expanded player stays dark in light mode (like the web's
                // theme-dark player); the mini player themes with the app.
                // Scoped, never `.preferredColorScheme` (that hits the window).
                // A workspace file's player (FilePlayerView) themes with the
                // app instead, like the rest of the workspace.
                // (A plain value, not a conditional modifier, so stepping
                // between a file and a track never rebuilds the player.)
                .environment(\.colorScheme, model.currentFileId == nil ? .dark : appColorScheme)
                // Tap feedback, centred on the player; never takes touches.
                if expanded {
                    PlayPauseFlash(event: playPauseFlash)
                        .frame(width: size.width, height: size.height)
                }
                ExpandProgressTracker(drag: drag)
                CoverageReporter(drag: drag, expanded: expanded, controller: model)
            }
            // Tap on empty space toggles full-screen mode.
            // NOTE: deliberately NO `.contentShape` here. The expanded player is
            // fully covered by hit-testable layers (NowPlayingBackground at
            // minimum), so the tap lands everywhere anyway. A Rectangle
            // contentShape spans the ZStack's *bounds* — and the expanded
            // content's fixed heights overflow the collapsed 56pt frame down
            // over the tab bar (ZStacks size to their largest child; overflow
            // isn't clipped), turning it into an invisible tap-catcher that
            // made the tab bar unresponsive after dismissing the player.
            .onTapGesture { onPlayerTap() }
            .onLongPressGesture(minimumDuration: 0.4) { onPlayerHold() }
            .playerTrackOptions(isPresented: $showTrackOptions)
            .frame(height: expanded ? nil : collapsedFrame.height, alignment: .top)
            // A workspace file's player lives INSIDE the card: revealed as the
            // card grows from the mini player, hidden as it shrinks. (Its
            // full-size layout overflows this frame, and used to float over
            // the page while the card was still small.) Here the mask's
            // bounds ARE the animating card. Tracks: an oversized rect, so
            // nothing of theirs is clipped.
            .mask { fileCardMask }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, insets.bottom)
            .padding(.leading, insets.leading)
            .padding(.trailing, insets.trailing)
            .modifier(DismissDragEffect(drag: drag))
            .gesture(
                PanGesture(
                    // Recognize alongside the comments scroll view so a drag that
                    // starts inside the list can still drive the dismiss.
                    simultaneous: true,
                    onChange: { handleGestureChange(value: $0, viewSize: size) },
                    onEnd: { handleGestureEnd(value: $0, viewSize: size) }
                )
            )
            .ignoresSafeArea()
        }
    }

    /// Whether the comments scroll view is the visible content — when it is, a
    /// downward drag should only dismiss from the very top.
    var commentsShowing: Bool {
        selectedPanel == 1
    }

    func handleGestureChange(value: PanGesture.Value, viewSize: CGSize) {
        // A finger still down from the hold mustn't drag the player about
        // behind the options sheet.
        guard expanded, !showTrackOptions else { return }
        // The file waveform (scrub / your comment's marker) owns this touch.
        if drag.surfaceDragActive { drag.surfaceClaimed = true }
        guard !drag.surfaceClaimed else { return }
        let dx = value.translation.width
        let dy = value.translation.height

        // Lock the axis on the first meaningful movement so the gesture is either a
        // panel swipe (horizontal) or a dismiss (vertical), never both.
        if drag.axis == nil, abs(dx) > 10 || abs(dy) > 10 {
            let axis: Axis = abs(dx) > abs(dy) ? .horizontal : .vertical
            drag.axis = axis
            // Anchor the dismiss at the lock point, not the touch-down point —
            // otherwise the dead-zone translation lands in one frame and the
            // player visibly snaps down as the drag starts.
            drag.baselineY = dy
            // Typing a comment: a pull down only puts the keyboard away — it
            // must not take the player with it.
            drag.startedTyping = drag.keyboardUp
            // Decide up front whether this vertical drag dismisses or scrolls the
            // comments: only arm dismiss when no scrollable comments are showing, or
            // when they're pinned to the top and the drag is heading down.
            drag.dismissArmed = !drag.startedTyping && (!commentsShowing || (commentsAtTop && dy > 0))
            // Full-screen mode: a pull down from the top edge still dismisses.
            drag.dismissFromTop = !drag.startedTyping && feedSwipeEnabled && axis == .vertical && dy > 0
                && value.startLocation.y < ViewConst.safeAreaInsets.top + 160
        }
        // A real panel swipe or dismiss pull puts the keyboard away — but only
        // once it's clearly one (~60pt), not on the first 10pt of any drag
        // (that closed it on every small nudge). Scrolling the comments
        // dismisses it the list's own interactive way.
        if !drag.keyboardPutAway,
           (drag.axis == .horizontal && abs(dx) > 60)
            || (drag.axis == .vertical && drag.dismissArmed && dy - drag.baselineY > 60) {
            drag.keyboardPutAway = true
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        // Horizontal swipe: slide the panels live under the finger, with a little
        // resistance when there's no panel to slide to.
        if drag.axis == .horizontal {
            // A workspace file's player has no panels to swipe between.
            guard !commentsLocked, model.currentFileId == nil else { return }
            var x = dx
            if (selectedPanel == 0 && x > 0) || (selectedPanel == 1 && x < 0) {
                x *= 0.25
            }
            drag.pageDragX = x
            return
        }

        // Full-screen mode: the drag pages tracks, never dismisses.
        if drag.axis == .vertical, feedSwipeEnabled, !drag.dismissFromTop {
            drag.dismissArmed = false
            // The SCREEN height, not the gesture view's (778 vs 874pt on a 17
            // Pro): the portrait backdrop is screen-tall, so paging by the
            // shorter view left its bottom ~96pt showing at the top after a
            // swipe. Same height the swipe-hint overlay already uses.
            stage.dragFeed(dy - drag.baselineY, height: UIScreen.size.height, controller: model)
            return
        }

        // Vertical drag that isn't a dismiss → leave it to the comments list to scroll.
        guard drag.dismissArmed else { return }

        let translation = max(dy - drag.baselineY, 0)
        drag.offsetY = translation
        drag.setCommentsScrollLocked(translation > 0)
        drag.expandTrack = 1 - max(min(translation / viewSize.height, 1), 0)
    }

    func handleGestureEnd(value: PanGesture.Value, viewSize: CGSize) {
        guard expanded else { return }
        guard !drag.surfaceClaimed, !drag.surfaceDragActive else {
            drag.resetGesture()
            return
        }
        let axis = drag.axis
        let armed = drag.dismissArmed
        let baseline = drag.baselineY
        let topDismiss = drag.dismissFromTop
        let typing = drag.startedTyping
        drag.resetGesture()
        drag.setCommentsScrollLocked(false)

        // Began while typing a comment: a pull down puts the keyboard away on
        // release (not yanked mid-drag) and never dismisses the player.
        if typing, axis == .vertical {
            if value.translation.height - baseline > 60 {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            stage.cancelFeedDrag()
            return
        }

        // Horizontal swipe → settle to the nearest panel (with a slide).
        if axis == .horizontal {
            // A workspace file's player has no panels to swipe between.
            guard !commentsLocked, model.currentFileId == nil else { return }
            let projected = value.translation.width + value.velocity.width / 6
            withAnimation(.smooth(duration: 0.32)) {
                if projected < -viewSize.width * 0.2 {
                    selectedPanel = min(selectedPanel + 1, 1)
                } else if projected > viewSize.width * 0.2 {
                    selectedPanel = max(selectedPanel - 1, 0)
                }
                drag.pageDragX = 0
            }
            return
        }

        if axis == .vertical, feedSwipeEnabled, !topDismiss {
            let projected = (value.translation.height - baseline) + value.velocity.height / 5
            stage.settleFeed(
                projected: projected,
                height: UIScreen.size.height,
                velocity: value.velocity.height,
                controller: model
            )
            return
        }
        // Any other ending must not strand a feed drag mid-screen (e.g. full
        // screen toggled off while the finger was down).
        stage.cancelFeedDrag()

        // The drag was a comments scroll, not a dismiss — nothing to settle.
        guard armed else { return }

        // Vertical drag → dismiss (or settle back).
        let translation = max(value.translation.height - baseline, 0)
        let velocity = value.velocity.height / 5
        withAnimation(.playerExpandAnimation) {
            if (translation + velocity) > (viewSize.height * 0.3) {
                expanded = false
                drag.expandTrack = 0
            } else {
                drag.expandTrack = 1
            }
            drag.offsetY = 0
        }
    }

    var insets: EdgeInsets {
        if expanded {
            return .init(top: 0, leading: 0, bottom: 0, trailing: 0)
        }

        return .init(
            top: 0,
            leading: collapsedFrame.minX,
            bottom: UIScreen.size.height - collapsedFrame.maxY,
            trailing: UIScreen.size.width - collapsedFrame.maxX
        )
    }
}

private extension View {
    /// A full-bleed layer (portrait video, visualizer) pinned to a constant
    /// full-screen size — NOT maxWidth/maxHeight, and no safe-area
    /// participation (see `immersiveBackdrop`): flexible bounds change as the
    /// card is dragged/collapsed and re-crop aspect-fill video mid-gesture.
    /// Rounded to the device corners until the card has fully expanded; the
    /// radius flips the moment a drag starts, so ease it rather than pop.
    func fullBleedLayer(isFullyExpanded: Bool) -> some View {
        frame(width: UIScreen.size.width, height: UIScreen.size.height)
            .clipShape(.rect(cornerRadius: isFullyExpanded ? 0 : UIScreen.deviceCornerRadius))
            .animation(.easeOut(duration: 0.18), value: isFullyExpanded)
    }
}

/// A black floor over the player's colour wash for as long as the feed is
/// moving (drag, slide, or landed ahead of playback) in full-screen mode.
/// There every page draws its own full-screen background, so the wash is
/// never meant to be seen — but the pages and the live video don't move in
/// perfect step, and on a fast swipe (and for a frame as it lands) the wash
/// showed between them as a light band. Reads the per-frame drag here so
/// only this view re-renders.
/// The swipe-only player's tap feedback (TikTok's): a play / pause glyph
/// that pops in at the centre and fades away. Each new `event` replays it,
/// cutting short one still showing.
struct PlayPauseFlash: View {
    struct Event: Equatable {
        let id: Int
        /// The tap paused (⏸) or resumed (▶).
        let pausing: Bool
    }

    let event: Event?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var pausing = false
    @State private var run: Task<Void, Never>?

    var body: some View {
        Image(systemName: pausing ? "pause.fill" : "play.fill")
            .font(.system(size: 34, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 84, height: 84)
            .background(.black.opacity(0.4), in: Circle())
            .scaleEffect(visible || reduceMotion ? 1 : 1.35)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            // A NEW tap only — never on appear: the player builds this view
            // as it opens, and a `.task(id:)` replayed the last tap then.
            .onChange(of: event) { _, event in
                guard let event else { return }
                run?.cancel()
                var reset = Transaction()
                reset.disablesAnimations = true
                withTransaction(reset) {
                    pausing = event.pausing
                    visible = false
                }
                withAnimation(.spring(duration: 0.14, bounce: 0.25)) { visible = true }
                run = Task {
                    try? await Task.sleep(for: .milliseconds(280))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.15)) { visible = false }
                }
            }
            .onDisappear {
                run?.cancel()
                visible = false
            }
    }
}

private struct FeedGapFloor: View {
    let stage: PlayerStageModel

    var body: some View {
        let moving = stage.stageFullScreen
            && (stage.feedDragY != 0 || stage.feedCommitting || stage.anchorOverride != nil)
        Color.black
            .opacity(moving ? 1 : 0)
            .allowsHitTesting(false)
    }
}

extension Animation {
    /// The player's expand / collapse curve.
    static let playerExpandAnimation: Animation = .smooth(duration: 0.3, extraBounce: 0)
}

#Preview {
    @Previewable @State var dependencies = Dependencies.stub
    @Previewable @State var playerController = PlayerController.stub

    OverlaidRootView()
        .environment(playerController)
        .environment(dependencies)
}

/// Tells the controller when the open player covers the whole screen: open
/// for a beat (the expand animation done) and not being pulled down. Reads the
/// per-frame drag here, in a tiny view, so the player itself doesn't redraw.
private struct CoverageReporter: View {
    let drag: PlayerDragState
    let expanded: Bool
    let controller: PlayerController

    private struct Key: Equatable {
        let expanded: Bool
        let dragging: Bool
    }

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .task(id: Key(expanded: expanded, dragging: drag.offsetY > 0.5)) {
                guard expanded, drag.offsetY <= 0.5 else {
                    // Collapsing or being pulled down: the app shows at once.
                    if controller.coversScreen { controller.coversScreen = false }
                    return
                }
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                controller.coversScreen = true
            }
    }
}

