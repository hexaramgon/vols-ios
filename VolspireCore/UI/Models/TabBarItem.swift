//
//  TabBarItem.swift
//  Volspire
//
//

import DesignSystem
import SwiftUI

enum TabBarItem: Hashable, CaseIterable {
    case home       // collabFirst: "Board" (the collab board); else "Explore"
    case meetups    // collabFirst: curated NYC meetups
    case library    // legacy: playlists, saved tracks, music lists
    case newPost
    /// collabFirst: the middle tab — Popular Today + Spotlight.
    case explore
    case messages   // collabFirst: inbox; each chat opens its shared folders
    case workspace  // legacy: Workspace folders
    case profile

    /// The tabs in the bar, left to right.
    static var bar: [TabBarItem] {
        FeatureFlags.collabFirst
            ? [.explore, .meetups, .home, .messages, .profile]
            : [.home, .library, .newPost, .workspace, .profile]
    }

    /// The tab the app opens on: collab-first, Explore (far left).
    static var launch: TabBarItem { FeatureFlags.collabFirst ? .explore : .home }

    /// The bar's tabs that show a screen (all but the New Post "+").
    static var content: [TabBarItem] { bar.filter { $0 != .newPost } }
}

extension TabBarItem {
    var title: String {
        switch self {
        case .home: FeatureFlags.collabFirst ? "Board" : "Explore"
        case .meetups: "Meetups"
        case .library: "Library"
        case .newPost: "New Post"
        case .explore: "Explore"
        case .messages: "Messages"
        case .workspace: "Workspace"
        case .profile: "Profile"
        }
    }

    var image: Image {
        switch self {
        case .home: FeatureFlags.collabFirst ? Image(lucide: .layoutGrid) : Image(lucide: .house)
        case .meetups: Image(lucide: .calendarDays)
        case .library: Image(lucide: .library)
        case .newPost: Image(lucide: .circlePlus)
        case .explore: Image(lucide: .sparkles)
        case .messages: Image(lucide: .messagesSquare)
        case .workspace: Image(lucide: .folder)
        case .profile: Image(lucide: .user)
        }
    }

    /// The filled glyph shown while the tab is selected (tabs without a
    /// filled Lucide variant keep their outline; the pill marks them).
    var selectedImage: Image {
        switch self {
        case .home: FeatureFlags.collabFirst ? Image(lucide: .layoutGrid) : Image(lucide: .houseFill)
        case .meetups: Image(lucide: .calendarDays)
        case .library: Image(lucide: .libraryFill)
        case .newPost: Image(lucide: .circlePlus)
        case .explore: Image(lucide: .sparkles)
        case .messages: Image(lucide: .messagesSquare)
        case .workspace: Image(lucide: .folderFill)
        case .profile: Image(lucide: .userFill)
        }
    }
}
