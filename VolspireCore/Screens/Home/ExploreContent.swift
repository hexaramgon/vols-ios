//
//  ExploreContent.swift
//  Volspire
//
//  The collab-first Explore page: Spotlight, Find your niche, Collab listings,
//  Nearby artists, Top tracks, then the endless Fresh grid (the sections are
//  in ExploreFeature.swift).
//
//  Its own view so the lists it works out (who's spotlit, the niche pool) are
//  only worked out again when the feed, the artists or your city change. What's
//  playing reaches the sections through `WithPlayback` instead of this body:
//  a play / pause redraws the sections that show it and nothing else.
//

import DesignSystem
import MediaLibrary
import Player
import Services
import SwiftUI

struct ExploreContent: View {
    let viewModel: HomeScreenViewModel

    @Environment(Router.self) private var router
    @Environment(Dependencies.self) private var dependencies
    @Environment(SocialStore.self) private var socialStore
    @Environment(ListingsStore.self) private var listingsStore
    @Environment(FeedStore.self) private var feedStore
    @Environment(\.isActiveRootTab) private var isActiveRootTab
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 36) {
            if !feedStore.spotlightLoaded {
                RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous)
                    .fill(Color.vSkeleton)
                    .frame(height: min((UIScreen.size.width - 40) * 1.22, 480))
                    .shimmering()
                    .padding(.horizontal, 20)
            } else {
                let spotlit = feedStore.spotlight
                let round = feedStore.spotlightRound
                WithPlayback(viewModel: viewModel) { playback in
                    ExploreSpotlightHero(artists: spotlit, round: round, playback: playback,
                                         onProfile: { router.navigateToProfile(userId: $0) })
                }
                // Reloaded: starts over from its first card.
                .id(round)
            }
            // Spotlight (above), then: Find your niche · Collab listings ·
            // Collaborators near you · What your community is playing.
            // The taste slot machine, rebranded: find your niche, spinning
            // through tracks from collaborators near you.
            let niche = nichePool
            if !niche.isEmpty {
                WithPlayback(viewModel: viewModel) { playback in
                    DiscoverTasteSection(
                        pool: niche, playback: playback,
                        onMoreLikeThis: { anchor, ranked in
                            router.openMoreLikeThis(anchor, ranked, player: dependencies.mediaPlayer)
                        },
                        title: "Find your niche",
                        intro: "Spin through tracks from collaborators near you. Swipe right on what you're into and it learns your sound, and who you'd click with.",
                        meterLabel: "Your niche"
                    )
                }
            }
            exploreListings
            ExploreNearbyRail(located: feedStore.artistLocations,
                              myId: dependencies.authManager.currentUserId,
                              myLocation: socialStore.myProfile?.location,
                              onProfile: { router.navigateToProfile(userId: $0) },
                              // "Add your city": the edit form, on its Location field.
                              onSettings: { router.navigateToEditProfile(focusLocation: true) })
            let top = feedStore.popularTracks
            let topLoaded = feedStore.loadState == .loaded
            WithPlayback(viewModel: viewModel) { playback in
                ExploreTopTracks(tracks: top, loaded: topLoaded, playback: playback,
                                 onShowAll: { router.openPopular(top) })
            }
            // The endless bottom: the newest tracks, as the profile grid.
            WithPlayback(viewModel: viewModel) { playback in
                ExploreFreshTracks(playback: playback)
            }
        }
        .loadingCrossfade(feedStore.spotlightLoaded)
        .task { await feedStore.loadSpotlightIfNeeded() }
        // Back on Explore, or in the app, on a new day: that day's Spotlight.
        .onChange(of: isActiveRootTab) { _, active in
            if active { Task { await feedStore.updateSpotlightDay() } }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await feedStore.updateSpotlightDay() } }
        }
    }

    /// Find your niche's pool: tracks by collaborators within ~160 km of you
    /// (your profile's city), when there are enough to spin (6+); otherwise
    /// every playable track.
    private var nichePool: [HomeTrack] {
        let all = feedStore.discoverPool
        guard let me = Geo.resolve(socialStore.myProfile?.location) else { return all }
        let near = Set(feedStore.artistLocations
            .filter { Geo.distanceKm(me.coords, $0.place.coords) <= 160 }
            .map { $0.artist.id.lowercased() })
        let local = all.filter { $0.artistId.map { near.contains($0.lowercased()) } ?? false }
        return local.count >= 6 ? local : all
    }

    /// Explore: the three newest collab listings as the Board's cards;
    /// "Go to Board" switches to the Board tab. Hidden when there are none.
    @ViewBuilder
    private var exploreListings: some View {
        let rows = Array(listingsStore.listings.prefix(3))
        if !listingsStore.listingsLoaded {
            VStack(alignment: .leading, spacing: 12) {
                HomeSectionHeader(title: "Collab listings", subtitle: listingsBlurb)
                ListingPostCardSkeleton().padding(.horizontal, -8)
            }
            .padding(.horizontal, ViewConst.screenPaddings)
        } else if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HomeSectionHeader(title: "Collab listings", trailingTitle: "Go to Board", trailingIcon: .arrowRight,
                                  trailing: { NotificationCenter.default.post(name: .selectBoardTab, object: nil) },
                                  subtitle: listingsBlurb)
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, listing in
                        ListingPostCard(listing: listing, respondInSheet: true, horizontalInset: 8,
                                        showsDivider: i < rows.count - 1)
                    }
                }
                // Cards run wider than the page's text column.
                .padding(.horizontal, -8)
            }
            .padding(.horizontal, ViewConst.screenPaddings)
        }
    }

    private var listingsBlurb: String { "Open calls from artists looking for someone like you." }
}

/// Hands `content` the current playback state, so the views around it don't
/// have to read it.
private struct WithPlayback<Content: View>: View {
    let viewModel: HomeScreenViewModel
    @ViewBuilder let content: (HomePlayback) -> Content

    @Environment(PlayerController.self) private var playerController

    var body: some View {
        content(HomePlayback(player: playerController, viewModel: viewModel))
    }
}

extension HomePlayback {
    /// Starts the track (queueing its list), or toggles it if it's loaded.
    @MainActor
    init(player: PlayerController, viewModel: HomeScreenViewModel) {
        self.init(currentId: player.state.currentMediaID?.value, isPlaying: player.state.isPlaying) { track, queue in
            if track.id == player.state.currentMediaID?.value {
                player.onPlayPause()
            } else {
                Task { await viewModel.playTrack(track, in: queue) }
            }
        }
    }
}

// MARK: - Pages opened from Explore

extension Router {
    /// "More like this" as a playlist-style page: the landed track first,
    /// then every track, closest first.
    func openMoreLikeThis(_ anchor: HomeTrack, _ ranked: [HomeTrack], player: MediaPlayer) {
        let items = ([anchor] + ranked).map { t in
            Media(id: MediaID(t.id),
                  meta: MediaMeta(artwork: t.coverURL, title: t.title, artist: t.artist, artistId: t.artistId, audioURL: t.audioURL))
        }
        // Start the list now, from the landed track: it becomes the queue, so
        // Next plays the closest match (it used to only open the page, leaving
        // the spin's one-track queue — Next had nothing to go to). Already
        // playing, the landed track carries on without restarting.
        Task { await player.play(MediaID(anchor.id), queue: items) }
        navigateToMedia(
            items: items,
            listMeta: .init(artwork: nil, title: "More like \(anchor.title)",
                            subtitle: "Every track on Volspire, closest to this one first."),
            showSave: false,
            compactHeader: true
        )
    }

    /// Popular Today as a playlist-style page (@volspire header, play/shuffle).
    func openPopular(_ tracks: [HomeTrack]) {
        let items = tracks.map { t in
            Media(id: MediaID(t.id),
                  meta: MediaMeta(artwork: t.coverURL, title: t.title, artist: t.artist, artistId: t.artistId, audioURL: t.audioURL))
        }
        navigateToMedia(
            items: items,
            listMeta: .init(artwork: nil, title: "Popular Today", subtitle: "The most-played tracks on Volspire today."),
            showSave: false,
            compactHeader: true
        )
    }
}
