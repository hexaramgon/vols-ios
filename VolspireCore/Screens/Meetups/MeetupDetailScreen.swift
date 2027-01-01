//
//  MeetupDetailScreen.swift
//  Volspire
//
//  A meetup's page: the gradient cover bleeding under the status bar (the
//  service page's stretchy hero), kind + title, when / where / spots, the
//  RSVP and Sponsor actions, who's presenting and hosting, the about text,
//  who it's for, a map of the venue, and who's going.
//  Data: Supabase via `MeetupsModel` (MeetupModels.swift).
//

import DesignSystem
import MapKit
import MediaLibrary
import Services
import SwiftUI

struct MeetupDetailScreen: View {
    let meetupId: String

    @Environment(\.dismiss) private var dismiss
    @Environment(MeetupsModel.self) private var model
    @Environment(WorkspaceStore.self) private var workspaceStore
    @Environment(Router.self) private var router
    @Environment(Dependencies.self) private var dependencies
    @Environment(PlayerController.self) private var playerController
    @State private var applyIntent: MeetupApplication.Intent?
    /// The host's edit form is open.
    @State private var editing = false
    /// This page's own fetch has answered (a meetup off the list — opened
    /// from a notification — shows once it has).
    @State private var fetched = false


    private let coverHeight: CGFloat = 170

    var body: some View {
        Group {
            if let meetup = model.meetup(meetupId) {
                page(meetup)
            } else if !model.loaded || !fetched {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .appNavBar(title: "Meetup", onBack: { dismiss() })
            } else {
                HomeEmpty(title: "Meetup not found", message: "It may have been taken down.") {
                    LucideIcon(.calendarDays, .hero).foregroundStyle(Color.vText3)
                }
                .appNavBar(title: "Meetup", onBack: { dismiss() })
            }
        }
        .background(Color.vBase.ignoresSafeArea())
        .navigationBarHidden(true)
        // Opened straight from a link: the list loads first. Every
        // appearance refreshes this meetup (back from the vault, its counts).
        .task {
            model.attach(dependencies.supabaseService)
            await model.loadIfNeeded()
            await model.reload(meetupId)
            fetched = true
        }
        .onAppear {
            // Back on the page (e.g. from its vault): fresh counts.
            if fetched { Task { await model.reload(meetupId) } }
            Task { await model.refreshStanding() }
        }
    }

    private func page(_ meetup: Meetup) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                GeometryReader { geo in
                    // Pull-down stretches the cover; the safe-area inset makes
                    // it bleed under the status bar. The reader's own frame
                    // stays `coverHeight`, so the content below never moves.
                    let safeTop = ViewConst.safeAreaInsets.top
                    let stretch = max(0, geo.frame(in: .global).minY)
                    let total = coverHeight + stretch + safeTop
                    MeetupCover(meetup: meetup, iconSize: 200)
                        .frame(height: total)
                        // Blends into the page like the profile banner: solid
                        // down to 45% of the visible cover, gone by its foot
                        // (no hard edge where the content starts).
                        .mask {
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0),
                                    .init(color: .black, location: 1 - (coverHeight * 0.55) / total),
                                    .init(color: .clear, location: 1),
                                ],
                                startPoint: .top, endPoint: .bottom
                            )
                        }
                        .transaction { $0.animation = nil }
                        .offset(y: -stretch - safeTop)
                }
                .frame(height: coverHeight)

                VStack(alignment: .leading, spacing: 24) {
                    titleBlock(meetup)
                    facts(meetup)
                    actions(meetup)
                    people(meetup)
                    vault(meetup)
                    section("About") {
                        Text(meetup.about)
                            .font(.appBody)
                            .foregroundStyle(Color.vText2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    section("Who it's for") {
                        FlowChips(items: meetup.lookingFor)
                    }
                    section("Where") { venueMap(meetup) }
                    section("Who's going") { going(meetup) }
                }
                .padding(.horizontal, ViewConst.screenPaddings)
                .padding(.top, 18)
                .padding(.bottom, 40 + playerController.contentBottomInset)
            }
        }
        .scrollIndicators(.hidden)
        .minimizesTabBarOnScroll()
        .appNavBar(title: meetup.title, collapsing: true, fadeTitle: true,
                   overlaysContent: true, onBack: { dismiss() })
        .fullScreenCover(item: $applyIntent) { intent in
            MeetupApplySheet(intent: intent, meetup: meetup)
        }
        .fullScreenCover(isPresented: $editing) {
            MeetupEditSheet(meetup: meetup)
        }
    }

    // MARK: - Blocks

    private func titleBlock(_ meetup: Meetup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(meetup.title)
                .font(.appTitleSemibold)
                .foregroundStyle(Color.vText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func facts(_ meetup: Meetup) -> some View {
        let day = meetup.startsAt.meetupFormatted(.dateTime.weekday(.wide).month(.wide).day())
        let start = meetup.startsAt.meetupClock
        let end = meetup.endsAt.meetupClock
        let spots = model.spotsLeft(meetup)
        return VStack(alignment: .leading, spacing: 14) {
            factRow(.calendarDays, day, "\(start) – \(end)")
            factRow(.mapPin, meetup.venue, "\(meetup.street) · \(meetup.place)")
            factRow(.users, "\(model.goingCount(meetup)) going",
                    spots == 0 ? "Full" : "\(spots) of \(meetup.capacity) spots left")
        }
    }

    private func factRow(_ icon: LucideIcon.Name, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            LucideIcon(icon, .md)
                .foregroundStyle(Color.vText2)
                .frame(width: 36, height: 36)
                .background(Color.vControl, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.appSubheadlineSemibold)
                    .foregroundStyle(Color.vText)
                Text(detail)
                    .font(.appFootnote)
                    .foregroundStyle(Color.vText3)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The vault: the meetup's shared folder. Going or hosting: opens it
    /// (drop your tracks in ahead of time, hear the room's). Otherwise: how
    /// full it is, locked until you RSVP.
    private func vault(_ meetup: Meetup) -> some View {
        let folderId = meetup.vaultFolderId
        let open = folderId != nil && (model.isGoing(meetup.id) || model.isHost(meetup))
        let n = meetup.vaultCount
        let dropped = n == 1 ? "1 track dropped" : "\(n) tracks dropped"
        let subtitle: String = if open {
            n == 0 ? "Be the first to drop a track before the night." : "\(dropped) · Add yours before the night."
        } else if model.isGoing(meetup.id) {
            "Opening your seat…"
        } else {
            n == 0 ? "RSVP to drop your tracks ahead of time." : "\(dropped) · RSVP to listen and add yours."
        }
        return VStack(alignment: .leading, spacing: 10) {
            vaultCard(meetup, open: open, subtitle: subtitle)
            // Going: what's in it, playable right here.
            if open, let folderId {
                vaultPreview(meetup, folderId: folderId)
            }
        }
    }

    private func vaultCard(_ meetup: Meetup, open: Bool, subtitle: String) -> some View {
        Button {
            guard open, let folderId = meetup.vaultFolderId else { return }
            router.navigateToFolder(folderId: folderId, folderName: "Vault · \(meetup.title)")
        } label: {
            HStack(spacing: 14) {
                LucideIcon(open ? .folderOpen : .lock, .md)
                    .foregroundStyle(Color.vText)
                    .frame(width: 44, height: 44)
                    .background(Color.vSurface2, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("The vault")
                        .font(.appSubheadlineSemibold)
                        .foregroundStyle(Color.vText)
                    Text(subtitle)
                        .font(.appFootnote)
                        .foregroundStyle(Color.vText3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if open {
                    LucideIcon(.chevronRight, .sm).foregroundStyle(Color.vText3)
                }
            }
            .padding(14)
            .background(Color.vSurface, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        }
        .buttonStyle(CardPress())
        .disabled(!open)
        .accessibilityLabel("The vault, \(subtitle)")
    }

    /// The vault's newest drops (up to 4) as rows — tap to play (the whole
    /// vault queues, like the folder screen); "See all" opens the folder.
    @ViewBuilder
    private func vaultPreview(_ meetup: Meetup, folderId: String) -> some View {
        let items = workspaceStore.files(in: folderId).compactMap { f in vaultItem(f).map { (f, $0) } }
        Group {
            if !items.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(items.prefix(4).enumerated()), id: \.element.0.id) { i, pair in
                        vaultRow(pair.0, item: pair.1, queue: items.map(\.1))
                        if i < min(items.count, 4) - 1 {
                            Rectangle().fill(Color.vDivider).frame(height: 1).padding(.leading, 62)
                        }
                    }
                    if items.count > 4 {
                        Button {
                            router.navigateToFolder(folderId: folderId, folderName: "Vault · \(meetup.title)")
                        } label: {
                            Text("See all \(items.count)")
                                .font(.appFootnoteMedium)
                                .foregroundStyle(Color.vText2)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.3), value: items.count)
        // Fresh on every visit (back from the folder with a new drop).
        .task(id: folderId) { await workspaceStore.refreshFiles(folderId: folderId) }
    }

    private func vaultRow(_ file: ApiFolderFile, item: PlayerController.WorkspacePlayItem,
                          queue: [PlayerController.WorkspacePlayItem]) -> some View {
        let current = playerController.state.currentMediaID == MediaID(item.mediaId)
        let playing = current && playerController.state.isPlaying
        return Button {
            if current { playerController.onPlayPause() } else { playerController.playWorkspace(queue, startAt: item.mediaId) }
        } label: {
            HStack(spacing: 12) {
                Group {
                    if let cover = item.coverURL {
                        ArtworkView(.webImage(cover), cornerRadius: Radius.tile, side: 48)
                    } else {
                        LucideIcon(.fileAudio, .md)
                            .foregroundStyle(Color.vText2)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.vSurface2)
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
                .playingCoverOverlay(active: current, playing: playing, cornerRadius: Radius.tile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.appSubheadlineMedium)
                        .foregroundStyle(Color.vText)
                        .lineLimit(1)
                    Text(item.artist.isEmpty ? "In the vault" : "@\(item.artist)")
                        .font(.appFootnote)
                        .foregroundStyle(Color.vText3)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                LucideIcon(playing ? .pauseFill : .playFill, .sm)
                    .foregroundStyle(Color.vText)
                    .frame(width: 32, height: 32)
                    .background(Color.vSurface, in: Circle())
            }
            .padding(.vertical, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.title)\(item.artist.isEmpty ? "" : " by \(item.artist)")")
    }

    /// A vault entry as a play item (the folder screen's mapping); nil if it
    /// isn't audio.
    private func vaultItem(_ file: ApiFolderFile) -> PlayerController.WorkspacePlayItem? {
        if file.type == "track", let audio = file.trackAudioUrl.flatMap({ URL(string: $0) }) {
            return .init(mediaId: file.trackId ?? file.fileId, fileId: nil,
                         title: file.trackTitle ?? file.name, artist: file.trackArtist ?? "",
                         audioURL: audio, coverURL: file.trackCoverUrl.flatMap { URL(string: $0) })
        }
        let ext = (file.name as NSString).pathExtension.lowercased()
        let isAudio = file.fileType?.lowercased().hasPrefix("audio/") == true
            || ["mp3", "wav", "aiff", "aif", "flac", "ogg", "aac", "m4a"].contains(ext)
        if isAudio, let audio = file.fileUrl.flatMap({ URL(string: $0) }) {
            return .init(mediaId: file.fileId, fileId: file.fileId,
                         title: FileNameRules.displayName(file.name), artist: file.uploaderUsername ?? "",
                         audioURL: audio, coverURL: nil, artistUserId: file.ownerId)
        }
        return nil
    }

    /// Cancelling: the app's confirm sheet (as Delete account) — and if you
    /// dropped tracks in the vault, that they'll leave with you.
    private func confirmCancel(_ meetup: Meetup) {
        // A host's drops stay (the vault is theirs either way).
        let n = model.isHost(meetup) ? 0 : meetup.myVaultCount
        let vaultNote = n == 0 ? "" : (n == 1
            ? " The track you dropped in the vault will be removed too."
            : " The \(n) tracks you dropped in the vault will be removed too.")
        ConfirmCenter.shared.present(DestructiveConfirm(
            icon: .logOut,
            title: "Cancel your RSVP?",
            message: "Your spot at \(meetup.title) goes to someone else." + vaultNote,
            actionLabel: "Cancel RSVP"
        ) {
            withAnimation(.smooth(duration: 0.2)) { model.toggleRSVP(meetup.id) }
        })
    }

    /// RSVP, minding your record: paused (strike limit) → why, and when it
    /// lifts; recent no-shows → are you sure (and how close the pause is);
    /// otherwise straight in.
    private func requestRSVP(_ meetup: Meetup) {
        let rsvp = {
            Haptics.success()
            withAnimation(.smooth(duration: 0.2)) { model.toggleRSVP(meetup.id) }
        }
        guard let standing = model.standing else { return rsvp() }
        let months = standing.windowMonths
        if let until = model.rsvpPausedUntil {
            let day = until.formatted(.dateTime.month(.wide).day())
            ConfirmCenter.shared.present(DestructiveConfirm(
                icon: .pause,
                title: "RSVPs are paused",
                message: "Our records show you didn't show up to \(standing.noShows) meetups you RSVP'd to in the last \(months) months, so you can't RSVP to new ones until \(day). RSVPs you already have still count.",
                actionLabel: "Got it",
                destructive: false
            ) {})
            return
        }
        let n = standing.noShows
        guard n > 0 else { return rsvp() }
        let left = standing.strikeLimit - n
        let stakes = left <= 1
            ? "One more no-show and you won't be able to RSVP for \(standing.pauseDays) days."
            : "At \(standing.strikeLimit) no-shows, RSVPs pause for \(standing.pauseDays) days."
        ConfirmCenter.shared.present(DestructiveConfirm(
            icon: .triangleAlert,
            title: "Can you make it?",
            message: "Our records show you didn't show up to \(n == 1 ? "a meetup" : "\(n) meetups") you RSVP'd to in the last \(months) months. \(stakes) Only RSVP if you're sure you'll come.",
            actionLabel: "RSVP",
            destructive: false
        ) { rsvp() })
    }

    private func actions(_ meetup: Meetup) -> some View {
        let going = model.isGoing(meetup.id)
        let full = model.spotsLeft(meetup) == 0 && !going
        return HStack(spacing: 8) {
            if going {
                // Once it has started there's no cancelling (not coming
                // then is a no-show).
                let started = meetup.startsAt <= .now
                SecondaryButton("You're going", icon: .check, size: .inline, enabled: !started) {
                    confirmCancel(meetup)
                }
                .accessibilityHint(started ? "" : "Cancels your RSVP")
            } else {
                // No waitlist yet: a full room just reads "Full" (the server
                // refuses the RSVP with `meetup_full`).
                PrimaryButton(full ? "Full" : "RSVP", size: .inline, enabled: !full) {
                    requestRSVP(meetup)
                }
            }
            // The host's panel (who's going, attendance, remove / allow back)
            // in the Sponsor button's place — hosts don't sponsor their own
            // meetup. Volspire admins get it too.
            if meetup.canManage {
                SecondaryButton("Guest list", icon: .users, size: .inline) {
                    router.navigateToMeetupAttendees(meetup.id, title: meetup.title)
                }
                // Editable until it starts; then locked.
                let locked = meetup.startsAt <= .now
                SecondaryButton(locked ? "Locked" : "Edit", icon: locked ? .lock : .squarePen,
                                size: .inline, expands: false, enabled: !locked) {
                    editing = true
                }
                .accessibilityHint(locked ? "Meetups can't be edited once they start" : "Edit the meetup's details")
            } else if meetup.sponsor == nil {
                // Sponsored meetups are taken; an open one takes applications.
                SecondaryButton(model.hasApplied(.sponsor, meetupId: meetup.id) ? "Applied" : "Sponsor",
                                icon: .handshake, size: .inline,
                                enabled: !model.hasApplied(.sponsor, meetupId: meetup.id)) {
                    applyIntent = .sponsor
                }
            }
        }
    }

    private func people(_ meetup: Meetup) -> some View {
        VStack(spacing: 0) {
            if let sponsor = meetup.sponsor {
                personRow(name: sponsor, role: "Presented by", trailing: "Sponsor")
                Rectangle().fill(Color.vDivider).frame(height: 1).padding(.leading, 56)
            }
            personRow(name: meetup.host, role: "Hosted by",
                      trailing: meetup.host == "Volspire" ? "Curated" : "Approved host")
        }
        .padding(.horizontal, 14)
        .background(Color.vSurface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    private func personRow(name: String, role: String, trailing: String) -> some View {
        HStack(spacing: 12) {
            AvatarView(url: nil, name: name, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(role)
                    .font(.appCaption)
                    .foregroundStyle(Color.vText3)
                Text(name)
                    .font(.appSubheadlineSemibold)
                    .foregroundStyle(Color.vText)
            }
            Spacer(minLength: 0)
            Text(trailing)
                .font(.appCaption2Medium)
                .foregroundStyle(Color.vText3)
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private func venueMap(_ meetup: Meetup) -> some View {
        let coordinate = CLLocationCoordinate2D(latitude: meetup.latitude, longitude: meetup.longitude)
        let region = MKCoordinateRegion(center: coordinate,
                                        span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012))
        return VStack(alignment: .leading, spacing: 10) {
            Map(initialPosition: .region(region), interactionModes: []) {
                Marker(meetup.venue, coordinate: coordinate)
            }
            .frame(height: 170)
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .allowsHitTesting(false)
            Text("\(meetup.venue) · \(meetup.street), \(meetup.place)")
                .font(.appFootnote)
                .foregroundStyle(Color.vText3)
        }
    }

    private func going(_ meetup: Meetup) -> some View {
        let count = model.goingCount(meetup)
        let others = max(count - meetup.attendees.count - (model.isGoing(meetup.id) ? 1 : 0), 0)
        // Everyone named past the first two counts as "others" too.
        let named = Array(meetup.attendees.prefix(2))
        let rest = others + max(meetup.attendees.count - named.count, 0)
        var parts = (model.isGoing(meetup.id) ? ["You"] : []) + named
        if rest > 0 { parts.append(rest == 1 ? "1 other" : "\(rest) others") }
        let line: String = switch parts.count {
        case 0: "Be the first to go"
        case 1:
            if model.isGoing(meetup.id) { "You're the first one going" }
            else if named.isEmpty { "\(rest) going" }
            else { parts[0] }
        default: parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        }
        return HStack(spacing: 10) {
            AttendeeStack(names: meetup.attendees, size: 28, limit: 5)
            Text(line)
                .font(.appFootnote)
                .foregroundStyle(Color.vText2)
                .lineLimit(2)
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.appHeadline)
                .foregroundStyle(Color.vText)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

/// Wrapping quiet chips (who the meetup is for).
struct FlowChips: View {
    let items: [String]

    var body: some View {
        ChipFlowLayout(spacing: 8) {
            ForEach(items, id: \.self) { item in
                Text(item)
                    .font(.appFootnoteMedium)
                    .foregroundStyle(Color.inkText(0.85))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.vRowActive, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
            }
        }
    }
}
