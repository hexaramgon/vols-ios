//
//  InboxTab.swift
//  Volspire
//
//  The Messages tab: the inbox, or Workspace, picked from the page's title
//  (`FeatureFlags.messagesWorkspaceMenu`). The bar's tab is Messages either way.
//

import DesignSystem
import SwiftUI

enum InboxPage: CaseIterable {
    case messages, workspace

    var title: String {
        switch self {
        case .messages: "Messages"
        case .workspace: "Workspace"
        }
    }

    var icon: LucideIcon.Name {
        switch self {
        case .messages: .messagesSquare
        case .workspace: .folder
        }
    }
}

struct InboxTab: View {
    @Binding var page: InboxPage
    /// Workspace is made the first time it's picked; then both stay, each
    /// where you left it (as the bar's tabs do).
    @State private var workspaceOpened = false
    @Environment(\.isActiveRootTab) private var isActiveTab

    var body: some View {
        ZStack {
            MessagesScreen(isTabRoot: true, titleMenu: menu)
                .modifier(Shown(page == .messages, inActiveTab: isActiveTab))
            if workspaceOpened || page == .workspace {
                WorkspaceScreen(titleMenu: menu)
                    .modifier(Shown(page == .workspace, inActiveTab: isActiveTab))
            }
        }
        .onChange(of: page) { _, page in
            if page == .workspace { workspaceOpened = true }
            // A search left open on the other page would keep its keyboard up.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    private var menu: ScreenHeaderMenu? {
        guard FeatureFlags.messagesWorkspaceMenu else { return nil }
        return ScreenHeaderMenu(
            items: InboxPage.allCases.map { .init(title: $0.title, icon: $0.icon) },
            onSelect: { title in
                if let pick = InboxPage.allCases.first(where: { $0.title == title }) { page = pick }
            }
        )
    }

    private struct Shown: ViewModifier {
        let shown: Bool
        let inActiveTab: Bool

        init(_ shown: Bool, inActiveTab: Bool) {
            self.shown = shown
            self.inActiveTab = inActiveTab
        }

        func body(content: Content) -> some View {
            content
                .opacity(shown ? 1 : 0)
                .allowsHitTesting(shown)
                .accessibilityHidden(!shown)
                .environment(\.isActiveRootTab, shown && inActiveTab)
        }
    }
}
