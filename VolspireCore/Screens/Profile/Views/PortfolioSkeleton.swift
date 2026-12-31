//
//  PortfolioSkeleton.swift
//  Volspire
//
//  The collab-first profile's loading placeholder, laid out exactly like
//  PortfolioHeroView + ProfilePortfolio (banner strip, the avatar centred
//  across its foot, the handle, roles, place, the pair of capsules, then a
//  section title over the two-column square grid), so nothing jumps sideways
//  when the real page lands. (The old ProfileSkeleton put the avatar and
//  name on the left — a flash of the old layout before the centred one.)
//
//  A seed (photo + handle from the row that was tapped) is drawn in place,
//  unshimmered; the photo uses the hero's decode size, so it's one cache
//  entry with the real one.
//

import DesignSystem
import Kingfisher
import SwiftUI

struct PortfolioSkeleton: View {
    var seed: ProfileSeeds.Seed? = nil

    private static let avatarSize: CGFloat = 112

    var body: some View {
        VStack(spacing: 0) {
            // The banner strip's height (PortfolioHeroView).
            Color.clear
                .frame(height: ViewConst.safeAreaInsets.top + ProfileHeroView.coverHeight)

            VStack(spacing: 0) {
                avatar
                handle
                    .padding(.top, 16)
                VStack(spacing: 8) {
                    bone(width: 190, height: 16)
                    bone(width: 150, height: 12)
                }
                .padding(.top, 10)
                HStack(spacing: 10) {
                    Capsule().fill(Color.vSkeleton).frame(height: 50).shimmering()
                    Capsule().fill(Color.vSkeleton).frame(height: 50).shimmering()
                }
                .frame(maxWidth: 440)
                .padding(.top, 26)
            }
            .padding(.top, -Self.avatarSize * 0.5)
            .padding(.horizontal, 24)
            .padding(.bottom, 28)

            VStack(alignment: .leading, spacing: 12) {
                bone(width: 150, height: 20)
                    .padding(.horizontal, ViewConst.screenPaddings)
                HStack(spacing: 6) {
                    ForEach(0 ..< 2, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
                                .fill(Color.vSkeleton)
                                .aspectRatio(1, contentMode: .fit)
                                .shimmering()
                            bone(width: 110, height: 13)
                                .padding(.horizontal, 4)
                            bone(width: 80, height: 10)
                                .padding(.horizontal, 4)
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            .padding(.top, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .ignoresSafeArea(edges: .top)
        .accessibilityLabel("Loading profile")
    }

    @ViewBuilder
    private var avatar: some View {
        if let url = seed?.avatarURL {
            KFImage(url)
                .placeholder { Circle().fill(Color.vSkeleton) }
                .loadDiskFileSynchronously()
                .downsampled(to: Self.avatarSize, fade: 0)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: Self.avatarSize, height: Self.avatarSize)
                .clipShape(Circle())
        } else {
            Circle()
                .fill(Color.vSkeleton)
                .frame(width: Self.avatarSize, height: Self.avatarSize)
                .shimmering()
        }
    }

    @ViewBuilder
    private var handle: some View {
        if let name = seed?.username {
            Text("@\(name)")
                .font(.geist(30, weight: .semibold))
                .foregroundStyle(Color.vText)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        } else {
            bone(width: 170, height: 30)
        }
    }

    private func bone(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
            .fill(Color.vSkeleton)
            .frame(width: width, height: height)
            .shimmering()
    }
}
