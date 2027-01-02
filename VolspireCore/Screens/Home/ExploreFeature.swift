//
//  ExploreFeature.swift
//  Volspire
//
//  The collab-first Explore tab, artists in front:
//
//    Spotlight hero   full-width artist cards you page through — their
//                     banner (or a track's cover, blown up and softened) behind
//                     a big @name, roles, followers · monthly, then Follow +
//                     Collab; page dots. A tap on the card plays one of their
//                     tracks, the name opens their profile. The day's five artists
//                     (FeedStore's `spotlight`), ones with videos first; the
//                     card that's showing plays the video behind it, with
//                     sound (AutoplayPreview), with the profile grid's speaker
//    Nearby artists   artists near you, nearest first, with how far away
//    Top tracks       No. 1 as a feature card on its blurred cover, then
//                     #2–#13 in swipeable columns of four; "Show all"
//
//  Real data: FeedStore's artists + popular tracks; each spotlit artist's
//  profile (banner, roles, newest track) is fetched as its card comes up.
//

import DesignSystem
import Kingfisher
import Services
import SwiftUI

// MARK: - Spotlight hero

struct ExploreSpotlightHero: View {
    let artists: [ExploreArtistItem]
    /// This load's number: which track each artist starts on.
    let round: Int
    let playback: HomePlayback
    let onProfile: (String) -> Void

    @Environment(Dependencies.self) private var dependencies
    @Environment(PlayerController.self) private var playerController
    @Environment(SocialStore.self) private var social
    @Environment(Router.self) private var router
    @Environment(\.isActiveRootTab) private var isActiveRootTab
    /// The collab-request composer, for whichever card's Collab was tapped.
    @State private var collab = ProfileScreenViewModel()
    /// How many of each artist's tracks have had their play since the load:
    /// the card moves on to the next one.
    @State private var turns: [String: Int] = [:]
    @State private var profiles: [String: ApiUserProfile] = [:]
    /// The settled-on SLOT (`slotKey`): the carousel loops, so each artist
    /// has a card in every lap.
    @State private var currentID: String?
    /// The hero is on screen (not scrolled away, not under a pushed page).
    @State private var onScreen = false
    /// The spotlit video's sound: on by itself when you arrive (see
    /// `PreviewSound`). Turning it on with the speaker pauses the main
    /// player; the main player starting turns it off. Kept across cards as
    /// you swipe; off when you leave (another tab, a pushed page).
    @State private var soundOn = false
    /// Enough of the hero is showing to be heard (not scrolled away).
    @State private var inEarshot = true
    /// The carousel is being swiped: the playing video pauses where it is.
    @State private var swiping = false
    /// Cards whose video is loaded: the current one, the ones either side of
    /// it (once it has its own — `settledSlot`), and any that have been
    /// current. Fully off screen, a card drops out — its video resets, so it
    /// starts over from its first frame next time. Keyed by slot.
    @State private var loadedVideos: Set<String> = []
    /// The ones of those that can play.
    @State private var readyVideos: Set<String> = []
    @PreviewAutoplay private var autoplays

    /// Looping: the artists repeat `laps` times and it opens on the middle
    /// lap, so you can swipe on past the last back to the first (or back
    /// before the first) for far longer than anyone swipes. Lazy, so only
    /// the cards near the screen exist. One artist: no loop.
    private var laps: Int { artists.count > 1 ? 41 : 1 }
    private struct Slot: Identifiable { let id: String; let artist: ExploreArtistItem; let rank: Int }
    private var slots: [Slot] {
        (0 ..< laps).flatMap { lap in
            artists.enumerated().map { i, a in Slot(id: slotKey(lap, a), artist: a, rank: i + 1) }
        }
    }
    private func slotKey(_ lap: Int, _ a: ExploreArtistItem) -> String { "\(lap)|\(a.id)" }
    /// Where it opens: the first artist, in the middle lap.
    private var startSlot: String? { artists.first.map { slotKey(laps / 2, $0) } }
    private var currentSlot: String? { currentID ?? startSlot }
    /// The artist a slot shows.
    private func artistID(ofSlot key: String?) -> String? {
        key.flatMap { $0.split(separator: "|", maxSplits: 1).last.map(String.init) }
    }

    /// The current slot, once the carousel is still and its video can play (or
    /// it has none to load): the cards either side can load theirs then,
    /// without slowing it or the swipe down.
    private var settledSlot: String? {
        guard !swiping, let slot = currentSlot else { return nil }
        if readyVideos.contains(slot) { return slot }
        guard let artist = artists.first(where: { $0.id == artistID(ofSlot: slot) }),
              profiles[artist.id] != nil else { return nil }
        let pick = lineup(artist).first
        let loads = pick.map { $0.hasVisual && !playback.isActive($0) } ?? false
        return loads ? nil : slot
    }

    /// The videos a swipe either way lands on: paused on their first frame.
    private func loadNeighbours(of slot: String) {
        let keys = slots.map(\.id)
        guard let at = keys.firstIndex(of: slot) else { return }
        loadedVideos.formUnion([at - 1, at + 1].filter(keys.indices.contains).map { keys[$0] })
    }

    /// Leaving lets every video go. Back again, the current one loads first.
    private func forgetNeighbours() {
        loadedVideos.formIntersection([currentSlot].compactMap(\.self))
        readyVideos = []
    }

    private static let side: CGFloat = 20
    private var cardWidth: CGFloat { UIScreen.size.width - 2 * Self.side }
    private var cardHeight: CGFloat { min(cardWidth * 1.22, 480) }

    var body: some View {
        if !artists.isEmpty {
            VStack(spacing: 14) {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(slots) { slot in
                            let a = slot.artist
                            card(a, slot: slot.id, rank: slot.rank)
                                .frame(width: cardWidth, height: cardHeight)
                                .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                    content
                                        .scaleEffect(phase.isIdentity ? 1 : 0.94)
                                        .opacity(phase.isIdentity ? 1 : 0.7)
                                }
                                .id(slot.id)
                                .task { await loadProfile(a.id) }
                                // Out of sight entirely: reset its video.
                                .onScrollVisibilityChange(threshold: 0.01) { visible in
                                    guard !visible else { return }
                                    loadedVideos.remove(slot.id)
                                    readyVideos.remove(slot.id)
                                }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $currentID)
                .onScrollPhaseChange { _, phase in swiping = phase != .idle }
                .scrollClipDisabled()
                .contentMargins(.horizontal, Self.side, for: .scrollContent)
                .excludesTabSwipe()

                // Page dots: the current one a short ink capsule.
                HStack(spacing: 6) {
                    ForEach(artists) { a in
                        let on = a.id == artistID(ofSlot: currentSlot)
                        Capsule()
                            .fill(on ? Color.vText : Color.vText4)
                            .frame(width: on ? 16 : 6, height: 6)
                    }
                }
                .animation(.smooth(duration: 0.25), value: currentID)
                .accessibilityHidden(true)
            }
            .onAppear {
                onScreen = true
                soundOn = startsWithSound
                // Open on the middle lap (so it can loop both ways).
                if currentID == nil { currentID = startSlot }
            }
            // Leaving (a pushed page): silent.
            .onDisappear {
                onScreen = false
                soundOn = false
                forgetNeighbours()
            }
            // Another tab: same.
            .onChange(of: isActiveRootTab) { _, active in
                soundOn = active && startsWithSound
                if !active { forgetNeighbours() }
            }
            // Scrolled down the page: silent, and back when you scroll up.
            .onScrollVisibilityChange(threshold: 0.4) { inEarshot = $0 }
            // Their track has been played and left: the card offers the next.
            .onChange(of: playback.currentId) { old, _ in
                guard let old else { return }
                for a in artists where lineup(a).first?.id == old { turns[a.id, default: 0] += 1 }
            }
            // The current artist was blocked, or it's a new day: back to the first card.
            .onChange(of: artists.map(\.id)) { _, ids in
                if let id = artistID(ofSlot: currentSlot), !ids.contains(id) { currentID = startSlot }
            }
            // The main player starting quiets the preview.
            .onChange(of: playback.isPlaying) { _, playing in
                if playing { soundOn = false }
            }
            .sheet(isPresented: $collab.showCollabSheet) {
                CollabRequestSheet(
                    viewModel: collab,
                    userId: collab.profileUserId ?? "",
                    username: collab.username,
                    currentUserId: dependencies.authManager.currentUserId ?? ""
                )
            }
            // Swiping between cards keeps the sound on (unmute once, then
            // browse); it resets only when you leave — above.
            // The settled-on card loads its video (and keeps it till it's gone).
            .onChange(of: currentID, initial: true) { _, id in
                if let id = id ?? startSlot { loadedVideos.insert(id) }
            }
            // Then the next ones, so they're moving as soon as you land on them.
            .onChange(of: settledSlot, initial: true) { _, slot in
                if let slot { loadNeighbours(of: slot) }
            }
        }
    }

    private func card(_ a: ExploreArtistItem, slot: String, rank: Int) -> some View {
        let profile = profiles[a.id]
        let banner = FeatureFlags.profileBanners
            ? profile?.bannerImageUrl.flatMap { URL(string: $0) } : nil
        let roles = (profile?.tags ?? a.tags).prefix(3).joined(separator: " · ")
        let lineup = lineup(a)
        // What a tap plays; a video also runs behind the card that's
        // showing (so it plays what you're watching).
        let pick = lineup.first
        let video = pick?.hasVisual == true ? pick : nil
        let isCurrent = slot == currentSlot
        let inPlayer = video.map(playback.isActive) ?? false
        // Loaded while it's current, next to it, or has been current and
        // stayed on screen; PLAYING only while it's current and the carousel
        // is still — a swipe pauses it on its frame, leaving the screen
        // resets it.
        let videoLoaded = video != nil && loadedVideos.contains(slot) && onScreen && isActiveRootTab && !inPlayer
        // The collab composer over it: the video waits.
        let previewing = videoLoaded && isCurrent && !swiping && !collab.showCollabSheet
        // Nothing moving to tap on (or it's in the player): show the glyph.
        let showsGlyph = video == nil || inPlayer || !(autoplays || soundOn)
        return ZStack(alignment: .bottomLeading) {
            // The backdrop: a video's own first frame (never its cover);
            // else their banner, else the track's cover blown up
            // and softened, else their photo the same way.
            Group {
                if let url = video?.audioURL {
                    VideoFirstFrame(url: url) { Color.vSurface2 }
                } else if let banner {
                    KFImage(banner)
                        .placeholder { Color.vSurface2 }
                        .downsampled(to: cardWidth)
                        .resizable()
                        .scaledToFill()
                } else if let cover = pick?.coverURL {
                    KFImage(cover)
                        .placeholder { Color.vSurface2 }
                        .downsampled(to: cardWidth / 2)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 18)
                        .scaleEffect(1.2)
                } else if let avatar = a.avatarURL {
                    KFImage(avatar)
                        .placeholder { Color.vSurface2 }
                        .downsampled(to: cardWidth / 2)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 18)
                        .scaleEffect(1.2)
                } else {
                    LinearGradient(colors: [Color.vSurface2, Color.vSurface], startPoint: .top, endPoint: .bottom)
                }
            }
            .frame(width: cardWidth, height: cardHeight)
            .clipped()
            // The video over its first frame (fades in when its own first
            // frame is up). Paused mid-swipe; reset once off screen.
            .overlay {
                if let video, let url = video.audioURL {
                    // Autoplay off: only once the speaker's been tapped.
                    AutoplayPreview(url: url, hasVideo: true, active: videoLoaded && (autoplays || soundOn),
                                    sound: previewing && soundOn && inEarshot, playing: previewing,
                                    onReady: { _ in readyVideos.insert(slot) })
                        .frame(width: cardWidth, height: cardHeight)
                        .clipped()
                        // The next track is a new video.
                        .id(url)
                }
            }
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.3),
                                       .init(color: .black.opacity(0.75), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }

            VStack(alignment: .leading, spacing: 0) {
                Button { onProfile(a.id) } label: {
                    Text("@\(a.username)")
                        .font(.appTitleXL)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .contentShape(.rect)
                }
                .buttonStyle(CardPress())
                .accessibilityLabel("Open @\(a.username)'s profile")
                if !roles.isEmpty {
                    Text(roles)
                        .font(.appSubheadlineMedium)
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .padding(.top, 2)
                }
                Text("\(a.followersCount.compactCount) followers · \(a.monthlyListeners.compactCount) monthly listeners")
                    .font(.appFootnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.top, 4)
                if a.id.lowercased() != dependencies.authManager.currentUserId?.lowercased() {
                    actions(a, profile: profile)
                        .padding(.top, 16)
                }
            }
            .padding(20)
        }
        // Between the top of the card and their name.
        .overlay(alignment: .top) {
            if let pick {
                playSpot(pick, lineup, showsGlyph: showsGlyph)
                    // The walkthrough lights this (the card on screen's).
                    .background { if isCurrent { Color.clear.tourAnchor(.play) } }
                    .padding(.top, cardHeight * 0.13)
            }
        }
        .overlay(alignment: .topTrailing) {
            if previewing { speaker.padding(12) }
        }
        .animation(.easeOut(duration: 0.2), value: previewing)
        .clipShape(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous))
        // The whole card plays; nothing to play, it's their profile.
        .onTapGesture {
            if let pick { play(pick, lineup) } else { onProfile(a.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("@\(a.username)")
    }

    /// Plays their track in the full player, their others following (swipe up
    /// for the next); already playing, just pauses.
    private func play(_ pick: HomeTrack, _ lineup: [HomeTrack]) {
        let starting = !playback.showsPause(pick)
        playback.toggle(pick, lineup)
        if starting { playerController.pendingExpand = true }
    }

    /// Play / Pause over the art. Not drawn while their video's running (the
    /// card itself is the button), but always there for VoiceOver.
    private func playSpot(_ pick: HomeTrack, _ lineup: [HomeTrack], showsGlyph: Bool) -> some View {
        let showsPause = playback.showsPause(pick)
        return Button { play(pick, lineup) } label: {
            LucideIcon(showsPause ? .pauseFill : .playFill, .lg)
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(.black.opacity(0.45), in: Circle())
                .opacity(showsGlyph ? 1 : 0)
                .contentShape(Circle())
        }
        .buttonStyle(CardPress())
        .accessibilityLabel("\(showsPause ? "Pause" : "Play") \(pick.title)")
    }

    /// Follow + Collab, the profile's pair, half the card's width each. Fixed
    /// colours: they sit on the artwork, which looks the same in both themes.
    private func actions(_ a: ExploreArtistItem, profile: ApiUserProfile?) -> some View {
        let following = social.isFollowing(a.id, fallback: profile?.isFollowing ?? a.isFollowing)
        let status = social.collabStatus(a.id, fallback: profile?.collaboratorStatus)
        return HStack(spacing: 8) {
            Button {
                Haptics.impact(.soft)
                Task { await social.toggleFollow(userId: a.id, currentlyFollowing: following) }
            } label: {
                followPill(following: following)
            }
            .buttonStyle(CardPress())
            .animation(.easeInOut(duration: 0.22), value: following)
            Button {
                if status == "none" {
                    collab.social = social
                    collab.startCollab(userId: a.id, username: a.username, avatarURL: a.avatarURL)
                } else {
                    openThread(a, profile: profile)
                }
            } label: {
                collabPill(status)
            }
            .buttonStyle(CardPress())
        }
    }

    /// White to follow, grey once you do.
    private func followPill(following: Bool) -> some View {
        pill(following ? .userCheck : .userPlus, following ? "Following" : "Follow",
             ink: following ? .white : .black, fill: following ? Self.greyFill : .white)
    }

    @ViewBuilder
    private func collabPill(_ status: String) -> some View {
        switch status {
        case "accepted": pill(.messageCircle, "Message")
        case "pending": pill(.clock, "Pending")
        default: pill(.send, "Collab")
        }
    }

    /// Solid, not see-through: the 18%-white look as an opaque grey, so the
    /// video doesn't show through it.
    private static let greyFill = Color(white: 0.22)

    private func pill(_ icon: LucideIcon.Name, _ title: String, ink: Color = .white,
                      fill: Color = greyFill) -> some View {
        HStack(spacing: 8) {
            LucideIcon(icon, .md)
            // Shrinks rather than outgrow its half with bigger text.
            Text(title).font(.appSubheadlineSemibold).lineLimit(1).minimumScaleFactor(0.7)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .background(fill, in: Capsule())
    }

    /// A request is out, or you're collaborators: the pair's thread.
    private func openThread(_ a: ExploreArtistItem, profile: ApiUserProfile?) {
        guard let convoId = social.collabConvoId(a.id, fallback: profile?.collabConvoId) else {
            router.navigateToMessages()
            return
        }
        router.navigateToConversation(ActiveConversation(
            convoId: convoId, otherUserId: a.id, username: a.username, avatarURL: a.avatarURL?.absoluteString
        ))
    }

    private var startsWithSound: Bool {
        PreviewSound.startsOn(autoplays: autoplays, mainPlayer: dependencies.mediaPlayer)
    }

    /// Sound on / off — swaps instantly (both glyphs drawn, no symbol
    /// effect), the same as the profile grid's speaker.
    private var speaker: some View {
        Button {
            if !soundOn, playback.isPlaying {
                dependencies.mediaPlayer.togglePlayPause()
            }
            soundOn.toggle()
            PreviewSound.muted = !soundOn
        } label: {
            ZStack {
                Image(systemName: "speaker.slash.fill").opacity(soundOn ? 0 : 1)
                Image(systemName: "speaker.wave.2.fill").opacity(soundOn ? 1 : 0)
            }
            .symbolEffectsRemoved()
            .animation(nil, value: soundOn)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 36, height: 36)
            .background(.black.opacity(0.45), in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(ExploreInstantButtonStyle())
        .transition(.opacity)
        .accessibilityLabel(soundOn ? "Mute preview" : "Play preview with sound")
    }

    private func loadProfile(_ id: String) async {
        guard profiles[id] == nil else { return }
        if let p = try? await dependencies.supabaseService.getUserProfile(userId: id) { profiles[id] = p }
    }

    /// Their public, playable tracks in the order the card plays them: the
    /// videos (all of them, when there are none) from a random starting
    /// point, then the rest.
    private func lineup(_ artist: ExploreArtistItem) -> [HomeTrack] {
        guard let p = profiles[artist.id] else { return [] }
        let storage = StorageService()
        let all = p.tracks
            .filter { ($0.visibility == nil || $0.visibility == "public") && $0.audioUrl != nil }
            .sorted { ($0.createdAt ?? "") > ($1.createdAt ?? "") }
            .map { t in
                HomeTrack(
                    id: t.id, title: t.title, artist: artist.username,
                    coverURL: storage.resolveTrackUrl(t.coverUrl).flatMap { URL(string: $0) },
                    audioURL: storage.trackMediaURL(t.audioUrl),
                    streams: t.streams, durationMs: nil,
                    artistId: artist.id, artistAvatarURL: artist.avatarURL,
                    hasVisual: t.hasVisual ?? false, createdAt: t.createdAt
                )
            }
        let videos = all.filter(\.hasVisual)
        let lead = videos.isEmpty ? all : videos
        guard !lead.isEmpty else { return [] }
        // The same all through one load, however often the card redraws.
        var hasher = Hasher()
        hasher.combine(round)
        hasher.combine(artist.id)
        let start = (Int(hasher.finalize().magnitude % UInt(lead.count)) + turns[artist.id, default: 0]) % lead.count
        return Array(lead[start...] + lead[..<start]) + (videos.isEmpty ? [] : all.filter { !$0.hasVisual })
    }
}

// MARK: - Nearby artists

/// Artists near you, nearest first, each with how far away they are (your
/// km / mi setting). No city of yours on file: artists around the world
/// (their city only) and a way to add yours.
struct ExploreNearbyRail: View {
    let located: [LocatedArtist]
    let myId: String?
    let myLocation: String?
    let onProfile: (String) -> Void
    let onSettings: () -> Void

    @AppStorage(SettingsKeys.distanceUnit) private var distanceUnit: DistanceUnit = .deviceDefault

    private var viewer: GeoPlace? { Geo.resolve(myLocation) }

    private var rows: [(LocatedArtist, Double?)] {
        let me = myId?.lowercased()
        let anchor = viewer?.coords
        return located
            .filter { $0.artist.id.lowercased() != me }
            .map { row in (row, anchor.map { a in Geo.distanceKm(a, row.place.coords) }) }
            .sorted { ($0.1 ?? .infinity) < ($1.1 ?? .infinity) }
            .prefix(15)
            .map { $0 }
    }

    var body: some View {
        let rows = rows
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(viewer != nil ? "Collaborators near you" : "Collaborators around the world")
                            .font(.appFont.sectionTitle)
                            .foregroundStyle(Color.vText)
                            .accessibilityAddTraits(.isHeader)
                        Text(viewer != nil
                             ? "Artists close enough to meet up and make something."
                             : "Add your city to see who's close enough to meet up.")
                            .font(.appFootnote)
                            .foregroundStyle(Color.vText3)
                    }
                    Spacer()
                    if viewer == nil {
                        PillLinkButton(title: "Add your city", action: onSettings)
                    }
                }
                .padding(.horizontal, ViewConst.screenPaddings)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(rows, id: \.0.id) { row in card(row.0, distance: row.1) }
                    }
                    .padding(.horizontal, ViewConst.screenPaddings)
                }
                .scrollIndicators(.hidden)
                .excludesTabSwipe()
            }
        }
    }

    private func card(_ a: LocatedArtist, distance: Double?) -> some View {
        Button { onProfile(a.artist.id) } label: {
            VStack(spacing: 0) {
                // No photo: a darker circle than the card, so it doesn't vanish.
                AvatarView(url: a.artist.avatarURL, name: a.artist.username, size: 76, fill: Color.vSurface2)
                    .overlay(alignment: .bottom) {
                        if let distance {
                            Text(Geo.formatDistance(distance, unit: distanceUnit))
                                .font(.appCaption2Semibold)
                                .foregroundStyle(Color.vOnInverse)
                                .monospacedDigit()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.vInverse, in: Capsule())
                                .offset(y: 8)
                        }
                    }
                Text("@\(a.artist.username)")
                    .font(.appSubheadlineSemibold)
                    .foregroundStyle(Color.vText)
                    .lineLimit(1)
                    .padding(.top, 16)
                Text(a.artist.tags.first ?? " ")
                    .font(.appCaption)
                    .foregroundStyle(Color.vText2)
                    .lineLimit(1)
                    .padding(.top, 1)
                HStack(spacing: 3) {
                    LucideIcon(.mapPin, size: 10)
                    Text(a.place.name.split(separator: ",").first.map(String.init) ?? a.place.name)
                        .lineLimit(1)
                }
                .font(.appCaption2)
                .foregroundStyle(Color.vText3)
                .padding(.top, 4)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 14)
            .frame(width: 128)
            .background(Color.vCardSolid, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        }
        .buttonStyle(CardPress())
        .accessibilityLabel("@\(a.artist.username), \(distance.map { Geo.formatDistance($0, unit: distanceUnit) + " away" } ?? a.place.name)")
    }
}

// MARK: - Top tracks

/// Today's chart: No. 1 as a wide feature card on its own blurred cover,
/// then #2–#13 in swipeable columns of four ranked rows (the next column
/// peeking in). "Show all" opens the whole chart.
struct ExploreTopTracks: View {
    let tracks: [HomeTrack]
    let loaded: Bool
    let playback: HomePlayback
    let onShowAll: () -> Void

    private var pad: CGFloat { ViewConst.screenPaddings }
    private static let rowsPerColumn = 4
    /// The column the chart has settled on — only its rows show their rank
    /// (the peeking next column's numbers stay hidden until you swipe to it).
    @State private var currentColumn: Int?
    private var columnWidth: CGFloat { UIScreen.size.width - pad * 2 - 36 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("What your community is playing")
                        .font(.appFont.sectionTitle)
                        .foregroundStyle(Color.vText)
                        .accessibilityAddTraits(.isHeader)
                    Text("The work artists on Volspire love most right now.")
                        .font(.appFootnote)
                        .foregroundStyle(Color.vText3)
                }
                Spacer()
                if tracks.count > 1 {
                    PillLinkButton(title: "Show all", action: onShowAll)
                }
            }
            .padding(.horizontal, pad)

            if !loaded && tracks.isEmpty {
                RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous)
                    .fill(Color.vSkeleton)
                    .frame(height: 150)
                    .shimmering()
                    .padding(.horizontal, pad)
            } else if let first = tracks.first {
                numberOne(first)
                    .padding(.horizontal, pad)
                let rest = Array(tracks.dropFirst().prefix(12))
                if !rest.isEmpty {
                    let columns = stride(from: 0, to: rest.count, by: Self.rowsPerColumn).map {
                        Array(rest[$0 ..< min($0 + Self.rowsPerColumn, rest.count)])
                    }
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 16) {
                            ForEach(Array(columns.enumerated()), id: \.offset) { c, column in
                                VStack(spacing: 0) {
                                    ForEach(Array(column.enumerated()), id: \.element.id) { r, t in
                                        chartRow(t, rank: 2 + c * Self.rowsPerColumn + r,
                                                 divider: r < column.count - 1,
                                                 showsRank: c == (currentColumn ?? 0))
                                    }
                                }
                                .frame(width: columnWidth, alignment: .top)
                                .id(c)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(.viewAligned)
                    .scrollPosition(id: $currentColumn)
                    .contentMargins(.leading, pad, for: .scrollContent)
                    // Room after the last column so it settles at the same
                    // spot as the others (it stopped short against the end,
                    // leaving the previous column peeking in on the left).
                    .contentMargins(.trailing, UIScreen.size.width - pad - columnWidth, for: .scrollContent)
                    .excludesTabSwipe()
                }
            } else {
                Text("Your community hasn't played anything yet today.")
                    .font(.appSubheadline)
                    .foregroundStyle(Color.vText3)
                    .padding(.horizontal, pad)
            }
        }
    }

    /// No. 1: its cover square on the left over a blurred copy of itself.
    private func numberOne(_ t: HomeTrack) -> some View {
        let showsPause = playback.showsPause(t)
        return Button { playback.toggle(t, tracks) } label: {
            HStack(spacing: 16) {
                ArtworkView(t.coverURL.map { .webImage($0) } ?? .album, cornerRadius: Radius.card, side: 112)
                    .frame(width: 112, height: 112)
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
                VStack(alignment: .leading, spacing: 4) {
                    // The old "Top today" tag's red: a hot tag, not an error.
                    HStack(spacing: 4) {
                        LucideIcon(.flame, .md)
                        Text("#1 in your community")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .font(.appCaptionBold)
                    .foregroundStyle(Color.vError)
                    // One line: it runs into the empty 32pt before the play
                    // button, so the flame moves nothing else.
                    .padding(.trailing, -32)
                    Text(t.title)
                        .font(.appTitle3Bold)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .padding(.top, 4)
                    Text("@\(t.artist)")
                        .font(.appFootnoteMedium)
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                    if let plays = t.streams {
                        Text("\(plays.compactCount) plays")
                            .font(.appCaption)
                            .foregroundStyle(.white.opacity(0.65))
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
                LucideIcon(showsPause ? .pauseFill : .playFill, .md)
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
                    .background(.white, in: Circle())
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    Color.vSurface2
                    if let cover = t.coverURL {
                        KFImage(cover)
                            .downsampled(to: 160)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: 26)
                            .scaleEffect(1.4)
                    }
                    Color.black.opacity(0.35)
                }
                .clipped()
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous))
        }
        .buttonStyle(CardPress())
        .accessibilityLabel("Number 1 in your community, \(t.title) by \(t.artist)")
    }

    private func chartRow(_ t: HomeTrack, rank: Int, divider: Bool, showsRank: Bool) -> some View {
        let active = playback.isActive(t)
        return Button { playback.toggle(t, tracks) } label: {
            HStack(spacing: 12) {
                // The rank leads in a fixed column so the numbers line up
                // down the chart — quiet (grey, semibold), and only on the
                // column you're looking at.
                Text("\(rank)")
                    .font(.geist(17, weight: .semibold))
                    .foregroundStyle(Color.vText3)
                    .monospacedDigit()
                    .frame(width: 28, alignment: .center)
                    .opacity(showsRank ? 1 : 0)
                    .animation(.easeOut(duration: 0.2), value: showsRank)
                ArtworkView(t.coverURL.map { .webImage($0) } ?? .album, cornerRadius: 8, side: 52)
                    .frame(width: 52, height: 52)
                    .playingCoverOverlay(active: active, playing: playback.showsPause(t), cornerRadius: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title)
                        .font(.appSubheadlineMedium)
                        .foregroundStyle(Color.vText)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text("@\(t.artist)").lineLimit(1)
                        if let plays = t.streams {
                            Text("·")
                            Text("\(plays.compactCount) plays").monospacedDigit().fixedSize()
                        }
                    }
                    .font(.appFootnote)
                    .foregroundStyle(Color.vText3)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) {
                if divider {
                    Rectangle().fill(Color.vDivider).frame(height: 1).padding(.leading, 104)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(CardPress())
        .accessibilityLabel("Number \(rank), \(t.title) by \(t.artist)")
    }
}

/// A button with no press feedback — the label just changes.
private struct ExploreInstantButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

// MARK: - Fresh tracks (the endless bottom)

/// Explore's last section, endless: tracks from all over Volspire, shuffled,
/// as the profile's grid — two tight columns of cards the shape of
/// their media, one playing its preview at a time (with sound, unless a track is playing). More
/// cards join as you near the end.
///
/// Reads its list itself (`FeedStore.freshTracks`, already in order), so a new
/// page redraws this section and not the rest of Explore.
struct ExploreFreshTracks: View {
    let playback: HomePlayback

    @Environment(FeedStore.self) private var feedStore
    @Environment(PlayerController.self) private var playerController
    @Environment(Dependencies.self) private var dependencies
    @Environment(\.isActiveRootTab) private var isActiveRootTab
    @State private var previews = PreviewCoordinator()
    @PreviewAutoplay private var autoplays

    var body: some View {
        let rows = feedStore.freshTracks
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Fresh from your community")
                    .font(.appFont.sectionTitle)
                    .foregroundStyle(Color.vText)
                    .accessibilityAddTraits(.isHeader)
                Text("New music from artists on Volspire.")
                    .font(.appFootnote)
                    .foregroundStyle(Color.vText3)
            }
            .padding(.horizontal, ViewConst.screenPaddings)

            if rows.isEmpty, feedStore.freshFailed {
                LoadErrorView(title: "Couldn't load new tracks") {
                    Task { await feedStore.reloadFresh() }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            } else if rows.isEmpty, !feedStore.freshLoaded {
                PreviewColumns(items: [VideoShapes.usual, 1, 1, VideoShapes.usual].enumerated().map { $0 },
                               id: { "\($0.offset)" }, shape: \.element) { _, item in
                    PreviewCardSkeleton(shape: item.element)
                }
                .shimmering()
                .padding(.horizontal, PreviewGrid.gutter)
            } else {
                PreviewColumns(items: rows, id: \.id, shape: \.shape, cover: \.coverURL,
                               more: feedStore.freshHasMore, coordinator: previews) { i, t in
                    ExploreFreshCard(track: t, queue: rows, playback: playback, coordinator: previews)
                        // Nearing the end: the next page.
                        .onAppear {
                            guard i >= rows.count - 12 else { return }
                            Task { await feedStore.loadMoreFresh() }
                        }
                }
                .padding(.horizontal, PreviewGrid.gutter)
                if !feedStore.freshHasMore {
                    Text("You're all caught up.")
                        .font(.appFootnote)
                        .foregroundStyle(Color.vText3)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
            }
        }
        // Room for the grid's last cards to get their turns too (the page
        // already clears the chrome + 24).
        .padding(.bottom, PreviewCoordinator.endRoom(bottomInset: playerController.contentBottomInset + 24))
        .task { await feedStore.loadFreshIfNeeded() }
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
        .onChange(of: playback.isPlaying) { _, playing in
            if playing { previews.mainPlayerStarted() }
        }
    }

}

/// One fresh track: its cover, the shape of its media (or its preview when
/// it's the one playing, with a speaker), with its title and artist
/// underneath. Tap opens it
/// in the main player.
private struct ExploreFreshCard: View {
    let track: HomeTrack
    let queue: [HomeTrack]
    let playback: HomePlayback
    let coordinator: PreviewCoordinator

    @Environment(Dependencies.self) private var dependencies
    @Environment(PlayerController.self) private var playerController
    @Environment(\.isActiveRootTab) private var isActiveRootTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var onScreen = false
    @PreviewAutoplay private var autoplays

    private var active: Bool { playback.isActive(track) }
    private var previewing: Bool {
        coordinator.activeId == track.id && onScreen && isActiveRootTab && !active
    }
    private var sound: Bool { previewing && coordinator.soundOn }
    private var showsVideo: Bool {
        previewing && track.hasVisual && (autoplays || sound)
    }
    /// Loading ahead of its turn (muted audio has nothing to load for).
    private var waiting: Bool {
        !previewing && coordinator.upNext.contains(track.id) && onScreen && isActiveRootTab && !active
            && autoplays && (track.hasVisual || coordinator.soundOn)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PreviewGrid.captionGap) {
            coverArea
            PreviewCardCaption(title: track.title, artist: track.artist, plays: track.streams ?? 0)
        }
        .contentShape(.rect)
        .onAppear {
            onScreen = true
            reportSpot()
        }
        .onChange(of: active) { _, _ in reportSpot() }
        .onDisappear {
            onScreen = false
            reportSpot()
        }
        .onTapGesture(perform: open)
        .offlineAvailability(track.audioURL)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(track.title) by \(track.artist)")
        .accessibilityHint("Opens in the player")
        .accessibilityAddTraits(.isButton)
        .overlay(alignment: .topTrailing) {
            speaker
                .animation(.easeOut(duration: 0.2), value: previewing)
        }
    }

    private func reportSpot() {
        coordinator.report(track.id, available: onScreen && !active)
    }

    private func open() {
        if !active {
            playback.toggle(track, queue)
        }
        playerController.pendingExpand = true
    }

    private var coverArea: some View {
        Color.clear
            .frame(height: PreviewGrid.coverHeight(track.shape))
            .overlay {
                cover
                    // Audio: a slow push-in while it's the one playing. Scoped
                    // to the scale, or a cover still fading in takes 14s too.
                    .animation(previewing ? .easeInOut(duration: 14) : .easeOut(duration: 0.4)) {
                        $0.scaleEffect(previewing && autoplays && !track.hasVisual && !reduceMotion ? 1.1 : 1)
                    }
            }
            .overlay {
                if let url = track.audioURL {
                    AutoplayPreview(url: url, hasVideo: track.hasVisual, active: showsVideo || sound,
                                    sound: sound || (waiting && coordinator.soundOn), waiting: waiting,
                                    onReady: { coordinator.ready(track.id, length: $0) })
                }
            }
            .playingCoverOverlay(active: active, playing: playback.showsPause(track), cornerRadius: 0)
            .clipShape(RoundedRectangle(cornerRadius: PreviewGrid.cornerRadius, style: .continuous))
    }

    /// The cover, filling the card.
    private var cover: some View {
        PreviewGridCover(url: track.coverURL, shape: track.shape)
    }

    /// The preview's sound: off → on pauses the main player first.
    @ViewBuilder
    private var speaker: some View {
        if previewing {
            let on = sound
            Button {
                coordinator.setSound(!on, mainPlayer: dependencies.mediaPlayer)
            } label: {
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
            .buttonStyle(ExploreInstantButtonStyle())
            .transition(.opacity)
            .accessibilityLabel(on ? "Mute preview" : "Play preview with sound")
        }
    }

}

// MARK: - Preview-grid cover

/// A preview-grid card's cover (PreviewGrid: Explore's "Fresh from your
/// community", the profile's Selected work): fills the card, decoded once at
/// its size.
struct PreviewGridCover: View {
    let url: URL?
    /// The card's media's width ÷ height.
    let shape: CGFloat

    /// What a cover's decoded at (its longest side): big enough to fill its
    /// card both ways, also when it's as wide as the media cropped to fit.
    static func side(_ shape: CGFloat) -> CGFloat {
        PreviewGrid.coverHeight(shape) * max(1, shape)
    }

    var body: some View {
        if let url {
            fill(url, decode: Self.side(shape))
        } else {
            ZStack {
                Color(.palette.artworkBackground)
                LucideIcon(.radio, size: 56)
                    .foregroundStyle(Color.iconSecondary)
            }
        }
    }

    private func fill(_ url: URL, decode side: CGFloat) -> some View {
        KFImage(url)
            .placeholder { Color.vSkeleton }
            // Cached covers draw on the first frame (no fade-in on every
            // scroll-back); only a real download fades.
            .loadDiskFileSynchronously()
            .downsampled(to: side)
            .resizable()
            .scaledToFill()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
    }
}

/// A preview card still on its way: its cover's place, and its words'.
struct PreviewCardSkeleton: View {
    let shape: CGFloat

    var body: some View {
        VStack(spacing: PreviewGrid.captionGap) {
            RoundedRectangle(cornerRadius: PreviewGrid.cornerRadius, style: .continuous)
                .fill(Color.vSkeleton)
                .frame(height: PreviewGrid.coverHeight(shape))
            PreviewCardCaption(title: " ", artist: " ", plays: 0)
                .hidden()
        }
    }
}

/// A preview card's words, under its cover: the title, then the artist (left
/// out on their own page) and the play count. One line each, so every card is
/// the same height (the grid's layout and its turns, PreviewPlan, rely on it).
struct PreviewCardCaption: View {
    let title: String
    var artist: String?
    let plays: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.appSubheadlineSemibold)
                .foregroundStyle(Color.vText)
                .lineLimit(1)
            HStack(spacing: 8) {
                if let artist {
                    Text(artist).lineLimit(1)
                }
                HStack(spacing: 3) {
                    LucideIcon(.playFill, size: 10)
                    Text(plays.compactCount).monospacedDigit()
                }
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(plays) plays")
            }
            .font(.appCaptionCompact)
            .foregroundStyle(Color.vText2)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
