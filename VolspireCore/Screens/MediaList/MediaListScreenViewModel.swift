//
//  MediaListScreenViewModel.swift
//  Volspire
//
//

import Combine
import DesignSystem
import MediaLibrary
import Observation
import Player
import Services
import SharedUtilities
import SwiftUI

@Observable @MainActor
class MediaListScreenViewModel {
    /// Settable so a page can fill in after its first frame (the playlist
    /// page renders its layout immediately, then its tracks land here).
    private(set) var items: [Media]
    private(set) var listMeta: MediaList.Meta?
    var playerState: MediaPlayerState = .paused(media: .none)
    var cancellables = Set<AnyCancellable>()

    /// "Go to artist" metadata lookups only — saved state lives in LibraryStore.
    private let supabaseService = SupabaseService()

    weak var player: MediaPlayer? {
        didSet {
            observeMediaPlayerState()
        }
    }

    /// Cover-derived palette for the hero mesh (empty → neutral fallback).
    var heroColors: [Color] = []

    /// The cover used for the hero + palette: explicit list cover, else first track's.
    var artwork: URL? { listMeta?.artwork ?? items.first?.meta.artwork }

    init(items: [Media], listMeta: MediaList.Meta?) {
        self.items = items
        self.listMeta = listMeta
    }

    func update(items: [Media], listMeta: MediaList.Meta?) {
        self.items = items
        self.listMeta = listMeta
    }

    /// Extracts the cover's dominant palette for the hero mesh. Runs on the VM's
    /// MainActor so the result lands on-main (a View's async `@State` write can
    /// resume off-main and get dropped). Retries briefly while the artwork view
    /// warms Kingfisher's cache — important for a just-uploaded cover.
    func loadHeroColors() async {
        guard let url = artwork else { return }
        for _ in 0 ..< 5 {
            if let colors = await url.image?
                .dominantColorFrequencies(with: .fair)?
                .map({ Color(uiColor: $0.color) }), !colors.isEmpty {
                withAnimation(.easeInOut(duration: 0.6)) { heroColors = colors }
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    // Playback goes through the shared queue-and-play helper, which registers
    // `items` in MediaState first (nothing else guarantees they're registered —
    // e.g. the Home "See all", where a track is only added on a direct tap).

    func onSelect(media: MediaID) {
        guard let player else { return }
        Task { await player.play(media, queue: items) }
    }

    /// The tracks that can start now — all of them online; offline, the ones
    /// on this device. Play / Shuffle start from these, so a list that has
    /// any song on the device plays (the rest are skipped).
    private var playableNow: [Media] {
        guard let player else { return [] }
        return items.filter { $0.meta.audioURL.map(player.canPlayNow) ?? false }
    }

    func onPlay() {
        // None playable (offline): the first track, so the player says why.
        guard let player, let item = playableNow.first ?? items.first else { return }
        Task { await player.play(item.id, queue: items) }
    }

    func onShuffle() {
        guard let player, !items.isEmpty else { return }
        // Random starting track + player-level shuffle: the queue keeps its real
        // order underneath, so toggling shuffle off in the player restores it.
        guard let start = (playableNow.isEmpty ? items : playableNow).map(\.id).randomElement() else { return }
        player.setShuffle(true)
        Task { await player.play(start, queue: items) }
    }

    // MARK: - Track 3-dot actions

    /// Resolves a track's artist user id (for "Go to artist") via track metadata.
    func artistUserId(for trackId: String) async -> String? {
        do {
            return try await supabaseService.getTrackMetadata(trackId: trackId).artist?.userId
        } catch {
            debugLog("[MediaListVM] artistUserId: \(error)")
            return nil
        }
    }
}

extension MediaListScreenViewModel: PlayerStateObserving {}
