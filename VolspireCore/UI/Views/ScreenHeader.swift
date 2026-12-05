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

struct ScreenHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: () -> Trailing

    init(_ title: String, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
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
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) -> some View {
        scrollEdgeEffectStyle(.soft, for: .top)
            .safeAreaBar(edge: .top, spacing: 0) {
                ScreenHeader(title, trailing: trailing)
            }
    }
}
