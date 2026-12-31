//
//  ListingPostCard.swift
//  Volspire
//
//  THE listing card, wherever listings are listed (web `ListingCard` in
//  listing-post-cards.tsx): the Home Listings tab, the Collab tab's preview,
//  the board and a profile's Listings tab. A flat feed row (no card fill —
//  rows are split by hairlines, like the rest of the app's lists), full
//  width: "Category · age", the author under it, the ask as the headline,
//  the full body, up to two playable clips, then a footer — replies on
//  the left, the one labelled action (Respond) then Save on the right. The
//  whole row opens the listing; the buttons do their own thing.
//
//  Save state comes from the shared ListingsStore (the viewer's saved-listings
//  list, with its optimistic overrides), so a save here shows on the detail
//  page and vice versa.
//

import DesignSystem
import Services
import SwiftUI

struct ListingPostCard: View {
    let listing: ApiListing
    /// Respond action (opens the respond composer). Nil = the card's Reply
    /// opens the listing detail, where Respond lives. Never shown on your own
    /// listing (the RPC rejects it anyway).
    var onRespond: (() -> Void)? = nil
    /// The reply icon opens the respond sheet right here (Home) instead of
    /// the listing page. A repeat response lands in the same DM.
    var respondInSheet = false
    /// Inside padding left/right — the Home feed runs it tighter.
    var horizontalInset: CGFloat = 20
    /// A category filter is on: the category shows as a pill (what it
    /// matched), not grey byline text.
    var showsMatch = false
    /// The hairline under the row — off for a list's last row.
    var showsDivider = true

    @Environment(Router.self) private var router
    @Environment(ListingsStore.self) private var listingsStore
    @Environment(Dependencies.self) private var dependencies
    @State private var showRespond = false
    @State private var isResponding = false

    private var isOwn: Bool {
        guard let me = dependencies.authManager.currentUserId else { return false }
        return listing.author.userId.lowercased() == me.lowercased()
    }

    private var saved: Bool {
        listingsStore.isSaved(listing.listingId, fallback: listing.viewerHasSaved)
    }

    /// Clips shown on the card before "+N more".
    private static let clipsInFeed = 2
    private static let storage = StorageService()

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                // "Category · age", who posted it, then the ask.
                meta
                author
                    .padding(.top, 8)
                // The full ask — never truncated.
                Text(listing.title)
                    .font(.geist(17, weight: .semibold))
                    .foregroundStyle(Color.vText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 10)

                if let desc = listing.description, !desc.isEmpty {
                    // The full description — never truncated.
                    Text(desc)
                        .font(.appSubheadline)
                        .foregroundStyle(Color.vText2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }

                if !listing.attachments.isEmpty {
                    clips.padding(.top, 12)
                }

                footer.padding(.top, 12)
            }
        }
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, 16)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle().fill(Color.vDivider).frame(height: 0.5)
                    .padding(.horizontal, horizontalInset)
            }
        }
        .contentShape(.rect)
        .onTapGesture { router.navigateToCollabListing(listing) }
        // Feed rows carry no viewer flags — warm the saved list once so the
        // bookmarks are right (guarded: a no-op after the first load).
        .task { await listingsStore.loadSavedIfNeeded() }
        .sheet(isPresented: $showRespond) {
            RespondSheet(author: listing.author, listingTitle: listing.title, isSending: isResponding) { message in
                await respond(message)
            }
        }
    }

    /// Sends the response, then opens the DM it started. Returns an error
    /// string on failure (the sheet shows it), nil on success.
    private func respond(_ message: String) async -> String? {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Write a message first." }
        isResponding = true
        defer { isResponding = false }
        do {
            let convoId = try await dependencies.supabaseService.respondToListing(listingId: listing.listingId, message: trimmed)
            listingsStore.listingResponded(listing.listingId, convoId: convoId)
            Haptics.success()
            showRespond = false
            router.navigateToConversation(ActiveConversation(
                convoId: convoId,
                otherUserId: listing.author.userId,
                username: listing.author.username,
                avatarURL: listing.author.profileImageUrl
            ))
            return nil
        } catch {
            return ListingDetailViewModel.respondError(error)
        }
    }

    // MARK: - Header

    /// "Category · 2d" — or, with a category filter on, the category as the
    /// pill it matched.
    private var meta: some View {
        HStack(spacing: 4) {
            if showsMatch {
                MatchPill(label: listing.categoryLabel, icon: listing.categoryIcon)
            } else {
                Text(listing.categoryLabel)
                    .font(.appCaptionMedium)
                    .foregroundStyle(Color.vText2)
            }
            Text("· \(MessageTime.ago(MessageTime.parse(listing.createdAt)))")
                .font(.appCaption)
                .foregroundStyle(Color.vText3)
            // Yours, kept out of discovery (only you get this flag).
            if listing.hiddenFromDiscovery == true {
                Text("· Hidden")
                    .font(.appCaptionMedium)
                    .foregroundStyle(Color.vText3)
                    .accessibilityLabel("Hidden from discovery")
            }
        }
        .lineLimit(1)
    }

    private var saveButton: some View {
        // Saved = the filled bookmark in the saved colour.
        CardActionIcon(icon: saved ? .bookmarkFill : .bookmark, active: saved,
                       activeColor: .vSaved, size: 24) {
            let next = !saved
            Task { await listingsStore.setSaved(next, listing: listing) }
        }
        .accessibilityLabel(saved ? "Saved" : "Save")
    }

    // MARK: - Clips

    /// Up to two clips, playable right on the card (the listing page's
    /// player); the rest are a tap away. Taps inside don't open the listing.
    private var clips: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 8) {
                ForEach(Array(listing.attachments.prefix(Self.clipsInFeed).enumerated()), id: \.offset) { idx, clip in
                    if let path = clip.fileUrl, let str = Self.storage.resolveTrackUrl(path), let url = URL(string: str) {
                        AudioAttachmentPlayer(url: url, name: clip.title ?? "Clip \(idx + 1)", fixedWidth: nil, showsMeta: false,
                                              seeksOnlyWhilePlaying: true)
                    }
                }
            }
            .contentShape(.rect)
            .onTapGesture {}
            let more = listing.attachments.count - Self.clipsInFeed
            if more > 0 {
                Button { router.navigateToCollabListing(listing) } label: {
                    Text("+\(more) more \(more == 1 ? "clip" : "clips")")
                        .font(.appCaptionMedium)
                        .foregroundStyle(Color.vText2)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Footer

    /// Who + replies on the left; Share and Respond on the right.
    /// The author — avatar + @username, under the category line.
    private var author: some View {
        Button { router.navigateToProfile(userId: listing.author.userId, username: listing.author.username, avatarURL: listing.author.profileImageUrl.flatMap { URL(string: $0) }) } label: {
            HStack(spacing: 6) {
                AvatarView(urlString: listing.author.profileImageUrl, name: listing.author.username, size: 20)
                Text("@\(listing.author.username)")
                    .font(.appCaptionMedium)
                    .foregroundStyle(Color.vText2)
                    .lineLimit(1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// Replies (or your views) on the left; Respond / Open chat + Save on the right.
    private var footer: some View {
        HStack(spacing: 12) {
            let count = listing.commentCount ?? 0
            if count > 0 {
                HStack(spacing: 5) {
                    LucideIcon(.messageCircle, size: 22)
                    Text(count.compactCount).monospacedDigit()
                }
                .font(.appSubheadlineMedium)
                .foregroundStyle(Color.vText3)
                .fixedSize()
                .accessibilityLabel("\(count) replies")
            }
            // Views are private to the author (the server only sends them
            // for your own listings).
            if isOwn, let views = listing.viewCount { ListingViewCount(count: views).fixedSize() }

            Spacer(minLength: 4)

            if !isOwn {
                if let convoId = listingsStore.convoId(for: listing) {
                    // Already responded: the chat it started, not a second
                    // response (the detail page's "Open chat").
                    Button {
                        router.navigateToConversation(ActiveConversation(
                            convoId: convoId,
                            otherUserId: listing.author.userId,
                            username: listing.author.username,
                            avatarURL: listing.author.profileImageUrl
                        ))
                    } label: {
                        CapsuleButtonLabel(title: "Open chat", style: .secondary, height: 32)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                } else {
                    Button {
                        if let onRespond { onRespond() }
                        else if respondInSheet { showRespond = true }
                        else { router.navigateToCollabListing(listing) }
                    } label: {
                        CapsuleButtonLabel(icon: .reply, title: "Respond", style: .primary, iconSize: .lg, height: 32)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }
            }
            // Save sits at the trailing end, after Respond / Open chat.
            saveButton
        }
        .frame(minHeight: 32)
    }
}

/// A listing's footer action (cards + the full listing page): a bare 22pt
/// glyph (no circle) in a 38pt tap target.
/// `active` draws it in full ink; `popOn` plays the 1 → 1.12 → 1 pop each
/// time it flips on (Save → Saved).
struct CardActionIcon: View {
    let icon: LucideIcon.Name
    var active: Bool = false
    /// The glyph's colour while `active` (full ink; the saved bookmark's red).
    var activeColor: Color = .vText
    var popOn: Bool = false
    /// Glyph size; the 38pt target grows with it (the detail page's footer
    /// uses a larger glyph than the cards).
    var size: CGFloat = 22
    let action: () -> Void

    @State private var popScale: CGFloat = 1

    var body: some View {
        Button(action: action) {
            // Between the old 20pt grey and the 24pt near-white try.
            Group {
                if icon == .bookmark || icon == .bookmarkFill {
                    // The shared save glyph (fill + pop + ripple on save).
                    SaveBookmarkIcon(saved: active, size: size)
                } else {
                    LucideIcon(icon, size: size)
                        .foregroundStyle(active ? activeColor : Color.inkText(0.78))
                }
            }
                .frame(width: size + 16, height: size + 16)
                .contentShape(.rect)
                .scaleEffect(popScale)
        }
        .buttonStyle(.plain)
        .onChange(of: popOn) { _, on in
            guard on else { return }
            withAnimation(.spring(duration: 0.16)) { popScale = 1.12 }
            withAnimation(.spring(duration: 0.16).delay(0.16)) { popScale = 1 }
        }
    }
}

/// Listing-row bones (web `ListingCards` loading state): three lines,
/// split by hairlines. Rows only — callers supply the
/// scroll container.
struct ListingPostCardSkeleton: View {
    var count = 3

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0 ..< count, id: \.self) { i in
                VStack(alignment: .leading, spacing: 10) {
                    Capsule().fill(Color.vSkeleton).frame(width: 96, height: 10)
                    Capsule().fill(Color.vSkeleton).frame(width: 220, height: 14)
                    Capsule().fill(Color.vSkeleton).frame(maxWidth: .infinity).frame(height: 10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 16)
                .overlay(alignment: .bottom) {
                    if i < count - 1 {
                        Rectangle().fill(Color.vDivider).frame(height: 0.5).padding(.horizontal, 8)
                    }
                }
            }
        }
        .shimmering()
    }
}

/// "👁 12 views" for the author of a listing — the board's view count is
/// private to them (`get_listings_feed` / `get_listing` send it only to the
/// author). One view per person per day.
struct ListingViewCount: View {
    let count: Int

    var body: some View {
        HStack(spacing: 4) {
            LucideIcon(.eye, .sm)
            Text(count == 1 ? "1 view" : "\(count.compactCount) views")
                .font(.appFootnote)
                .monospacedDigit()
        }
        .foregroundStyle(Color.vText3)
        .accessibilityElement(children: .combine)
    }
}
