//
//  ProfileHero.swift
//  Volspire
//
//  The profile hero: a colour band (banner or username mesh) fading into the
//  page, with the avatar across its edge and the name, bio, stats and action
//  buttons on the page itself — themed with the app, no scrims or shadows.
//

import DesignSystem
import Kingfisher
import SwiftUI

struct ProfileHeroView: View {
    @Environment(Router.self) private var router

    let viewModel: ProfileScreenViewModel
    let isOwnProfile: Bool
    let userId: String
    let onEditProfile: () -> Void
    let onShareProfile: () -> Void

    /// Avatar zoom is driven by `ProfileScreen`: the hero hides the avatar
    /// while the zoom is up, and hands its on-screen frame over at TAP time so
    /// the zoomed copy grows from the right spot.
    var avatarHidden: Bool
    var onAvatarTap: (CGRect) -> Void

    /// Banner fades in via a plain opacity (not Kingfisher's transition, which
    /// scales a non-square `.fill` image in — that was the "stretch" on load).
    @State private var bannerLoaded = false
    /// The avatar's live frame, kept OUT of observed state: it changes on every
    /// scroll frame, and writing it into `@State`/a binding re-rendered the
    /// whole profile per frame (the old stutter). It's only read at tap time.
    @State private var avatarFrameBox = FrameBox()

    final class FrameBox {
        var rect: CGRect = .zero
    }


    /// Where the hero's content starts below the status bar — clears the nav
    /// row and lets the avatar sit across the band's fade.
    static let contentTop: CGFloat = 56
    /// A cover photo's height below the status bar: a strip behind the top
    /// of the hero, fading out across the avatar / name. The content sits at
    /// `contentTop` either way, so a cover never moves the layout (the
    /// loading skeleton can't know whether there'll be one).
    static let coverHeight: CGFloat = 112
    /// How far the cover extends above the screen's top edge (see `hero`).
    static let coverOverhang: CGFloat = 400
    /// The name's type: 28pt semibold.
    static let nameFont = Font.geist(28, weight: .semibold)
    static let avatarSize: CGFloat = 96
    /// The action row's height (Follow / Collab / Share, Edit / Share /
    /// Settings) — a touch under the 40pt hero buttons elsewhere.
    static let buttonHeight: CGFloat = 37
    /// The action row's label type: 13pt semibold (a point under the 14pt
    /// hero buttons elsewhere).
    static let buttonFont = Font.geist(13, weight: .semibold)

    var body: some View {
        hero
    }

    private var hero: some View {
        ZStack(alignment: .topLeading) {
            // Decorative band only — the pull-down stretch lives HERE, so
            // per-frame geometry reads re-render gradients + one image, never
            // the interactive content below (whose tap targets never move).
            GeometryReader { geo in
                let stretch = max(0, geo.frame(in: .scrollView).minY)
                // No colour wash (dropped 2026-11-21 now covers are back):
                // the hero sits on the plain page; a cover, when there is
                // one, is the only art.
                if bannerURL != nil {
                    // The cover also runs `coverOverhang` up past the top of
                    // the screen (off-screen at rest). The stretch above
                    // tracks the pull, but not the refresh spinner's hold —
                    // which left a strip of bare page over the cover for a
                    // second on refresh. With the overhang, any pull or hold
                    // just reveals more photo.
                    let visible = ViewConst.safeAreaInsets.top + Self.coverHeight + stretch
                    band(width: geo.size.width, height: visible + Self.coverOverhang, fadeFrom: visible)
                        .offset(y: -stretch - Self.coverOverhang)
                }
            }
            .allowsHitTesting(false)

            content
                .padding(.horizontal, ViewConst.screenPaddings)
                .padding(.bottom, 16)
                .padding(.top, ViewConst.safeAreaInsets.top + Self.contentTop)
        }
        // Pin to the scroll view's width (the hero is always full-bleed) so the
        // width can't resolve/animate while clipped — that reveals the band
        // sideways. (Not `UIScreen` width: where the window is narrower than
        // the screen, that pushed the whole hero off the left edge.)
        .containerRelativeFrame(.horizontal)
        .background(Color.vBase)
    }
}

// MARK: - Band

private extension ProfileHeroView {
    /// The banner band (when banners are on), fading into the page colour
    /// toward its lower edge. No scrims, grain or text shadows — the name and
    /// stats sit on the page itself. Without a banner the hero is the plain page.
    func band(width: CGFloat, height: CGFloat, fadeFrom visible: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            if let banner = bannerURL {
                // Far overhang (rarely seen): the photo, blurred.
                coverImage(banner)
                    .frame(width: width, height: height)
                    .blur(radius: 24, opaque: true)
                    .clipped()
                VStack(spacing: 0) {
                    // Directly above the cover: the cover MIRRORED, so its
                    // top edge continues seamlessly upward. The refresh
                    // spinner drops the page a few frames before the stretch
                    // catches up; that moment used to show a flat blurred
                    // band (and before that, bare page).
                    coverImage(banner)
                        .frame(width: width, height: visible)
                        .clipped()
                        .scaleEffect(x: 1, y: -1)
                    // The cover itself, at its visible size (so the overhang
                    // never zooms it).
                    coverImage(banner)
                        .frame(width: width, height: visible)
                        .clipped()
                }
            }
        }
        .frame(width: width, height: height)
        .clipped()
        // No implicit animation on the geometry; the load fade is outside it.
        .transaction { $0.animation = nil }
        .opacity(bannerLoaded ? 1 : 0)
        // Melt into the page: solid down to 45% of the visible cover, gone
        // by its bottom (the overhang above is all solid).
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 1 - (visible * 0.55) / height),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
    }

    func coverImage(_ banner: URL) -> some View {
        KFImage(banner)
            // A FIXED decode size: sized to the live (stretching) height,
            // every overscroll frame re-processed the image — the flash.
            // Cached covers render on the first frame.
            .downsampled(to: UIScreen.size.width * 1.2, fade: 0)
            .loadDiskFileSynchronously()
            // Fade in only when actually downloaded; instant from cache.
            .onSuccess { result in
                if result.cacheType == .none {
                    withAnimation(.easeOut(duration: 0.35)) { bannerLoaded = true }
                } else {
                    bannerLoaded = true
                }
            }
            .resizable()
            .aspectRatio(contentMode: .fill)
    }
}

// MARK: - Content

private extension ProfileHeroView {
    /// Top to bottom: who (avatar · name · stats), what you can do
    /// (actions), what they're about (roles + bio), then — on your own
    /// profile — the way into your numbers (Artist Dashboard).
    var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            identity
            actions
                .padding(.top, 20)
            if hasAbout {
                about
                    .padding(.top, 18)
            }
            if isOwnProfile {
                ProfileDashboardCard()
                    .padding(.top, 18)
            }
        }
    }

    /// Avatar beside the name with the stats under it — the name + stats
    /// block centred on the avatar's middle.
    var identity: some View {
        HStack(alignment: .center, spacing: 16) {
            avatar
            VStack(alignment: .leading, spacing: 8) {
                Text(viewModel.username.isEmpty ? "—" : viewModel.username)
                    .font(Self.nameFont)
                    .foregroundStyle(Color.vText)
                    // One line, never "…", as big as it can be: tighten the
                    // letters first, then shrink only as much as needed.
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.3)
                    // Its full height, always (else the scale factor shrank
                    // the name to fit a shorter row).
                    .fixedSize(horizontal: false, vertical: true)
                stats
            }
            // The name column takes ALL the width right of the avatar.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Quiet grey chips (the control fill) — location and role tags.
    func chip(_ text: String, icon: LucideIcon.Name? = nil) -> some View {
        HStack(spacing: 4) {
            if let icon { LucideIcon(icon, .xs) }
            Text(text).lineLimit(1)
        }
        .font(.appCaption2Medium)
        .foregroundStyle(Color.vTextRow)
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(Color.vControl, in: Capsule())
    }

    var hasAbout: Bool { hasChips || !viewModel.bio.isEmpty }
    var hasChips: Bool { !viewModel.location.isEmpty || !viewModel.tags.isEmpty }

    /// Location + role tags as ink chips (like Follow), then the bio (3 lines, "See more" when it
    /// runs longer — bios cap at 300).
    var about: some View {
        VStack(alignment: .leading, spacing: 10) {
            if hasChips {
                // Location first (with its pin), then the role tags —
                // wrapping onto a second line if they don't fit.
                ChipFlowLayout(spacing: 6, lineSpacing: 6) {
                    if !viewModel.location.isEmpty {
                        chip(viewModel.location, icon: .mapPin)
                            .accessibilityLabel("Location: \(viewModel.location)")
                    }
                    ForEach(viewModel.tags.prefix(ProfileRoles.max), id: \.self) { tag in
                        chip(tag)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if !viewModel.bio.isEmpty {
                ExpandableText(viewModel.bio, lineLimit: 3, font: .appSubheadline,
                               textColor: .vText, moreColor: .vText2)
            }
        }
    }

    var avatar: some View {
        Group {
            if let url = viewModel.profileImageURL {
                KFImage(url)
                    // A photo EXISTS here, it just hasn't arrived — shimmer a
                    // neutral circle while it loads (the initial letter is
                    // reserved for accounts we KNOW have no photo).
                    .placeholder { loadingPlaceholder }
                    // Disk-cached avatars render on the FIRST frame.
                    .loadDiskFileSynchronously()
                    .downsampled(to: Self.avatarSize, fade: 0)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                avatarPlaceholder
            }
        }
        .frame(width: Self.avatarSize, height: Self.avatarSize)
        .clipShape(Circle())
        // Hidden while the zoomed copy is on screen, so only one avatar shows.
        .opacity(avatarHidden ? 0 : 1)
        .contentShape(Circle())
        .onTapGesture {
            guard viewModel.profileImageURL != nil else { return }
            onAvatarTap(avatarFrameBox.rect)
        }
        // Writes land in a plain class — deliberately NOT observed state; the
        // frame changes every scroll frame and must not invalidate any view.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { avatarFrameBox.rect = $0 }
        // No animation may reach the avatar from ANY source — the
        // placeholder→image change is always a hard cut.
        .transaction { $0.animation = nil }
    }

    /// Neutral shimmering circle for a photo that exists but is still
    /// downloading — never the initial letter (that's a claim, not a wait).
    private var loadingPlaceholder: some View {
        LinearGradient(colors: [Color.vSurface2, .vBase], startPoint: .top, endPoint: .bottom)
            .shimmering()
    }

    /// Gradient + initial letter, for profiles without a photo.
    private var avatarPlaceholder: some View {
        ZStack {
            LinearGradient(colors: [Color.vSurface2, .vBase], startPoint: .top, endPoint: .bottom)
            Text(viewModel.username.first.map { String($0).uppercased() } ?? "?")
                .font(.appDisplay)
                .foregroundStyle(Color.vText3)
        }
    }

    /// Compact stats under the name: each a bold number with its label
    /// underneath, left-aligned and packed left. In the column beside the
    /// avatar, big counts shorten "Monthly listeners" and tighten the gaps.
    var stats: some View {
        ViewThatFits(in: .horizontal) {
            statsRow(monthlyLabel: "Monthly listeners", spacing: 20)
            statsRow(monthlyLabel: "Monthly", spacing: 20)
            statsRow(monthlyLabel: "Monthly", spacing: 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func statsRow(monthlyLabel: String, spacing: CGFloat) -> some View {
        HStack(alignment: .top, spacing: spacing) {
            stat(value: viewModel.trackCount, label: "Tracks")
            followersStat
            stat(value: viewModel.monthlyListenersCount, label: monthlyLabel)
        }
    }

    /// Your own Followers opens your Network (followers / following).
    @ViewBuilder
    var followersStat: some View {
        if isOwnProfile {
            Button { router.navigateToNetwork() } label: {
                stat(value: viewModel.followersCount, label: "Followers")
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens your network")
        } else {
            stat(value: viewModel.followersCount, label: "Followers")
        }
    }

    func stat(value: Int, label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value.compactCount)
                .font(.geist(16, weight: .semibold))
                .foregroundStyle(Color.vText)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.snappy, value: value)
            Text(label)
                .font(.geist(12))
                .foregroundStyle(Color.vText3)
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Button style with no press feedback — the profile action buttons keep their
/// fill/colour when tapped (no dim/highlight).
private struct StaticButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}



// MARK: - Actions

/// Folder-sized (40pt) buttons. Own profile: one lead Edit profile, then round Share /
/// Settings. Someone else's: Follow + Collab sharing the width evenly, then a
/// round Share (Remove collaborator / Report / Block are in the nav bar's "…").
private extension ProfileHeroView {
    var actions: some View {
        HStack(spacing: 8) {
            if isOwnProfile {
                leadButton(.squarePen, "Edit profile", action: onEditProfile)
                iconButton(.share2, "Share profile", action: onShareProfile)
                iconButton(.settings, "Settings") { router.navigateToSettings() }
            } else {
                // Follow + Collab split the width evenly, then Share.
                // (Report / Block live in the nav bar's "…".)
                followButton
                collabButton
                iconButton(.share2, "Share profile", action: onShareProfile)
            }
        }
    }

    /// 16pt glyph, 13pt semibold (`buttonFont`), 8pt icon gap. (Height: `buttonHeight`.)
    static var leadIconSize: IconSize { .md }
    static var iconButtonIconSize: IconSize { .lg }

    /// The flexible ink lead button (own profile's Edit).
    func leadButton(_ icon: LucideIcon.Name, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            CapsuleButtonLabel(icon: icon, title: title, expands: true, iconSize: Self.leadIconSize,
                               height: Self.buttonHeight, font: Self.buttonFont, spacing: 8)
        }
        .buttonStyle(StaticButtonStyle())
    }

    func iconButton(_ icon: LucideIcon.Name, _ label: String, style: CapsuleButtonLabel.Style = .secondary,
                    action: @escaping () -> Void) -> some View {
        Button(action: action) {
            CapsuleIconButtonLabel(icon: icon, iconSize: Self.iconButtonIconSize, style: style, size: Self.buttonHeight)
        }
        .buttonStyle(StaticButtonStyle())
        .minimumHitArea(for: Self.buttonHeight)
        .accessibilityLabel(label)
    }

    func collabPill(_ icon: LucideIcon.Name, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            CapsuleButtonLabel(icon: icon, title: title, style: .secondary, expands: true, iconSize: Self.leadIconSize,
                               height: Self.buttonHeight, font: Self.buttonFont, spacing: 8)
        }
        .buttonStyle(StaticButtonStyle())
    }

    /// The pair's DM (the profile RPC hands us its id for any collab state);
    /// the inbox is only a fallback for missing data.
    func openCollabThread() {
        if let convoId = viewModel.collabConvoId {
            router.navigateToConversation(ActiveConversation(
                convoId: convoId,
                otherUserId: viewModel.profileUserId,
                username: viewModel.username,
                avatarURL: viewModel.profileImageURL?.absoluteString
            ))
        } else {
            router.navigateToMessages()
        }
    }

    var followButton: some View {
        Button {
            Haptics.impact(.soft) // very subtle tap on follow/unfollow
            Task { await viewModel.toggleFollow(userId: userId) }
        } label: {
            HStack(spacing: 8) {
                LucideIcon(viewModel.isFollowing ? .userCheck : .userPlus, Self.leadIconSize)
                Text(viewModel.isFollowing ? "Following" : "Follow").font(Self.buttonFont)
            }
            // Following = the grey control fill with the same label colour as
            // the Message / Collab pills beside it (CapsuleButtonLabel
            // .secondary); still tappable — the profile is where you unfollow.
            .foregroundStyle(viewModel.isFollowing ? Color.vText : Color.vOnInverse)
            .frame(maxWidth: .infinity)
            .frame(height: Self.buttonHeight)
            // Cross-fade between ink and grey so following ↔ not
            // following fades instead of hard-cutting the fill. The toggle is
            // optimistic (VM flips instantly, rolls back on failure) so no spinner.
            .background {
                // vControl is translucent, so fade the ink OUT over it rather
                // than a grey over the ink.
                Color.vControl
                    .overlay(Color.vInverse.opacity(viewModel.isFollowing ? 0 : 1))
                    .clipShape(Capsule())
            }
            // The web's pop on toggle (1 → 1.12 → 1); the width never changes.
            .keyframeAnimator(initialValue: 1.0, trigger: viewModel.isFollowing) { content, scale in
                content.scaleEffect(scale)
            } keyframes: { _ in
                SpringKeyframe(1.06, duration: 0.14)
                SpringKeyframe(1.0, duration: 0.18)
            }
        }
        .buttonStyle(StaticButtonStyle())
        .animation(.easeInOut(duration: 0.22), value: viewModel.isFollowing)
    }

    /// Collab, on the "…" button's control fill: "Collab" (opens the request
    /// composer), or — once there's a request out either way ("Pending") or
    /// you're collaborators ("Message") — straight into the pair's thread.
    @ViewBuilder
    var collabButton: some View {
        switch viewModel.collaboratorStatus {
        case "accepted":
            collabPill(.messageCircle, "Message", action: openCollabThread)
        case "pending":
            collabPill(.clock, "Pending", action: openCollabThread)
        default:
            // Opens the collab-request composer → `send_collab_request` (web parity).
            collabPill(.send, "Collab") {
                viewModel.resetCollabComposer()
                viewModel.showCollabSheet = true
            }
        }
    }
}


private extension ProfileHeroView {
    /// The cover photo to show — none while banners are parked
    /// (`FeatureFlags.profileBanners`), so the hero is the plain page.
    var bannerURL: URL? { FeatureFlags.profileBanners ? viewModel.bannerImageURL : nil }
}
