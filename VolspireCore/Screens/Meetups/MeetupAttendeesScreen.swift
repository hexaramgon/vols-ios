//
//  MeetupAttendeesScreen.swift
//  Volspire
//
//  A meetup's host panel (opened from its page, host only): who's going,
//  newest RSVP first, each with Remove — their seat, vault access and vault
//  drops go, and they can't RSVP again — and who was removed, each with
//  Allow back (they may RSVP again; they aren't re-seated). Once the meetup
//  starts (until 14 days after it ends), each guest is marked Showed up or
//  No-show; a no-show is a strike, and every row shows the person's record
//  across meetups so a flaky guest stands out. Rows open the person's
//  profile. Reads `get_meetup_attendees`; the server refuses anyone but the
//  host or a Volspire admin (`not_meetup_host`).
//

import DesignSystem
import Services
import SwiftUI

struct MeetupAttendeesScreen: View {
    let meetupId: String
    let title: String

    @Environment(Dependencies.self) private var dependencies
    @Environment(MeetupsModel.self) private var model

    @State private var going: [ApiMeetupAttendee] = []
    @State private var removed: [ApiMeetupAttendee] = []
    @State private var loading = true
    @State private var failed = false
    /// The rows whose Remove / Allow back is on its way.
    @State private var busy: Set<String> = []
    /// Set once the first load has landed — row moves animate after it.
    @State private var settled = false
    /// Attendance can be marked (started, and within 14 days of the end).
    @State private var canMark = false
    /// The guest whose mark sheet is open.
    @State private var markTarget: ApiMeetupAttendee?
    /// Guests' ratings (shown once the meetup is over).
    @State private var feedback: ApiMeetupFeedback?

    var body: some View {
        SettingsSectionPage(title: "Guest list") {
            if failed && going.isEmpty && removed.isEmpty {
                LoadErrorView { Task { await load() } }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
            } else {
                ZStack(alignment: .top) {
                    if loading {
                        SettingsGroup(title: "Going") {
                            SkeletonRows(count: 4, thumb: .circle(size: 32), line2: nil, verticalPadding: 12)
                        }
                        .transition(.opacity)
                    } else {
                        VStack(alignment: .leading, spacing: 32) {
                            goingGroup
                            if let feedback, feedback.ended == true { feedbackGroup(feedback) }
                            if !removed.isEmpty { removedGroup }
                        }
                        .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: loading)
            }
        }
        .task { await load() }
        .confirmationDialog(
            markTarget.map { "@\($0.username ?? "user")" } ?? "",
            isPresented: Binding(get: { markTarget != nil }, set: { if !$0 { markTarget = nil } }),
            titleVisibility: .visible,
            presenting: markTarget
        ) { person in
            Button("Showed up") { mark(person, "attended") }
            Button("No-show (adds a strike)", role: .destructive) { mark(person, "no_show") }
            if person.attendance != nil {
                Button("Clear mark") { mark(person, nil) }
            }
            Button("Remove from meetup", role: .destructive) { confirmRemove(person) }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Groups

    private var goingGroup: some View {
        SettingsGroup(
            title: "Going",
            caption: going.isEmpty ? nil : canMark
                ? "Mark who showed up. A no-show is a strike on their record for 6 months, and every host sees it. Three strikes pause their RSVPs for 30 days."
                : "\(going.count) \(going.count == 1 ? "person has" : "people have") RSVP'd to \(title). Removing someone frees their spot and takes their tracks out of the vault."
        ) {
            if going.isEmpty {
                EmptyStateView(icon: .users, title: "No RSVPs yet",
                               message: "People who RSVP show up here.")
                    .padding(.vertical, 28)
            } else {
                ForEach(Array(going.enumerated()), id: \.element.id) { index, person in
                    if index > 0 { SettingsDivider() }
                    row(person, detail: goingDetail(person)) {
                        if canMark {
                            SecondaryButton(markLabel(person), size: .inline, expands: false,
                                            busy: busy.contains(person.userId),
                                            labelColor: person.attendance == "no_show" ? .vWarning : .vText) {
                                markTarget = person
                            }
                        } else {
                            SecondaryButton("Remove", size: .inline, expands: false,
                                            busy: busy.contains(person.userId), labelColor: .vText) {
                                confirmRemove(person)
                            }
                        }
                    }
                }
            }
        }
        .animation(settled ? .snappy : nil, value: going.map(\.id))
    }

    private func feedbackGroup(_ feedback: ApiMeetupFeedback) -> some View {
        let caption = feedback.count == 0
            ? "Guests can rate the meetup for 14 days after it ends."
            : "\(feedback.average.map { String(format: "%.1f", $0) } ?? "–")★ average from \(feedback.count) \(feedback.count == 1 ? "guest" : "guests")."
        return SettingsGroup(title: "Feedback", caption: caption) {
            if feedback.items.isEmpty {
                EmptyStateView(icon: .star, title: "No feedback yet",
                               message: "Ratings from your guests show up here.")
                    .padding(.vertical, 28)
            } else {
                ForEach(Array(feedback.items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { SettingsDivider() }
                    feedbackRow(item)
                }
            }
        }
    }

    private func feedbackRow(_ item: ApiMeetupFeedbackItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(urlString: item.profileImageUrl, name: item.username, size: 36)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("@\(item.username ?? "user")")
                        .font(.appFont.trackTitle)
                        .foregroundStyle(Color.vTextRow)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    HStack(spacing: 2) {
                        ForEach(1...5, id: \.self) { n in
                            LucideIcon(n <= item.rating ? .starFill : .star, .sm)
                                .foregroundStyle(n <= item.rating ? Color.vWarning : Color.vText4)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(item.rating) out of 5")
                }
                if let comment = item.comment, !comment.isEmpty {
                    Text(comment)
                        .font(.appBody)
                        .foregroundStyle(Color.vText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let when = relative(item.at) {
                    Text(when)
                        .font(.appFootnote)
                        .foregroundStyle(Color.vText3)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var removedGroup: some View {
        SettingsGroup(title: "Removed", caption: "They can't RSVP to this meetup unless you allow them back.") {
            ForEach(Array(removed.enumerated()), id: \.element.id) { index, person in
                if index > 0 { SettingsDivider() }
                row(person, detail: relative(person.at).map { "Removed \($0)" }.map { [$0] } ?? []) {
                    SecondaryButton("Allow back", size: .inline, expands: false,
                                    busy: busy.contains(person.userId), labelColor: .vText) {
                        restore(person)
                    }
                }
            }
        }
        .animation(settled ? .snappy : nil, value: removed.map(\.id))
    }

    private func goingDetail(_ person: ApiMeetupAttendee) -> [String] {
        var parts: [String] = []
        if let when = relative(person.at) { parts.append("RSVP'd \(when)") }
        if let n = person.vaultCount, n > 0 { parts.append(n == 1 ? "1 track in the vault" : "\(n) tracks in the vault") }
        return parts
    }

    /// The mark button: what's set, or "Mark".
    private func markLabel(_ person: ApiMeetupAttendee) -> String {
        switch person.attendance {
        case "attended": "Showed up"
        case "no_show": "No-show"
        default: "Mark"
        }
    }

    /// The row's second line: `parts`, then the person's record across
    /// meetups — no-shows (strikes) in the warning color.
    private func detailText(_ parts: [String], _ person: ApiMeetupAttendee) -> Text? {
        let attended = person.attendedCount ?? 0
        let strikes = person.noShowCount ?? 0
        var line = Text(parts.joined(separator: " · "))
        var any = !parts.isEmpty
        if attended > 0 {
            line = line + Text((any ? " · " : "") + "\(attended) attended")
            any = true
        }
        if strikes > 0 {
            line = line + Text(any ? " · " : "")
                + Text(strikes == 1 ? "1 no-show" : "\(strikes) no-shows").foregroundStyle(Color.vWarning)
            any = true
        }
        return any ? line : nil
    }

    // MARK: Row

    private func row(_ person: ApiMeetupAttendee, detail parts: [String],
                     @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 12) {
            Button {
                NotificationCenter.default.post(name: .navigateToProfile, object: nil,
                                                userInfo: ["userId": person.userId])
            } label: {
                HStack(spacing: 12) {
                    AvatarView(urlString: person.profileImageUrl, name: person.username, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("@\(person.username ?? "user")")
                            .font(.appFont.trackTitle)
                            .foregroundStyle(Color.vTextRow)
                            .lineLimit(1)
                        if let detail = detailText(parts, person) {
                            detail
                                .font(.appFootnote)
                                .foregroundStyle(Color.vText3)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: Actions

    private func confirmRemove(_ person: ApiMeetupAttendee) {
        let name = person.username ?? "user"
        let n = person.vaultCount ?? 0
        let vaultNote = n == 0 ? "" : (n == 1
            ? " The track they dropped in the vault will be removed."
            : " The \(n) tracks they dropped in the vault will be removed.")
        ConfirmCenter.shared.present(DestructiveConfirm(
            icon: .circleMinus,
            title: "Remove @\(name)?",
            message: "They lose their spot and their access to the vault, and can't RSVP again unless you allow them back." + vaultNote,
            actionLabel: "Remove"
        ) {
            run(person) {
                try await dependencies.supabaseService.removeMeetupAttendee(meetupId: meetupId, userId: person.userId)
            }
        })
    }

    private func mark(_ person: ApiMeetupAttendee, _ status: String?) {
        run(person) {
            try await dependencies.supabaseService.markMeetupAttendance(
                meetupId: meetupId, userId: person.userId, status: status)
        }
    }

    private func restore(_ person: ApiMeetupAttendee) {
        run(person) {
            try await dependencies.supabaseService.restoreMeetupAttendee(meetupId: meetupId, userId: person.userId)
        }
    }

    /// Runs a Remove / Allow back, then shows the server's fresh lists (and
    /// refreshes the meetup's counts).
    private func run(_ person: ApiMeetupAttendee, _ call: @escaping () async throws -> ApiMeetupAttendees) {
        guard !busy.contains(person.userId) else { return }
        busy.insert(person.userId)
        Task {
            defer { busy.remove(person.userId) }
            do {
                apply(try await call())
                Haptics.success()
                await model.reload(meetupId)
                await model.refreshToReview()
            } catch {
                ToastCenter.shared.show("Couldn't update the guest list. Try again.", style: .error)
            }
        }
    }

    private func load() async {
        failed = false
        async let lists = dependencies.supabaseService.getMeetupAttendees(meetupId: meetupId)
        async let ratings = try? dependencies.supabaseService.getMeetupFeedback(meetupId: meetupId)
        do {
            apply(try await lists)
        } catch {
            failed = true
        }
        feedback = await ratings ?? feedback
        loading = false
        Task { @MainActor in settled = true }
    }

    private func apply(_ lists: ApiMeetupAttendees) {
        going = lists.going
        removed = lists.removed
        canMark = lists.canMark ?? false
    }

    private func relative(_ iso: String?) -> String? {
        guard let iso else { return nil }
        let f = ISO8601DateFormatter()
        var date = f.date(from: iso)
        if date == nil {
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            date = f.date(from: iso)
        }
        return date.map { $0.formatted(.relative(presentation: .named)) }
    }
}
