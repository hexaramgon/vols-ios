//
//  PlaylistsScreen.swift
//  Volspire
//
//  The Playlists "see all" — an immersive, colour-washed header over a grid of
//  the user's playlists. Tap a card to open it; tap + (or the New card) to make one.
//

import DesignSystem
import Services
import SwiftUI

struct PlaylistsScreen: View {
    @Environment(Router.self) var router
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var libraryStore
    @State private var viewModel = PlaylistsViewModel()
    @State private var scrollY: CGFloat = 0

    private let gridColumns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
    private var heroHeight: CGFloat { ViewConst.safeAreaInsets.top + 122 }

    private var isLoading: Bool { libraryStore.playlistsLoadState == .loading && libraryStore.playlists.isEmpty }

    private var countText: String {
        let n = libraryStore.playlists.count
        return "\(n) playlist\(n == 1 ? "" : "s")"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                GeometryReader { geo in
                    let safeTop = ViewConst.safeAreaInsets.top
                    let stretch = max(0, geo.frame(in: .global).minY)
                    hero(height: heroHeight + stretch + safeTop)
                        .offset(y: -stretch - safeTop)
                }
                .frame(height: heroHeight)

                content
            }
            .padding(.bottom, 28)
        }
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in scrollY = y }
        .background(Color.vBase.ignoresSafeArea())
        .ignoresSafeArea(edges: .top)
        .navigationBarBackButtonHidden(true)
        .toolbarBackground(.hidden, for: .navigationBar)
        .overlay(alignment: .top) { collapsingTitleBar }
        .toolbar {
            // Our own glass circle — no second system glass around it.
            ToolbarItem(placement: .topBarLeading) { backButton }
                .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .principal) {
                Text("Playlists")
                    .font(.appHeadline)
                    .foregroundStyle(Color.vText)
                    .opacity(titleBarOpacity)
            }
        }
        .enableSwipeBack()
        .floatingAction(owner: "playlists", icon: .plus) { viewModel.showCreate = true }
        .refreshable { await libraryStore.refreshPlaylists() }
        .task {
            viewModel.library = libraryStore
            await libraryStore.loadPlaylistsIfNeeded()
        }
        .sheet(isPresented: $viewModel.showCreate) { createSheet }
    }

    private var backButton: some View {
        BackButton()
    }

    private var titleBarOpacity: Double {
        let start = heroHeight - 150
        let end = heroHeight - 80
        return Double(min(1, max(0, (scrollY - start) / (end - start))))
    }

    /// The iOS 26 soft scroll-edge blur, fading in as the hero scrolls away.
    private var collapsingTitleBar: some View {
        ScrollEdgeBackdrop()
            .frame(height: ViewConst.safeAreaInsets.top + ViewConst.headerBandHeight)
            .opacity(titleBarOpacity)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
    }
}

// MARK: - Hero

private extension PlaylistsScreen {
    func hero(height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            Color.vBase
            LinearGradient(
                stops: [
                    .init(color: Color.brand.opacity(0.42), location: 0),
                    .init(color: Color.brand.opacity(0.12), location: 0.42),
                    .init(color: Color.brand.opacity(0), location: 0.72),
                ],
                startPoint: .top, endPoint: .bottom
            )
            RadialGradient(colors: [Color.brand.opacity(0.18), Color.brand.opacity(0)], center: .topTrailing, startRadius: 0, endRadius: 200)
            GrainOverlay()

            VStack(alignment: .leading, spacing: 4) {
                Text("Playlists")
                    .font(.appTitleXL)
                    .foregroundStyle(Color.vText)
                // Always in the layout (just faded in) so its line is reserved —
                // gating it on load made the hero reflow + shift up when it appeared.
                Text(countText)
                    .font(.appFootnoteMedium)
                    .foregroundStyle(Color.vText2)
                    .opacity(isLoading ? 0 : 1)
            }
            .padding(.horizontal, ViewConst.screenPaddings)
            .padding(.bottom, 22)
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipped()
    }
}

// MARK: - Content

private extension PlaylistsScreen {
    @ViewBuilder
    var content: some View {
        if isLoading {
            skeletonGrid
        } else if case .error = libraryStore.playlistsLoadState, libraryStore.playlists.isEmpty {
            LoadErrorView { Task { await libraryStore.refreshPlaylists() } }
                .frame(minHeight: UIScreen.size.height * 0.5)
        } else {
            LazyVGrid(columns: gridColumns, spacing: 18) {
                ForEach(libraryStore.playlists) { card($0) }
            }
            .padding(.horizontal, ViewConst.gridPaddings)
            .padding(.top, 10)
        }
    }

    func card(_ playlist: ApiPlaylist) -> some View {
        PlaylistCard(playlist: playlist, coverURL: libraryStore.playlistCover(playlist.coverUrl)) {
            router.navigateToPlaylist(playlistId: playlist.playlistId, title: playlist.title)
        }
    }

    var skeletonGrid: some View {
        LazyVGrid(columns: gridColumns, spacing: 18) {
            ForEach(0 ..< 6, id: \.self) { _ in
                PlaylistCardSkeleton(line2Width: 60)
            }
        }
        .padding(.horizontal, ViewConst.gridPaddings)
        .padding(.top, 10)
        .skeletonPulse()
    }
}

// MARK: - Create sheet

private extension PlaylistsScreen {
    var createSheet: some View {
        PlaylistCreateSheet(viewModel: viewModel)
    }
}

/// The "New Playlist" form bound to a `PlaylistsViewModel` — one definition for
/// the Library rail and the Playlists grid, which presented identical sheets.
struct PlaylistCreateSheet: View {
    @Bindable var viewModel: PlaylistsViewModel

    var body: some View {
        ItemFormSheet(
            icon: .listMusic,
            title: "New Playlist",
            subtitle: "Give it a cover, name, and description",
            namePrompt: "Playlist name",
            name: $viewModel.newTitle,
            description: $viewModel.newDescription,
            cover: .init(data: $viewModel.newCoverData),
            actionTitle: "Create",
            busy: viewModel.isCreating,
            onSubmit: { await viewModel.create() }
        )
    }
}

#Preview {
    @Previewable @State var dependencies = Dependencies.stub
    @Previewable @State var playerController = PlayerController.stub
    PlaylistsScreen()
        .withRouter()
        .environment(dependencies)
        .environment(playerController)
        .environment(dependencies.libraryStore)
}
