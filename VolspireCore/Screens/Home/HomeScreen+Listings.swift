//
//  HomeScreen+Listings.swift
//  Volspire
//
//  The Listings tab (web HomeSocialColumn / ListingsBoard): the shared
//  FilterBar (Saved + categories), then the board as post cards — hottest
//  first (engagement + recency, `get_listings_feed`), loading more as you
//  scroll. Categories filter on the server; Saved swaps in your saved
//  listings (ListingsStore), narrowed by any picked categories on device.
//  Saved state also shows on each card's bookmark. The header's search
//  runs the server's listing search (`search_listings`).
//

import DesignSystem
import Services
import SwiftUI

extension HomeScreen {
    /// Every listing category, for the shared FilterBar.
    private var categoryFilterOptions: [FilterOption] {
        listingCategories.map { FilterOption(id: $0.id, label: $0.label, icon: $0.icon) }
    }

    /// The picked categories (the selection minus Saved).
    private var pickedCategories: Set<String> { listingFilter.subtracting([FilterBar.savedId]) }
    private var showsSavedListings: Bool { listingFilter.contains(FilterBar.savedId) }

    /// The board slice for the picked categories (the whole board when none).
    private var listingPage: ListingsStore.ListingsPage { listingsStore.page(for: pickedCategories) }

    /// Saved listings in the picked categories (all of them when none).
    private var savedListingRows: [ApiListing] {
        let rows = listingsStore.savedListings
        return pickedCategories.isEmpty ? rows : rows.filter { pickedCategories.contains($0.category) }
    }

    var listingsTab: some View {
        tabScroll(.listings, refresh: { await refreshTab(.listings) }) {
            VStack(alignment: .leading, spacing: 0) {
                if boardSearchOpen {
                    BoardSearchField(text: $boardQuery) {
                        withAnimation(.smooth(duration: 0.22)) { boardSearchOpen = false; boardQuery = "" }
                    }
                    .padding(.bottom, 12)
                    .transition(.blurFade(y: -10))
                }
                // Categories combine: a listing in any picked one shows.
                FilterBar(
                    sectionTitle: "Categories",
                    options: categoryFilterOptions,
                    quick: ["vocalist", "producer", "beatmaker", "instrumentalist"],
                    showsSaved: true,
                    selection: $listingFilter,
                    noun: "listings"
                )
                .padding(.bottom, 12)
                .blurArrive(1, pace: .quick)
                // Category filtering is server-side (the board pages) — fetch
                // the picked categories' first page. (Saved filters on device.)
                .onChange(of: listingFilter) { _, picked in
                    Task { await listingsStore.setFilter(picked.subtracting([FilterBar.savedId])) }
                }
                .task { await listingsStore.loadSavedIfNeeded() }
                // Fresh sign-in: once the first page has answered, the board
                // settles in (a beat later, so the cards mount unarrived).
                .onChange(of: listingPage.loaded || listingPage.failed, initial: true) { _, ready in
                    guard freshSignIn, ready, !boardArrived else { return }
                    DispatchQueue.main.async { boardArrived = true }
                }

                if !searchTerm.isEmpty {
                    searchResults
                } else if showsSavedListings {
                    savedListingsContent
                        .loadingCrossfade(listingsStore.savedListingsLoaded)
                } else {
                    listingsContent
                        .loadingCrossfade(listingPage.loaded)
                }
            }
        }
    }

    /// The Saved filter: your saved listings (in the picked categories), as
    /// the board's cards. Un-saving one drops it here in place.
    @ViewBuilder
    private var savedListingsContent: some View {
        if !listingsStore.savedListingsLoaded && listingsStore.savedListingsFailed {
            LoadErrorView(icon: .bookmark, title: "Couldn't load saved listings") {
                Task { await listingsStore.refreshSaved() }
            }
            .padding(.top, 40)
        } else if !listingsStore.savedListingsLoaded {
            ListingPostCardSkeleton().padding(.horizontal, -8)
        } else if savedListingRows.isEmpty {
            HomeEmpty(title: pickedCategories.isEmpty ? "No saved listings" : "No saved listings here",
                      message: "Tap the bookmark on a listing to keep it here.") {
                GhostListingCards()
            }
            .padding(.vertical, -8)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(Array(savedListingRows.enumerated()), id: \.element.id) { i, listing in
                    ListingPostCard(listing: listing, respondInSheet: true, horizontalInset: 8,
                                    showsMatch: !pickedCategories.isEmpty,
                                    showsDivider: i < savedListingRows.count - 1).staggeredAppear(i, in: "explore.savedListings")
                }
            }
            .padding(.horizontal, -8)
            .animation(.easeInOut(duration: 0.25), value: savedListingRows.map(\.listingId))
        }
    }

    /// The search text, trimmed and lowercased ("" = not searching).
    private var searchTerm: String {
        boardSearchOpen ? boardQuery.trimmingCharacters(in: .whitespaces).lowercased() : ""
    }

    /// Searching: the server's listing search (`search_listings`), in the
    /// picked categories — title / description / tags / category / @handle.
    private var searchResults: some View {
        BoardSearchResults(term: boardQuery.trimmingCharacters(in: .whitespaces),
                           categories: pickedCategories)
    }

    @ViewBuilder
    private var listingsContent: some View {
        let page = listingPage
        if page.failed && page.rows.isEmpty {
            LoadErrorView(icon: .megaphone, title: "Couldn't load listings") {
                Task { await refreshTab(.listings) }
            }
            .padding(.top, 40)
        } else if !page.loaded {
            ListingPostCardSkeleton().padding(.horizontal, -8)
        } else if page.rows.isEmpty {
            HomeEmpty(title: pickedCategories.isEmpty ? "No open listings"
                          : (pickedCategories.count == 1 ? "Nothing in this category yet" : "Nothing in these categories yet"),
                      message: "Post what you're looking for and it shows up here.") {
                GhostListingCards()
            }
            .padding(.vertical, -8)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(Array(page.rows.enumerated()), id: \.element.id) { i, listing in
                    ListingPostCard(listing: listing, respondInSheet: true, horizontalInset: 8,
                                    showsMatch: !pickedCategories.isEmpty,
                                    showsDivider: i < page.rows.count - 1)
                        .modifier(BoardCardEntrance(index: i, fresh: freshSignIn))
                }
                PageFooter(hasMore: page.hasMore, failed: page.pageFailed, rowCount: page.rows.count) {
                    await listingsStore.loadMore(categories: pickedCategories)
                }
            }
            // Cards run wider than the page's text column.
            .padding(.horizontal, -8)
        }
    }
}

/// A board card's entrance: after a fresh sign-in, the signup's blur-fade in
/// the board's stagger (`blurArrive`, after the title and filters); otherwise
/// the usual light fade-and-rise.
private struct BoardCardEntrance: ViewModifier {
    let index: Int
    let fresh: Bool

    func body(content: Content) -> some View {
        if fresh {
            content.blurArrive(2 + min(index, 8), y: 16, pace: .quick)
        } else {
            content.staggeredAppear(index, in: "explore.listings")
        }
    }
}

/// The Board's listing search field (the Messages search field's look).
private struct BoardSearchField: View {
    @Binding var text: String
    let onClose: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            LucideIcon(.search, .md).foregroundStyle(Color.vText3)
            TextField("", text: $text, prompt: Text("Search collab listings…").foregroundStyle(Color.vText3))
                .font(.appBody)
                .foregroundStyle(Color.vText)
                .tint(Color.vText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
            Button(action: onClose) {
                LucideIcon(.x, .md)
                    .foregroundStyle(Color.vText3)
                    .frame(width: 28, height: 28)
                    .minimumHitArea(for: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close search")
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(height: 40)
        .background(focused ? Color.vFieldFocus : Color.vField,
                    in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .onAppear { focused = true }
    }
}

/// The Board's search results: `search_listings` for the text (after a
/// short pause in typing), paged in as you scroll, as the board's cards.
private struct BoardSearchResults: View {
    let term: String
    let categories: Set<String>

    @Environment(Dependencies.self) private var dependencies
    @State private var rows: [ApiListing] = []
    @State private var loaded = false
    @State private var failed = false
    @State private var pageFailed = false
    @State private var hasMore = false
    private static let page = 20

    private var key: String { term.lowercased() + "|" + categories.sorted().joined(separator: ",") }

    var body: some View {
        Group {
            if !loaded {
                ListingPostCardSkeleton().padding(.horizontal, -8)
            } else if failed && rows.isEmpty {
                LoadErrorView(icon: .search, title: "Couldn't search listings") {
                    Task { await search() }
                }
                .padding(.top, 40)
            } else if rows.isEmpty {
                HomeEmpty(title: "No listings match \u{201C}\(term)\u{201D}",
                          message: "Try a role, a genre or someone's @handle.") {
                    GhostListingCards()
                }
                .padding(.vertical, -8)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, listing in
                        ListingPostCard(listing: listing, respondInSheet: true, horizontalInset: 8,
                                        showsMatch: !categories.isEmpty,
                                        showsDivider: i < rows.count - 1)
                    }
                    PageFooter(hasMore: hasMore, failed: pageFailed, rowCount: rows.count) {
                        await loadMore()
                    }
                }
                .padding(.horizontal, -8)
            }
        }
        // A new term / category set: a fresh search, a beat after typing stops.
        .task(id: key) {
            loaded = false
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await search()
        }
    }

    private func search() async {
        do {
            let found = try await dependencies.supabaseService.searchListings(
                query: term, categories: categories, limit: Self.page, offset: 0)
            guard !Task.isCancelled else { return }
            rows = found
            hasMore = found.count == Self.page
            failed = false
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
        loaded = true
    }

    private func loadMore() async {
        guard hasMore else { return }
        do {
            let more = try await dependencies.supabaseService.searchListings(
                query: term, categories: categories, limit: Self.page, offset: rows.count)
            let have = Set(rows.map(\.id))
            rows += more.filter { !have.contains($0.id) }
            hasMore = more.count == Self.page
            pageFailed = false
        } catch {
            pageFailed = true
        }
    }
}
