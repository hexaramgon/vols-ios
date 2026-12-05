//
//  SheetHeader.swift
//  DesignSystem
//
//  The shared header for slide-up bottom sheets — a leading icon/avatar tile, a
//  title + optional subtitle, and a trailing "X" close button. No hairline
//  under it by default (2026-10-24: the sheets read cleaner without it; pass
//  `divider: true` for one that needs it). Mirrors the CollabRequestSheet look so every sheet reads as
//  one family. Use the `icon:` convenience for a Lucide-glyph tile, or the
//  trailing-closure form to supply a custom leading view (e.g. an avatar).
//

import SwiftUI

public struct SheetHeader<Leading: View>: View {
    private let title: String
    private let subtitle: String?
    private let onClose: () -> Void
    private let leading: Leading
    /// A touch larger (title 15 / subtitle 13) for sheets that are a primary
    /// choice, e.g. New post.
    private let prominent: Bool
    /// The hairline under the header; off for list pickers (Add to
    /// playlist / Workspace), where the rows start right under it.
    private let divider: Bool
    /// Space above the row. 24 clears a sheet's drag indicator; full-screen
    /// flows (New post pages) have no indicator and pass less.
    private let topPadding: CGFloat
    /// The close X in a Liquid Glass circle (New post) instead of bare.
    private let glassClose: Bool
    /// Title Case the title (fixed UI titles). Off when it's something a
    /// person typed — a track / file / listing name, a username — which
    /// shows exactly as written.
    private let titleCase: Bool

    public init(
        title: String,
        subtitle: String? = nil,
        prominent: Bool = false,
        divider: Bool = false,
        topPadding: CGFloat = 24,
        glassClose: Bool = false,
        titleCase: Bool = true,
        onClose: @escaping () -> Void,
        @ViewBuilder leading: () -> Leading
    ) {
        self.glassClose = glassClose
        self.titleCase = titleCase
        self.title = title
        self.subtitle = subtitle
        self.prominent = prominent
        self.divider = divider
        self.topPadding = topPadding
        self.onClose = onClose
        self.leading = leading()
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                leading
                VStack(alignment: .leading, spacing: 2) {
                    Text(titleCase ? title.titleCased : title)
                        .font(prominent ? .appCalloutSemibold : .appSubheadlineSemibold)
                        .foregroundStyle(Color.vText)
                    if let subtitle {
                        Text(subtitle)
                            .font(prominent ? .appFootnote : .appCaption)
                            .foregroundStyle(Color.vText3)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Button(action: onClose) {
                    if glassClose {
                        // iOS 26 close: the X in a Liquid Glass circle, the
                        // same 36pt as the leading tile (row height unchanged).
                        LucideIcon(.x, .lg)
                            .foregroundStyle(Color.vText2)
                            .frame(width: 36, height: 36)
                            .contentShape(Circle())
                            .glassEffect(.regular.interactive(), in: Circle())
                    } else {
                        LucideIcon(.x, .xl)
                            .foregroundStyle(Color.vText3)
                            .frame(width: 32, height: 32)
                            .minimumHitArea(for: 32)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            // Top padding clears the drag indicator / sheet edge (see topPadding).
            .padding(.top, topPadding)
            .padding(.bottom, 14)

            if divider {
                Divider().overlay(Color.vSurface2)
            }
        }
    }
}

/// The default leading element — a Lucide glyph in a soft circular tile,
/// matching the 36pt avatar used by the collab sheet.
public struct SheetHeaderIcon: View {
    private let name: LucideIcon.Name

    public init(_ name: LucideIcon.Name) { self.name = name }

    public var body: some View {
        LucideIcon(name, .md)
            .foregroundStyle(Color.vText2)
            .frame(width: 36, height: 36)
            .background(Color.vControl, in: Circle())
    }
}

public extension SheetHeader where Leading == SheetHeaderIcon {
    /// Convenience for the common case: a Lucide-glyph tile as the leading view.
    init(
        icon: LucideIcon.Name,
        title: String,
        subtitle: String? = nil,
        prominent: Bool = false,
        divider: Bool = false,
        topPadding: CGFloat = 24,
        glassClose: Bool = false,
        titleCase: Bool = true,
        onClose: @escaping () -> Void
    ) {
        self.init(title: title, subtitle: subtitle, prominent: prominent, divider: divider,
                  topPadding: topPadding, glassClose: glassClose, titleCase: titleCase, onClose: onClose) {
            SheetHeaderIcon(icon)
        }
    }
}
