//
//  APIModels+Meetups.swift
//  Services
//
//  Curated NYC meetups (`get_meetups` / `get_meetup` / `rsvp_meetup`).
//

import Foundation

/// One meetup as the app reads it. `goingOthers` counts everyone going but
/// you (`viewerGoing` says whether you are), so an RSVP toggles cleanly.
public struct ApiMeetup: Codable, Sendable, Identifiable, Hashable {
    public var id: String { meetupId }
    public let meetupId: String
    public let title: String
    /// session / mixer / workshop / cypher / showcase
    public let kind: String
    public let startsAt: String
    public let endsAt: String
    public let venue: String
    public let neighborhood: String
    /// manhattan / brooklyn / queens / bronx / statenIsland
    public let borough: String
    public let street: String?
    public let latitude: Double
    public let longitude: Double
    public let hostName: String
    public let hostUserId: String?
    public let about: String?
    public let lookingFor: [String]?
    public let capacity: Int
    public let sponsorName: String?
    public let featured: Bool?
    /// Cover gradient, hex ("#5C218C"), top-leading → bottom-trailing.
    public let gradient: [String]?
    public let goingOthers: Int
    public let viewerGoing: Bool
    /// You run this one (its host, or a Volspire admin): the Guest list.
    public let viewerCanManage: Bool?
    /// A few names for the avatar stack (up to 5).
    public let attendees: [String]?
    /// The meetup's vault (a Workspace folder) — only when you're going or
    /// hosting; nil otherwise.
    public let vaultFolderId: String?
    /// Tracks in the vault (shown to everyone, as a teaser).
    public let vaultCount: Int?
    /// Of those, the ones you dropped (they leave with you if you cancel).
    public let viewerVaultCount: Int?
}

/// One of your host / sponsor applications (`get_my_meetup_applications`).
public struct ApiMeetupApplication: Codable, Sendable, Identifiable, Hashable {
    public var id: String { applicationId }
    public let applicationId: String
    /// host / sponsor
    public let intent: String
    public let meetupId: String?
    public let name: String
    /// pending / approved / declined
    public let status: String
    public let createdAt: String?
}

/// One person on a meetup's host panel (`get_meetup_attendees`).
public struct ApiMeetupAttendee: Codable, Sendable, Identifiable, Hashable {
    public var id: String { userId }
    public let userId: String
    public let username: String?
    public let profileImageUrl: String?
    /// When they RSVP'd (going) or were removed (removed).
    public let at: String?
    /// Tracks they dropped in the vault (going only).
    public let vaultCount: Int?
    /// This meetup's mark: attended / no_show; nil = not marked yet.
    public let attendance: String?
    /// Their record across all meetups: attended, and no-shows (strikes).
    public let attendedCount: Int?
    public let noShowCount: Int?
}

/// The host panel: who's going (newest first) and who the host removed.
public struct ApiMeetupAttendees: Codable, Sendable, Hashable {
    /// The meetup has started.
    public let started: Bool?
    /// Attendance can be marked (from the start until 14 days after the end).
    public let canMark: Bool?
    public let going: [ApiMeetupAttendee]
    public let removed: [ApiMeetupAttendee]
}

/// One of your ended meetups with guests not yet marked (`get_my_meetups_to_review`).
public struct ApiMeetupToReview: Codable, Sendable, Identifiable, Hashable {
    public var id: String { meetupId }
    public let meetupId: String
    public let title: String
    public let startsAt: String
    public let endsAt: String
    /// Guests still to mark attended / no-show.
    public let unmarked: Int
    /// Feedback so far (guests' ratings).
    public let feedbackCount: Int?
    public let feedbackAverage: Double?
}

/// Your meetup standing (`get_my_meetup_standing`): no-shows (strikes) in the
/// window, and until when new RSVPs are paused.
public struct ApiMeetupStanding: Codable, Sendable, Hashable {
    public let attended: Int
    public let noShows: Int
    /// Set while RSVPs are paused (strike limit reached); nil otherwise.
    public let pausedUntil: String?
    public let strikeLimit: Int
    public let windowMonths: Int
    public let pauseDays: Int
}

/// A meetup you went to that's waiting for your feedback (`get_my_meetups_to_rate`).
public struct ApiMeetupToRate: Codable, Sendable, Identifiable, Hashable {
    public var id: String { meetupId }
    public let meetupId: String
    public let title: String
    public let startsAt: String
    public let endsAt: String
    public let hostName: String?

    public init(meetupId: String, title: String, startsAt: String = "", endsAt: String = "", hostName: String? = nil) {
        self.meetupId = meetupId
        self.title = title
        self.startsAt = startsAt
        self.endsAt = endsAt
        self.hostName = hostName
    }
}

/// One guest's rating of a meetup.
public struct ApiMeetupFeedbackItem: Codable, Sendable, Identifiable, Hashable {
    public var id: String { userId }
    public let userId: String
    public let username: String?
    public let profileImageUrl: String?
    public let rating: Int
    public let comment: String?
    public let at: String?
}

/// A meetup's feedback, for its host (`get_meetup_feedback`).
public struct ApiMeetupFeedback: Codable, Sendable, Hashable {
    public let ended: Bool?
    public let count: Int
    public let average: Double?
    public let items: [ApiMeetupFeedbackItem]
}
