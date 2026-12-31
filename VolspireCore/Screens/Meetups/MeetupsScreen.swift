//
//  MeetupsScreen.swift
//  Volspire
//
//  The Meetups tab (collab-first): curated in-person meetups in NYC.
//  The tab-root header, the city line, the featured meetup as a cover card,
//  filter chips (This week + kinds), then the upcoming meetups grouped by
//  day, and a closing card to apply to host or sponsor one.
//  Seed data for now (MeetupModels.swift).
//

import DesignSystem
import Services
import SwiftUI

struct MeetupsScreen: View {
    @Environment(Router.self) private var router
    @Environment(MeetupsModel.self) private var model
    @Environment(Dependencies.self) private var dependencies
    @Environment(PlayerController.self) private var playerController

    private enum Filter: Hashable {
        case all, thisWeek, going
        case kind(MeetupKind)
    }

    @State private var filter: Filter = .all
    @State private var applyIntent: MeetupApplication.Intent?
    /// The feedback form for a meetup you went to.
    @State private var rating: ApiMeetupToRate?

    private var pad: CGFloat { ViewConst.screenPaddings }

    private var featured: Meetup? { model.meetups.first(where: \.featured) }

    private var filtered: [Meetup] {
        let weekOut = Date.now.addingTimeInterval(7 * 86400)
        return model.meetups.filter { m in
            switch filter {
            case .all: return true
            case .thisWeek: return m.startsAt < weekOut
            case .going: return model.isGoing(m.id)
            case let .kind(kind): return m.kind == kind
            }
        }
    }

    /// The list grouped by calendar day, in order.
    private var days: [(day: Date, meetups: [Meetup])] {
        let cal = MeetupTime.calendar
        var out: [(Date, [Meetup])] = []
        for m in filtered {
            let day = cal.startOfDay(for: m.startsAt)
            if let i = out.firstIndex(where: { $0.0 == day }) {
                out[i].1.append(m)
            } else {
                out.append((day, [m]))
            }
        }
        return out.map { (day: $0.0, meetups: $0.1) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id("top")
                    Color.clear.frame(height: 8)

                    // Hosts: ended meetups — mark who came, read feedback.
                    ForEach(model.toReview) { r in
                        reviewCard(r)
                            .padding(.horizontal, pad)
                            .padding(.bottom, 12)
                    }
                    // Guests: meetups you went to, waiting for your feedback.
                    ForEach(model.toRate) { r in
                        promptCard(icon: .star, title: "How was \(r.title)?",
                                   detail: "Rate it and tell the host what you thought") { rating = r }
                            .padding(.horizontal, pad)
                            .padding(.bottom, 12)
                    }

                    if filter == .all, let featured {
                        Button { router.navigateToMeetup(featured.id) } label: {
                            FeaturedMeetupCard(meetup: featured)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, pad)
                        .padding(.bottom, 20)
                        // The Board's entrance: each block fades and rises in turn.
                        .staggeredAppear(0, in: "meetups")
                    }

                    if model.loaded && !model.failed {
                        filterRow
                            .padding(.bottom, 8)
                            .staggeredAppear(1, in: "meetups")
                    }

                    if !model.loaded {
                        // First load: the day sections' shape.
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(0 ..< 3, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
                                    .fill(Color.vSkeleton)
                                    .frame(height: 96)
                            }
                        }
                        .shimmering()
                        .padding(.horizontal, pad)
                        .padding(.top, 12)
                    } else if model.failed {
                        LoadErrorView(icon: .calendarDays, title: "Couldn't load meetups") {
                            Task { await model.refresh() }
                        }
                        .padding(.top, 40)
                    } else if days.isEmpty {
                        HomeEmpty(title: filter == .going ? "No RSVPs yet" : "Nothing here yet",
                                  message: filter == .going
                                      ? "Meetups you RSVP to show up here."
                                      : "New meetups are added every week.") {
                            LucideIcon(.calendarDays, .xl).foregroundStyle(Color.vText3)
                        }
                    } else {
                        ForEach(Array(days.enumerated()), id: \.element.day) { i, group in
                            daySection(group.day, group.meetups)
                                .staggeredAppear(2 + i, in: "meetups")
                        }
                    }

                    if model.loaded {
                        applyCard
                            .padding(.horizontal, pad)
                            .padding(.top, 24)
                            .staggeredAppear(2 + days.count, in: "meetups")
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, playerController.contentBottomInset + 24)
                .animation(.easeInOut(duration: 0.2), value: filter)
                // Skeleton → content crossfades (the Board's loadingCrossfade).
                .loadingCrossfade(model.loaded)
            }
            .minimizesTabBarOnScroll()
            .scrollIndicators(.hidden)
            .refreshable { await model.refresh() }
            .task {
                model.attach(dependencies.supabaseService)
                await model.loadIfNeeded()
            }
            .onChange(of: router.rootResetTick) { _, _ in
                withAnimation(.smooth(duration: 0.35)) { proxy.scrollTo("top", anchor: .top) }
            }
            // The Explore / Collab Board header (the city line moved up into it).
            .screenHeader("Meetups", subtitle: "New York City · Curated by Volspire", subtitleIcon: .mapPin) {
                HeaderIconButton(icon: .plus) { applyIntent = .host }
                    .accessibilityLabel("Host or sponsor a meetup")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.vBase.ignoresSafeArea())
        .navigationBarHidden(true)
        .fullScreenCover(item: $applyIntent) { intent in
            MeetupApplySheet(intent: intent, meetup: nil)
        }
        .fullScreenCover(item: $rating) { meetup in
            MeetupFeedbackSheet(meetup: meetup)
        }
    }

    // MARK: - Pieces

    private var filterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip("All", isOn: filter == .all) { filter = .all }
                FilterChip("This week", isOn: filter == .thisWeek) { filter = .thisWeek }
                if !model.rsvps.isEmpty {
                    FilterChip("Going", icon: .check, isOn: filter == .going) { filter = .going }
                }
                ForEach(MeetupKind.allCases, id: \.self) { kind in
                    FilterChip(kind.pluralLabel, isOn: filter == .kind(kind)) {
                        filter = filter == .kind(kind) ? .all : .kind(kind)
                    }
                }
            }
            .padding(.horizontal, pad)
        }
    }

    private func daySection(_ day: Date, _ meetups: [Meetup]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Self.dayTitle(day))
                .font(.appSubheadlineSemibold)
                .foregroundStyle(Color.vText)
                .padding(.horizontal, pad)
                .padding(.top, 20)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(meetups.enumerated()), id: \.element.id) { i, m in
                Button { router.navigateToMeetup(m.id) } label: {
                    MeetupRow(meetup: m, going: model.isGoing(m.id),
                              goingCount: model.goingCount(m), spotsLeft: model.spotsLeft(m))
                }
                .buttonStyle(.plain)
                if i < meetups.count - 1 {
                    Rectangle().fill(Color.vDivider).frame(height: 1)
                        .padding(.leading, pad + 70)
                }
            }
        }
    }

    /// One of your ended meetups: "Mark attendance" while guests are
    /// unmarked, then "See feedback" — opens its guest list either way.
    private func reviewCard(_ r: ApiMeetupToReview) -> some View {
        let reviews = r.feedbackCount ?? 0
        let rated = reviews == 0 ? "No feedback yet"
            : "\(r.feedbackAverage.map { String(format: "%.1f", $0) } ?? "–")★ from \(reviews) \(reviews == 1 ? "guest" : "guests")"
        return r.unmarked > 0
            ? promptCard(icon: .userCheck, title: "Mark attendance",
                         detail: "\(r.title) · \(r.unmarked == 1 ? "1 guest" : "\(r.unmarked) guests") to mark") {
                router.navigateToMeetupAttendees(r.meetupId, title: r.title)
            }
            : promptCard(icon: .star, title: "See feedback", detail: "\(r.title) · \(rated)") {
                router.navigateToMeetupAttendees(r.meetupId, title: r.title)
            }
    }

    /// A tappable prompt above the list (hosts' reviews, guests' ratings).
    private func promptCard(icon: LucideIcon.Name, title: String, detail: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                LucideIcon(icon, .md)
                    .foregroundStyle(Color.vText2)
                    .frame(width: 36, height: 36)
                    .background(Color.vControl, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.appSubheadlineSemibold)
                        .foregroundStyle(Color.vText)
                        .lineLimit(1)
                    Text(detail)
                        .font(.appFootnote)
                        .foregroundStyle(Color.vText3)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                LucideIcon(.chevronRight, .sm).foregroundStyle(Color.vText3)
            }
            .padding(14)
            .background(Color.vSurface, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        }
        .buttonStyle(CardPress())
        .accessibilityLabel("\(title), \(detail)")
    }

    private var applyCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                LucideIcon(.handshake, .md)
                    .foregroundStyle(Color.vText2)
                    .frame(width: 36, height: 36)
                    .background(Color.vControl, in: Circle())
                Text("Host or sponsor a meetup")
                    .font(.appSubheadlineSemibold)
                    .foregroundStyle(Color.vText)
            }
            Text("Every meetup is curated. Pitch a session you'd run, or put your space, gear or brand behind one.")
                .font(.appFootnote)
                .foregroundStyle(Color.vText2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                PrimaryButton("Apply to host", size: .inline, expands: true) { applyIntent = .host }
                SecondaryButton("Sponsor", size: .inline, expands: true) { applyIntent = .sponsor }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.vSurface, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
    }

    /// "Tonight" / "Tomorrow" / "Saturday, Dec 19".
    static func dayTitle(_ day: Date) -> String {
        let cal = MeetupTime.calendar
        if cal.isDateInToday(day) { return "Tonight" }
        if cal.isDateInTomorrow(day) { return "Tomorrow" }
        return day.meetupFormatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }
}

extension MeetupApplication.Intent: Identifiable {
    var id: String { rawValue }
}

// MARK: - Featured card

struct FeaturedMeetupCard: View {
    let meetup: Meetup

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            MeetupCover(meetup: meetup, iconSize: 120)
            VStack(alignment: .leading, spacing: 8) {
                MeetupKindPill(kind: meetup.kind, onCover: true)
                Text(meetup.title)
                    .font(.appTitle2Semibold)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text("\(meetup.startsAt.meetupFormatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) · \(meetup.startsAt.meetupClock) · \(meetup.neighborhood)")
                    .font(.appFootnoteMedium)
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
            }
            .padding(16)
        }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 6) {
                LucideIcon(.star, .xs)
                Text("Featured")
            }
            .font(.appCaption2Semibold)
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.white.opacity(0.16), in: Capsule())
            .padding(14)
        }
        .overlay(alignment: .topTrailing) {
            if let sponsor = meetup.sponsor {
                Text("Presented by \(sponsor)")
                    .font(.appCaption2Medium)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                    .padding(14)
            }
        }
        .aspectRatio(16 / 11, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// The gradient cover with the kind's glyph, large and faint, at its corner.
struct MeetupCover: View {
    let meetup: Meetup
    var iconSize: CGFloat = 160

    var body: some View {
        LinearGradient(colors: meetup.gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(alignment: .topTrailing) {
                LucideIcon(meetup.kind.icon, size: iconSize)
                    .foregroundStyle(.white.opacity(0.08))
                    .offset(x: iconSize * 0.18, y: iconSize * 0.1)
            }
            .overlay {
                // Keeps the bottom text legible on the lighter gradients.
                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom)
            }
            .clipped()
    }
}

struct MeetupKindPill: View {
    let kind: MeetupKind
    var onCover = false

    var body: some View {
        HStack(spacing: 5) {
            LucideIcon(kind.icon, .xs)
            Text(kind.label)
        }
        .font(.appCaption2Semibold)
        .foregroundStyle(onCover ? .white : Color.vText2)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(onCover ? AnyShapeStyle(.white.opacity(0.16)) : AnyShapeStyle(Color.vControl), in: Capsule())
    }
}

// MARK: - Row

struct MeetupRow: View {
    let meetup: Meetup
    let going: Bool
    let goingCount: Int
    let spotsLeft: Int

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            MeetupDateTile(date: meetup.startsAt, tint: meetup.gradient.first ?? .gray)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    LucideIcon(meetup.kind.icon, .xs)
                    Text(meetup.kind.label)
                    if meetup.sponsor != nil {
                        Text("·")
                        Text("Sponsored")
                    }
                }
                .font(.appCaption2Medium)
                .foregroundStyle(Color.vText3)
                Text(meetup.title)
                    .font(.appSubheadlineSemibold)
                    .foregroundStyle(Color.vText)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                Text("\(meetup.startsAt.meetupClock) · \(meetup.venue) · \(meetup.neighborhood)")
                    .font(.appFootnote)
                    .foregroundStyle(Color.vText2)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    AttendeeStack(names: meetup.attendees, size: 20)
                    Text(spotsLeft == 0 ? "\(goingCount) going · Full" : "\(goingCount) going · \(spotsLeft) left")
                        .font(.appCaption)
                        .foregroundStyle(spotsLeft <= 3 ? Color.vWarning : Color.vText3)
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
            if going {
                HStack(spacing: 4) {
                    LucideIcon(.check, .xs)
                    Text("Going")
                }
                .font(.appCaption2Semibold)
                .foregroundStyle(Color.vOnInverse)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.vInverse, in: Capsule())
            }
        }
        .padding(.horizontal, ViewConst.screenPaddings)
        .padding(.vertical, 14)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// "DEC / 19" on a tinted tile.
struct MeetupDateTile: View {
    let date: Date
    let tint: Color

    var body: some View {
        VStack(spacing: 0) {
            Text(date.meetupFormatted(.dateTime.month(.abbreviated)).uppercased())
                .font(.appNanoBold)
                .foregroundStyle(.white.opacity(0.8))
            Text(date.meetupFormatted(.dateTime.day()))
                .font(.appTitle2Semibold)
                .foregroundStyle(.white)
                .monospacedDigit()
        }
        .frame(width: 56, height: 60)
        .background(tint, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Overlapping initials avatars ("who's going").
struct AttendeeStack: View {
    let names: [String]
    var size: CGFloat = 24
    var limit = 4

    var body: some View {
        HStack(spacing: -size * 0.3) {
            ForEach(Array(names.prefix(limit).enumerated()), id: \.offset) { _, name in
                AvatarView(url: nil, name: name, size: size)
                    .overlay(Circle().stroke(Color.vBase, lineWidth: 1.5))
            }
        }
        .accessibilityHidden(true)
    }
}
