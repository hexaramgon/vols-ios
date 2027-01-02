//
//  ProfilePortfolio.swift
//  Volspire
//
//  Collab-first profile body, under PortfolioHeroView: the profile reads as
//  a portfolio, one scroll of sections instead of tabs. Each title carries
//  its count. (Followers and the "open to collab" stamp live in the hero.)
//
//    Collab requests  their open collab posts, as the board's own cards
//                     (ListingPostCard); + New on your own, or a prompt
//                     when empty
//    Selected work    releases rail, then the tracks as TikTok's search
//                     grid: two tight columns of cards the shape of their
//                     media, playing one at a time as you scroll, with sound
//                     (muted while a track plays); + Add on your own
//
//  Parked for now, code kept: Credits (tracks they're credited on), Worked
//  with (the artists behind those credits) and Just for you (your Artist
//  Dashboard card).
//
//  All real data the profile already loads (ProfileScreenViewModel).
//
//  Motion is the signup's (BlurFade.swift): sections settle in one after
//  another as the page arrives, the counts roll up from zero, and work and
//  credit cards settle as they scroll into view. All still with Reduce Motion.
//

import DesignSystem
import Kingfisher
import MediaLibrary
import Services
import SwiftUI

struct ProfilePortfolio: View {
    let viewModel: ProfileScreenViewModel
    let isOwnProfile: Bool

    @Environment(Router.self) private var router
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerController.self) private var playerController
    @Environment(Dependencies.self) private var dependencies
    @Environment(\.isActiveRootTab) private var isActiveRootTab
    /// The grid's one-at-a-time preview + its speaker (PortfolioWorkCard).
    @State private var previews = PreviewCoordinator()
    @PreviewAutoplay private var autoplays
    /// Each work card's title line count (1 or 2), measured by the card.
    @Environment(\.blurArrived) private var arrived
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pad: CGFloat { ViewConst.screenPaddings }

    private var availableCredits: [CreditedTrack] {
        viewModel.creditedTracks.filter { !$0.isUnavailable }
    }

    /// The artists behind their credits, first appearance first.
    private var collaborators: [(name: String, id: String?)] {
        var seen = Set<String>()
        var out: [(String, String?)] = []
        for t in availableCredits where !t.artist.isEmpty && t.artist != viewModel.username {
            if seen.insert(t.artist.lowercased()).inserted { out.append((t.artist, t.artistId)) }
        }
        return out.map { (name: $0.0, id: $0.1) }
    }

    private var openListings: [ApiListing] {
        viewModel.listings.filter { $0.status != "closed" }
    }

    private var hasReleases: Bool {
        viewModel.profileUserId.map { !libraryStore.releases(for: $0).isEmpty } ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            if !openListings.isEmpty || (isOwnProfile && viewModel.listingsLoaded) {
                collabRequests
                    .blurArrive(6)
            }
            selectedWork
                .blurArrive(7)
            // Under the grid: a closing card, tall enough that the last of
            // the work gets its preview turn like the rest (TikTok's grid
            // never ends; ours does — real content, not blank).
            if !viewModel.tracks.isEmpty {
                closingCard
                    .blurArrive(8)
            }
            // Parked for now (2026-12-16): Credits (`credits`), Worked with
            // (`workedWith`) and, on your own profile, your analytics (the
            // Artist Dashboard card, `dashboard`). The code is kept — put
            // them back here to show them again.
        }
        // The still-page rotation (both columns get their turn). Previews
        // only play above the tab bar / mini player.
        .onChange(of: playerController.contentBottomInset, initial: true) { _, inset in
            previews.bottomInset = inset
        }
        .task(id: autoplays) {
            let player = dependencies.mediaPlayer
            let autoplays = autoplays
            previews.startsWithSound = { PreviewSound.startsOn(autoplays: autoplays, mainPlayer: player) }
            previews.isCovered = { [playerController] in playerController.coversScreen }
            previews.refreshSound()
            await previews.run(autoplays: autoplays)
        }
        .onChange(of: isActiveRootTab) { _, active in
            if active { previews.refreshSound() }
        }
        // The main player starting quiets any preview playing with sound.
        .onChange(of: viewModel.playerState) { _, state in
            if state.isPlaying { previews.mainPlayerStarted() }
        }
        .padding(.top, 28)
        // Clears the floating tab bar (+ the mini-player when one's up).
        .padding(.bottom, playerController.contentBottomInset + 16)
    }

    // MARK: - Collab requests

    private var collabRequests: some View {
        // The cards bring their own space above.
        VStack(alignment: .leading, spacing: openListings.isEmpty ? 12 : 0) {
            sectionHeader("Collab requests", count: openListings.count) {
                if isOwnProfile {
                    pillButton("New", label: "New collab request") { openNewPost("listing") }
                }
            }
            if openListings.isEmpty {
                Text("Post what you're looking for, like a vocalist, a mix or a session. It shows here and on the board.")
                    .font(.appSubheadline)
                    .foregroundStyle(Color.vText3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, pad)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(openListings.enumerated()), id: \.element.id) { i, listing in
                        ListingPostCard(listing: listing, respondInSheet: true, horizontalInset: pad,
                                        showsDivider: i < openListings.count - 1)
                    }
                }
            }
        }
    }

    // MARK: - Selected work

    private var selectedWork: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Selected work", count: viewModel.trackCount) {
                if isOwnProfile {
                    pillButton("Add", label: "Add work") { openNewPost("track") }
                }
            }
            if let userId = viewModel.profileUserId, hasReleases {
                ProfileReleasesRail(userId: userId, showsTitle: false)
            }
            if viewModel.tracks.isEmpty {
                if !hasReleases {
                    Text(isOwnProfile ? "Your tracks and demos show here. Add your first one." : "No work posted yet.")
                        .font(.appSubheadline)
                        .foregroundStyle(Color.vText3)
                        .padding(.horizontal, pad)
                }
            } else {
                // Two columns of covers the shape of their media
                // (PreviewGrid); one plays at a time (PortfolioWorkCard).
                PreviewColumns(items: viewModel.tracks, id: \.id, shape: \.shape, cover: \.coverURL,
                               coordinator: previews) { _, track in
                    if viewModel.tracksShaped {
                        PortfolioWorkCard(viewModel: viewModel, track: track, isOwnProfile: isOwnProfile,
                                          coordinator: previews)
                    } else {
                        PreviewCardSkeleton(shape: track.shape)
                    }
                }
                .padding(.horizontal, PreviewGrid.gutter)
            }
        }
    }

    /// Parked (see `body`): your Artist Dashboard card.
    private var dashboard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Just for you")
            ProfileDashboardCard()
                .padding(.horizontal, pad)
        }
    }

    // MARK: - Credits

    private var credits: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Credits", count: availableCredits.count)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(availableCredits) { track in
                        creditCard(track)
                    }
                }
                .padding(.horizontal, pad)
            }
        }
    }

    private func creditCard(_ track: CreditedTrack) -> some View {
        let activity = viewModel.mediaActivity(MediaID(track.id))
        return VStack(alignment: .leading, spacing: 6) {
            ArtworkView(.placeholder(track.coverURL, name: track.title), cornerRadius: Radius.card, side: 132)
                .frame(width: 132, height: 132)
                .playingCoverOverlay(active: activity != nil, playing: activity == .playing,
                                     cornerRadius: Radius.card)
                .overlay(alignment: .bottomLeading) {
                    if !track.role.isEmpty {
                        Text(track.role.capitalized)
                            .font(.appCaption2Semibold)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(8)
                    }
                }
            Text(track.title)
                .font(.appFootnoteSemibold)
                .foregroundStyle(Color.vText)
                .lineLimit(1)
            Text("@\(track.artist)")
                .font(.appCaption)
                .foregroundStyle(Color.vText3)
                .lineLimit(1)
        }
        .frame(width: 132, alignment: .leading)
        .contentShape(.rect)
        .wrappedInButton(style: CardPress()) { viewModel.playCredited(track) }
        .settlesOnScroll()
    }

    // MARK: - Worked with

    private var workedWith: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Worked with", count: collaborators.count)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(collaborators, id: \.name) { person in
                        Button {
                            if let id = person.id { router.navigateToProfile(userId: id) }
                        } label: {
                            VStack(spacing: 6) {
                                AvatarView(url: nil, name: person.name, size: 56)
                                Text("@\(person.name)")
                                    .font(.appCaption)
                                    .foregroundStyle(Color.vText2)
                                    .lineLimit(1)
                            }
                            .frame(width: 72)
                        }
                        .buttonStyle(CardPress())
                        .settlesOnScroll()
                        .disabled(person.id == nil)
                    }
                }
                .padding(.horizontal, pad)
            }
        }
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String, count: Int? = nil) -> some View {
        sectionHeader(title, count: count) { EmptyView() }
    }

    /// The title with its count beside it (the counts the old stat strip
    /// carried), rolling up as the page settles.
    private func sectionHeader(_ title: String, count: Int? = nil, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.appFont.sectionTitle)
                .foregroundStyle(Color.vText)
                .accessibilityAddTraits(.isHeader)
            if let count, count > 0 {
                let shown = arrived || reduceMotion ? count : 0
                Text(shown.compactCount)
                    .font(.appSubheadlineMedium)
                    .foregroundStyle(Color.vText3)
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(shown)))
                    .animation(.smooth(duration: 0.9).delay(0.6), value: shown)
            }
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.horizontal, pad)
    }

    /// The black "+ Add" / "+ New" pill at a section title's end.
    private func pillButton(_ title: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                LucideIcon(.plus, .md)
                Text(title)
            }
            .font(.appSubheadlineSemibold)
            .foregroundStyle(Color.vOnInverse)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Color.vInverse, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - Closing card

    /// The page's last word: yours → keep adding work; theirs → make
    /// something together. Takes (at least) the room the grid's last cards
    /// need to get their preview turns (PreviewCoordinator.endRoom).
    private var closingCard: some View {
        // The grid's bottom spacing (32) + this page's own bottom inset sit
        // under the grid too.
        let room = PreviewCoordinator.endRoom(bottomInset: playerController.contentBottomInset + 16) - 32
        return VStack(alignment: .leading, spacing: 6) {
            Text(isOwnProfile ? "Keep it growing" : "Make something with @\(viewModel.username)")
                .font(.appHeadline)
                .foregroundStyle(Color.vText)
            Text(isOwnProfile
                 ? "Demos, sketches and finished tracks all belong here."
                 : "Send a collab request and pick it up in Messages.")
                .font(.appSubheadline)
                .foregroundStyle(Color.vText3)
                .fixedSize(horizontal: false, vertical: true)
            closingButton
                .padding(.top, 10)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.vSurface, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        .padding(.horizontal, pad)
        .frame(minHeight: max(room, 0), alignment: .top)
    }

    @ViewBuilder
    private var closingButton: some View {
        if isOwnProfile {
            PrimaryButton("Add work", icon: .plus, size: .inline, expands: false) { openNewPost("track") }
        } else {
            switch viewModel.collaboratorStatus {
            case "accepted":
                SecondaryButton("Message", icon: .messageCircle, size: .inline, expands: false) { openCollabThread() }
            case "pending":
                SecondaryButton("Request sent", icon: .clock, size: .inline, expands: false) { openCollabThread() }
            default:
                PrimaryButton("Send a collab request", icon: .send, size: .inline, expands: false) {
                    viewModel.resetCollabComposer()
                    viewModel.showCollabSheet = true
                }
            }
        }
    }

    private func openCollabThread() {
        if let convoId = viewModel.collabConvoId {
            router.navigateToConversation(ActiveConversation(
                convoId: convoId,
                otherUserId: viewModel.profileUserId,
                username: viewModel.username,
                avatarURL: viewModel.profileImageURL?.absoluteString
            ))
        } else {
            router.navigateToMessages()
        }
    }

    /// Opens a create flow by its New post id (RootTabView handles it).
    private func openNewPost(_ type: String) {
        NotificationCenter.default.post(name: .openNewPost, object: type)
    }
}

/// One piece of work in the preview grid: its cover, the shape of its
/// media; one card at a time plays, the turn passing down the page as you
/// scroll and rotating when it's still (PreviewCoordinator)
/// — a video track silently on a loop, an audio track's cover slowly pushing
/// in. Its speaker button plays the preview WITH sound (pausing the main
/// player); the main player starting mutes it again. Tapping the card itself
/// opens the track in the main player. The title and play count sit under
/// the cover.
///
/// Not previewed: when it isn't on the active tab or is pushed under another
/// page, or when it's the track the main player already has (that shows the
/// playing overlay). Respects Auto-Play Video Previews and Reduce Motion.
private struct PortfolioWorkCard: View {
    let viewModel: ProfileScreenViewModel
    let track: ProfileTrack
    let isOwnProfile: Bool
    let coordinator: PreviewCoordinator

    @Environment(Dependencies.self) private var dependencies
    @Environment(PlayerController.self) private var playerController
    @Environment(\.isActiveRootTab) private var isActiveRootTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var onScreen = false
    @PreviewAutoplay private var autoplays

    private var hidden: Bool { isOwnProfile && track.visibility != .public }
    private var activity: MediaActivity? { viewModel.mediaActivity(MediaID(track.id)) }
    /// The one card that plays: centred, on screen, not the player's track.
    private var previewing: Bool {
        coordinator.activeId == track.id && onScreen && isActiveRootTab && activity == nil
    }
    private var sound: Bool { previewing && coordinator.soundOn }
    private var showsVideo: Bool {
        previewing && track.hasVisual && (autoplays || sound)
    }
    /// Loading ahead of its turn (muted audio has nothing to load for).
    private var waiting: Bool {
        !previewing && coordinator.upNext.contains(track.id) && onScreen && isActiveRootTab && activity == nil
            && autoplays && (track.hasVisual || coordinator.soundOn)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PreviewGrid.captionGap) {
            coverArea
            PreviewCardCaption(title: track.title, plays: track.streams)
        }
        .contentShape(.rect)
        .onAppear {
            onScreen = true
            reportSpot()
        }
        // The player's track sits out (it shows the playing overlay), so the
        // pick moves to the next card — and comes back when it's let go.
        .onChange(of: activity == nil) { _, _ in reportSpot() }
        .onDisappear {
            onScreen = false
            reportSpot()
        }
        // Tap: the track in the main player, opened. Own work: hold for
        // Edit / Hide / Delete.
        .modifier(HoldToOpen(enabled: isOwnProfile, onTap: openInPlayer,
                             onHold: { viewModel.trackOptionsTrack = track }))
        .offlineAvailability(track.audioURL)
        .accessibilityElement(children: .contain)
        .accessibilityHint(isOwnProfile ? "Opens in the player. Hold for options." : "Opens in the player")
        .accessibilityAction(named: "Track options") {
            if isOwnProfile { viewModel.trackOptionsTrack = track }
        }
        // The speaker sits OUTSIDE the hold gesture (a touch on it used to
        // sink the whole card), in the top-right corner.
        .overlay(alignment: .topTrailing) {
            speaker
                // Fades in as the card takes its turn (scrolling), out as it
                // passes it on. Keyed to the turn only — mute ↔ sound below
                // stays instant.
                .animation(.easeOut(duration: 0.2), value: previewing)
        }
    }

    /// In the running for the one preview: on screen and not the player's track.
    private func reportSpot() {
        coordinator.report(track.id, available: onScreen && activity == nil)
    }

    private func openInPlayer() {
        viewModel.play(track)
        playerController.pendingExpand = true
    }

    private var coverArea: some View {
        let activity = activity
        return Color.clear
            .frame(height: PreviewGrid.coverHeight(track.shape))
            .overlay { coverArt }
            .overlay { preview }
            .playingCoverOverlay(active: activity != nil, playing: activity == .playing, cornerRadius: 0)
            .clipShape(RoundedRectangle(cornerRadius: PreviewGrid.cornerRadius, style: .continuous))
            // Not faded: fading let the cover show through a playing video.
            .overlay(alignment: .topLeading) { hiddenBadge }
    }

    private var coverArt: some View {
        let pushIn = previewing && autoplays && !track.hasVisual && !reduceMotion
        return cover
            // Audio: a slow push-in while it's the one playing. Scoped to the
            // scale, or a cover still fading in takes 14s too.
            .animation(previewing ? .easeInOut(duration: 14) : .easeOut(duration: 0.4)) {
                $0.scaleEffect(pushIn ? 1.1 : 1)
            }
    }

    /// The cover, filling the card.
    private var cover: some View {
        PreviewGridCover(url: track.coverURL, shape: track.shape)
    }

    @ViewBuilder
    private var preview: some View {
        if let url = track.audioURL {
            AutoplayPreview(url: url, hasVideo: track.hasVisual, active: showsVideo || sound,
                            sound: sound || (waiting && coordinator.soundOn), waiting: waiting,
                            onReady: { coordinator.ready(track.id, length: $0) })
        }
    }

    @ViewBuilder
    /// Your own private / unlisted work: a small "🔒 Private" / "🔗 Unlisted"
    /// pill in the corner — the card itself stays fully opaque.
    private var hiddenBadge: some View {
        if hidden {
            HStack(spacing: 4) {
                LucideIcon(track.visibility.icon, .xs)
                Text(track.visibility.label)
            }
            .font(.appCaption2Semibold)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.black.opacity(0.55), in: Capsule())
            .padding(8)
            .accessibilityLabel(track.visibility.label)
        }
    }

    /// The preview's sound: off → on pauses the main player first.
    @ViewBuilder
    private var speaker: some View {
        if previewing {
            let on = sound
            Button {
                coordinator.setSound(!on, mainPlayer: dependencies.mediaPlayer)
            } label: {
                // Both glyphs always drawn, only the right one visible — no
                // symbol is ever REPLACED, so iOS's built-in replace effect
                // (the fade-out / fade-in between mute and sound) can't run.
                ZStack {
                    Image(systemName: "speaker.slash.fill").opacity(on ? 0 : 1)
                    Image(systemName: "speaker.wave.2.fill").opacity(on ? 1 : 0)
                }
                .symbolEffectsRemoved()
                .animation(nil, value: on)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.black.opacity(0.45), in: Circle())
                    .padding(6)
                    .contentShape(Rectangle())
            }
            // Mute ↔ sound swaps instantly: no press dim, fade or symbol effect.
            .buttonStyle(InstantButtonStyle())
            .transition(.opacity)
            .accessibilityLabel(on ? "Mute preview" : "Play preview with sound")
        }
    }

}

/// Tap → `onTap`. Held (own work): the card sinks and softens as you
/// press, then, once the hold lands, pops back with a haptic and runs
/// `onHold`. Lifting early is just a tap. Reduce Motion: no sink.
private struct HoldToOpen: ViewModifier {
    let enabled: Bool
    let onTap: () -> Void
    let onHold: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pressing = false
    @State private var pops = 0

    func body(content: Content) -> some View {
        let sink = pressing && !reduceMotion
        content
            .scaleEffect(sink ? 0.93 : 1)
            .brightness(sink ? -0.04 : 0)
            .animation(sink ? .easeOut(duration: 0.45) : .spring(response: 0.35, dampingFraction: 0.6),
                       value: pressing)
            .keyframeAnimator(initialValue: 1.0, trigger: pops) { view, scale in
                view.scaleEffect(scale)
            } keyframes: { _ in
                SpringKeyframe(1.05, duration: 0.14)
                SpringKeyframe(1.0, duration: 0.22)
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: pops)
            .onTapGesture(perform: onTap)
            .onLongPressGesture(minimumDuration: 0.45, maximumDistance: 12) {
                guard enabled else { return }
                pops += 1
                onHold()
            } onPressingChanged: { isPressing in
                pressing = enabled && isPressing
            }
    }
}

private extension View {
    /// The view as the label of a plain button in `style`.
    func wrappedInButton(style: some ButtonStyle, action: @escaping () -> Void) -> some View {
        Button(action: action) { self }
            .buttonStyle(style)
    }
}

/// A button with no press feedback at all — the label just changes.
private struct InstantButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
