//
//  APIModels.swift
//  Services
//
//  DTOs decoded from the Supabase RPC / PostgREST responses. Extracted from
//  SupabaseService.swift, which retains the client and implementation.
//
//  Key mapping: every DTO decodes through `JSONDecoder.api` (snake_case →
//  camelCase), so DTOs need NO CodingKeys for mechanical mappings — only true
//  renames declare one (sole case today: ApiListing.attachmentsValue).
//

import Foundation

public extension JSONDecoder {
    /// The one decoder for API payloads: converts the wire's snake_case keys to
    /// the DTOs' camelCase properties. NOT for `AnyJSON` param encoding — the
    /// strategy also mangles dictionary keys, which would corrupt RPC params.
    static let api: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()
}

// MARK: - Home API Response Models

/// Mirrors the `get_home_tracks` RPC (and the web app's `HomeTracksData`),
/// which returns three track buckets.
public struct HomeTracksResponse: Codable, Sendable {
    public let popularTracks: [ApiHomeTrack]?
    public let demos: [ApiHomeTrack]?
    public let samples: [ApiHomeTrack]?
}

public struct ApiHomeTrack: Codable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let artist: String?
    public let coverUrl: String?
    public let audioUrl: String?
    public let streams: Int?
    public let durationMs: Int?
    public let artistId: String?
    public let artistProfileImageUrl: String?
    public let hasVisual: Bool?
}

/// An artist row from `get_explore_artists` (Explore "Artists" tab).
public struct ApiExploreArtist: Codable, Sendable, Identifiable {
    public var id: String { userId }
    public let userId: String
    public let username: String?
    public let profileImageUrl: String?
    public let accountType: String?
    public let monthlyListeners: Int?
    public let followersCount: Int?
    public let tags: [String]?
    public let isFollowing: Bool?
}

// MARK: - Messages Models

/// One row from `get_user_conversations`. Only the fields the iOS messages UI
/// consumes are decoded; everything optional so order/collab convo variants
/// (which carry extra columns) still decode cleanly.
public struct ApiConversation: Codable, Sendable, Identifiable {
    public var id: String { convoId }
    public let convoId: String
    public let title: String?
    public let type: String?
    public let lastMessageContent: String?
    public let lastMessageAt: String?
    public let lastMessageUserId: String?
    public let lastMessageType: String?
    /// MIME type of the last message's attachment (e.g. "image/jpeg"), for a
    /// type-aware preview ("Image" vs "Attachment"). Nil for plain messages.
    public let lastMessageAttachmentType: String?
    public let unreadCount: Int?
    public let otherUserId: String?
    public let otherUsername: String?
    public let otherProfileImageUrl: String?
    public let archivedAt: String?
    /// Collab-request lifecycle (`pending` / `accepted` / `rejected`) — drives
    /// the messages list's Requests vs Archived classification.
    public let requestStatus: String?
}

/// One row from `get_convo_messages` (returned oldest-first).
public struct ApiConvoMessage: Codable, Sendable, Identifiable {
    public var id: String { messageId }
    public let messageId: String
    public let convoId: String?
    public let userId: String?
    public let content: String?
    public let createdAt: String?
    public let attachment: Bool?
    public let attachmentUrl: String?
    public let attachmentType: String?
    public let attachmentName: String?
    public let username: String?
    public let profileImageUrl: String?
    public let messageType: String?
    /// Structured request payload (collab requests): `{ "track_ids": [...] }`.
    /// The referenced tracks are resolved separately via `getTracksByIds` and
    /// rendered as cards — the message `content` stays a plain caption.
    public let requestType: String?
    public let requestMetadata: RequestMetadata?
    /// Collab-request lifecycle — drives the inline Accept/Decline UI.
    public let requestId: String?
    public let requestStatus: String?     // "pending" | "accepted" | "rejected" | "withdrawn"
    public let requestFromUserId: String?

    public struct RequestMetadata: Codable, Sendable {
        public let trackIds: [String]?
    }
}

/// Compact, render-ready track for share cards (`get_tracks_by_ids`). Cover/audio
/// come back as bare storage paths — resolve via `StorageService` before use.
public struct ApiSharedTrack: Codable, Sendable, Identifiable {
    public var id: String { trackId }
    public let trackId: String
    public let title: String?
    public let coverUrl: String?
    public let audioUrl: String?
    public let artistUserId: String?
    public let artistUsername: String?
    public let artistImageUrl: String?
}

// MARK: - User Profile Response Models

public struct ApiUserProfile: Codable, Sendable {
    public let userId: String
    public let username: String?
    public let bio: String?
    public let accountType: String?
    public let profileImageUrl: String?
    public let bannerImageUrl: String?
    public let location: String?
    public let tags: [String]?
    public let followersCount: Int?
    public let monthlyListenersCount: Int
    public let trackCount: Int
    public let tracks: [ApiProfileTrack]
    public let services: [ApiUserService]
    /// Whether the signed-in viewer follows this profile. Computed server-side.
    public let isFollowing: Bool?
    /// Collaborator relationship from the viewer's perspective: `none` | `pending` | `accepted`.
    public let collaboratorStatus: String?
    /// Existing DM conversation id with this user, when one exists (drives "Message").
    public let collabConvoId: String?
    /// Blocked (either direction) or suspended — show "User unavailable"
    /// instead of the profile.
    public let isUnavailable: Bool?
    /// The viewer blocked this user — drives the Unblock affordance on the
    /// unavailable state.
    public let viewerHasBlocked: Bool?
}

public struct ApiUpdateProfileResponse: Codable, Sendable {
    public let userId: String
    public let username: String?
    public let bio: String?
    public let accountType: String?
    public let location: String?
    public let profileImageUrl: String?
    public let bannerImageUrl: String?
    public let tags: [String]?
}

public struct ApiUserService: Codable, Sendable, Identifiable {
    public var id: String { serviceId }
    public let serviceId: String
    public let title: String
    public let description: String?
    public let serviceType: String?
    public let price: Double?
    public let currency: String?
    public let deliveryTimeDays: Int?
    /// Optional seller-uploaded cover (bare storage path in `post-uploads`).
    public let coverUrl: String?
    /// Tailwind gradient class used as the cover fallback in the web app.
    public let gradient: String?
    /// `false` means the listing is private/owner-only (shown as a "Private" pill).
    public let isActive: Bool?
}

public struct ApiProfileTrack: Codable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let coverUrl: String?
    public let audioUrl: String?
    public let streams: Int?
    public let hasVisual: Bool?
    /// `public` | `private` — own-profile rows surface a lock on private tracks.
    public let visibility: String?
    /// Upload time — Home's Spotlight sorts by it ("N plays · 3d").
    public let createdAt: String?
    /// A video's width ÷ height, if it was uploaded with it.
    public let aspectRatio: Double?
}

/// A track owned by another artist where this profile's user is credited
/// (returned by `get_tracks_credited_to_user`). Cover/audio come back as bare
/// storage paths; resolve via `StorageService` before display/playback.
public struct ApiCreditedTrack: Codable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let artist: String?
    public let artistId: String?
    public let artistProfileImageUrl: String?
    public let coverUrl: String?
    public let audioUrl: String?
    public let hasVisual: Bool?
    public let streams: Int?
    public let durationMs: Int?
    /// The role this user was credited as (e.g. "Producer", "Mixing").
    public let role: String?
    /// True when the owning artist privatized/delisted the track. Only ever true
    /// for the credited user viewing their own profile (server owner-bypass).
    public let isUnavailable: Bool?
    /// `delisted` | `private` | nil — why an unavailable row is tombstoned.
    public let unavailableReason: String?
}

/// A sample/preset/plugin pack owned by the profile user (`get_user_packs`).
/// `coverUrl` is a bare storage path in `post-uploads` when present.
public struct ApiUserPack: Codable, Sendable, Identifiable {
    public var id: String { packId }
    public let packId: String
    public let name: String
    public let packType: String?
    public let price: Double?
    public let fileCount: Int?
    public let formats: [String]?
    public let downloads: Int?
    public let coverUrl: String?
    public let isPublished: Bool?
    public let deprecated: Bool?
    public let createdAt: String?
}

// MARK: - Folder share link DTO

/// A folder's active public share link (`get/create/update_folder_share_link`).
/// The token is the access — anyone with `shareURL` can view the folder,
/// plus the password when `hasPassword` (the password itself is never sent
/// back; visitors unlock on the web for 12 hours).
public struct ApiFolderShareLink: Codable, Sendable, Hashable {
    public let token: String
    public let allowDownloads: Bool
    public let expiresAt: String?
    public let expired: Bool
    public let hasPassword: Bool
    public let createdAt: String?

    /// The page a link visitor opens (no account needed).
    public var shareURL: URL? { URL(string: "https://volspire.com/f/\(token)") }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        token = try c.decode(String.self, forKey: .token)
        allowDownloads = try c.decode(Bool.self, forKey: .allowDownloads)
        expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt)
        expired = try c.decode(Bool.self, forKey: .expired)
        // Absent from servers before the password migration — not protected.
        hasPassword = try c.decodeIfPresent(Bool.self, forKey: .hasPassword) ?? false
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
    }
}

/// The share-link password rule — mirrors `_share_password_hash` (migration
/// 20261201000000_folder_share_passwords), which is the real gate. Length
/// only (NIST 800-63B): 8–64 characters, at most 72 UTF-8 bytes (bcrypt's limit).
public enum FolderSharePassword {
    public static let minLength = 8
    public static let maxLength = 64
    public static let hint = "At least 8 characters. Send it separately from the link."

    /// A short user-facing problem, or nil when it's acceptable.
    public static func problem(_ password: String) -> String? {
        // Code points, like Postgres char_length.
        let chars = password.unicodeScalars.count
        if chars < minLength { return "Use at least \(minLength) characters." }
        if chars > maxLength { return "Use at most \(maxLength) characters." }
        if password.utf8.count > 72 { return "That password is too long." }
        return nil
    }
}

// MARK: - Folder pack DTO

/// A pack linked into a workspace folder (`get_folder_packs`) — a reference,
/// not a copy. `available == false` (pack unpublished, removed, or its creator
/// blocked) carries only the id.
public struct ApiFolderPack: Codable, Sendable, Identifiable, Hashable {
    public var id: String { packId }
    public let packId: String
    public let available: Bool
    public let name: String?
    public let packType: String?
    public let price: Double?
    public let fileCount: Int?
    public let coverUrl: String?
    public let creator: ApiUserRef?
    public let addedByUsername: String?
    public let addedAt: String?

    /// Marketplace-shaped, so a row can open the pack page.
    public var asMarketplacePack: ApiMarketplacePack? {
        guard available, let name else { return nil }
        return ApiMarketplacePack(
            packId: packId, name: name, packType: packType, price: price,
            downloads: nil, fileCount: fileCount, avgRating: nil,
            coverUrl: coverUrl, creator: creator
        )
    }
}

// MARK: - Folder File DTOs

public struct ApiFolderFile: Codable, Sendable, Identifiable {
    public var id: String { fileId }
    public let fileId: String
    public let name: String
    /// `var` (like the two track URLs below): StorageService swaps the raw
    /// storage paths for signed/public URLs in place.
    public var fileUrl: String?
    public let fileType: String?
    public let fileSize: Int?
    public let timespan: Double?
    public let ownerId: String
    public let createdAt: String

    // Uploader info (optional — present when the API joins uploader profile data).
    public let uploaderUsername: String?
    public let uploaderProfileImageUrl: String?

    // Track-reference fields (optional — present when `type == "track"`).
    public let type: String?
    public let trackId: String?
    public let trackTitle: String?
    public let trackArtist: String?
    public let trackArtistId: String?
    public var trackCoverUrl: String?
    public var trackAudioUrl: String?
    public let trackVisibility: String?

    // Version history (regular files; `get_folder_files` since 2026-12).
    // The row's own fields always describe the latest version. Optional so
    // track references and older payloads still decode.
    public let versionNo: Int?
    public let versionCount: Int?
}

/// One entry of a workspace file's history (`get_file_versions`), newest first.
public struct ApiFileVersion: Codable, Sendable, Identifiable, Hashable {
    public var id: String { versionId }
    public let versionId: String
    public let fileId: String
    public let versionNo: Int
    public let name: String
    /// Bare storage path in the private `files` bucket — sign before use.
    public let fileUrl: String
    public let fileType: String?
    public let fileSize: Int?
    public let timespan: Double?
    public let note: String?
    public let restoredFromVersionNo: Int?
    public let createdAt: String
    public let isCurrent: Bool
    public let commentCount: Int
    public let uploader: Uploader

    public struct Uploader: Codable, Sendable, Hashable {
        public let userId: String?
        public let username: String?
        public let profileImageUrl: String?
    }
}

/// The file row after a version change (`add_file_version` /
/// `restore_file_version`, and `delete_file_version`'s `file`).
public struct ApiFileVersionChange: Codable, Sendable {
    public let fileId: String
    public let versionNo: Int
    public let versionCount: Int
}

/// `delete_file_version`: the file's new state, plus whether its storage
/// object is now unreferenced (then the client removes it, best effort).
public struct ApiFileVersionDelete: Codable, Sendable {
    public let file: ApiFileVersionChange
    public let path: String
    public let pathOrphaned: Bool
}

// MARK: - User Folder DTOs

public struct ApiUserFolder: Codable, Sendable, Identifiable {
    public var id: String { folderId }
    public let folderId: String
    public let name: String
    public let description: String?
    public let ownerId: String
    public let createdAt: String
    public let role: String
    /// The owner's handle + avatar (bare storage path or URL) and the item
    /// count (files + tracks) — `get_user_folders` sends them; optional so
    /// older payloads still decode.
    public let ownerUsername: String?
    public let ownerAvatarUrl: String?
    public let fileCount: Int?
}

/// One row from `get_workspace_activity` — a collaborator's recent action
/// (file upload / file comment / joining a folder) across the caller's
/// workspace folders.
public struct ApiWorkspaceActivity: Codable, Sendable, Identifiable {
    /// "upload" | "comment" | "join"
    public let activityType: String
    public let actorId: String
    public let actorUsername: String?
    /// Bare storage path or full URL — resolve via `StorageService.avatarUrl`.
    public let actorAvatar: String?
    public let folderId: String
    public let folderName: String?
    public let fileName: String?
    public let createdAt: String?

    /// No event PK comes back from the RPC — synthesize a stable identity.
    public var id: String { "\(activityType)-\(actorId)-\(createdAt ?? "")-\(fileName ?? "")" }
}

public struct ApiFolderMember: Codable, Sendable, Identifiable {
    public var id: String { userId }
    public let userId: String
    public let username: String?
    public let profileImageUrl: String?
    /// Mutable so the members sheet can update a role optimistically (the
    /// picker slides immediately; the write confirms or reverts it).
    public var role: String
}

// MARK: - Shared user references

/// THE "user row" shape (id + username + avatar) with a guaranteed id — search
/// results, collaborators, comment authors, like/library artists, blocked accounts.
/// A follower of the current user (`get_my_followers`).
public struct ApiFollower: Codable, Sendable, Hashable, Identifiable {
    public var id: String { userId }
    public let userId: String
    public let username: String?
    public let profileImageUrl: String?
    public let followedAt: String?
    /// Whether the current user follows them back.
    public let isFollowing: Bool?
}

public struct ApiUserSummary: Codable, Sendable, Hashable, Identifiable {
    public var id: String { userId }
    public let userId: String
    public let username: String?
    public let profileImageUrl: String?

    public init(userId: String, username: String?, profileImageUrl: String?) {
        self.userId = userId
        self.username = username
        self.profileImageUrl = profileImageUrl
    }
}

/// The same shape with a nullable id — rows behind a left join where the user
/// may be deleted/absent (notification actors, marketplace creators, reviewers).
public struct ApiUserRef: Codable, Sendable, Hashable {
    public let userId: String?
    public let username: String?
    public let profileImageUrl: String?

    public init(userId: String?, username: String?, profileImageUrl: String?) {
        self.userId = userId
        self.username = username
        self.profileImageUrl = profileImageUrl
    }
}

// MARK: - Notification DTOs

public struct ApiNotification: Codable, Sendable, Identifiable {
    public let id: String
    public let createdAt: String
    public let action: String?          // activity_log.action is nullable
    public let objectType: String?
    public let objectId: String?
    public let objectTitle: String?
    public let contextType: String?
    public let contextId: String?
    public let contextPreview: String?
    /// Live status of a `collaborator` context ('pending' / 'accepted'; nil
    /// once declined or for other contexts) — so an answered request never
    /// shows Accept / Decline again.
    public let contextStatus: String?
    public let isRead: Bool?            // activity_log.is_read is nullable
    public let actor: ApiUserRef?
    /// How many activity rows collapsed into this notification (> 1 only for
    /// aggregated likes/saves/shares).
    public let actionCount: Int?
}

/// The signed-in user's save/like state for a track (`get_track_interaction_status`).
public struct ApiTrackInteractionStatus: Codable, Sendable {
    public let isSaved: Bool
    public let isLiked: Bool
}

// MARK: - Notification Preferences

/// Per-event push/notification toggles (`user_notification_preferences`).
/// Mirrors the web settings page; every flag defaults to `true`.
public struct ApiNotificationPreferences: Codable, Sendable {
    public let newFollowers: Bool
    public let likes: Bool
    public let saves: Bool
    public let comments: Bool
    public let shares: Bool
    public let purchases: Bool
    public let uploads: Bool
    public let collaborations: Bool
    public let folders: Bool
    public let messages: Bool
    /// Meetups (RSVPs, changes, reminders, feedback). Optional so an older
    /// server's answer still decodes; absent = on.
    public let meetups: Bool?

    /// Flag lookup by the RPC column name (e.g. "likes", "new_followers").
    public func value(for key: String) -> Bool? {
        switch key {
        case "new_followers": return newFollowers
        case "likes": return likes
        case "saves": return saves
        case "comments": return comments
        case "shares": return shares
        case "purchases": return purchases
        case "uploads": return uploads
        case "collaborations": return collaborations
        case "folders": return folders
        case "messages": return messages
        case "meetups": return meetups ?? true
        default: return nil
        }
    }
}

// MARK: - Analytics

/// Per-track analytics for the signed-in creator (`get_my_track_analytics`),
/// ordered by total streams. `coverUrl` is a bare `post-uploads` path.
public struct ApiTrackAnalytics: Codable, Sendable, Identifiable {
    public var id: String { trackId }
    public let trackId: String
    public let title: String
    public let coverUrl: String?
    public let streams: Int
    public let uniqueListeners: Int
    public let avgListenTime: Double
    public let avgSeekCount: Double
    public let sources: [String: Int]
    public let dailyPlays: [DailyPlay]
    public let createdAt: String?

    public struct DailyPlay: Codable, Sendable {
        public let date: String
        public let plays: Int
    }
}

/// Unread indicator counts (`get_unread_counts`): bell (activity), Inbox
/// (DMs), and pending seller actions.
public struct ApiUnreadCounts: Codable, Sendable {
    public let notifications: Int
    public let messages: Int
    public let serviceActions: Int
}

/// Creator engagement aggregates (`get_my_engagement_stats`): audience counts
/// with last-30-day deltas.
public struct ApiEngagementStats: Codable, Sendable {
    public let followersTotal: Int
    public let followers30d: Int
    public let likesTotal: Int
    public let likes30d: Int
    public let savesTotal: Int
    public let saves30d: Int
    public let commentsTotal: Int
    public let comments30d: Int
    public let shares30d: Int
}

// MARK: - Marketplace DTOs (get_explore_data)

public struct ApiMarketplacePack: Codable, Sendable, Identifiable, Hashable {
    public var id: String { packId }
    public let packId: String
    public let name: String
    public let packType: String?
    public let price: Double?
    public let downloads: Int?
    public let fileCount: Int?
    public let avgRating: Double?
    public let coverUrl: String?
    public let creator: ApiUserRef?
}

public struct ApiMarketplaceService: Codable, Sendable, Identifiable, Hashable {
    public var id: String { serviceId }
    public let serviceId: String
    public let title: String
    public let serviceType: String?
    public let price: Double?
    public let deliveryTimeDays: Int?
    public let avgRating: Double?
    public let coverUrl: String?
    public let gradient: String?
    public let artist: ApiUserRef?
}

/// A track's cheapest paid license (`track_licenses`) — Marketplace beats.
public struct ApiTrackPrice: Codable, Sendable {
    public let trackId: String
    public let price: Double
    public let currency: String?
}

public struct ApiExploreData: Codable, Sendable {
    public let packs: [ApiMarketplacePack]?
    public let services: [ApiMarketplaceService]?
}

// MARK: - Profile → Marketplace adapters

public extension ApiUserPack {
    /// Builds a marketplace-shaped pack (so a profile pack can navigate to the pack
    /// detail). `avgRating` isn't in the profile payload — the detail screen loads
    /// the full data on open anyway.
    func asMarketplacePack(creatorUserId: String?, creatorUsername: String?, creatorImageUrl: String?) -> ApiMarketplacePack {
        ApiMarketplacePack(
            packId: packId, name: name, packType: packType, price: price,
            downloads: downloads, fileCount: fileCount, avgRating: nil,
            coverUrl: coverUrl,
            creator: ApiUserRef(userId: creatorUserId, username: creatorUsername, profileImageUrl: creatorImageUrl)
        )
    }
}

public extension ApiUserService {
    /// Builds a marketplace-shaped service (so a profile service can navigate to the
    /// service detail).
    func asMarketplaceService(artistUserId: String?, artistUsername: String?, artistImageUrl: String?) -> ApiMarketplaceService {
        ApiMarketplaceService(
            serviceId: serviceId, title: title, serviceType: serviceType, price: price,
            deliveryTimeDays: deliveryTimeDays, avgRating: nil,
            coverUrl: coverUrl, gradient: gradient,
            artist: ApiUserRef(userId: artistUserId, username: artistUsername, profileImageUrl: artistImageUrl)
        )
    }
}

// MARK: - Search DTOs (search_all)

/// One track row from `search_all`. `coverUrl` / `audioUrl` are bare
/// `post-uploads` paths — resolve via StorageService before display/playback.
public struct ApiSearchTrack: Codable, Sendable, Identifiable {
    public var id: String { trackId }
    public let trackId: String
    public let title: String
    public let artist: String?
    public let artistId: String?
    public let coverUrl: String?
    public let audioUrl: String?
    public let streams: Int?
    public let durationMs: Int?
    public let hasVisual: Bool?
}

/// Combined `search_all` payload. Packs/services/artists reuse the existing
/// marketplace/explore DTOs — the RPC returns a superset of their columns and
/// Codable ignores the extras.
public struct ApiSearchResults: Codable, Sendable {
    public let tracks: [ApiSearchTrack]
    public let services: [ApiMarketplaceService]
    public let packs: [ApiMarketplacePack]
    public let artists: [ApiExploreArtist]
}

// MARK: - Collab board (listings) DTOs

/// Board/card shape returned by `get_listings`.
public struct ApiListing: Codable, Sendable, Identifiable, Hashable {
    public var id: String { listingId }
    public let listingId: String
    public let category: String
    public let title: String
    public let description: String?
    public let tags: [String]?
    /// `attachments` should be a JSON array. Correctly-created listings store an
    /// array; legacy rows hold a double-encoded JSON *string* like "[]". Decoded
    /// flexibly either way, exposed via `attachments`.
    private let attachmentsValue: FlexibleListingAttachments?
    /// `var`: ListingsStore patches status/counts in place when the detail
    /// screen mutates a listing, so board rows react without a refetch
    /// (mirrors `ApiFolderMember.role` / `ApiPlaylist.trackCount`).
    public var status: String?
    public let createdAt: String?
    public let author: ApiListingAuthor
    public var responseCount: Int?
    public var saveCount: Int?
    public var commentCount: Int?
    /// Unique daily views (`get_listings_feed` only).
    public var viewCount: Int?
    /// The feed's opaque paging token for the row after this one
    /// (`get_listings_feed` only) — hand it back as-is, never parse it.
    public var cursor: String?
    // Detail-only viewer flags (nil from the board feed; populated by `get_listing`).
    public let updatedAt: String?
    public let isAuthor: Bool?
    public let viewerHasSaved: Bool?
    public let viewerHasResponded: Bool?
    public let viewerConvoId: String?
    /// The poster kept it out of the Board / Explore feeds and search
    /// (author-only: nil for everyone else).
    public var hiddenFromDiscovery: Bool?

    /// The attachment clips (empty if none).
    public var attachments: [ApiListingAttachment] { attachmentsValue?.items ?? [] }

    /// The one true rename in the API surface: the wire key `attachments` decodes
    /// into `attachmentsValue` (a flexible wrapper), freeing the `attachments`
    /// name for the typed accessor above. Raw values here are matched AFTER the
    /// decoder's snake_case conversion, so every other case is just the property name.
    enum CodingKeys: String, CodingKey {
        case listingId, category, title, description, tags, status, author
        case attachmentsValue = "attachments"
        case createdAt, responseCount, saveCount, commentCount, viewCount, cursor, updatedAt
        case isAuthor, viewerHasSaved, viewerHasResponded, viewerConvoId, hiddenFromDiscovery
    }
}

/// One flat comment on a listing (`get_listing_comments` / `post_listing_comment`).
public struct ApiListingComment: Codable, Sendable, Identifiable {
    public var id: String { commentId }
    public let commentId: String
    public let content: String
    public let createdAt: String?
    /// nil for top-level comments; set to the parent's id for replies.
    public let parentId: String?
    public let user: ApiListingAuthor
    /// One level of nested replies (oldest first), present only on top-level
    /// comments. `var` so the VM can insert an optimistic reply.
    public var replies: [ApiListingComment]?
}

/// One responder to a listing (author-only, `get_listing_responses`).
public struct ApiListingResponse: Codable, Sendable, Identifiable {
    public var id: String { responseId }
    public let responseId: String
    public let convoId: String?
    public let createdAt: String?
    public let messagePreview: String?
    public let responder: ApiListingAuthor
}

public struct ApiListingAttachment: Codable, Sendable, Hashable {
    public let title: String?
    public let fileUrl: String?
}

/// Decodes a listing's `attachments` whether it arrives as a proper JSON array
/// (correct) or a legacy double-encoded JSON string like "[]".
struct FlexibleListingAttachments: Codable, Sendable, Hashable {
    let items: [ApiListingAttachment]

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let array = try? container.decode([ApiListingAttachment].self) {
            items = array
        } else if let string = try? container.decode(String.self),
                  let data = string.data(using: .utf8),
                  let array = try? JSONDecoder.api.decode([ApiListingAttachment].self, from: data) {
            items = array
        } else {
            items = []
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(items)
    }
}

public struct ApiListingAuthor: Codable, Sendable, Hashable {
    public let userId: String
    public let username: String
    public let profileImageUrl: String?
}

// MARK: - Marketplace detail DTOs (get_pack / get_service_detail)

/// Aggregate rating across all of a seller's packs + services.
public struct ApiSellerReputation: Codable, Sendable, Hashable {
    public let avgRating: Double?
    public let reviewCount: Int?
}

public struct ApiReview: Codable, Sendable, Hashable, Identifiable {
    public var id: String { reviewId }
    public let reviewId: String
    public let rating: Double?
    public let body: String?
    public let createdAt: String?
    public let verified: Bool?
    public let reviewer: ApiUserRef?
}

/// `can_review`: whether the signed-in user may review a pack / service and
/// whether they already have. Packs need a download at least 3 days old.
/// `reason` says why not (own_item / purchase_required / not_downloaded /
/// too_soon); `reviewableAt` is when, for too_soon.
public struct ApiReviewEligibility: Codable, Sendable, Equatable {
    public let canReview: Bool
    public let hasReviewed: Bool
    public let reason: String?
    public let reviewableAt: String?
}

/// `get_pack_stats` — the owner's performance numbers for one pack. Views
/// exclude the owner's own; `downloaders` counts people (recorded since
/// 2026-11-05), `downloadsTotal` every download.
public struct ApiPackStats: Codable, Sendable {
    public struct Day: Codable, Sendable {
        public let date: String
        public let views: Int
        public let downloads: Int
        public let saves: Int

        public init(date: String, views: Int, downloads: Int, saves: Int) {
            self.date = date
            self.views = views
            self.downloads = downloads
            self.saves = saves
        }
    }

    public let viewsTotal: Int
    public let viewsLast30Days: Int
    public let viewersLast30Days: Int
    public let downloadsTotal: Int
    public let downloaders: Int
    public let downloadsLast30Days: Int
    public let savesTotal: Int
    public let savesLast30Days: Int
    public let likesTotal: Int
    public let avgRating: Double
    public let reviewCount: Int
    public let daily: [Day]

    public init(
        viewsTotal: Int, viewsLast30Days: Int, viewersLast30Days: Int, downloadsTotal: Int, downloaders: Int,
        downloadsLast30Days: Int, savesTotal: Int, savesLast30Days: Int, likesTotal: Int, avgRating: Double,
        reviewCount: Int, daily: [Day]
    ) {
        self.viewsTotal = viewsTotal
        self.viewsLast30Days = viewsLast30Days
        self.viewersLast30Days = viewersLast30Days
        self.downloadsTotal = downloadsTotal
        self.downloaders = downloaders
        self.downloadsLast30Days = downloadsLast30Days
        self.savesTotal = savesTotal
        self.savesLast30Days = savesLast30Days
        self.likesTotal = likesTotal
        self.avgRating = avgRating
        self.reviewCount = reviewCount
        self.daily = daily
    }
}

/// `get_listing_stats` — the author's performance numbers for one collab
/// listing. `viewsTotal` is the listing's own view count (matches its footer);
/// the 30-day numbers and `daily` come from per-day view records.
public struct ApiListingStats: Codable, Sendable {
    public struct Day: Codable, Sendable {
        public let date: String
        public let views: Int
        public let responses: Int
        public let saves: Int

        public init(date: String, views: Int, responses: Int, saves: Int) {
            self.date = date
            self.views = views
            self.responses = responses
            self.saves = saves
        }
    }

    public let viewsTotal: Int
    public let viewersTotal: Int
    public let viewsLast30Days: Int
    public let viewersLast30Days: Int
    public let responsesTotal: Int
    public let responsesLast30Days: Int
    public let savesTotal: Int
    public let savesLast30Days: Int
    public let commentsTotal: Int
    public let commentsLast30Days: Int
    public let daily: [Day]

    public init(
        viewsTotal: Int, viewersTotal: Int, viewsLast30Days: Int, viewersLast30Days: Int,
        responsesTotal: Int, responsesLast30Days: Int, savesTotal: Int, savesLast30Days: Int,
        commentsTotal: Int, commentsLast30Days: Int, daily: [Day]
    ) {
        self.viewsTotal = viewsTotal
        self.viewersTotal = viewersTotal
        self.viewsLast30Days = viewsLast30Days
        self.viewersLast30Days = viewersLast30Days
        self.responsesTotal = responsesTotal
        self.responsesLast30Days = responsesLast30Days
        self.savesTotal = savesTotal
        self.savesLast30Days = savesLast30Days
        self.commentsTotal = commentsTotal
        self.commentsLast30Days = commentsLast30Days
        self.daily = daily
    }
}

/// One sample/file inside a pack.
public struct ApiPackFile: Codable, Sendable, Hashable, Identifiable {
    public var id: String { fileId }
    public let fileId: String
    public let name: String
    public let category: String?
    public let format: String?
    public let duration: Double?
    public let fileUrl: String?
    public let fileSize: Int?
    public let isPreview: Bool
}

public struct ApiPackDetail: Codable, Sendable {
    public let packId: String
    public let name: String
    public let packType: String?
    public let description: String?
    public let price: Double?
    public let currency: String?
    public let formats: [String]?
    public let coverUrl: String?
    public let tags: [String]?
    public let fileCount: Int?
    public let downloads: Int?
    public let likes: Int?
    public let saves: Int?
    public let avgRating: Double?
    public let reviewCount: Int?
    public let createdAt: String?
    public let ownerId: String?
    public let creatorUsername: String?
    public let creatorImage: String?
    public let sellerReputation: ApiSellerReputation?
    public let files: [ApiPackFile]?
    public let reviews: [ApiReview]?
    public let isPublished: Bool?
}

/// A service pricing tier (Basic / Standard / Pro).
public struct ApiServicePackage: Codable, Sendable, Hashable, Identifiable {
    public var id: String { name }
    public let name: String
    public let price: Double?
    public let delivery: Int?
    public let revisions: Int?
    public let features: [String]?
}

public struct ApiServiceProcessStep: Codable, Sendable, Hashable, Identifiable {
    public var id: String { step }
    public let step: String
    public let description: String?
}

public struct ApiServiceFaq: Codable, Sendable, Hashable, Identifiable {
    public var id: String { q }
    public let q: String
    public let a: String?
}

public struct ApiServiceArtist: Codable, Sendable, Hashable {
    public let userId: String?
    public let username: String?
    public let profileImageUrl: String?
    public let bio: String?
}

public struct ApiServiceDetail: Codable, Sendable {
    public let serviceId: String
    public let title: String
    public let serviceType: String?
    public let longDescription: String?
    public let price: Double?
    public let currency: String?
    public let deliveryTimeDays: Int?
    public let revisions: Int?
    public let tags: [String]?
    public let coverUrl: String?
    public let gradient: String?
    public let avgRating: Double?
    public let reviewCount: Int?
    public let likes: Int?
    public let saves: Int?
    public let createdAt: String?
    public let artist: ApiServiceArtist?
    public let packages: [ApiServicePackage]?
    public let process: [ApiServiceProcessStep]?
    public let deliverables: [String]?
    public let faqs: [ApiServiceFaq]?
    public let portfolio: [ApiListingAttachment]?
    public let sellerReputation: ApiSellerReputation?
    public let reviews: [ApiReview]?
}

// MARK: - Playlist DTOs

public struct ApiPlaylist: Codable, Sendable, Identifiable {
    public var id: String { playlistId }
    public let playlistId: String
    public let title: String
    public let description: String?
    public let coverUrl: String?
    public let visibility: String?
    public let createdAt: String?
    public let updatedAt: String?
    /// `var`: LibraryStore patches counts in place as tracks are added/removed,
    /// so pickers and rails react without a refetch.
    public var trackCount: Int?
}

public struct ApiPlaylistTrack: Codable, Sendable, Identifiable {
    public var id: String { trackId }
    public let trackId: String
    public let title: String
    public let coverUrl: String?
    public let audioUrl: String?
    public let durationMs: Int?
    public let createdBy: String?
    public let artistUsername: String?
    public let artistAvatarUrl: String?
    public let position: Int?
    public let addedAt: String?
}

public struct ApiPlaylistDetail: Codable, Sendable, Identifiable {
    public var id: String { playlistId }
    public let playlistId: String
    public let title: String
    public let description: String?
    public let coverUrl: String?
    public let visibility: String?
    public let ownerId: String?
    public let ownerUsername: String?
    public let ownerAvatarUrl: String?
    public let createdAt: String?
    public let updatedAt: String?
    public let tracks: [ApiPlaylistTrack]?
}

// MARK: - Release DTOs

/// A release on a profile's rail (`get_user_releases`). `trackCount` counts
/// only the tracks the viewer can see.
public struct ApiRelease: Codable, Sendable, Identifiable, Hashable {
    public var id: String { releaseId }
    public let releaseId: String
    public var title: String
    public var coverUrl: String?
    public var visibility: String?
    public var releaseDate: String?
    public let createdAt: String?
    /// `var`: the store patches it as tracks are added / removed.
    public var trackCount: Int?

    public init(releaseId: String, title: String, coverUrl: String?, visibility: String?,
                releaseDate: String?, createdAt: String?, trackCount: Int?) {
        self.releaseId = releaseId
        self.title = title
        self.coverUrl = coverUrl
        self.visibility = visibility
        self.releaseDate = releaseDate
        self.createdAt = createdAt
        self.trackCount = trackCount
    }
}

public struct ApiReleaseTrack: Codable, Sendable, Identifiable {
    public var id: String { trackId }
    public let trackId: String
    public let title: String
    public let coverUrl: String?
    public let audioUrl: String?
    public let hasVisual: Bool?
    public let durationMs: Int?
    public let visibility: String?
    public let createdBy: String?
    public let artistUsername: String?
    public let artistAvatarUrl: String?
    public let position: Int?
    public let addedAt: String?
}

/// A release page (`get_release`) — same shape as `get_playlist`.
public struct ApiReleaseDetail: Codable, Sendable, Identifiable {
    public var id: String { releaseId }
    public let releaseId: String
    public let title: String
    public let description: String?
    public let coverUrl: String?
    public let visibility: String?
    public let releaseDate: String?
    public let ownerId: String?
    public let ownerUsername: String?
    public let ownerAvatarUrl: String?
    public let createdAt: String?
    public let updatedAt: String?
    public let tracks: [ApiReleaseTrack]?
}

/// One of the caller's releases + whether it holds a given track
/// (`get_releases_for_track`, the "Add to release" picker).
public struct ApiReleaseMembership: Codable, Sendable, Identifiable {
    public var id: String { releaseId }
    public let releaseId: String
    public let title: String
    public let coverUrl: String?
    public let visibility: String?
    public let contains: Bool
}

// MARK: - User Likes DTOs

/// Used for both liked tracks (`get_user_likes`) and the saved library
/// (`get_user_library`) — their shapes overlap; fields absent in one decode to nil.
public struct ApiUserLike: Codable, Sendable, Identifiable {
    public var id: String { trackId }
    public let trackId: String
    public let title: String
    public let coverUrl: String?
    public let audioUrl: String?
    public let streams: Int?
    public let createdAt: String?
    public let savedAt: String?
    public let durationMs: Int?
    public let artist: ApiUserSummary?
}

// MARK: - Track Detail DTO

public struct ApiTrackDetailArtist: Codable, Sendable {
    public let userId: String
    public let username: String?
    public let profileImageUrl: String?
    public let accountType: String?
}

public struct ApiTrackDetail: Codable, Sendable, Identifiable {
    public var id: String { trackId }
    public let trackId: String
    public let title: String
    public let description: String?
    public let visibility: String?
    public let location: String?
    public let occupation: String?
    public let coverUrl: String?
    public let audioUrl: String?
    public let visualUrl: String?
    public let streams: Int?
    public let likes: Int?
    public let saves: Int?
    public let comments: Int?
    public let credits: [ApiTrackCredit]?
    public let metadata: ApiTrackMetadata?
    public let createdAt: String?
    public let artist: ApiTrackDetailArtist?
    /// `tracks.is_ai` — the uploader marked the track as AI-generated.
    public let isAi: Bool?
}

/// A collaborator credited on a track. `get_track_metadata` returns these as a
/// JSON array (one per `track_credits` row), or null when there are none.
public struct ApiTrackCredit: Codable, Sendable, Identifiable {
    public let userId: String?
    public let username: String?
    public let profileImageUrl: String?
    public let accountType: String?
    public let role: String?

    public var id: String { "\(userId ?? "")|\(role ?? "")" }
}

/// Free-form track metadata (`tracks.metadata` jsonb). Only `tags` is modeled;
/// any other keys are ignored.
public struct ApiTrackMetadata: Codable, Sendable {
    public let tags: [String]?
}

// MARK: - Track Comments DTOs

public struct ApiTrackComment: Codable, Sendable, Identifiable {
    public var id: String { commentId }
    public let commentId: String
    public let content: String
    public let createdAt: String
    /// nil for file comments (which carry `file_id` instead).
    public let trackId: String?
    public let parentId: String?
    public let user: ApiUserSummary
    public var replies: [ApiTrackComment]?
    /// Playback position (seconds) this comment is pinned to, if any.
    public let timestampSeconds: Double?
    /// Optional end of a timestamped range.
    public let timestampEndSeconds: Double?
    /// Workspace file comments only: the file version it was left on
    /// (`get_file_comments` since 2026-12). nil on track comments.
    public var versionNo: Int? = nil

    public init(commentId: String, content: String, createdAt: String, trackId: String?, parentId: String?, user: ApiUserSummary, replies: [ApiTrackComment]?, timestampSeconds: Double? = nil, timestampEndSeconds: Double? = nil) {
        self.commentId = commentId
        self.content = content
        self.createdAt = createdAt
        self.trackId = trackId
        self.parentId = parentId
        self.user = user
        self.replies = replies
        self.timestampSeconds = timestampSeconds
        self.timestampEndSeconds = timestampEndSeconds
    }
}
