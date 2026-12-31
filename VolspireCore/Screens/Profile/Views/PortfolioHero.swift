//
//  PortfolioHero.swift
//  Volspire
//
//  The collab-first profile's top, on the plain page: the banner as it
//  always was — the photo in a strip under the status bar, fading into the
//  page, with the old hero's stretch when you pull down. No banner: their
//  name as a faint type plate, drifting slowly.
//
//  Then centred, the way the signup assembles your profile: the avatar
//  across the strip's edge (your own with no photo has a "+" badge; tap:
//  Edit profile), "@handle", roles, place · followers, the
//  bio, and a pair of capsules. Settings / Share / "…" are in the nav bar
//  (ProfileScreen). Their open collab posts are the portfolio's first
//  section (ProfilePortfolio).
//
//  Every piece settles in with the signup's staggered blur-fade
//  (`blurArrive`). All still with Reduce Motion.
//

import DesignSystem
import Kingfisher
import Services
import SwiftUI

struct PortfolioHeroView: View {
    @Environment(Router.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.blurArrived) private var arrived
    /// The banner photo is in: a fresh download fades in over the loading
    /// shimmer; from cache it's there on the first frame.
    @State private var bannerLoaded = false

    let viewModel: ProfileScreenViewModel
    let isOwnProfile: Bool
    let userId: String
    let onEditProfile: () -> Void
    let onShareProfile: () -> Void
    /// Avatar zoom (ProfileScreen): hidden while the zoomed copy is up; the
    /// on-screen frame is handed over at tap time.
    var avatarHidden: Bool
    var onAvatarTap: (CGRect) -> Void

    @State private var avatarFrameBox = FrameBox()
    @State private var drift = false

    final class FrameBox { var rect: CGRect = .zero }

    /// The page's own colours (the header sits on the plain page).
    private var inks: HeroInks { HeroInks() }
    private static let avatarSize: CGFloat = 112
    private static let buttonHeight: CGFloat = 50
    /// The banner strip's height below the status bar (the old hero's
    /// `coverHeight`).
    private static let bannerHeight: CGFloat = ProfileHeroView.coverHeight

    /// The banner, while banners are on (as the old hero).
    private var bannerURL: URL? { FeatureFlags.profileBanners ? viewModel.bannerImageURL : nil }

    var body: some View {
        let inks = inks
        VStack(spacing: 0) {
            bannerStrip(inks)
            content(inks)
                // The avatar sits across the print's fade.
                .padding(.top, -Self.avatarSize * 0.5)
                .padding(.horizontal, 24)
                .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity)
        .background(Color.vBase)
        .containerRelativeFrame(.horizontal)
    }

    // MARK: - The banner

    private func bannerStrip(_ inks: HeroInks) -> some View {
        let height = ViewConst.safeAreaInsets.top + Self.bannerHeight
        return Group {
            if let url = bannerURL {
                ZStack {
                    // Loading: a shimmering strip in the banner's place,
                    // fading out the same way the photo does.
                    Color.vSkeleton
                        .shimmering()
                        .mask(
                            LinearGradient(stops: [.init(color: .black, location: 0.45), .init(color: .clear, location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                        )
                        .opacity(bannerLoaded ? 0 : 1)
                    // The old hero's parallax stretch, scoped to this decorative
                    // strip (nothing interactive sits under the per-frame read):
                    // pulling down stretches the cover with the pull instead of
                    // baring page above it.
                    GeometryReader { geo in
                        let stretch = max(0, geo.frame(in: .scrollView).minY)
                        let visible = height + stretch
                        stretchyBanner(url, width: geo.size.width, visible: visible,
                                       total: visible + Self.bannerOverhang)
                            .offset(y: -stretch - Self.bannerOverhang)
                    }
                    .opacity(bannerLoaded ? 1 : 0)
                }
                // A new banner (edited): load it in afresh.
                .onChange(of: url) { _, _ in bannerLoaded = false }
            } else {
                typePlate(inks)
                    .frame(width: UIScreen.size.width, height: height)
                    .clipped()
                    .mask(
                        LinearGradient(stops: [.init(color: .black, location: 0.45), .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    )
            }
        }
        .frame(height: height)
        .opacity(arrived || reduceMotion ? 1 : 0)
        .animation(.smooth(duration: 0.6), value: arrived)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// How far the cover runs up past the strip's top (off-screen at rest),
    /// so the refresh spinner's hold — which the stretch doesn't track —
    /// reveals more photo, never a strip of bare page (the old hero's fix).
    private static let bannerOverhang: CGFloat = 400

    /// As the old hero's band: the cover at its visible size, a mirrored
    /// copy directly above it so its top edge carries on upward, and the
    /// photo blurred behind for the far overhang; solid down to 45% of the
    /// visible cover, gone by its foot.
    private func stretchyBanner(_ url: URL, width: CGFloat, visible: CGFloat, total: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            coverImage(url)
                .frame(width: width, height: total)
                .blur(radius: 24, opaque: true)
                .clipped()
            VStack(spacing: 0) {
                coverImage(url)
                    .frame(width: width, height: visible)
                    .clipped()
                    .scaleEffect(x: 1, y: -1)
                coverImage(url)
                    .frame(width: width, height: visible)
                    .clipped()
            }
        }
        .frame(width: width, height: total)
        .clipped()
        // No implicit animation on the per-frame geometry.
        .transaction { $0.animation = nil }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 1 - (visible * 0.55) / total),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
    }

    private func coverImage(_ url: URL) -> some View {
        KFImage(url)
            // A FIXED decode size: sized to the live (stretching) height,
            // every overscroll frame would re-process the image.
            .downsampled(to: UIScreen.size.width * 1.2, fade: 0)
            .loadDiskFileSynchronously()
            // Fade in only when actually downloaded; instant from cache.
            .onSuccess { result in
                if result.cacheType == .none, !reduceMotion {
                    withAnimation(.easeOut(duration: 0.4)) { bannerLoaded = true }
                } else {
                    bannerLoaded = true
                }
            }
            .resizable()
            .aspectRatio(contentMode: .fill)
    }

    /// No banner: a type plate — their name set big and faint, row after
    /// row, each row shifted like a misprint, drifting slowly.
    private func typePlate(_ inks: HeroInks) -> some View {
        VStack(alignment: .leading, spacing: -14) {
            ForEach(0 ..< 4, id: \.self) { row in
                Text(String(repeating: "\(viewModel.username.uppercased()) ", count: 3))
                    .font(.geist(76, weight: .bold))
                    .foregroundStyle(inks.type.opacity(row.isMultiple(of: 2) ? 0.06 : 0.03))
                    .lineLimit(1)
                    .fixedSize()
                    .offset(x: CGFloat(row) * -46)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .offset(x: 12, y: ViewConst.safeAreaInsets.top - 8)
        .scaleEffect(drift ? 1.05 : 1, anchor: .topLeading)
        .onAppear {
            // A render-server animation, so it costs nothing per frame.
            guard !reduceMotion, !drift else { return }
            withAnimation(.easeInOut(duration: 24).repeatForever(autoreverses: true)) { drift = true }
        }
    }

    // MARK: - On the field (centred, like the signup's assembling profile)

    private func content(_ inks: HeroInks) -> some View {
        VStack(spacing: 0) {
            avatar(inks)
                .blurArrive(0, y: 0, scale: 0.86)

            handle(inks)
                .padding(.top, 16)
                .blurArrive(1, y: 8)

            meta(inks)
                .padding(.top, 8)
                .blurArrive(2)

            if !viewModel.bio.isEmpty {
                Text(viewModel.bio)
                    .font(.appSubheadline)
                    .foregroundStyle(Color.vText)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .frame(maxWidth: 320)
                    .padding(.top, 14)
                    .blurArrive(3)
            }

            actions(inks)
                .padding(.top, 22)
                .frame(maxWidth: 440)
                .blurArrive(4)
        }
        .frame(maxWidth: .infinity)
    }

    /// "@handle", whole — it settles in with the rest of the header.
    private func handle(_ inks: HeroInks) -> some View {
        let name = viewModel.username.isEmpty ? "—" : viewModel.username
        return Text("@\(name)")
            .font(.geist(30, weight: .semibold))
            .foregroundStyle(inks.type)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .accessibilityAddTraits(.isHeader)
    }

    private func avatar(_ inks: HeroInks) -> some View {
        let hasPhoto = viewModel.profileImageURL != nil
        let inviting = isOwnProfile && !hasPhoto
        return ZStack {
            Group {
                if let url = viewModel.profileImageURL {
                    KFImage(url)
                        .placeholder { Color.vSurface2 }
                        .loadDiskFileSynchronously()
                        .downsampled(to: Self.avatarSize, fade: 0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(colors: [Color.vSurface2, .vBase], startPoint: .top, endPoint: .bottom)
                        Text(viewModel.username.first.map { String($0).uppercased() } ?? "?")
                            .font(.geist(44, weight: .semibold))
                            .foregroundStyle(Color.vText3)
                    }
                }
            }
            .frame(width: Self.avatarSize, height: Self.avatarSize)
            .clipShape(Circle())
            .opacity(avatarHidden ? 0 : 1)
            // Not observed state: it changes every scroll frame (see ProfileHero).
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { avatarFrameBox.rect = $0 }
            .transaction { $0.animation = nil }
        }
        .overlay(alignment: .bottomTrailing) {
            if inviting {
                LucideIcon(.plus, .sm)
                    .foregroundStyle(Color.vOnInverse)
                    .frame(width: 30, height: 30)
                    .background(Color.vInverse, in: Circle())
                    .offset(x: -2, y: -2)
            }
        }
        .contentShape(Circle())
        .onTapGesture {
            if hasPhoto {
                onAvatarTap(avatarFrameBox.rect)
            } else if isOwnProfile {
                onEditProfile()
            }
        }
        .accessibilityLabel(inviting ? "Add profile photo" : "Profile photo")
        .accessibilityAddTraits(hasPhoto || inviting ? .isButton : [])
    }

    /// "Producer · Songwriter" over "📍 New York · 12 followers", centred.
    private func meta(_ inks: HeroInks) -> some View {
        let roles = viewModel.tags.prefix(ProfileRoles.max).joined(separator: " · ")
        let followers = "\(viewModel.followersCount.compactCount) \(viewModel.followersCount == 1 ? "follower" : "followers")"
        return VStack(spacing: 5) {
            if !roles.isEmpty {
                Text(roles)
                    .font(.appBodyMedium)
                    .foregroundStyle(inks.type)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            HStack(spacing: 5) {
                if !viewModel.location.isEmpty {
                    LucideIcon(.mapPin, .xs)
                    Text(viewModel.location).lineLimit(1)
                    Text("·")
                }
                // Your own follower count: Followers & collaborators, with the
                // Artist Dashboard card at its top.
                Button {
                    router.navigateToNetwork()
                } label: {
                    Text(followers).underline(isOwnProfile, color: inks.type.opacity(0.35))
                }
                .buttonStyle(.plain)
                .allowsHitTesting(isOwnProfile)
            }
            .font(.appFootnote)
            .foregroundStyle(Color.vText3)
        }
    }

    // MARK: - Buttons (the welcome screen's pair of capsules)

    @ViewBuilder
    private func actions(_ inks: HeroInks) -> some View {
        HStack(spacing: 10) {
            if isOwnProfile {
                capsule("Edit profile", icon: .squarePen, filled: true, inks, action: onEditProfile)
                capsule("Share", icon: .share2, filled: false, inks, action: onShareProfile)
            } else {
                capsule(viewModel.isFollowing ? "Following" : "Follow",
                        icon: viewModel.isFollowing ? .userCheck : .userPlus,
                        filled: !viewModel.isFollowing, inks) {
                    Haptics.impact(.soft)
                    Task { await viewModel.toggleFollow(userId: userId) }
                }
                .animation(.easeInOut(duration: 0.22), value: viewModel.isFollowing)
                collabCapsule(inks)
            }
        }
    }

    /// Collab → the request composer; once there's a request ("Pending") or
    /// you're collaborators ("Message"), straight into the pair's thread.
    @ViewBuilder
    private func collabCapsule(_ inks: HeroInks) -> some View {
        switch viewModel.collaboratorStatus {
        case "accepted":
            capsule("Message", icon: .messageCircle, filled: false, inks, action: openCollabThread)
        case "pending":
            capsule("Pending", icon: .clock, filled: false, inks, action: openCollabThread)
        default:
            capsule("Collab", icon: .send, filled: false, inks) {
                viewModel.resetCollabComposer()
                viewModel.showCollabSheet = true
            }
        }
    }

    private func openCollabThread() {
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

    /// The pair of capsules: ink for the lead, the control fill for the other.
    private func capsule(_ title: String, icon: LucideIcon.Name, filled: Bool, _ inks: HeroInks,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                LucideIcon(icon, .md)
                Text(title)
                    .font(.appCalloutSemibold)
            }
                .foregroundStyle(filled ? Color.vOnInverse : Color.vText)
                .frame(maxWidth: .infinity)
                .frame(height: Self.buttonHeight)
                .background(filled ? Color.vInverse : Color.vControl, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(CardPress())
    }
}

/// The header's colours: the plain page's (it once sat on a brand-blue field).
private struct HeroInks {
    let type = Color.vText
}
