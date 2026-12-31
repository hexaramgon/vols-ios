//
//  MeetupModels.swift
//  Volspire
//
//  Curated NYC meetups: only Volspire and approved hosts post them; anyone
//  can RSVP, and anyone can apply to host one or sponsor one.
//
//  Data: Supabase (`meetups`, `meetup_rsvps`, `meetup_applications`, read
//  and written through `get_meetups` / `rsvp_meetup` / …). The rows there
//  are MOCK for now (the old seed below, moved to the server with a mock
//  head-start "going" count and attendee names). `Meetup.seed()` is kept for
//  previews only. Every venue, host and sponsor is made up.
//

import DesignSystem
import Foundation
import Services
import SharedUtilities
import SwiftUI

enum MeetupKind: String, CaseIterable, Hashable {
    case session, mixer, workshop, cypher, showcase

    var label: String {
        switch self {
        case .session: "Studio session"
        case .mixer: "Mixer"
        case .workshop: "Workshop"
        case .cypher: "Cypher"
        case .showcase: "Showcase"
        }
    }

    /// The filter chip's plural.
    var pluralLabel: String {
        switch self {
        case .session: "Studio sessions"
        case .mixer: "Mixers"
        case .workshop: "Workshops"
        case .cypher: "Cyphers"
        case .showcase: "Showcases"
        }
    }

    var icon: LucideIcon.Name {
        switch self {
        case .session: .headphones
        case .mixer: .users
        case .workshop: .sparkles
        case .cypher: .micVocal
        case .showcase: .star
        }
    }
}

enum Borough: String, CaseIterable, Hashable {
    case manhattan, brooklyn, queens, bronx, statenIsland

    var label: String {
        switch self {
        case .manhattan: "Manhattan"
        case .brooklyn: "Brooklyn"
        case .queens: "Queens"
        case .bronx: "Bronx"
        case .statenIsland: "Staten Island"
        }
    }
}

struct Meetup: Identifiable, Hashable {
    let id: String
    let title: String
    let kind: MeetupKind
    let startsAt: Date
    let endsAt: Date
    let venue: String
    let neighborhood: String
    let borough: Borough
    /// Street only (no number) until real venues are in.
    let street: String
    let latitude: Double
    let longitude: Double
    let host: String
    let about: String
    /// Who the room is for ("Vocalists", "Producers"…).
    let lookingFor: [String]
    let capacity: Int
    /// RSVPs before yours.
    let baseGoing: Int
    /// A few attendee names for the avatar stack.
    let attendees: [String]
    /// "Presented by …" — nil while the meetup is open for sponsorship.
    let sponsor: String?
    let featured: Bool
    /// Cover gradient, top-leading → bottom-trailing (dark, for white text).
    let gradient: [Color]
    /// The host's account (nil when Volspire hosts) — hosts have the vault
    /// without an RSVP.
    var hostUserId: String? = nil
    /// You run this one (host or Volspire admin): its Guest list.
    var canManage = false
    /// The vault: the meetup's Workspace folder people drop tracks into
    /// ahead of time. Its id only once you're going (or hosting).
    var vaultFolderId: String? = nil
    /// Tracks in the vault (everyone sees how full it is).
    var vaultCount = 0
    /// Of those, yours — removed if you cancel your RSVP.
    var myVaultCount = 0

    var place: String { "\(neighborhood), \(borough.label)" }
}

extension Meetup {
    /// From the server's row; nil if its kind / borough / dates don't parse.
    init?(api m: ApiMeetup) {
        guard let kind = MeetupKind(rawValue: m.kind), let borough = Borough(rawValue: m.borough),
              let start = Self.date(m.startsAt), let end = Self.date(m.endsAt) else { return nil }
        let colors = (m.gradient ?? []).compactMap(Self.color(hex:))
        self.init(id: m.meetupId, title: m.title, kind: kind, startsAt: start, endsAt: end,
                  venue: m.venue, neighborhood: m.neighborhood, borough: borough, street: m.street ?? "",
                  latitude: m.latitude, longitude: m.longitude, host: m.hostName, about: m.about ?? "",
                  lookingFor: m.lookingFor ?? [], capacity: m.capacity, baseGoing: m.goingOthers,
                  attendees: m.attendees ?? [], sponsor: m.sponsorName, featured: m.featured ?? false,
                  gradient: colors.count >= 2 ? colors : [Color(red: 0.12, green: 0.20, blue: 0.55),
                                                          Color(red: 0.03, green: 0.04, blue: 0.14)],
                  hostUserId: m.hostUserId, canManage: m.viewerCanManage ?? false, vaultFolderId: m.vaultFolderId, vaultCount: m.vaultCount ?? 0,
                  myVaultCount: m.viewerVaultCount ?? 0)
    }

    static func parseDate(_ s: String) -> Date? { date(s) }

    private static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    /// "#5C218C" → a Color.
    private static func color(hex: String) -> Color? {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                     blue: Double(v & 0xFF) / 255)
    }
}

/// A host or sponsor application.
struct MeetupApplication: Identifiable {
    enum Intent: String, Hashable { case host, sponsor }

    let id = UUID()
    let intent: Intent
    let meetupId: String?
    let name: String
    var kind: MeetupKind? = nil
    var borough: Borough? = nil
    var offers: [String] = []
    let message: String
}

/// The Meetups tab's data, from Supabase (`get_meetups` & co.): RSVPs flip
/// at once and settle with the server's counts (reverting if it refuses);
/// applications are sent for real.
@MainActor
@Observable
final class MeetupsModel {
    private(set) var meetups: [Meetup] = []
    private(set) var loaded = false
    private(set) var failed = false
    private(set) var rsvps: Set<String> = []
    /// Meetups whose RSVP / cancel is on its way (further taps wait for it).
    private(set) var rsvpInFlight: Set<String> = []
    /// Your ended meetups with guests still to mark (the list's prompt).
    private(set) var toReview: [ApiMeetupToReview] = []
    /// Meetups you went to, waiting for your feedback (the list's prompt).
    private(set) var toRate: [ApiMeetupToRate] = []
    /// Meetups opened from a notification that aren't in the list (over,
    /// or cancelled) — their pages still show.
    private var extras: [String: Meetup] = [:]
    /// The feedback form a notification asked for (RootTabView presents it).
    var feedbackRequest: ApiMeetupToRate?
    /// Your no-shows and RSVP pause (the RSVP warning).
    private(set) var standing: ApiMeetupStanding?
    /// Your applications, as (intent, meetupId) — the Sponsor button's "Applied".
    private(set) var applied: [(intent: MeetupApplication.Intent, meetupId: String?)] = []
    @ObservationIgnored private var service: SupabaseService?
    @ObservationIgnored private var loading = false

    /// The service to talk to (RootTabView, once).
    func attach(_ service: SupabaseService) {
        self.service = service
    }

    /// First load (no-op once loaded).
    func loadIfNeeded() async {
        guard !loaded else { return }
        await refresh()
    }

    func refresh() async {
        guard let service, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            async let rows = service.getMeetups()
            async let mine = service.getMyMeetupApplications()
            async let review = service.getMyMeetupsToReview()
            async let standingCall = service.getMyMeetupStanding()
            async let rateCall = service.getMyMeetupsToRate()
            let list = try await rows
            meetups = list.compactMap(Meetup.init(api:))
            // An RSVP still on its way keeps its local state; its answer settles it.
            let serverGoing = Set(list.filter(\.viewerGoing).map(\.meetupId))
            rsvps = serverGoing.subtracting(rsvpInFlight).union(rsvps.intersection(rsvpInFlight))
            applied = ((try? await mine) ?? []).compactMap { a in
                MeetupApplication.Intent(rawValue: a.intent).map { ($0, a.meetupId) }
            }
            toReview = (try? await review) ?? toReview
            standing = (try? await standingCall) ?? standing
            toRate = (try? await rateCall) ?? toRate
            failed = false
        } catch {
            if meetups.isEmpty { failed = true }
            debugLog("[Meetups] load: \(error)")
        }
        loaded = true
    }

    func meetup(_ id: String) -> Meetup? { meetups.first { $0.id == id } ?? extras[id] }

    /// Puts a fresh copy where it lives: the list, or the off-list extras.
    private func store(_ m: Meetup) {
        if let i = meetups.firstIndex(where: { $0.id == m.id }) {
            meetups[i] = m
        } else {
            extras[m.id] = m
        }
    }

    /// A notification's "How was it?": opens the feedback form for it.
    func requestFeedback(meetupId: String, title: String?) {
        if let title, !title.isEmpty {
            feedbackRequest = ApiMeetupToRate(meetupId: meetupId, title: title)
            return
        }
        Task {
            guard let service, let m = try? await service.getMeetup(id: meetupId) else { return }
            feedbackRequest = ApiMeetupToRate(meetupId: meetupId, title: m.title)
        }
    }

    /// One meetup, fresh (its page on each appearance — e.g. back from its
    /// vault, where you may have dropped tracks).
    func reload(_ id: String) async {
        guard let service, !rsvpInFlight.contains(id) else { return }
        let fresh: ApiMeetup
        do {
            fresh = try await service.getMeetup(id: id)
        } catch {
            // Taken down (unpublished / cancelled) since the list loaded.
            if "\(error)".contains("meetup_not_found") {
                meetups.removeAll { $0.id == id }
                extras[id] = nil
                rsvps.remove(id)
            }
            return
        }
        guard !rsvpInFlight.contains(id), let m = Meetup(api: fresh) else { return }
        store(m)
        if fresh.viewerGoing { rsvps.insert(id) } else { rsvps.remove(id) }
    }

    func isGoing(_ id: String) -> Bool { rsvps.contains(id) }

    /// Re-reads your standing (each meetup page visit: a host may have just
    /// marked you).
    func refreshStanding() async {
        guard let service, let s = try? await service.getMyMeetupStanding() else { return }
        standing = s
    }

    /// Until when your new RSVPs are paused; nil = not paused.
    var rsvpPausedUntil: Date? {
        guard let iso = standing?.pausedUntil, let d = Meetup.parseDate(iso), d > .now else { return nil }
        return d
    }

    /// Re-reads the "mark attendance" prompts (after marking on the guest list).
    func refreshToReview() async {
        guard let service, let list = try? await service.getMyMeetupsToReview() else { return }
        toReview = list
    }

    /// You host this one (the vault is yours whether or not you RSVP).
    func isHost(_ meetup: Meetup) -> Bool {
        guard let me = service?.currentUserId, let host = meetup.hostUserId else { return false }
        return me.lowercased() == host.lowercased()
    }

    func goingCount(_ meetup: Meetup) -> Int { meetup.baseGoing + (isGoing(meetup.id) ? 1 : 0) }

    func spotsLeft(_ meetup: Meetup) -> Int { max(meetup.capacity - goingCount(meetup), 0) }

    /// Flips at once; the server's answer then sets the counts (or undoes it).
    /// One request per meetup at a time: taps while one is on its way are
    /// ignored, so answers can't land out of order.
    func toggleRSVP(_ id: String) {
        guard let service, !rsvpInFlight.contains(id) else { return }
        let going = !rsvps.contains(id)
        rsvpInFlight.insert(id)
        if going { rsvps.insert(id) } else { rsvps.remove(id) }
        Task {
            defer { rsvpInFlight.remove(id) }
            do {
                let fresh = going ? try await service.rsvpMeetup(id: id) : try await service.cancelMeetupRSVP(id: id)
                if let m = Meetup(api: fresh) { store(m) }
                if fresh.viewerGoing { rsvps.insert(id) } else { rsvps.remove(id) }
            } catch {
                if going { rsvps.remove(id) } else { rsvps.insert(id) }
                let text = "\(error)"
                let message: String
                if text.contains("meetup_full") {
                    message = "This one's full."
                } else if text.contains("meetup_started") {
                    message = "It's already started, so you can't cancel now."
                } else if text.contains("rsvp_paused") {
                    message = "Your RSVPs are paused for now."
                    Task { await self.refreshStanding() }
                } else if text.contains("meetup_removed") {
                    message = "You can't RSVP to this meetup."
                } else if text.contains("meetup_ended") {
                    message = "This meetup has already happened."
                } else if text.contains("meetup_not_found") {
                    message = "This meetup is no longer available."
                    meetups.removeAll { $0.id == id }
                    rsvps.remove(id)
                } else {
                    message = "Couldn't update your RSVP."
                }
                ToastCenter.shared.show(message, style: .error)
            }
        }
    }

    /// Saves a meetup's edited details (host, before it starts) and shows
    /// the saved version. Throws if the server refuses (`meetup_locked`, …).
    func update(_ meetup: Meetup, title: String, about: String, lookingFor: [String], capacity: Int,
                startsAt: Date, endsAt: Date, venue: String, street: String, neighborhood: String,
                borough: Borough, latitude: Double, longitude: Double) async throws {
        guard let service else { throw CancellationError() }
        let fresh = try await service.updateMeetup(
            id: meetup.id, title: title, about: about, lookingFor: lookingFor, capacity: capacity,
            startsAt: startsAt, endsAt: endsAt, venue: venue, street: street, neighborhood: neighborhood,
            borough: borough.rawValue, latitude: latitude, longitude: longitude)
        if let m = Meetup(api: fresh) {
            store(m)
            meetups.sort { $0.startsAt < $1.startsAt }
        }
    }

    /// Sends your rating of a meetup you went to; it leaves the prompts.
    func submitFeedback(meetupId: String, rating: Int, comment: String) async throws {
        guard let service else { throw CancellationError() }
        try await service.submitMeetupFeedback(meetupId: meetupId, rating: rating, comment: comment)
        toRate.removeAll { $0.meetupId == meetupId }
    }

    /// Sends a host / sponsor application. Throws if the server refuses.
    func submit(_ application: MeetupApplication) async throws {
        guard let service else { throw CancellationError() }
        do {
            try await service.submitMeetupApplication(
                intent: application.intent.rawValue, name: application.name, meetupId: application.meetupId,
                kind: application.kind?.rawValue, borough: application.borough?.rawValue,
                offers: application.offers, message: application.message)
        } catch {
            // Already on file (another device, or a stale "Sponsor" button):
            // remember it so the button reads "Applied", and still report it.
            if "\(error)".contains("already_applied") {
                applied.append((application.intent, application.meetupId))
            }
            throw error
        }
        applied.append((application.intent, application.meetupId))
    }

    /// Whether you've already applied for this (meetup, intent).
    func hasApplied(_ intent: MeetupApplication.Intent, meetupId: String?) -> Bool {
        applied.contains { $0.intent == intent && $0.meetupId == meetupId }
    }
}

// MARK: - Time

/// Meetups happen in New York, so their days and times are New York's
/// whatever the phone is set to: shown, grouped by day, and picked in the
/// edit form.
enum MeetupTime {
    static let zone = TimeZone(identifier: "America/New_York") ?? .current
    static var calendar: Calendar {
        var c = Calendar.current
        c.timeZone = zone
        return c
    }
}

extension Date {
    /// This moment in meetup (New York) time.
    func meetupFormatted(_ style: FormatStyle) -> String {
        var style = style
        style.timeZone = MeetupTime.zone
        return formatted(style)
    }

    /// "7:00 PM", New York time.
    var meetupClock: String { meetupFormatted(FormatStyle(date: .omitted, time: .shortened)) }
}

// MARK: - Seed

extension Meetup {
    /// `day` days from today at `hour`:`minute`, lasting `hours`.
    private static func slot(_ day: Int, _ hour: Int, _ minute: Int = 0, hours: Double) -> (Date, Date) {
        let cal = MeetupTime.calendar
        let today = cal.startOfDay(for: .now)
        let date = cal.date(byAdding: .day, value: day, to: today) ?? today
        let start = cal.date(bySettingHour: hour, minute: minute, second: 0, of: date) ?? date
        return (start, start.addingTimeInterval(hours * 3600))
    }

    static func seed() -> [Meetup] {
        func make(_ id: String, _ title: String, _ kind: MeetupKind, _ when: (Date, Date),
                  venue: String, _ neighborhood: String, _ borough: Borough, street: String,
                  _ lat: Double, _ lon: Double, host: String = "Volspire", about: String,
                  lookingFor: [String], capacity: Int, going: Int, attendees: [String],
                  sponsor: String? = nil, featured: Bool = false, gradient: [Color]) -> Meetup {
            Meetup(id: id, title: title, kind: kind, startsAt: when.0, endsAt: when.1,
                   venue: venue, neighborhood: neighborhood, borough: borough, street: street,
                   latitude: lat, longitude: lon, host: host, about: about, lookingFor: lookingFor,
                   capacity: capacity, baseGoing: going, attendees: attendees, sponsor: sponsor,
                   featured: featured, gradient: gradient)
        }
        return [
            make("producers-x-vocalists", "Producers × Vocalists Mixer", .mixer, slot(2, 19, hours: 3),
                 venue: "Loft 47", "Lower East Side", .manhattan, street: "Orchard St",
                 40.7194, -73.9897,
                 about: "Bring a pair of headphones and a beat or a verse. We pair producers with vocalists in 15-minute rounds, and whoever clicks books a session before they leave. Drinks on the house until 8.",
                 lookingFor: ["Producers", "Vocalists", "Songwriters"],
                 capacity: 60, going: 41, attendees: ["Maya", "Jules", "Theo", "Rin", "Dev"],
                 sponsor: "Northside Monitors", featured: true,
                 gradient: [Color(red: 0.36, green: 0.13, blue: 0.55), Color(red: 0.07, green: 0.05, blue: 0.16)]),
            make("late-night-cypher", "Late Night Beat Cypher", .cypher, slot(0, 21, hours: 3),
                 venue: "The Halsey Room", "Bushwick", .brooklyn, street: "Wyckoff Ave",
                 40.6994, -73.9196,
                 about: "An open cypher over beats from the room. Producers queue up a 16-bar loop, MCs and singers jump on. No sign-ups, no stage, just a circle.",
                 lookingFor: ["MCs", "Producers", "Singers"],
                 capacity: 40, going: 33, attendees: ["Kai", "Nia", "Omar", "Lu"],
                 gradient: [Color(red: 0.62, green: 0.18, blue: 0.12), Color(red: 0.12, green: 0.04, blue: 0.04)]),
            make("low-end-clinic", "Mixing Clinic: Low End", .workshop, slot(4, 18, 30, hours: 2),
                 venue: "Vernon Sound Lab", "Long Island City", .queens, street: "Vernon Blvd",
                 40.7447, -73.9485, host: "Ari Okafor",
                 about: "Bring a bounce of a mix you're stuck on. Ari walks through kick and bass relationships on the lab's monitors, then we A/B everyone's fixes together.",
                 lookingFor: ["Producers", "Engineers"],
                 capacity: 18, going: 15, attendees: ["Sam", "Priya", "Leo"],
                 gradient: [Color(red: 0.05, green: 0.36, blue: 0.42), Color(red: 0.02, green: 0.09, blue: 0.13)]),
            make("open-studio-sunday", "Open Studio Sunday", .session, slot(5, 13, hours: 5),
                 venue: "Lenox Lane Studios", "Harlem", .manhattan, street: "Lenox Ave",
                 40.8116, -73.9465,
                 about: "Two rooms, a live booth and a piano, open all afternoon. Drop in, find a room with people making something you like, and join. Engineers on hand to bounce stems for everyone.",
                 lookingFor: ["Everyone"],
                 capacity: 30, going: 12, attendees: ["Ade", "Mo", "Zoe"],
                 gradient: [Color(red: 0.70, green: 0.45, blue: 0.10), Color(red: 0.16, green: 0.08, blue: 0.02)]),
            make("new-voices", "Showcase: New Voices", .showcase, slot(8, 20, hours: 2.5),
                 venue: "Kent Street Hall", "Williamsburg", .brooklyn, street: "Kent Ave",
                 40.7181, -73.9637,
                 about: "Six artists who met on Volspire this season play what they made together. Come early to meet them, and stay after for the open mic.",
                 lookingFor: ["Fans", "Artists", "A&Rs"],
                 capacity: 120, going: 64, attendees: ["Iris", "Ben", "Tay", "Gio", "Ana"],
                 sponsor: "Canal Street Audio",
                 gradient: [Color(red: 0.12, green: 0.20, blue: 0.55), Color(red: 0.03, green: 0.04, blue: 0.14)]),
            make("songwriters-circle", "Songwriters Circle", .workshop, slot(10, 19, hours: 2),
                 venue: "Ditmars Back Room", "Astoria", .queens, street: "Ditmars Blvd",
                 40.7750, -73.9120, host: "Lena Park",
                 about: "Eight writers, one prompt, ninety minutes. Everyone leaves with a co-written hook and a few new numbers in their phone.",
                 lookingFor: ["Songwriters", "Topliners"],
                 capacity: 8, going: 6, attendees: ["Cass", "Eli"],
                 gradient: [Color(red: 0.45, green: 0.10, blue: 0.32), Color(red: 0.11, green: 0.03, blue: 0.08)]),
            make("sample-dig", "Sample Dig & Flip", .session, slot(12, 15, hours: 3),
                 venue: "Third Ave Records", "Mott Haven", .bronx, street: "Third Ave",
                 40.8090, -73.9230,
                 about: "Dig the crates for an hour, then flip what you found. The best flip of the day gets pressed onto the shop's next compilation.",
                 lookingFor: ["Producers", "Beatmakers", "DJs"],
                 capacity: 25, going: 9, attendees: ["Rico", "Dee"],
                 gradient: [Color(red: 0.20, green: 0.42, blue: 0.16), Color(red: 0.04, green: 0.10, blue: 0.04)]),
        ]
        .sorted { $0.startsAt < $1.startsAt }
    }
}
