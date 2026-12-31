//
//  ChatFoldersSheet.swift
//  Volspire
//
//  Collab-first, Workspace lives inside Messages: a chat's header folder
//  button opens this sheet, which lists the Workspace folders you and the
//  other person are both in. Tap one to open it. With none, "Create shared
//  folder" makes one and adds them as an editor.
//
//  "Shared" is read from membership: folders they own that you're in, plus
//  folders you're both members of (each other folder's member list is
//  fetched in parallel). No new tables.
//

import DesignSystem
import Services
import SwiftUI

struct ChatFoldersSheet: View {
    let otherUserId: String
    let otherUsername: String
    /// Opens the picked folder; the presenter navigates once the sheet is gone.
    let onOpen: (_ folderId: String, _ folderName: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(Dependencies.self) private var dependencies
    @Environment(WorkspaceStore.self) private var workspaceStore
    @Environment(SocialStore.self) private var socialStore

    @State private var shared: [ApiUserFolder]?
    @State private var failed = false
    @State private var creating = false
    @State private var createError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(icon: .folder, title: "Shared Folders",
                        subtitle: "You and @\(otherUsername)", prominent: true) { dismiss() }
            content
                .padding(.top, 6)
                .padding(.bottom, 12)
        }
        .selfSizedDetent()
        .sheetBackground()
        .task { await load() }
        .animation(.easeInOut(duration: 0.2), value: shared?.map(\.folderId))
    }

    @ViewBuilder
    private var content: some View {
        if failed {
            LoadErrorView(icon: .folder, title: "Couldn't load folders") {
                Task { await load() }
            }
            .padding(.vertical, 24)
        } else if let shared {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(shared) { folder in
                    WorkspaceFolderRow(folder: folder) { onOpen(folder.folderId, folder.name) }
                        .padding(.horizontal, ViewConst.screenPaddings)
                }
                if shared.isEmpty {
                    Text("Nothing shared yet. Make a folder for the files you trade in this chat: stems, demos, lyrics.")
                        .font(.appSubheadline)
                        .foregroundStyle(Color.vText3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, ViewConst.screenPaddings)
                        .padding(.bottom, 16)
                }
                if let createError {
                    Text(createError)
                        .font(.appFootnote)
                        .foregroundStyle(Color.vError)
                        .padding(.horizontal, ViewConst.screenPaddings)
                        .padding(.bottom, 8)
                }
                let label = shared.isEmpty ? "Create shared folder" : "New shared folder"
                Group {
                    if shared.isEmpty {
                        PrimaryButton(label, icon: .folderPlus, busy: creating) { Task { await create() } }
                    } else {
                        SecondaryButton(label, icon: .folderPlus, busy: creating) { Task { await create() } }
                    }
                }
                .padding(.horizontal, ViewConst.screenPaddings)
                .padding(.top, shared.isEmpty ? 0 : 12)
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
        }
    }

    // MARK: - Data

    private func load() async {
        failed = false
        await workspaceStore.loadFoldersIfNeeded()
        guard workspaceStore.foldersLoaded else {
            failed = workspaceStore.foldersFailed
            return
        }
        let other = otherUserId.lowercased()
        let folders = workspaceStore.folders
        // Theirs: you're in it (it's in your list). Anyone else's (yours
        // included): check whether they're a member too.
        let theirs = Set(folders.filter { $0.ownerId.lowercased() == other }.map(\.folderId))
        let toCheck = folders.filter { !theirs.contains($0.folderId) }.map(\.folderId)
        let service = dependencies.supabaseService
        let withThem: Set<String> = await withTaskGroup(of: String?.self) { group in
            for id in toCheck {
                group.addTask {
                    let members = (try? await service.getFolderMembers(folderId: id)) ?? []
                    return members.contains { $0.userId.lowercased() == other } ? id : nil
                }
            }
            var ids = Set<String>()
            for await id in group { if let id { ids.insert(id) } }
            return ids
        }
        shared = folders.filter { theirs.contains($0.folderId) || withThem.contains($0.folderId) }
    }

    private func create() async {
        creating = true
        createError = nil
        defer { creating = false }
        let me = socialStore.myProfile?.username ?? "Me"
        do {
            let folderId = try await workspaceStore.createFolder(
                name: "\(me) × \(otherUsername)",
                description: "Shared from your chat"
            )
            try await dependencies.supabaseService.addFolderMember(
                folderId: folderId, username: otherUsername, role: "editor"
            )
            await workspaceStore.refreshFolders()
            Haptics.success()
            onOpen(folderId, workspaceStore.folder(folderId)?.name ?? "\(me) × \(otherUsername)")
        } catch {
            createError = error.localizedDescription
        }
    }
}
