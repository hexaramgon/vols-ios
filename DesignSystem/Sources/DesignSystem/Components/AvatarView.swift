//
//  AvatarView.swift
//  Volspire
//
//  The one avatar treatment: remote image in a circle with an initial-letter
//  fallback (person glyph when there's no name). Every user avatar — chat,
//  inbox, comments, listings, notifications, rails, settings — renders
//  through this; don't hand-roll KFImage + Circle + fallback again.
//  Decorations that vary by surface (unread dots, action badges, borders)
//  stay at the call site as overlays.
//

import Kingfisher
import SwiftUI

public struct AvatarView: View {
    let url: URL?
    let name: String?
    let size: CGFloat
    private let fill: Color

    /// - fill: the no-photo circle's colour (default vSurface) — for avatars
    ///   sitting on a vSurface card, where the default would vanish.
    public init(url: URL?, name: String?, size: CGFloat, fill: Color? = nil) {
        // Anywhere else reads as no photo (the initial).
        self.url = url.flatMap { ImageHosts.allows($0) ? $0 : nil }
        self.name = name
        self.size = size
        self.fill = fill ?? Self.fallbackFill
    }

    /// Convenience for the common "optional URL string" DTO shape.
    public init(urlString: String?, name: String?, size: CGFloat) {
        self.init(url: urlString.flatMap { URL(string: $0) }, name: name, size: size)
    }

    public var body: some View {
        Group {
            if let url {
                KFImage(url)
                    // Shimmering grey while the image loads — never a blank
                    // hole in the layout.
                    .placeholder { Circle().fill(fill).shimmering() }
                    .downsampled(to: Self.decodeSide(size))
                    .resizable()
                    .scaledToFill()
            } else if let letter = name?.first {
                Text(String(letter).uppercased())
                    .font(.geist(max(9, (size * 0.42).rounded()), weight: .semibold))
                    .foregroundStyle(Self.fallbackTint)
            } else {
                LucideIcon(.user, size: (size * 0.45).rounded())
                    .foregroundStyle(Self.fallbackTint)
            }
        }
        .frame(width: size, height: size)
        .background(fill)
        .clipShape(Circle())
    }

    /// The size the photo is decoded at: the next step up from `size`, so the
    /// app's fifteen or so avatar sizes share a few copies instead of each
    /// making its own. Close enough together that it looks the same.
    private static func decodeSide(_ size: CGFloat) -> CGFloat {
        [24, 32, 40, 56, 80, 120].first { $0 >= size } ?? size
    }

    private static let fallbackFill = Color.vSurface
    private static let fallbackTint = Color.vText2
}

#Preview {
    HStack(spacing: 14) {
        AvatarView(url: nil, name: "volspire", size: 44)
        AvatarView(url: nil, name: nil, size: 44)
        AvatarView(url: nil, name: "k", size: 22)
    }
    .padding()
    .background(Color.black)
}
