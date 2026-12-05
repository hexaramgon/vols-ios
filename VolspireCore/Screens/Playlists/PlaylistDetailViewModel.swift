//
//  PlaylistDetailViewModel.swift
//  Volspire
//
//  Loads a single playlist (`get_playlist`), plays its tracks through the shared
//  media player, and manages tracks/deletion for the owner.
//

import Foundation
import MediaLibrary
import Observation
import Services
import SharedUtilities

@Observable @MainActor
final class PlaylistDetailViewModel {

    var detail: ApiPlaylistDetail?
    var state: LoadState = .loading
    /// The last load failed for lack of a connection (not a refusal — a
    /// deleted or now-private playlist must not open from its saved copy).
    var failedOffline = false

    /// Edit sheet state (name, description, and an optionally picked new cover).
    var showEdit = false
    var editTitle = ""
    var editDescription = ""
    var pickedCoverData: Data?
    var isSaving = false
    /// Shown in the edit screen's bottom bar when a save fails.
    var editError: String?
    /// Save stays off until the name, description, or cover changed.
    var hasEditChanges: Bool {
        pickedCoverData != nil
            || editTitle.trimmingCharacters(in: .whitespacesAndNewlines) != (detail?.title ?? "")
            || editDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            != (detail?.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    let playlistId: String
    var currentUserId: String?
    weak var mediaState: MediaState?
    /// The shared library store (assigned by the screen's `.task`) — playlist
    /// mutations route through it so the Library rail/pickers stay in sync.
    weak var library: LibraryStore?

    private let service: SupabaseService
    private let storage: StorageService

    init(playlistId: String, service: SupabaseService = SupabaseService(), storage: StorageService = StorageService()) {
        self.playlistId = playlistId
        self.service = service
        self.storage = storage
    }

    var tracks: [ApiPlaylistTrack] { detail?.tracks ?? [] }

    /// Playlist tracks as playable media for the reused `MediaCollectionScreen`.
    var mediaItems: [Media] { tracks.map { media(for: $0) } }
    var isOwner: Bool {
        // `currentUserId` is an uppercase uuidString; the DB returns lowercase —
        // compare case-insensitively (same gotcha as NowPlayingCommentsModel.isOwn).
        guard let owner = detail?.ownerId, let me = currentUserId else { return false }
        return owner.caseInsensitiveCompare(me) == .orderedSame
    }

    func load() async {
        do {
            let detail = try await service.getPlaylist(playlistId: playlistId)
            self.detail = detail
            failedOffline = false
            for track in detail.tracks ?? [] { await mediaState?.addTrack(media(for: track)) }
            state = .loaded
        } catch {
            debugLog("[PlaylistDetailVM] load: \(error)")
            if case SupabaseError.network = error { failedOffline = true } else { failedOffline = false }
            state.fail(error, ifEmpty: detail == nil)
        }
    }

    /// Removes a track from this playlist (via the shared store, which patches
    /// the rail count), then reloads so this list reflects it.
    func removeTrack(trackId: String) async {
        guard let library else { return }
        if await library.removeTrack(fromPlaylist: playlistId, trackId: trackId) {
            ToastCenter.shared.show("Removed from playlist")
            await load()
        } else {
            ToastCenter.shared.show("Couldn't remove the track. Try again.", style: .error)
        }
    }

    /// Opens the edit sheet seeded with the playlist's current title and description.
    func startEditing() {
        editTitle = detail?.title ?? ""
        editDescription = detail?.description ?? ""
        pickedCoverData = nil
        showEdit = true
    }

    /// Uploads a newly picked cover (if any), persists title/description/cover via
    /// `update_playlist`, then reloads the detail.
    func saveEdit() async {
        let title = editTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !isSaving else { return }
        isSaving = true
        editError = nil
        do {
            var coverUrl: String?
            if let data = pickedCoverData, let me = currentUserId {
                coverUrl = try await service.uploadPlaylistCover(playlistId: playlistId, userId: me, imageData: data)
            }
            try await service.updatePlaylist(
                playlistId: playlistId,
                title: title,
                description: editDescription.trimmingCharacters(in: .whitespacesAndNewlines),
                coverUrl: coverUrl
            )
            pickedCoverData = nil
            showEdit = false
            await load()
            // Title/cover changed — refresh the shared list so the Library
            // rail and pickers show the new meta.
            await library?.playlistEdited()
        } catch {
            debugLog("[PlaylistDetailVM] saveEdit: \(error)")
            editError = "Couldn't save your changes. Please try again."
        }
        isSaving = false
    }

    func cover(_ path: String?) -> URL? {
        storage.resolveTrackUrl(path).flatMap { URL(string: $0) }
    }

    private func media(for track: ApiPlaylistTrack) -> Media {
        Media(
            id: MediaID(track.trackId),
            meta: MediaMeta(
                artwork: cover(track.coverUrl),
                title: track.title,
                artist: track.artistUsername,
                audioURL: storage.trackMediaURL(track.audioUrl)
            )
        )
    }
}
