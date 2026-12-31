//
//  MeetupNotificationRoute.swift
//  Volspire
//
//  Where a meetup notification goes when tapped — the same for a row in
//  Notifications and a push. Written server-side (`_meetup_notify`, the
//  sweep) with object_type 'meetup' / 'meetup_application' and these
//  actions; the push payload carries the action (notify_activity_targets).
//
//    meetup_rate                  → the feedback form ("How was it?")
//    meetup_feedback,
//    meetup_mark_attendance       → the meetup's guest list (host)
//    meetup_application_*         → the Meetups tab
//    anything else (RSVPs, edits, reminders, no-shows, …) → the meetup's page
//

import Foundation

@MainActor
enum MeetupNotificationRoute {
    static func open(action: String?, objectType: String?, objectId: String?, title: String?,
                     router: Router, model: MeetupsModel, selectMeetupsTab: () -> Void) {
        if objectType == "meetup_application" {
            selectMeetupsTab()
            return
        }
        guard objectType == "meetup", let id = objectId else { return }
        switch action {
        case "meetup_rate":
            model.requestFeedback(meetupId: id, title: title)
        case "meetup_feedback", "meetup_mark_attendance":
            router.navigateToMeetupAttendees(id, title: title ?? "Meetup")
        default:
            router.navigateToMeetup(id)
        }
    }

    /// Whether a notification belongs to meetups.
    static func handles(objectType: String?) -> Bool {
        objectType == "meetup" || objectType == "meetup_application"
    }
}
