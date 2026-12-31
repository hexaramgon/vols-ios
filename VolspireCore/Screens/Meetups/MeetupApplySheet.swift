//
//  MeetupApplySheet.swift
//  Volspire
//
//  Apply to host a meetup, or to sponsor one. Meetups are curated, so
//  this is a pitch reviewed by hand, not a publish. Host: the idea, its kind,
//  the borough, a note. Sponsor: the brand, what it can offer, a note, for a
//  given meetup (from its page) or any meetup.
//  Sent to Supabase (`submit_meetup_application` via `MeetupsModel.submit`).
//

import DesignSystem
import SwiftUI

struct MeetupApplySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(MeetupsModel.self) private var model

    /// The meetup being sponsored (from its page); nil = any meetup / a new one.
    let meetup: Meetup?
    @State private var intent: MeetupApplication.Intent

    // Host
    @State private var idea = ""
    @State private var kind: MeetupKind?
    @State private var borough: Borough?
    // Sponsor
    @State private var brand = ""
    @State private var offers: Set<String> = []
    /// The application is on its way (the button waits).
    @State private var sending = false
    // Both
    @State private var note = ""

    @State private var sent = false

    private static let offerOptions = ["Venue", "Gear", "Drinks", "Funding", "Promotion"]

    init(intent: MeetupApplication.Intent, meetup: Meetup?) {
        self.meetup = meetup
        _intent = State(initialValue: intent)
    }

    private var canSubmit: Bool {
        switch intent {
        case .host: !idea.trimmingCharacters(in: .whitespaces).isEmpty && kind != nil && borough != nil
        case .sponsor: !brand.trimmingCharacters(in: .whitespaces).isEmpty && !offers.isEmpty
        }
    }

    /// What's still missing, for the bottom bar's hint.
    private var missingHint: String? {
        switch intent {
        case .host:
            if idea.trimmingCharacters(in: .whitespaces).isEmpty { return "Add your meetup idea" }
            if kind == nil { return "Pick what kind of meetup" }
            if borough == nil { return "Pick a borough" }
        case .sponsor:
            if brand.trimmingCharacters(in: .whitespaces).isEmpty { return "Add your brand or business" }
            if offers.isEmpty { return "Pick what you can offer" }
        }
        return nil
    }

    var body: some View {
        // A full-screen page (slides up like New post / New listing): the
        // create-flow header, the form, the pinned CTA bar.
        VStack(spacing: 0) {
            UploadFlowHeader(icon: .handshake,
                             title: sent ? "Application sent" : "Work with us",
                             subtitle: sent ? nil : "Meetups are curated and reviewed by hand") { dismiss() }
            if sent {
                sentState
            } else {
                form
            }
        }
        .background(Color.vBase.ignoresSafeArea())
        .animation(.smooth(duration: 0.25), value: sent)
    }

    // MARK: - Form

    private var form: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // From a meetup's page it's that meetup's sponsorship: no switch.
                    if meetup == nil {
                        SegmentedControl(selection: $intent, segments: [
                            .init(.host, title: "Host", icon: .calendarDays),
                            .init(.sponsor, title: "Sponsor", icon: .handshake),
                        ])
                    }
                    switch intent {
                    case .host: hostFields
                    case .sponsor: sponsorFields
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        UploadFieldLabel(intent == .host ? "Tell us about it" : "Anything else?")
                        UploadDescriptionField(
                            text: $note,
                            prompt: intent == .host
                                ? "Who's it for, what happens, what you need from us"
                                : "Budget, timing, what you'd like in return",
                            limit: 600
                        )
                    }
                }
                .padding(.horizontal, ViewConst.screenPaddings)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            UploadBottomBar(error: nil, hint: canSubmit ? nil : missingHint) {
                PrimaryButton(intent == .host ? "Send application" : "Send sponsorship request",
                              busy: sending, enabled: canSubmit) { submit() }
            }
        }
    }

    @ViewBuilder
    private var hostFields: some View {
        UploadTextField(label: "Meetup idea", text: $idea,
                        prompt: "e.g. Monthly R&B writing camp", limit: 80)
        chipGroup("What kind?") {
            ForEach(MeetupKind.allCases, id: \.self) { k in
                FilterChip(k.label, icon: k.icon, isOn: kind == k) { kind = k }
            }
        }
        chipGroup("Where?") {
            ForEach(Borough.allCases, id: \.self) { b in
                FilterChip(b.label, isOn: borough == b) { borough = b }
            }
        }
    }

    @ViewBuilder
    private var sponsorFields: some View {
        if let meetup {
            HStack(spacing: 12) {
                MeetupDateTile(date: meetup.startsAt, tint: meetup.gradient.first ?? .gray)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sponsoring")
                        .font(.appCaption)
                        .foregroundStyle(Color.vText3)
                    Text(meetup.title)
                        .font(.appSubheadlineSemibold)
                        .foregroundStyle(Color.vText)
                    Text(meetup.place)
                        .font(.appFootnote)
                        .foregroundStyle(Color.vText3)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color.vSurface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
        UploadTextField(label: "Brand or business", text: $brand,
                        prompt: "e.g. your studio, label or shop", limit: 80)
        chipGroup("What can you offer?") {
            ForEach(Self.offerOptions, id: \.self) { o in
                FilterChip(o, isOn: offers.contains(o)) {
                    if offers.contains(o) { offers.remove(o) } else { offers.insert(o) }
                }
            }
        }
    }

    private func chipGroup(_ label: String, @ViewBuilder chips: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            UploadFieldLabel(label)
            ChipFlowLayout(spacing: 8) { chips() }
        }
    }

    // MARK: - Sent

    private var sentState: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 0)
            LucideIcon(.check, .hero)
                .foregroundStyle(Color.vOnInverse)
                .frame(width: 88, height: 88)
                .background(Color.vInverse, in: Circle())
            VStack(spacing: 6) {
                Text(intent == .host ? "Thanks for pitching" : "Thanks for reaching out")
                    .font(.appTitle3Bold)
                    .foregroundStyle(Color.vText)
                Text("We read every application and reply in Messages within a few days.")
                    .font(.appSubheadline)
                    .foregroundStyle(Color.vText3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
            Spacer(minLength: 0)
            PrimaryButton("Done") { dismiss() }
                .padding(.horizontal, ViewConst.screenPaddings)
                .padding(.bottom, 12)
        }
        .transition(.opacity)
    }

    private func submit() {
        guard !sending else { return }
        let name = intent == .host ? idea : brand
        let application = MeetupApplication(
            intent: intent,
            meetupId: intent == .sponsor ? meetup?.id : nil,
            name: name.trimmingCharacters(in: .whitespaces),
            kind: intent == .host ? kind : nil,
            borough: intent == .host ? borough : nil,
            offers: intent == .sponsor ? offers.sorted() : [],
            message: note
        )
        sending = true
        Task {
            do {
                try await model.submit(application)
                Haptics.success()
                sent = true
            } catch {
                let text = "\(error)"
                let message = if text.contains("already_applied") {
                    "You've already applied for this. We'll be in touch."
                } else if text.contains("meetup_not_sponsorable") {
                    "This meetup isn't open for sponsorship anymore."
                } else if text.contains("too_many_pending_applications") {
                    "You have too many applications waiting. We'll reply to those first."
                } else {
                    "Couldn't send your application. Try again."
                }
                ToastCenter.shared.show(message, style: .error)
            }
            sending = false
        }
    }
}
