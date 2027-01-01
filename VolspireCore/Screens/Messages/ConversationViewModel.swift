//
//  ConversationViewModel.swift
//  Volspire
//
//  Loads + sends messages (text + attachments) for a single conversation,
//  mirroring the web app's `useConvoMessages` hook (get_convo_messages /
//  send_message / send_message_with_attachment / mark_convo_read). Realtime
//  isn't wired on iOS yet, so new messages are picked up by a light poll.
//

import DesignSystem
import Foundation
import ImageIO
import Services
import UIKit
import SharedUtilities

/// Strips metadata from image attachments before upload.
enum ImageSanitizer {
    /// Re-encodes a still image as baseline JPEG. UIImage bakes orientation into the
    /// pixels and the JPEG re-encode carries no EXIF/GPS/TIFF metadata, so this drops
    /// any embedded location. Returns nil if the bytes aren't a decodable image
    /// (caller keeps the original). Animated GIFs must be excluded by the caller —
    /// a single-frame re-encode would drop the animation.
    static func jpegStrippingMetadata(_ data: Data, quality: CGFloat = 0.9) -> Data? {
        UIImage(data: data)?.jpegData(compressionQuality: quality)
    }

    /// Lossless: the same format and pixels (no re-encode), minus GPS and
    /// XMP — for files shared as-is (workspace folders), where a JPEG
    /// re-encode would degrade artwork. nil if ImageIO can't rewrite it.
    static func removingLocation(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, type, CGImageSourceGetCount(source), nil
        ) else { return nil }
        let options: [CFString: Any] = [
            kCGImageMetadataShouldExcludeGPS: true,
            kCGImageMetadataShouldExcludeXMP: true,
        ]
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil) else {
            return nil
        }
        return output as Data
    }
}

/// A track shared in a collab-request message — resolved from the message's
/// structured `request_metadata.track_ids` (not parsed from text/URLs).
struct SharedTrack: Identifiable, Equatable {
    let id: String
    let title: String
    let artist: String?
    let coverURL: URL?
    let audioURL: URL?
    let artistUserId: String?
}

struct ChatMessage: Identifiable, Equatable {
    let id: String
    let text: String
    let isFromMe: Bool
    let createdAt: Date
    let type: String        // "message" | "system" | "collab_request" | …
    let isAttachment: Bool
    /// Signed (expiring) link — re-resolved from `attachmentPath` while the
    /// thread is open (see `refreshAttachmentLinks`).
    var attachmentURL: URL?
    let attachmentType: String?
    let attachmentName: String?
    var pending: Bool = false
    /// Tracks referenced by a collab request, resolved to render-ready cards.
    var sharedTracks: [SharedTrack] = []
    /// Collab-request lifecycle — drives the inline Accept/Decline UI.
    var requestId: String? = nil
    var requestStatus: String? = nil        // mutated optimistically on respond
    var requestFromUserId: String? = nil
    /// The attachment's storage path — the stable key its link is signed from.
    var attachmentPath: String? = nil

    var isSystem: Bool { type == "system" }
    var isImageAttachment: Bool { isAttachment && (attachmentType?.hasPrefix("image") ?? false) }
    var isAudioAttachment: Bool { isAttachment && (attachmentType?.hasPrefix("audio") ?? false) }
    var isCollabRequest: Bool { type == "collab_request" }
    /// A collab request still awaiting a decision (not answered or withdrawn).
    var isPendingRequest: Bool {
        isCollabRequest && !["accepted", "rejected", "withdrawn"].contains(requestStatus ?? "pending")
    }
}

/// Why the composer is closed while a collab request is open or declined.
/// A request is an ask, not an open channel — for either side: the requester
/// gets the one message the request carried, and the recipient answers it
/// (Accept / Decline) before the thread opens. Accepting is the only way in.
enum CollabRequestGate: Equatable {
    /// My request, waiting on the recipient.
    case awaitingReply
    /// My request, and they said no.
    case declined
    /// Their request, waiting on me.
    case needsResponse
    /// Their request, and I said no.
    case youDeclined

    var message: String {
        switch self {
        case .awaitingReply: "Waiting for a reply to your collab request. You can message once they accept."
        case .declined: "Your collab request was declined, so you can't send messages here."
        case .needsResponse: "Accept the collab request to start messaging, or decline it."
        case .youDeclined: "You declined this collab request, so messaging is closed."
        }
    }
}

extension ConversationViewModel {
    /// The thread is known well enough to pick the composer: messages are on
    /// screen, or the first load came back. Until then the collab gate can't
    /// be computed (no messages = it reads as OPEN), so the screen shows no
    /// composer — a pending request's thread briefly offered a working input.
    var composerReady: Bool {
        !messages.isEmpty || loadingState == .loaded
    }

    /// True when a collab request in this thread was accepted — the other
    /// participant is a collaborator (drives the "Remove Collaborator" option).
    var hasAcceptedCollabRequest: Bool {
        messages.contains { $0.isCollabRequest && $0.requestStatus == "accepted" }
    }

    /// Mirrors the server's `collab_request_gate` so the composer reflects what
    /// `send_message` would do rather than failing after the fact. The RPC stays
    /// authoritative — this only decides what the UI offers.
    ///
    /// Nil status reads as OPEN, matching the server: it means no `requests` row
    /// backs the message, which is the one case the gate lets through.
    var collabRequestGate: CollabRequestGate? {
        // Accepted anywhere in the thread = collaborators, gate lifted.
        guard !hasAcceptedCollabRequest else { return nil }
        // The latest request decides, whichever side sent it.
        guard let latest = messages.last(where: \.isCollabRequest) else { return nil }
        switch (latest.requestStatus, latest.isFromMe) {
        case ("pending", true): return .awaitingReply
        case ("rejected", true): return .declined
        case ("pending", false): return .needsResponse
        case ("rejected", false): return .youDeclined
        default: return nil
        }
    }
}

@Observable
@MainActor
final class ConversationViewModel {

    var messages: [ChatMessage] = [] {
        // Kept for the next open of this thread (InboxStore's thread cache).
        didSet { inbox?.cacheThread(convoId, messages: messages, hasOlder: hasOlder) }
    }
    var loadingState: LoadState = .idle
    var draft = ""
    var isSending = false
    var attachmentError: String?
    /// The server has messages older than the oldest one loaded (the last page
    /// came back full) — the thread pages them in as you scroll up.
    private(set) var hasOlder = false
    private(set) var isLoadingOlder = false
    /// The collab listing this conversation was opened from (Collab Board
    /// respond flow) — drives the "about this listing" banner. Nil for DMs.
    var linkedListing: ApiListing?

    let convoId: String
    /// The shared inbox store — the thread reports list-affecting events
    /// (latest message, read state, request status) so the conversation list
    /// updates in memory with no refetch on close.
    weak var inbox: InboxStore?
    /// The shared social store — collab accept/decline updates the overlay a
    /// mounted profile renders from.
    weak var social: SocialStore?
    /// The other participant (for the collab-status overlay writes).
    var otherUserId: String?
    private let currentUserId: String?
    private let service: SupabaseService
    private let storage: StorageService
    /// Resolved shared tracks, cached across polls (keyed by track id).
    private var sharedTrackCache: [String: SharedTrack] = [:]

    init(
        convoId: String,
        currentUserId: String?,
        service: SupabaseService = SupabaseService(),
        storage: StorageService = StorageService()
    ) {
        self.convoId = convoId
        self.currentUserId = currentUserId
        self.service = service
        self.storage = storage
    }

    /// `settleDelay` defers *applying* the result (not fetching it): the first
    /// load happens during the nav-push animation, and building the full thread
    /// mid-transition stutters — so the fetch overlaps the push, but the heavy
    /// first render waits until the transition has settled. Costs nothing on a
    /// slow network (the delay runs concurrently with the fetch).
    /// Shows a reopened thread's cached messages at once; `load` then
    /// refreshes them in place.
    func seed(from cached: InboxStore.CachedThread) {
        hasOlder = cached.hasOlder
        messages = cached.messages
        loadingState = .loaded
    }

    func load(settleDelay: Duration = .zero) async {
        if messages.isEmpty { loadingState = .loading }
        async let settled: Void = Self.sleep(settleDelay)
        do {
            let latest = try await fetchLatest()
            await settled
            apply(latest)
            loadingState = .loaded
            // The two follow-up chains are independent of each other — running
            // them concurrently collapses the old 4-deep serial tail
            // (mark-read → true-up → listing-id → listing) to one parallel
            // round of RTTs. mark-read stays AFTER a successful fetch so a
            // failed load can't clear the unread dot.
            async let readChain: Void = runMarkReadChain()
            async let listingChain: Void = resolveLinkedListing()
            _ = await (readChain, listingChain)
        } catch {
            debugLog("[ConversationVM] load: \(error)")
            await settled
            loadingState.fail(error, ifEmpty: messages.isEmpty)
        }
    }

    /// The newest messages as the server has them, plus what was on screen
    /// when they were asked for (so `apply` can tell rows the server no longer
    /// has from rows added while the request ran).
    private struct Latest {
        var messages: [ChatMessage]
        let known: Set<String>
        /// Reaches back to a row already on screen, or to the thread's start.
        var joins: Bool
        var hasMoreBefore: Bool
    }

    /// Fetches the newest page — and, after a long absence, the pages before
    /// it until they meet the rows on screen, so no stretch in between is
    /// skipped (paging further back goes by count and would never fill it).
    private func fetchLatest() async throws -> Latest {
        let known = Set(messages.map(\.id).filter { !$0.hasPrefix("local-") })
        var rows: [ApiConvoMessage] = []
        var hasMoreBefore = true
        var joins = known.isEmpty
        for _ in 0 ..< Self.maxCatchUpPages {
            let page = try await service.getConvoMessages(convoId: convoId, limit: Self.pageSize, offset: rows.count)
            let have = Set(rows.map(\.messageId))
            rows += page.filter { !have.contains($0.messageId) }
            hasMoreBefore = page.count == Self.pageSize
            joins = joins || !hasMoreBefore || page.contains { known.contains($0.messageId) }
            if joins { break }
        }
        return Latest(messages: await mapAll(rows).sorted { $0.createdAt < $1.createdAt },
                      known: known, joins: joins, hasMoreBefore: hasMoreBefore)
    }

    /// How far back to look for the rows on screen before starting over from
    /// the newest messages.
    private static let maxCatchUpPages = 4

    /// Merges fetched messages into the thread in one step (no suspension, so
    /// a send or another merge can't slip in between and duplicate a row).
    /// Keeps unsent rows, anything added while the fetch ran, and the earlier
    /// pages already loaded.
    private func apply(_ latest: Latest) {
        let fetched = Set(latest.messages.map(\.id))
        let oldest = latest.messages.first?.createdAt ?? .distantFuture
        var keptEarlier = false
        let kept = messages.filter { m in
            if fetched.contains(m.id) { return false }
            if m.id.hasPrefix("local-") || !latest.known.contains(m.id) { return true }
            // Older than what was fetched — kept only if the two stretches meet.
            guard latest.joins, m.createdAt < oldest else { return false }
            keptEarlier = true
            return true
        }
        if !keptEarlier { hasOlder = latest.hasMoreBefore }
        let merged = (kept + latest.messages).sorted { $0.createdAt < $1.createdAt }
        if merged != messages { messages = merged }
    }

    /// mark-read + dot/badge true-up (their internal order is a real dependency).
    private func runMarkReadChain() async {
        try? await service.markConvoRead(convoId: convoId)
        PushNotificationManager.shared.clearDeliveredNotifications(convoId: convoId)
        // markConvoRead has completed — the store zeroes the row and
        // trues up dots + app badge from the single unread pipeline.
        inbox?.threadMarkedRead(convoId: convoId)
    }

    /// Best-effort: resolve the listing this thread was opened from
    /// (one cheap id lookup; full fetch only for listing conversations).
    private func resolveLinkedListing() async {
        if linkedListing == nil,
           let listingId = try? await service.getConvoListingId(convoId: convoId),
           let listing = try? await service.getListing(listingId: listingId) {
            linkedListing = listing
        }
    }

    /// Messages per page — the first load, each earlier page, and the poll.
    static let pageSize = 50

    /// Prepends the next page of older messages. The RPC pages newest-first by
    /// offset, so messages that arrived since the first load shift the window
    /// and can re-deliver a few already shown — deduped by id (never a gap).
    func loadOlder() async {
        guard hasOlder, !isLoadingOlder else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        let loaded = messages.filter { !$0.id.hasPrefix("local-") }.count
        do {
            let rows = try await service.getConvoMessages(convoId: convoId, limit: Self.pageSize, offset: loaded)
            hasOlder = rows.count == Self.pageSize
            let existing = Set(messages.map(\.id))
            let older = await mapAll(rows).filter { !existing.contains($0.id) }
            messages = (older + messages).sorted { $0.createdAt < $1.createdAt }
        } catch {
            debugLog("[ConversationVM] loadOlder: \(error)")
        }
    }

    private static func sleep(_ duration: Duration) async {
        guard duration > .zero else { return }
        try? await Task.sleep(for: duration)
    }

    /// Matches the server-side `convo_messages.content` length cap (defence in depth;
    /// the server CHECK is authoritative since a raw RPC call bypasses the client).
    static let maxMessageLength = InputLimits.message

    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines).capped(at: Self.maxMessageLength)
        guard !text.isEmpty, !isSending, composerReady, collabRequestGate == nil else { return }
        draft = ""
        isSending = true

        let tempId = "local-\(UUID().uuidString)"
        let sentAt = Date()
        messages.append(ChatMessage(id: tempId, text: text, isFromMe: true, createdAt: sentAt,
                                    type: "message", isAttachment: false, attachmentURL: nil,
                                    attachmentType: nil, attachmentName: nil, pending: true))

        do {
            let newId = try await service.sendMessage(convoId: convoId, content: text)
            // The 4s poll can merge the server copy before this returns —
            // renaming the temp row too would duplicate the message (and its
            // SwiftUI id), so just drop the temp row then.
            if messages.contains(where: { $0.id == newId }) {
                messages.removeAll { $0.id == tempId }
            } else if let i = messages.firstIndex(where: { $0.id == tempId }) {
                messages[i] = ChatMessage(id: newId, text: text, isFromMe: true, createdAt: sentAt,
                                          type: "message", isAttachment: false, attachmentURL: nil,
                                          attachmentType: nil, attachmentName: nil, pending: false)
            }
            inbox?.threadLatestChanged(convoId: convoId, preview: text, at: sentAt, fromMe: true)
            // The sent text is gone from the composer; whatever's typed since
            // (maybe after leaving the thread mid-send) is the draft now —
            // clearing the stored draft here used to wipe it.
            inbox?.setDraft(draft, for: convoId)
        } catch {
            debugLog("[ConversationVM] send: \(error)")
            messages.removeAll { $0.id == tempId }
            restoreDraft(text)
            await handleCollabGateRejection(error)
        }
        isSending = false
    }

    /// Puts unsent text back in the composer, ahead of anything typed since —
    /// and in the stored draft, in case the screen has closed.
    private func restoreDraft(_ text: String) {
        draft = [text, draft].filter { !$0.isEmpty }.joined(separator: "\n").capped(at: Self.maxMessageLength)
        inbox?.setDraft(draft, for: convoId)
    }

    /// The server is authoritative on the collab gate, so it can refuse a send
    /// the UI thought was fine — the recipient may have declined mid-compose.
    /// Re-loading pulls the new request status, which swaps the composer for the
    /// explanation instead of leaving a silent failure.
    private func handleCollabGateRejection(_ error: Error) async {
        let detail = error.serverRawDetail
        guard detail.contains("collab_request_")
        else { return }
        await load()
    }

    /// Uploads + sends an attachment (with an optional caption from the draft).
    /// False when it wasn't sent: the caption is back in the composer, and the
    /// caller restages the file.
    /// Mirrors the server's `send_message_with_attachment` MIME allowlist so the
    /// client rejects unsupported files up front instead of uploading then failing.
    static let allowedAttachmentTypes: Set<String> = [
        "image/jpeg", "image/png", "image/webp", "image/gif",
        "audio/mpeg", "audio/wav", "audio/x-wav", "audio/aac", "audio/mp4", "audio/flac", "audio/ogg",
        "video/mp4", "video/quicktime", "video/webm",
        "application/pdf", "text/plain", "application/zip",
        "application/msword",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    ]

    @discardableResult
    func sendAttachment(data: Data, fileName: String, fileType: String, caption: String) async -> Bool {
        // An attachment is a message: same gate, checked before the upload so a
        // blocked send never puts bytes in storage.
        guard let userId = currentUserId, !isSending, composerReady, collabRequestGate == nil else {
            restoreDraft(caption)
            return false
        }

        // Strip EXIF/GPS from still images by re-encoding to JPEG off the main
        // thread. (Avatars/covers already do this; the DM path previously shipped
        // the original bytes, leaking any embedded location.) Animated GIFs are left
        // intact. Normalising to JPEG also brings iPhone HEIC photos into the
        // server's allowlist. An image that won't decode is refused rather than
        // sent with its metadata.
        var uploadData = data
        var uploadName = fileName
        var uploadType = fileType
        if fileType.hasPrefix("image"), fileType != "image/gif" {
            guard let cleaned = await Task.detached(priority: .userInitiated, operation: {
                ImageSanitizer.jpegStrippingMetadata(data)
            }).value else {
                attachmentError = "Couldn't read that image."
                restoreDraft(caption)
                return false
            }
            uploadData = cleaned
            uploadName = (fileName as NSString).deletingPathExtension + ".jpg"
            uploadType = "image/jpeg"
        } else if fileType == "video/mp4" || fileType == "video/quicktime" {
            // Camera-roll videos carry location + device metadata too. Re-muxed
            // without it (no quality loss); unreadable → refused, not sent raw.
            let named = (fileName as NSString).pathExtension.lowercased()
            let ext = named.isEmpty ? (fileType == "video/mp4" ? "mp4" : "mov") : named
            guard let cleaned = await VideoTranscoder.removingMetadata(data, fileExtension: ext) else {
                attachmentError = "Couldn't read that video."
                restoreDraft(caption)
                return false
            }
            uploadData = cleaned
            // Matches the container removingMetadata wrote.
            let mp4 = ext == "mp4" || ext == "m4v"
            uploadName = (fileName as NSString).deletingPathExtension + (mp4 ? ".mp4" : ".mov")
            uploadType = mp4 ? "video/mp4" : "video/quicktime"
        }

        let maxBytes = StorageBucket.messageAttachments.maxUploadBytes
        guard uploadData.count <= maxBytes else {
            attachmentError = FileTooLargeError(maxBytes: maxBytes).localizedDescription
            restoreDraft(caption)
            return false
        }
        guard Self.allowedAttachmentTypes.contains(uploadType) else {
            attachmentError = "That file type isn't supported."
            restoreDraft(caption)
            return false
        }

        let text = caption.trimmingCharacters(in: .whitespacesAndNewlines).capped(at: Self.maxMessageLength)
        isSending = true
        defer { isSending = false }
        let tempId = "local-\(UUID().uuidString)"
        let sentAt = Date()
        messages.append(ChatMessage(id: tempId, text: text, isFromMe: true, createdAt: sentAt,
                                    type: "message", isAttachment: true, attachmentURL: nil,
                                    attachmentType: uploadType, attachmentName: uploadName, pending: true))

        do {
            let path = try await service.uploadMessageAttachment(
                convoId: convoId, userId: userId, fileName: uploadName, data: uploadData, fileType: uploadType
            )
            let newId = try await service.sendMessageWithAttachment(
                convoId: convoId, content: text, fileUrl: path, fileType: uploadType,
                fileName: uploadName, fileSize: uploadData.count
            )
            let signed = (await storage.signAttachmentUrls(paths: [path])).first ?? nil
            // Same poll race as `send()`: the server copy may already be merged.
            if messages.contains(where: { $0.id == newId }) {
                messages.removeAll { $0.id == tempId }
            } else if let i = messages.firstIndex(where: { $0.id == tempId }) {
                messages[i] = ChatMessage(id: newId, text: text, isFromMe: true, createdAt: sentAt,
                                          type: "message", isAttachment: true,
                                          attachmentURL: signed.flatMap { URL(string: $0) },
                                          attachmentType: uploadType, attachmentName: uploadName, pending: false,
                                          attachmentPath: path)
            }
            let label = text.isEmpty ? Self.attachmentLabel(uploadType) : text
            inbox?.threadLatestChanged(convoId: convoId, preview: label, at: sentAt, fromMe: true)
            return true
        } catch {
            debugLog("[ConversationVM] sendAttachment: \(error)")
            messages.removeAll { $0.id == tempId }
            attachmentError = "Couldn't send the attachment."
            restoreDraft(caption)
            await handleCollabGateRejection(error)
            return false
        }
    }

    /// Fallback poll while the thread is on screen. New messages normally
    /// arrive through `mergeLatestNow()` on the realtime event (InboxStore);
    /// this catches missed events (socket gaps, backgrounding) and request-
    /// status flips. Was a 4s poll refetching 50 rows forever.
    func startPolling() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(15))
            if Task.isCancelled { break }
            // Sitting in another tab's stack: caught up on return.
            guard isVisible else { continue }
            await mergeLatestNow()
        }
    }

    private var isMerging = false
    private var mergeAgain = false

    /// Merges the newest page now — the realtime path. Calls that land while
    /// one is running fold into a single follow-up run: two overlapping
    /// merges would each append the same new rows (duplicates).
    func mergeLatestNow() async {
        guard loadingState == .loaded else { return } // the first load brings them
        if isMerging { mergeAgain = true; return }
        isMerging = true
        defer { isMerging = false }
        repeat {
            mergeAgain = false
            await mergeLatest()
        } while mergeAgain && !Task.isCancelled
    }

    private func mergeLatest() async {
        guard let latest = try? await fetchLatest() else { return }
        let before = Set(messages.map(\.id))
        apply(latest)
        let fresh = latest.messages.filter { !before.contains($0.id) }

        await refreshAttachmentLinks()

        guard !fresh.isEmpty else { return }
        // Keep the list row's preview/order live while the thread is open.
        if let last = messages.last {
            let label = last.text.isEmpty ? Self.attachmentLabel(last.attachmentType ?? "") : last.text
            inbox?.threadLatestChanged(
                convoId: convoId, preview: label, at: last.createdAt,
                fromMe: last.isFromMe, messageType: last.type
            )
        }
        if fresh.contains(where: { !$0.isFromMe }) {
            if isVisible {
                await runMarkReadChain()
            } else {
                // Arrived under a pushed page / in a background tab: stays
                // unread until the thread is actually seen.
                unreadWhileHidden = true
            }
        }
    }

    /// The thread is on screen — not covered by a pushed page or sitting in
    /// another tab's stack (its view and realtime handlers stay alive there).
    /// Only a visible thread polls and marks messages read.
    @ObservationIgnored var isVisible = false {
        didSet {
            guard isVisible, unreadWhileHidden else { return }
            unreadWhileHidden = false
            Task { await runMarkReadChain() }
        }
    }

    @ObservationIgnored private var unreadWhileHidden = false

    /// Preview label for an attachment-only message (mirrors the list mapping).
    private static func attachmentLabel(_ type: String) -> String {
        switch type.lowercased() {
        case let t where t.hasPrefix("image"): "Image"
        case let t where t.hasPrefix("audio"): "Audio"
        case let t where t.hasPrefix("video"): "Video"
        default: "Attachment"
        }
    }

    /// Maps rows to chat messages: signs attachment paths (through the shared
    /// signed-URL memo — a local lookup unless a link is new or nearing expiry)
    /// and batch-resolves any collab-request track references into cards.
    private func mapAll(_ rows: [ApiConvoMessage]) async -> [ChatMessage] {
        let paths: [String?] = rows.map { ($0.attachment ?? false) ? $0.attachmentUrl : nil }
        let signed = await storage.signAttachmentUrls(paths: paths)
        let tracks = await resolveSharedTracks(rows)
        return rows.enumerated().map { idx, m in map(m, signedURL: signed[idx], tracks: tracks) }
    }

    /// Signed attachment links expire after an hour, so an open thread re-resolves
    /// EVERY loaded attachment each poll (earlier pages too, not just the latest
    /// page the poll fetched). Through the shared memo that's a local lookup until
    /// a link nears expiry, then one batched re-sign — no dead links on screen.
    private func refreshAttachmentLinks() async {
        let paths = Array(Set(messages.compactMap(\.attachmentPath)))
        guard !paths.isEmpty else { return }
        let signed = await storage.signAttachmentUrls(paths: paths.map { Optional($0) })
        var byPath: [String: URL] = [:]
        for (path, link) in zip(paths, signed) {
            if let link, let url = URL(string: link) { byPath[path] = url }
        }
        for i in messages.indices {
            guard let path = messages[i].attachmentPath, let url = byPath[path],
                  messages[i].attachmentURL != url else { continue }
            messages[i].attachmentURL = url
        }
    }

    /// Resolves every distinct referenced track id, fetching only the ones not
    /// already cached (so the 4s poll doesn't re-fetch unchanged tracks).
    private func resolveSharedTracks(_ rows: [ApiConvoMessage]) async -> [String: SharedTrack] {
        let ids = Set(rows.flatMap { $0.requestMetadata?.trackIds ?? [] })
        let missing = ids.filter { sharedTrackCache[$0] == nil }
        if !missing.isEmpty, let fetched = try? await service.getTracksByIds(Array(missing)) {
            for t in fetched {
                sharedTrackCache[t.trackId] = SharedTrack(
                    id: t.trackId,
                    title: t.title ?? "Track",
                    artist: t.artistUsername,
                    coverURL: storage.resolveTrackUrl(t.coverUrl).flatMap { URL(string: $0) },
                    audioURL: storage.trackMediaURL(t.audioUrl),
                    artistUserId: t.artistUserId
                )
            }
        }
        return sharedTrackCache
    }

    private func map(_ m: ApiConvoMessage, signedURL: String?, tracks: [String: SharedTrack]) -> ChatMessage {
        let type = m.messageType ?? "message"
        let isAttachment = m.attachment ?? false
        let shared = (m.requestMetadata?.trackIds ?? []).compactMap { tracks[$0] }
        return ChatMessage(
            id: m.messageId,
            text: m.content ?? "",
            // Case-insensitive: UUIDs are case-insensitive by spec, and the two
            // sides can differ in case (Postgres text is lowercase; some SDK paths
            // yield uppercase).
            isFromMe: type != "system" && m.userId != nil && m.userId?.lowercased() == currentUserId?.lowercased(),
            createdAt: MessageTime.parse(m.createdAt) ?? Date(),
            type: type,
            isAttachment: isAttachment,
            attachmentURL: signedURL.flatMap { URL(string: $0) },
            attachmentType: m.attachmentType,
            attachmentName: m.attachmentName,
            sharedTracks: shared,
            requestId: m.requestId,
            requestStatus: m.requestStatus,
            requestFromUserId: m.requestFromUserId,
            attachmentPath: isAttachment ? m.attachmentUrl : nil
        )
    }

    /// Accepts or declines a collab request, updating the bubble in place.
    func respondToRequest(_ message: ChatMessage, accept: Bool) async {
        guard let requestId = message.requestId, message.isPendingRequest else { return }
        // Optimistic: flip the status now, revert on failure.
        let previous = message.requestStatus
        setRequestStatus(message.id, accept ? "accepted" : "rejected")
        do {
            if accept {
                try await service.acceptRequest(requestId: requestId, from: otherUserId)
            } else {
                try await service.rejectRequest(requestId: requestId, from: otherUserId)
            }
            // The Requests bucket and any mounted profile's collab badge
            // re-derive from the shared stores. This thread IS the pair's DM,
            // so an accept also hands the profile its "Message" deep-link.
            if accept { Haptics.success() }
            inbox?.requestStatusChanged(convoId: convoId, status: accept ? "accepted" : "rejected")
            if let otherUserId {
                social?.recordCollabAnswer(accepted: accept, from: otherUserId)
                social?.setCollabStatus(
                    accept ? "accepted" : "none",
                    userId: otherUserId,
                    convoId: accept ? convoId : nil
                )
            }
        } catch {
            debugLog("[ConversationVM] respondToRequest: \(error)")
            setRequestStatus(message.id, previous)
        }
    }

    /// Takes back my own pending collab request: the card reads "withdrawn"
    /// and the thread opens as a normal DM. Optimistic, rolled back on failure.
    /// Returns whether it went through (the caller toasts).
    func withdrawRequest(_ message: ChatMessage) async -> Bool {
        guard let requestId = message.requestId, message.isFromMe, message.isPendingRequest else { return false }
        let previous = message.requestStatus
        setRequestStatus(message.id, "withdrawn")
        do {
            try await service.withdrawCollabRequest(requestId: requestId, to: otherUserId)
            inbox?.requestStatusChanged(convoId: convoId, status: "withdrawn")
            if let otherUserId {
                social?.setCollabStatus("none", userId: otherUserId, convoId: nil)
            }
            return true
        } catch {
            debugLog("[ConversationVM] withdrawRequest: \(error)")
            setRequestStatus(message.id, previous)
            return false
        }
    }

    private func setRequestStatus(_ messageId: String, _ status: String?) {
        guard let i = messages.firstIndex(where: { $0.id == messageId }) else { return }
        messages[i].requestStatus = status
    }
}
