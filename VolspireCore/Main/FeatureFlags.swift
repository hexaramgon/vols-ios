//
//  FeatureFlags.swift
//  Volspire
//
//  Central feature flags, mirroring the web app's `FEATURES` (lib/feature-flags.ts).
//  Flip a flag here to toggle a gated feature app-wide.
//

import Foundation

enum FeatureFlags {
    /// Monetization: paid track tiers, buyer downloads, and marketplace selling.
    /// Off until monetization ships — mirrors the web's `FEATURES.marketplace`
    /// (gated there on `NEXT_PUBLIC_FEATURE_MARKETPLACE`). When off, the upload
    /// flow hides Buyer Downloads, drops paid tiers, and uses free-only copy.
    static let marketplace = false

    /// Design preview of the Marketplace browse tab and its Sell entry points
    /// while monetization is still off: on in DEBUG builds only, so the design
    /// can be seen and iterated on from Xcode; Release / TestFlight never show
    /// it. Paid upload tiers and checkout stay behind `marketplace`.
    /// Parked (2026-10-23): the design is built; flip back to the DEBUG-only
    /// `true` below to see it again.
    // #if DEBUG
    // static let marketplacePreview = true
    // #else
    static let marketplacePreview = false
    // #endif

    /// Whether the full Marketplace (beats, services, paid packs) + its Sell
    /// entries show (live, or the preview).
    static var marketplaceSurfaces: Bool { marketplace || marketplacePreview }

    /// Free sample packs — the first slice of the marketplace, live ahead of
    /// monetization: the Marketplace tab showing free packs only, the pack
    /// page with a free download, "Pack" in New post (no price field), and
    /// free packs in search. Beats, services, prices and paid packs stay
    /// behind `marketplace`.
    ///
    /// Hidden 2026-12-29 on all three apps (collab first), not removed: no
    /// packs on profiles, in search, in folders, or in the help answers.
    /// true = back.
    static let freePacks = false

    /// The Marketplace tab shows (full marketplace, or free packs only).
    static var marketplaceTab: Bool { marketplaceSurfaces || freePacks }

    /// Paid packs stay hidden: only free ones may show, if packs show at all
    /// (`marketplaceTab`).
    static var freePacksOnly: Bool { !marketplaceSurfaces }

    /// The NYC, in-person collab-first layout (2026-12-15). The tab bar is
    /// Board · Meetups · + · Messages · Profile:
    ///   • Board: the collab board (Explore's Listings) is the whole home.
    ///   • Meetups: curated NYC meetups (Supabase `get_meetups` & co.).
    ///   • Messages: a tab of its own; each chat opens the Workspace
    ///     folder(s) you share with that person from its header.
    ///   • +: Collab post or Meetup (apply to host).
    /// Explore's Collab / My Network / Marketplace tabs, Library and the
    /// Workspace tab are hidden, not deleted: false = the old layout.
    static let collabFirst = true

    /// Test (2026-12-31): the Messages tab's title is a dropdown that switches
    /// the page to Workspace and back (InboxTab); the choice lasts until the
    /// app is closed. false = plain Messages.
    static let messagesWorkspaceMenu = true

    /// The full player's Add to playlist + Save (bookmark) column and its
    /// Queue button (2026-12-16: hidden, not removed). Hidden, they keep their
    /// slots — invisible and untappable — so nothing else in the player moves.
    static let playerLibraryActions = false

    /// The expanded player is swipe-only (2026-12-17): it always opens in
    /// full-screen mode (controls tucked away, swipe up / down for the next /
    /// previous track, swipe left for comments, pull down from the top to
    /// close), the control panel can't be brought back, and a tap on the
    /// stage plays / pauses. Shuffle and repeat are hidden (their slots kept);
    /// the artist line opens the credits sheet (the facepile became Comments).
    /// Workspace files keep their own player.
    /// false = the old behaviour (opens on the controls; a tap toggles
    /// full-screen mode).
    static let swipeOnlyPlayer = true

    /// Debug builds only: the Explore walkthrough (TourCenter) runs on every
    /// launch instead of once — for working on it. Never affects release.
    static let tourEveryLaunch = false

    /// "Add to playlist" in the track "…" menus (feed rows, track lists,
    /// the full player) — 2026-12-16: hidden, not removed (Library, where
    /// playlists live, is hidden under collabFirst too). true = back.
    static let playlists = false

    /// "Save" (bookmark) on tracks and packs: the player's and feed's "…"
    /// menus, track-list rows, the pack page — 2026-12-28: hidden, not removed
    /// (what you save lives in Library / Marketplace, hidden under
    /// collabFirst). Collab posts keep their own Save: the Board has a Saved
    /// filter. true = back.
    static let saving = false

    /// "Add to Workspace" / "Add to folder": the player's "…" menu, a chat's
    /// audio attachments, the pack page — 2026-12-28: hidden, not removed.
    /// Folders themselves (a chat's shared folders) are unaffected.
    /// true = back.
    static let addToWorkspace = false

    /// Saving tracks for offline: "Make Available Offline" in track "…" menus,
    /// the download button on Saved tracks / playlists, Settings → Offline
    /// Play — 2026-12-28: hidden, not removed. Off, nothing new can be saved;
    /// tracks already on the device still play offline and keep their Remove
    /// row, and the Settings page stays while there are any. true = back.
    static let offlineSaving = false

    /// Releases (EP / album-style groups of tracks) — 2026-12-27: hidden, not
    /// removed. Off: no Release in New post, no "Add to Release" (track "…"
    /// menus, the upload form), no releases on any profile, no FAQ entry, and
    /// they're never fetched. Tracks in a release still show as normal tracks.
    /// true = back.
    static let releases = false

    /// "Play next" / "Add to queue" in every track "…" menu (they all come
    /// from TrackOptionsSheet) — 2026-12-16: hidden, not removed; the full
    /// player's Queue button has its own flag (playerQueueButton).
    static let queue = false
    static let playerQueueButton = false

    /// Experiment (2026-10-31): the Workspace tab shows folders as a 2-column
    /// grid of cover cards (the Marketplace pack card's anatomy) instead of
    /// the list rows. false = back to `WorkspaceFolderRow`.
    static let workspaceFolderGrid = true

    /// Experiment (2026-11-27): the iOS 26 minimizing tab bar — scrolling
    /// down collapses the bar to the selected tab's icon in a glass circle
    /// (the mini-player slides into the row beside it); scrolling up, reaching
    /// the top, or tapping the circle brings it back. false = the bar never
    /// collapses.
    static let minimizingTabBar = false

    /// Native MilkDrop-style visualizer in the expanded player (full-bleed
    /// behind the controls via the sparkles button; quality toggle in
    /// Settings). Built as a POC — fully working, parked behind this flag.
    /// Flipping to true restores the whole feature: button, fullscreen layer,
    /// Settings row, and the audio tap.
    static let visualizer = false

    /// Profile banner photos ("covers"). Parked 2026-10-24, back ON
    /// 2026-11-21 to try with the redesigned profile hero: a cover runs
    /// behind the top of the profile, the avatar across its faded edge. Off =
    /// every hero shows the username wash, and the banner pickers in sign-up
    /// and Edit Profile are hidden. Stored banners stay in the database
    /// either way. Mirrors the web's `FEATURES.profileBanners` (still off).
    static let profileBanners = true
}

/// UserDefaults keys for user-configurable settings (shared between the
/// Settings screen and the features that read them).
enum SettingsKeys {
    /// Bool — visualizer renders at the battery-lean 1.25× profile instead of
    /// the crisp 2× default.
    static let visualizerLowPower = "visualizerLowPower"
    /// `DistanceUnit` raw value — how the Collab map's distances read.
    static let distanceUnit = "distanceUnit"
    /// Bool — Settings → "Covers only": video tracks play like audio ones,
    /// showing their cover; no video is ever drawn.
    static let coversOnly = "coversOnly"
    /// Bool, on by default — Settings → Playback: a track ending moves on to
    /// the next one in the queue.
    static let autoplayNext = "autoplayNext"
    /// Bool, on by default — video previews play by themselves (`PreviewAutoplay`).
    static let autoplayPreviews = "autoplayPreviews"
    /// Bool, on by default — …on cellular too, not only on Wi-Fi.
    static let previewsOnCellular = "previewsOnCellular"
}

/// Settings → App Preferences → Distance. Defaults to the device's measurement system.
enum DistanceUnit: String, Hashable {
    case metric, imperial

    static var deviceDefault: DistanceUnit {
        Locale.current.measurementSystem == .us ? .imperial : .metric
    }
}
