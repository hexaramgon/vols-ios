//
//  ScreenHeader.swift
//  Volspire
//
//  The tab-root header bar (Library, Workspace): the title centred in
//  headline weight in a 44pt row under the status bar, with trailing actions
//  as iOS 26 Liquid Glass buttons. Attach it with `.screenHeader(...)` on the
//  page's scroll view: it rides in a `safeAreaBar`, so the page scrolls under
//  it with the system scroll-edge effect (no fill or hairline of its own).
//

import DesignSystem
import SwiftUI

/// Pages a tab can switch between from its header's title: the title gets an
/// arrow, and a tap on it opens the list.
struct ScreenHeaderMenu {
    struct Item: Hashable {
        let title: String
        let icon: LucideIcon.Name
    }

    let items: [Item]
    let onSelect: (_ title: String) -> Void
}

struct ScreenHeader<Trailing: View>: View {
    let title: String
    /// With a subtitle it's the Explore / Collab Board header instead: the
    /// title bold at the leading edge over a small caption line (optionally
    /// with an icon), actions at the trailing edge.
    var subtitle: String?
    var subtitleIcon: LucideIcon.Name?
    /// Only with a subtitle.
    var titleMenu: ScreenHeaderMenu?
    @ViewBuilder let trailing: () -> Trailing

    init(_ title: String, subtitle: String? = nil, subtitleIcon: LucideIcon.Name? = nil,
         titleMenu: ScreenHeaderMenu? = nil,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.subtitleIcon = subtitleIcon
        self.titleMenu = titleMenu
        self.trailing = trailing
    }

    var body: some View {
        if let subtitle {
            // ExploreHeaderBand's brand row, the same type and spacing.
            HStack(spacing: 2) {
                if let titleMenu {
                    Menu {
                        Picker("Show", selection: Binding(get: { title }, set: { titleMenu.onSelect($0) })) {
                            ForEach(titleMenu.items, id: \.title) { item in
                                Label { Text(item.title) } icon: { Image(lucide: item.icon) }
                            }
                        }
                    } label: {
                        titleBlock(subtitle).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title)
                    .accessibilityHint("Switches to another page")
                } else {
                    titleBlock(subtitle)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) { trailing() }
                        .environment(\.inGlassBar, true)
                }
                .padding(.vertical, 2)
            }
            .padding(.horizontal, ViewConst.screenPaddings - 9)
        } else {
            centredHeader
        }
    }

    private func titleBlock(_ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.appTitle3Bold)
                if titleMenu != nil { LucideIcon(.chevronDown, .md) }
            }
            .foregroundStyle(Color.vText)
            HStack(spacing: 4) {
                if let subtitleIcon { LucideIcon(subtitleIcon, .xs) }
                Text(subtitle)
            }
            .font(.appCaptionMedium)
            .foregroundStyle(Color.vText3)
        }
        .padding(.vertical, 4)
        .padding(.leading, 9)
    }

    private var centredHeader: some View {
        ZStack {
            Text(title.titleCased)
                .font(.appHeadline)
                .foregroundStyle(Color.vText)
                .lineLimit(1)
                .padding(.horizontal, 64)
                .accessibilityAddTraits(.isHeader)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    trailing()
                        .environment(\.inGlassBar, true)
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(height: 44)
        .frame(maxWidth: .infinity)
    }
}

extension View {
    /// Pins a tab-root `ScreenHeader` over this scroll view as a
    /// `safeAreaBar`: content starts below it and scrolls under it with the
    /// soft iOS 26 scroll-edge effect.
    func screenHeader<Trailing: View>(
        _ title: String,
        subtitle: String? = nil,
        subtitleIcon: LucideIcon.Name? = nil,
        titleMenu: ScreenHeaderMenu? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) -> some View {
        scrollEdgeEffectStyle(.soft, for: .top)
            .safeAreaBar(edge: .top, spacing: 0) {
                ScreenHeader(title, subtitle: subtitle, subtitleIcon: subtitleIcon, titleMenu: titleMenu, trailing: trailing)
                    .padding(.top, ViewConst.headerTopPadding)
                    .padding(.bottom, ViewConst.headerBottomPadding)
            }
    }
}
