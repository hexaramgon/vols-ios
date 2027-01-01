//
//  RootTabView.swift
//  Volspire
//
//

import DesignSystem
import Foundation
import MediaLibrary
import Services
import SwiftUI

/// Lightweight context for the conversation overlay shown over the tab bar.
struct ActiveConversation: Identifiable, Equatable, Hashable {
    let convoId: String
    let otherUserId: String?
    let username: String
    let avatarURL: String?
    var id: String { convoId }
}

@Observable
class ConversationState {
    // Set directly by ConversationScreen's onAppear/onDisappear; the tab bar and
    // mini-player observe it with their own scoped animations, so no withAnimation
    // is needed (or wanted — competing curves made the hide look janky).
    var activeConversation: ActiveConversation?

    /// Set by a bottom-docked composer (e.g. the listing detail's comment field)
    /// while its keyboard is up, so the tab bar slides away instead of wedging
    /// between the composer and the keyboard — the same hide conversations use.
    var composerActive = false

    /// Set while Explore's full-screen search is open, so the tab bar and
    /// mini-player slide away instead of floating over it.
    var searchOpen = false

    /// The tab bar is collapsed to the selected tab's icon (iOS 26
    /// minimize-on-scroll; `FeatureFlags.minimizingTabBar`).
    var tabBarMinimized = false
    /// How the bar collapses / expands — the mini-player and anything docked
    /// above the bar ride the same spring.
    static let tabBarMotion: Animation = .spring(duration: 0.45, bounce: 0.18)
    /// Where the scroll was when its direction last settled — a turn only
    /// counts once it has run `minimizeTravel` from here.
    @ObservationIgnored private var scrollAnchorY: CGFloat = 0
    private static let minimizeTravel: CGFloat = 24
    /// Within this of the top the bar is always full.
    private static let topZone: CGFloat = 12

    /// The active tab scrolled (offsets from the top of the content): down
    /// past `minimizeTravel` collapses the bar, back up as far expands it.
    func tabScrolled(from oldY: CGFloat, to newY: CGFloat) {
        guard FeatureFlags.minimizingTabBar else { return }
        if newY <= Self.topZone {
            scrollAnchorY = newY
            if tabBarMinimized { tabBarMinimized = false }
            return
        }
        let moved = newY - scrollAnchorY
        if tabBarMinimized {
            // Further down keeps the anchor at the lowest point reached.
            if moved > 0 { scrollAnchorY = newY }
            if moved < -Self.minimizeTravel { tabBarMinimized = false; scrollAnchorY = newY }
        } else {
            if moved < 0 { scrollAnchorY = newY }
            if moved > Self.minimizeTravel { tabBarMinimized = true; scrollAnchorY = newY }
        }
    }

    /// The scroll moved for a reason other than scrolling: measure from here.
    func rebaseTabScroll(at y: CGFloat) {
        scrollAnchorY = y
    }

    /// Back to the full bar (tab switch, tap on the collapsed one).
    func expandTabBar() {
        if tabBarMinimized { tabBarMinimized = false }
    }
}

extension View {
    /// This scroll view drives the minimizing tab bar
    /// (`FeatureFlags.minimizingTabBar`): scrolling down collapses it,
    /// scrolling up brings it back. Put it on a screen's main vertical scroll
    /// view — the ones that run under the tab bar.
    func minimizesTabBarOnScroll() -> some View {
        modifier(TabBarMinimizeOnScroll())
    }
}

private struct ScrollSample: Equatable {
    let y: CGFloat
    let maxY: CGFloat
}

private struct TabBarMinimizeOnScroll: ViewModifier {
    @Environment(ConversationState.self) private var chrome
    /// Tabs stay mounted while hidden — only the shown one drives the bar.
    @Environment(\.isActiveRootTab) private var isActiveTab
    /// Only an actual scroll counts: a hidden page (another Explore section,
    /// the screen under a pushed one) still changes geometry as its content
    /// loads, and that mustn't fold the bar.
    @State private var isScrolling = false

    func body(content: Content) -> some View {
        content
        .onScrollPhaseChange { _, phase in isScrolling = phase.isScrolling }
        .onScrollGeometryChange(for: ScrollSample.self) { geo in
            let maxY = max(0, geo.contentSize.height + geo.contentInsets.top + geo.contentInsets.bottom
                - geo.containerSize.height)
            // Clamped at the bottom: the rubber-band bounce past the end
            // isn't a scroll up.
            return ScrollSample(y: min(geo.contentOffset.y + geo.contentInsets.top, maxY), maxY: maxY)
        } action: { old, new in
            guard isActiveTab, isScrolling else { return }
            // The scrollable range changed (content loaded, an inset moved —
            // e.g. a dock that follows the bar): the offset shifts with it,
            // which is no scroll. Counting it fed back — collapsing moved the
            // listing's comment dock, the page's end moved up, the offset
            // followed, and that "scroll up" opened the bar again.
            guard old.maxY == new.maxY else {
                chrome.rebaseTabScroll(at: new.y)
                return
            }
            chrome.tabScrolled(from: old.y, to: new.y)
        }
    }
}

private struct IsActiveRootTabKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// True when the enclosing root tab is the one currently shown. RootTabView keeps
    /// every visited tab mounted (at opacity 0), so views that run timers/animations
    /// use this to pause work while their tab is hidden. Defaults true (previews /
    /// standalone use).
    var isActiveRootTab: Bool {
        get { self[IsActiveRootTabKey.self] }
        set { self[IsActiveRootTabKey.self] = newValue }
    }
}

struct RootTabView: View {
    @State private var showNewPost = false
    @State private var selectedPostType: String?
    /// Picked in the New post sheet; presented once that sheet has dismissed
    /// (a full-screen cover can't present from a dismissing sheet).
    @State private var pendingPostType: String?
    /// A file to open the track upload with (Workspace "Post as track").
    @State private var trackPrefill: TrackFilePrefill?
    /// A Workspace folder's files for New Pack ("Publish as pack").
    @State private var packPrefill: PackPrefill?
    @State private var selectedTab: TabBarItem = .launch
    /// What the Messages tab shows: the inbox, or Workspace (InboxTab).
    @State private var inboxPage: InboxPage = .messages
    @State private var tour = TourCenter.shared
    @State private var profileAvatarImage: Image?
    @State private var visitedTabs: Set<TabBarItem> = [.launch]
    /// Measured height of the custom tab bar (varies with Dynamic Type).
    @State private var tabBarHeight: CGFloat = 52
    /// The finger's position in the tab row while dragging (nil = not).
    @State private var lensX: CGFloat?
    @State private var tabRowWidth: CGFloat = 0
    /// Seconds the tab bar's selection pill takes to slide to a tapped tab.
    private static let tabPillDuration: Double = 0.12
    /// The selected tab's icon travels between its slot in the row and the
    /// minimized bar's circle (one icon moving, not two crossfading).
    @Namespace private var tabIconSpace
    @Environment(\.scenePhase) private var scenePhase

    // One router (nav stack) per content tab, owned here so navigation can be
    // driven into whichever tab is currently active.
    @State private var homeRouter = Router()
    @State private var meetupsRouter = Router()
    @State private var libraryRouter = Router()
    @State private var messagesRouter = Router()
    @State private var exploreRouter = Router()
    @State private var workspaceRouter = Router()
    @State private var profileRouter = Router()
    /// Curated meetups (Supabase), shared by the list and detail pages.
    @State private var meetupsModel = MeetupsModel()
    /// The "+" sheet's Meetup option: apply to host one (presented once the
    /// New post sheet has dismissed).
    @State private var showMeetupApply = false

    private func router(for tab: TabBarItem) -> Router {
        switch tab {
        case .home, .newPost: homeRouter
        case .meetups: meetupsRouter
        case .library: libraryRouter
        case .messages: messagesRouter
        case .explore: exploreRouter
        case .workspace: workspaceRouter
        case .profile: profileRouter
        }
    }

    /// Logical screen name for analytics `page_view` events.
    private func analyticsName(_ tab: TabBarItem) -> String {
        switch tab {
        case .home: "home"
        case .meetups: "meetups"
        case .library: "library"
        case .messages: "messages"
        case .explore: "explore"
        case .workspace: "workspace"
        case .profile: "profile"
        case .newPost: "new_post"
        }
    }

    /// Tabs that show a screen (everything except the New Post "+" which opens a sheet).
    private var contentTabs: [TabBarItem] { TabBarItem.content }
    @Environment(ConversationState.self) var conversationState
    @Environment(Dependencies.self) var dependencies
    @Environment(PlayerController.self) private var playerController

    /// The collapsed mini-player floats above the tab bar, so content is padded to clear it.
    private var showMiniPlayer: Bool { playerController.hasMedia }

    private var isConversationOpen: Bool { conversationState.activeConversation != nil }

    /// Tab bar slides away for a full-screen conversation OR while a bottom
    /// composer's keyboard is up (so it doesn't wedge above the keyboard).
    private var hideTabBar: Bool { isConversationOpen || conversationState.composerActive }

    /// Bottom safe-area reservation: the tab bar plus clearance for the floating mini-player.
    private var bottomBarReservation: CGFloat {
        tabBarHeight + (showMiniPlayer ? ViewConst.compactNowPlayingHeight + 16 : 0)
    }

    init() {
        // (The bottom bar is a custom SwiftUI view, so no UITabBar appearance here.)
        // Default (not opaque) background: on iOS 26 that's no fill + the
        // system scroll-edge effect, with bar items on Liquid Glass.
        let navBarAppearance = UINavigationBarAppearance()
        navBarAppearance.configureWithDefaultBackground()
        navBarAppearance.titleTextAttributes = [.font: UIFont(name: "Geist-SemiBold", size: 17) ?? .systemFont(ofSize: 17, weight: .semibold)]
        navBarAppearance.largeTitleTextAttributes = [.font: UIFont(name: "Geist-Bold", size: 34) ?? .systemFont(ofSize: 34, weight: .bold)]
        UINavigationBar.appearance().standardAppearance = navBarAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navBarAppearance
        UINavigationBar.appearance().compactAppearance = navBarAppearance
    }

    var body: some View {
        ZStack {
            // Custom tab bar instead of SwiftUI's TabView: the system TabView cross-
            // dissolves between tabs on iOS 18+ with no way to disable it. Here each
            // visited tab is kept alive and the selected one is shown instantly.
            ZStack {
                ForEach(contentTabs, id: \.self) { tab in
                    if visitedTabs.contains(tab) {
                        tab.destinationView(router: router(for: tab), inboxPage: $inboxPage)
                            .opacity(selectedTab == tab ? 1 : 0)
                            .allowsHitTesting(selectedTab == tab)
                            .environment(\.isActiveRootTab, selectedTab == tab)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(meetupsModel)
            .task { meetupsModel.attach(dependencies.supabaseService) }
        // A new account (or the debug flag): the walkthrough's greeting, on
        // Explore. Up at once (under the splash, so Explore never flashes
        // first); its animation waits for the splash to go (TourGreeting).
        .task {
            TourCenter.shared.beginGreetingIfNeeded(fallbackName: dependencies.socialStore.myProfile?.username)
            if TourCenter.shared.step == .greeting {
                selectedTab = .explore
                visitedTabs.insert(.explore)
            }
        }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // Invisible reservation that keeps tab content above the bar (and
                // the floating mini-player). Inside a conversation it collapses so
                // the chat is full-screen — with NO animation: animating a safe-area
                // change re-lays-out every kept-alive tab on every frame of the nav
                // push, which is what made the tab-bar hide look choppy. The one-off
                // jump happens behind the sliding bar / incoming chat, so it's
                // never visible.
                Color.clear
                    .frame(height: hideTabBar ? 0 : bottomBarReservation)
                    .animation(nil, value: hideTabBar)
            }
            .overlay(alignment: .bottom) {
                // The visible bar never unmounts — hiding is a pure offset, which
                // stays smooth while the push animation runs alongside it.
                customTabBar
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        tabBarHeight = $0
                        // Publish for chrome consumers outside this view —
                        // contentBottomInset and the mini-player's collapsed
                        // frame (OverlaidRootView hardcoded 49pt before, which
                        // drifted from the real bar at larger Dynamic Type).
                        playerController.tabBarHeight = $0
                    }
                    // Search only moves the bar (not the reservation above),
                    // so Home's layout doesn't jump behind it.
                    .offset(y: hideTabBar || conversationState.searchOpen ? tabBarHeight + ViewConst.safeAreaInsets.bottom : 0)
                    // Conversation hide keeps its tuned spring. The composer hide
                    // uses a plain scoped ease — decoupled from the keyboard's
                    // system animation (never withAnimation'd in the keyboard
                    // handler) so it can't merge and overshoot.
                    .animation(.smooth(duration: 0.35), value: isConversationOpen)
                    .animation(.easeInOut(duration: 0.25), value: conversationState.composerActive)
                    .animation(.easeInOut(duration: 0.25), value: conversationState.searchOpen)
                    .allowsHitTesting(!hideTabBar && !conversationState.searchOpen)
            }
            // New post: the app's standard option sheet (header + icon rows).
            .sheet(isPresented: $showNewPost, onDismiss: {
                if let type = pendingPostType {
                    pendingPostType = nil
                    if type == "meetup" {
                        showMeetupApply = true
                    } else {
                        selectedPostType = type
                    }
                }
            }) {
                NewPostSheet { type in
                    pendingPostType = type
                    showNewPost = false
                }
            }
            .fullScreenCover(isPresented: $showMeetupApply) {
                MeetupApplySheet(intent: .host, meetup: nil)
                    .environment(meetupsModel)
            }
            .fullScreenCover(item: Binding(
                get: { selectedPostType.map { PostTypeID(id: $0) } },
                set: { selectedPostType = $0?.id }
            )) { wrapper in
                switch wrapper.id {
                case "listing":
                    CreateListingScreen(
                        viewModel: CreateListingViewModel(
                            supabaseService: dependencies.supabaseService,
                            authManager: dependencies.authManager
                        )
                    )
                case "release":
                    CreateReleaseScreen(
                        viewModel: CreateReleaseViewModel(
                            service: dependencies.supabaseService,
                            auth: dependencies.authManager
                        )
                    )
                case "sample_pack":
                    CreatePackScreen(
                        viewModel: CreatePackViewModel(
                            supabaseService: dependencies.supabaseService,
                            authManager: dependencies.authManager
                        ),
                        prefill: packPrefill
                    )
                case "service":
                    NewServiceScreen(
                        viewModel: NewServiceViewModel(
                            supabaseService: dependencies.supabaseService,
                            authManager: dependencies.authManager
                        )
                    )
                default:
                    UploadTrackScreen(
                        viewModel: UploadTrackViewModel(
                            supabaseService: dependencies.supabaseService,
                            authManager: dependencies.authManager
                        ),
                        prefill: trackPrefill
                    )
                }
            }
            .onChange(of: selectedPostType) { _, type in
                if type == nil { trackPrefill = nil; packPrefill = nil }
            }
            .ignoresSafeArea(.keyboard)
            // The Marketplace tab's Sell sheet opens a create flow by its
            // New post id ("sample_pack", "service", "track").
            .onReceive(NotificationCenter.default.publisher(for: .openNewPost)) { notification in
                trackPrefill = notification.userInfo?["trackPrefill"] as? TrackFilePrefill
                packPrefill = notification.userInfo?["packPrefill"] as? PackPrefill
                if let type = notification.object as? String { selectedPostType = type }
            }
            // Explore's "Go to Board".
            .onReceive(NotificationCenter.default.publisher(for: .selectBoardTab)) { _ in
                tapTab(.home)
            }
            .onReceive(NotificationCenter.default.publisher(for: .selectMeetupsTab)) { _ in
                if FeatureFlags.collabFirst { tapTab(.meetups) }
            }
            // A meetup notification's "How was it?" (from a row or a push).
            .fullScreenCover(item: Binding(
                get: { meetupsModel.feedbackRequest },
                set: { meetupsModel.feedbackRequest = $0 }
            )) { meetup in
                MeetupFeedbackSheet(meetup: meetup)
                    .environment(meetupsModel)
            }
            .onReceive(NotificationCenter.default.publisher(for: .navigateToProfile)) { notification in
                if let userId = notification.userInfo?["userId"] as? String {
                    // Push onto whichever tab is currently active — no detour through Home.
                    visitedTabs.insert(selectedTab)
                    router(for: selectedTab).navigateToProfile(userId: userId)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .openPushNotification)) { _ in
                routePendingPush()
            }
            // Fired when the post-publish confirmation card finishes: open what
            // the user just posted — their track in the expanded player, or
            // their listing's detail page.
            .onReceive(NotificationCenter.default.publisher(for: .openOwnPost)) { note in
                if let trackId = note.userInfo?["trackId"] as? String {
                    openTrackFromPush(trackId, fallbackToNotifications: false)
                } else if let listingId = note.userInfo?["listingId"] as? String {
                    openListingFromPush(listingId, fallbackToNotifications: false)
                }
            }

        }
        // Unread dots + app badge refresh at every moment the counts can
        // change — one pipeline in InboxStore.
        .task {
            await dependencies.inboxStore.refreshUnread()
            dependencies.inboxStore.startLiveUpdates()
        }
        // Warm the library store once per session so bookmark glyphs are
        // correct on every surface — not just after the Library tab loads.
        .task { await dependencies.libraryStore.loadIfNeeded() }
        // Cold launch: route a push tapped before the UI was ready to receive it.
        .task { routePendingPush() }
        // Uploads left running (or cut off) last session: restart / post them.
        .task { await resumeBackgroundUploads() }
        // Push primer: once, a beat after the app settles, for anyone who
        // hasn't been asked yet. Its button shows the system prompt.
        .task {
            let push = PushNotificationManager.shared
            await push.refreshStatus()
            guard push.authorizationStatus == .notDetermined else { return }
            try? await Task.sleep(for: .seconds(2))
            // The Explore walkthrough first; the ask follows it.
            while TourCenter.shared.step != nil, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard !Task.isCancelled else { return }
            IntroModalCenter.shared.present(.pushPrimer) {
                Task { await push.requestPermission() }
            }
        }
        // Queued after the app was already up (an Apple / Google sign-up can
        // reach the main UI a beat before sign-up finishes): start it then.
        .onChange(of: tour.pendingGreeting) { _, name in
            guard name != nil else { return }
            tour.beginGreetingIfNeeded(fallbackName: nil)
            if tour.step == .greeting {
                selectedTab = .explore
                visitedTabs.insert(.explore)
            }
        }
        // The walkthrough visits Meetups, then the Board; "Let's go" opens Profile.
        .onChange(of: tour.step) { _, step in
            let tab: TabBarItem? = switch step {
            case .meetups: .meetups
            case .board: .home
            case nil where tour.opensProfile: .profile
            default: nil
            }
            if step == nil { tour.profileOpened() }
            guard let tab, tab != selectedTab else { return }
            selectedTab = tab
            visitedTabs.insert(tab)
        }
        .onChange(of: selectedTab) { _, _ in
            conversationState.expandTabBar()
            Task { await dependencies.inboxStore.refreshUnread() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await dependencies.inboxStore.appBecameActive() }
                dependencies.inboxStore.startLiveUpdates()
                Task { await resumeBackgroundUploads() }
            } else if phase == .background {
                dependencies.inboxStore.stopLiveUpdates()
            }
        }
        // The avatar tab icon is off (tabIcon draws the Lucide glyph), so the
        // full-size avatar download + crop no longer runs. To bring it back,
        // call rebuildProfileAvatar() here and on profileImageUrl changes.
        .task { await dependencies.socialStore.loadMyProfileIfNeeded() }
        .task { AnalyticsService.shared?.log(.pageView, metadata: ["to": .string(analyticsName(selectedTab))]) }
    }

    /// Deep-links a tapped push notification to the entity it references
    /// (message → conversation, folder share → folder, else → notifications).
    private func routePendingPush() {
        guard let info = PushInbox.pending else { return }
        PushInbox.pending = nil
        // Out of the full-screen player, or the page would open behind it.
        playerController.pendingCollapse = true
        // Collab-first: a message opens in the Messages tab.
        if FeatureFlags.collabFirst, info["type"] == "message" {
            selectedTab = .messages
            inboxPage = .messages
        }
        let r = router(for: selectedTab)
        visitedTabs.insert(selectedTab)
        switch info["type"] {
        case "message":
            guard let convoId = info["convo_id"] else { return }
            r.navigateToConversation(ActiveConversation(
                convoId: convoId,
                otherUserId: info["sender_id"],
                username: info["title"] ?? "Conversation",
                avatarURL: nil
            ))
        case "activity":
            if MeetupNotificationRoute.handles(objectType: info["object_type"]) {
                // Meetups: by action (rate → form, host notices → guest
                // list, the rest → the meetup's page). Attached here too: a
                // cold-start tap can land before the tab content's .task.
                meetupsModel.attach(dependencies.supabaseService)
                MeetupNotificationRoute.open(
                    action: info["action"], objectType: info["object_type"], objectId: info["object_id"],
                    title: nil, router: r, model: meetupsModel,
                    selectMeetupsTab: { if FeatureFlags.collabFirst { tapTab(.meetups) } })
            } else if let type = info["object_type"], type.contains("folder"), let id = info["object_id"] {
                // Share / upload / add in a folder → open the folder itself.
                openFolderFromPush(id)
            } else if info["object_type"] == "track", let id = info["object_id"] {
                // Comment / like / save on a track → open the track itself.
                openTrackFromPush(id)
            } else if info["object_type"] == "listing", let id = info["object_id"] {
                // A response to your collab listing → open the listing.
                openListingFromPush(id)
            } else {
                r.navigateToNotifications()
            }
        default:
            break
        }
    }

    /// A listing push opens the listing detail — fetched fresh so responses
    /// and counts are current; notifications page as the fallback (own-post
    /// opens fail quietly instead — there's no sensible fallback screen).
    private func openListingFromPush(_ listingId: String, fallbackToNotifications: Bool = true) {
        Task {
            guard let listing = try? await dependencies.supabaseService.getListing(listingId: listingId) else {
                if fallbackToNotifications { router(for: selectedTab).navigateToNotifications() }
                return
            }
            router(for: selectedTab).navigateToCollabListing(listing)
        }
    }

    /// A folder push resolves the real folder first (its name — the screen
    /// header) instead of navigating with a "Folder" placeholder; the
    /// recipient is a member, so it's in their folder list.
    private func openFolderFromPush(_ folderId: String) {
        Task {
            let name = (try? await dependencies.supabaseService.getUserFolders())?
                .first { $0.folderId.lowercased() == folderId.lowercased() }?.name ?? "Folder"
            router(for: selectedTab).navigateToFolder(folderId: folderId, folderName: name)
        }
    }

    private func resumeBackgroundUploads() async {
        guard let uid = dependencies.supabaseService.currentUserId else { return }
        await BackgroundUploads.shared.resume(userId: uid)
    }

    /// A track push opens the track: fetch it, start playback, and expand the
    /// player (that's the app's track view — comments included). Falls back to
    /// the notifications page if the track can't be loaded (deleted/offline);
    /// own-post opens fail quietly instead.
    private func openTrackFromPush(_ trackId: String, fallbackToNotifications: Bool = true) {
        Task {
            let storage = StorageService()
            guard let track = (try? await dependencies.supabaseService.getTracksByIds([trackId]))?.first,
                  let audioURL = storage.trackMediaURL(track.audioUrl)
            else {
                if fallbackToNotifications { router(for: selectedTab).navigateToNotifications() }
                return
            }
            let media = Media(
                id: MediaID(track.trackId),
                meta: MediaMeta(
                    artwork: storage.resolveTrackUrl(track.coverUrl).flatMap { URL(string: $0) },
                    title: track.title ?? "Track",
                    artist: track.artistUsername,
                    artistId: track.artistUserId,
                    audioURL: audioURL
                )
            )
            playerController.playSingle(media)
            playerController.pendingExpand = true
        }
    }

    /// Builds the Profile tab's avatar from the shared SocialStore profile
    /// (so an avatar edit updates the tab without a relaunch). The tab bar
    /// renders an icon at its *natural* size, so we pre-crop to a small circle
    /// rather than relying on SwiftUI `.frame`/`.clipShape` (which the tab bar ignores).
    private func rebuildProfileAvatar() async {
        guard let urlString = dependencies.socialStore.myProfile?.profileImageUrl,
              let url = URL(string: urlString) else {
            profileAvatarImage = nil
            return
        }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let uiImage = UIImage(data: data) else { return }
        profileAvatarImage = Image(uiImage: circularThumbnail(uiImage, pointSize: 26))
    }

    /// Center-crops `image` into a circle sized for a tab icon.
    private func circularThumbnail(_ image: UIImage, pointSize: CGFloat) -> UIImage {
        let target = CGSize(width: pointSize, height: pointSize)
        let renderer = UIGraphicsImageRenderer(size: target)
        let result = renderer.image { _ in
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: target)).addClip()
            let fill = max(target.width / image.size.width, target.height / image.size.height)
            let drawn = CGSize(width: image.size.width * fill, height: image.size.height * fill)
            image.draw(in: CGRect(
                x: (target.width - drawn.width) / 2,
                y: (target.height - drawn.height) / 2,
                width: drawn.width,
                height: drawn.height
            ))
        }
        return result.withRenderingMode(.alwaysOriginal)
    }

    /// Every tab — Profile included, for now — uses its plain Lucide icon
    /// (Profile: the User glyph, not the avatar). The avatar crop above is kept
    /// (but not called) so it can come back.
    /// Icon-only tabs: the outline glyph, filled in while selected.
    private func tabIcon(for item: TabBarItem, active: Bool) -> some View {
        (active ? item.selectedImage : item.image)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: IconSize.xxl.rawValue, height: IconSize.xxl.rawValue)
    }

    /// Collapsed to the selected tab's icon (see `ConversationState.tabScrolled`).
    private var minimized: Bool { FeatureFlags.minimizingTabBar && conversationState.tabBarMinimized }

    /// Custom bottom tab bar (replaces SwiftUI's TabView to avoid the system
    /// cross-dissolve), drawn as the iOS 26 floating Liquid Glass capsule:
    /// content scrolls under it, and the selected tab sits on a sliding pill.
    /// Minimized (scrolling down), the glass shrinks to a circle at the
    /// leading edge holding the selected tab's icon — tap it for the full bar.
    /// Same height either way, so nothing behind it re-lays out.
    private var customTabBar: some View {
        // The full bar's width: the screen less the side insets.
        let fullWidth = UIScreen.size.width - 32
        return tabRow
            .frame(width: fullWidth)
            .allowsHitTesting(!minimized)
            // The row sets the height; the collapsed button just fills the
            // circle at its leading end. Its icon is an invisible marker: the
            // row's own selected icon moves onto it (matchedGeometryEffect —
            // one icon travelling, while the rest of the row fades).
            .overlay(alignment: .leading) {
                Button { conversationState.expandTabBar() } label: {
                    tabLabelContent(for: selectedTab, active: true)
                        .opacity(0)
                        .matchedGeometryEffect(id: selectedTab, in: tabIconSpace,
                                               properties: .position, isSource: minimized)
                        .frame(width: minimizedDiameter)
                        .frame(maxHeight: .infinity)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(minimized)
                .accessibilityHidden(!minimized)
                .accessibilityHint("Shows all tabs")
            }
            .frame(width: minimized ? minimizedDiameter : fullWidth, alignment: .leading)
        .clipShape(Capsule())
        .glassEffect(.regular.interactive(), in: Capsule())
        // The bar bulges a touch while it's being dragged — the liquid feel.
        .scaleEffect(lensX == nil ? 1 : 1.04)
        .animation(.spring(duration: 0.3, bounce: 0.35), value: lensX == nil)
        .animation(ConversationState.tabBarMotion, value: minimized)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 2)
    }

    /// The collapsed bar: a circle as tall as the full bar.
    private var minimizedDiameter: CGFloat { max(tabBarHeight - 2, 44) }

    /// The full row of tabs on the selection pill.
    private var tabRow: some View {
        HStack(spacing: 0) {
            ForEach(TabBarItem.bar, id: \.self) { item in
                Button { tapTab(item) } label: {
                    if item == .newPost {
                        newPostTabButton
                    } else {
                        tabLabel(for: item)
                    }
                }
                .buttonStyle(.plain)
                // Minimized: everything but the selected tab fades (that one
                // moves to the circle — see `tabLabel`).
                .opacity(minimized && item != selectedTab ? 0 : 1)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabRowWidth = $0 }
        // ONE selection pill behind the row (Instagram-style): it glides to
        // the selected tab, and while you press and slide along the bar it
        // follows your finger; letting go snaps it onto the tab under it.
        // Taps still go to the buttons (the drag starts after a few points).
        .background { selectionPill.opacity(minimized ? 0 : 1) }
        .simultaneousGesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .local)
                .onChanged { value in
                    let x = min(max(value.location.x, 0), tabRowWidth)
                    if lensX == nil {
                        // Picks up from the selected tab and glides to the finger.
                        withAnimation(.spring(duration: 0.25, bounce: 0.2)) { lensX = x }
                    } else {
                        lensX = x
                    }
                }
                .onEnded { value in
                    // Dropping on any tab picks it — New post included
                    // (opens its sheet, same as a tap).
                    tapTab(tabItem(at: value.location.x), fromDrag: true)
                    withAnimation(.spring(duration: 0.35, bounce: 0.25)) { lensX = nil }
                }
        )
        .padding(4)
        // Only the selection pill / tint slide; tab content swaps instantly.
        // `tabPillDuration` sets how fast the pill moves between tabs.
        .animation(.smooth(duration: Self.tabPillDuration), value: selectedTab)
    }

    /// A tab tapped (or dropped on by the drag lens).
    private func tapTab(_ item: TabBarItem, fromDrag: Bool = false) {
        if item == .newPost {
            showNewPost = true
        } else if selectedTab == item {
            // Re-tapping the ACTIVE tab: first pops its nav stack back to the
            // tab's root (your place kept); a further tap at the root scrolls
            // it to the top. (Dropping the lens back on it does nothing.)
            if !fromDrag { router(for: item).popToRoot() }
        } else {
            // Arriving from another tab resumes this tab exactly where it was
            // left — same page, same scroll.
            selectedTab = item
            visitedTabs.insert(item)
            AnalyticsService.shared?.log(.pageView, metadata: ["to": .string(analyticsName(item))])
        }
    }

    /// The tab under `x` in the bar's row (all slots are equal width).
    private func tabItem(at x: CGFloat) -> TabBarItem {
        let all = TabBarItem.bar
        guard tabRowWidth > 0 else { return selectedTab }
        let slot = tabRowWidth / CGFloat(all.count)
        let i = min(max(Int(x / slot), 0), all.count - 1)
        return all[i]
    }

    /// The selection pill: on the selected tab (gliding there on a switch),
    /// or under the finger while dragging — a little darker and taller then,
    /// like it's been picked up.
    private var selectionPill: some View {
        GeometryReader { geo in
            let all = TabBarItem.bar
            let slot = geo.size.width / CGFloat(all.count)
            let index = all.firstIndex(of: selectedTab) ?? 0
            let restX = slot * (CGFloat(index) + 0.5)
            // Centre stays inside the bar while dragging past its ends.
            let x = lensX.map { min(max($0, slot / 2), geo.size.width - slot / 2) } ?? restX
            let dragging = lensX != nil
            Capsule()
                .fill(Color.vText.opacity(dragging ? 0.16 : 0.1))
                .frame(width: slot, height: geo.size.height + (dragging ? 6 : 0))
                .position(x: x, y: geo.size.height / 2)
        }
        .allowsHitTesting(false)
    }

    /// The center New-post action — a 44×36 ink capsule with a "+". It
    /// stays as-is while the New post sheet is up (the sheet is the feedback).
    private var newPostTabButton: some View {
        LucideIcon(.plus, .lg)
            .foregroundStyle(Color.vOnInverse)
            .frame(width: 44, height: 36)
            .background(Color.vInverse, in: Capsule())
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
            .accessibilityLabel(TabBarItem.newPost.title)
    }

    private func tabLabel(for item: TabBarItem) -> some View {
        // The pill (selectionPill) sits behind the row. Only the tab you're
        // actually ON is lit (filled, full ink) — dragging the pill across
        // the bar moves the pill, never the icons' colour.
        return tabLabelContent(for: item, active: selectedTab == item)
            // Minimized, the selected icon follows the circle's marker (see
            // `customTabBar`); otherwise it holds its own slot.
            .matchedGeometryEffect(id: item, in: tabIconSpace, properties: .position,
                                   isSource: !(minimized && item == selectedTab))
            .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .contentShape(Capsule())
    }

    /// Collab-first: Messages carries the DM dot and Explore the
    /// notifications dot (its header has the bell). Legacy: Explore carries
    /// both — its header hosts the Messages and bell buttons.
    private func showsUnreadDot(_ item: TabBarItem) -> Bool {
        let inbox = dependencies.inboxStore
        if FeatureFlags.collabFirst {
            switch item {
            case .messages: return inbox.unreadMessages > 0
            // The bell lives on Explore only.
            case .explore: return inbox.unreadNotifications > 0
            default: return false
            }
        }
        return item == .home && inbox.inboxHasUnread
    }

    /// A tab's icon (no title — the label stays for VoiceOver).
    private func tabLabelContent(for item: TabBarItem, active: Bool) -> some View {
        tabIcon(for: item, active: active)
            // Unread dot on the Explore tab — DMs OR notifications; its
            // header hosts both the Messages and bell buttons. (It sat on
            // Workspace after those buttons moved out of Workspace's
            // header, pointing at a tab with no way to the message.)
            .overlay(alignment: .topTrailing) {
                if showsUnreadDot(item) {
                    Circle()
                        .fill(Color.vUnread)
                        .frame(width: 8, height: 8)
                        .offset(x: 2, y: -2)
                }
            }
            .padding(.vertical, 6)
            .foregroundStyle(active ? Color.vText : Color.vText3)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.title)
            .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
    }
}

private struct PostTypeID: Identifiable {
    let id: String
}

private extension TabBarItem {
    @MainActor
    @ViewBuilder
    func destinationView(router: Router, inboxPage: Binding<InboxPage>) -> some View {
        switch self {
        case .home:
            HomeScreen()
                .withRouter(router)
        case .meetups:
            MeetupsScreen()
                .withRouter(router)
        case .library:
            LibraryScreen()
                .withRouter(router)
        case .newPost:
            EmptyView()
        case .messages:
            InboxTab(page: inboxPage)
                .withRouter(router)
        case .explore:
            HomeScreen(mode: .explore)
                .withRouter(router)
        case .workspace:
            WorkspaceScreen()
                .withRouter(router)
        case .profile:
            ProfileScreen()
                .withRouter(router)
        }
    }
}

#Preview {
    @Previewable @State var dependencies = Dependencies.stub
    @Previewable @State var playerController = PlayerController.stub

    RootTabView()
        .environment(playerController)
        .environment(dependencies)
        .environment(dependencies.libraryStore)
        .environment(dependencies.workspaceStore)
        .environment(dependencies.socialStore)
        .environment(dependencies.inboxStore)
        .environment(dependencies.listingsStore)
        .environment(dependencies.feedStore)
        .environment(dependencies.packsStore)
}

// MARK: - New post sheet

/// The New post picker as the app's standard option sheet: shared header,
/// icon rows with a caption, sized to its rows. Service / Pack only with the
/// marketplace on.
private struct NewPostSheet: View {
    let onSelect: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private struct Option: Identifiable {
        let id: String
        let icon: LucideIcon.Name
        let title: String
        let caption: String
    }

    private var options: [Option] {
        if FeatureFlags.collabFirst {
            return [
                .init(id: "listing", icon: .megaphone, title: "Collab post",
                      caption: "Find people to make something with in NYC"),
                .init(id: "meetup", icon: .calendarDays, title: "Meetup",
                      caption: "Apply to host a meetup"),
            ]
        }
        var list: [Option] = [
            .init(id: "track", icon: .music2, title: "Track", caption: "Upload audio or video"),
            .init(id: "listing", icon: .megaphone, title: "Listing", caption: "Post a collab call"),
        ]
        if FeatureFlags.releases {
            list.insert(.init(id: "release", icon: .layers, title: "Release",
                              caption: "Upload several tracks as one release"), at: 1)
        }
        if FeatureFlags.marketplaceSurfaces {
            list.append(.init(id: "service", icon: .briefcase, title: "Service", caption: "Offer mixing, features and more"))
            list.append(.init(id: "sample_pack", icon: .package, title: "Pack",
                              caption: "Sell samples or presets"))
        } else if FeatureFlags.freePacks {
            list.append(.init(id: "sample_pack", icon: .package, title: "Pack",
                              caption: "Share samples or presets"))
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(icon: .plus, title: "New post", subtitle: "What are you sharing?", prominent: true) { dismiss() }
            VStack(spacing: 0) {
                ForEach(options) { o in
                    OptionSheetRow(icon: o.icon, title: o.title, subtitle: o.caption) { onSelect(o.id) }
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
        .selfSizedDetent()
        .sheetBackground()
    }
}
