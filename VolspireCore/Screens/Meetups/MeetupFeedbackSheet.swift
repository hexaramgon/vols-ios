//
//  MeetupFeedbackSheet.swift
//  Volspire
//
//  After a meetup you went to: rate it 1–5 and leave an optional note for
//  the host. Opened from the Meetups list's "How was …?" card, for 14 days
//  after it ends. Sent through `submit_meetup_feedback`
//  (MeetupsModel.submitFeedback); the host reads it on the guest list.
//

import DesignSystem
import Services
import SwiftUI

struct MeetupFeedbackSheet: View {
    let meetup: ApiMeetupToRate

    @Environment(\.dismiss) private var dismiss
    @Environment(MeetupsModel.self) private var model

    @State private var rating = 0
    @State private var comment = ""
    @State private var sending = false
    @State private var sent = false

    private static let labels = ["", "Not great", "Could be better", "Good", "Great", "Loved it"]

    var body: some View {
        VStack(spacing: 0) {
            UploadFlowHeader(icon: .star, title: sent ? "Thanks!" : "How was it?",
                             subtitle: sent ? nil : meetup.title) { dismiss() }
            if sent {
                sentState
            } else {
                form
            }
        }
        .background(Color.vBase.ignoresSafeArea())
        .animation(.smooth(duration: 0.25), value: sent)
    }

    private var form: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(spacing: 12) {
                        HStack(spacing: 10) {
                            ForEach(1...5, id: \.self) { n in
                                Button {
                                    Haptics.impact(.soft)
                                    rating = n
                                } label: {
                                    LucideIcon(n <= rating ? .starFill : .star, .xl)
                                        .foregroundStyle(n <= rating ? Color.vWarning : Color.vText3)
                                        .frame(width: 48, height: 48)
                                        .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(n) star\(n == 1 ? "" : "s")")
                                .accessibilityAddTraits(n == rating ? .isSelected : [])
                            }
                        }
                        Text(rating == 0 ? "Tap to rate" : Self.labels[rating])
                            .font(.appSubheadlineMedium)
                            .foregroundStyle(rating == 0 ? Color.vText3 : Color.vText)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)

                    VStack(alignment: .leading, spacing: 8) {
                        UploadFieldLabel("Anything for the host? (optional)")
                        UploadDescriptionField(text: $comment,
                                               prompt: "What worked, what you'd change next time",
                                               limit: 500)
                    }
                }
                .padding(.horizontal, ViewConst.screenPaddings)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            UploadBottomBar(error: nil, hint: rating == 0 ? "Pick a rating" : nil) {
                PrimaryButton("Send feedback", busy: sending, enabled: rating > 0) { submit() }
            }
        }
    }

    private var sentState: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 0)
            LucideIcon(.check, .hero)
                .foregroundStyle(Color.vOnInverse)
                .frame(width: 88, height: 88)
                .background(Color.vInverse, in: Circle())
            Text("Your feedback goes to the host and helps shape the next one.")
                .font(.appSubheadline)
                .foregroundStyle(Color.vText3)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Spacer(minLength: 0)
            PrimaryButton("Done") { dismiss() }
                .padding(.horizontal, ViewConst.screenPaddings)
                .padding(.bottom, 12)
        }
        .transition(.opacity)
    }

    private func submit() {
        guard !sending, rating > 0 else { return }
        sending = true
        Task {
            defer { sending = false }
            do {
                try await model.submitFeedback(meetupId: meetup.meetupId, rating: rating,
                                               comment: comment.trimmingCharacters(in: .whitespacesAndNewlines))
                Haptics.success()
                sent = true
            } catch {
                let text = "\(error)"
                ToastCenter.shared.show(text.contains("feedback_closed")
                    ? "Feedback for this meetup has closed."
                    : "Couldn't send your feedback. Try again.", style: .error)
            }
        }
    }
}
