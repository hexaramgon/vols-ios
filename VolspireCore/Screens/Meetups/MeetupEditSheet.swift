//
//  MeetupEditSheet.swift
//  Volspire
//
//  The host edits a meetup's details — title, when, where, capacity, who
//  it's for, about — until it starts; from then on it's locked (the page's
//  Edit button reads "Locked", and the server refuses with `meetup_locked`).
//  A changed address is looked up (CLGeocoder) so the map pin follows; if
//  the lookup finds nothing, the pin stays where it was.
//  Saved through `update_meetup` (MeetupsModel.update).
//

import CoreLocation
import DesignSystem
import SwiftUI

struct MeetupEditSheet: View {
    let meetup: Meetup

    @Environment(\.dismiss) private var dismiss
    @Environment(MeetupsModel.self) private var model

    @State private var title: String
    @State private var day: Date
    @State private var startTime: Date
    @State private var endTime: Date
    @State private var venue: String
    @State private var street: String
    @State private var neighborhood: String
    @State private var borough: Borough
    @State private var capacity: Int
    @State private var lookingFor: [String]
    @State private var newTag = ""
    @State private var about: String
    @State private var saving = false
    @State private var error: String?

    init(meetup: Meetup) {
        self.meetup = meetup
        _title = State(initialValue: meetup.title)
        _day = State(initialValue: meetup.startsAt)
        _startTime = State(initialValue: meetup.startsAt)
        _endTime = State(initialValue: meetup.endsAt)
        _venue = State(initialValue: meetup.venue)
        _street = State(initialValue: meetup.street)
        _neighborhood = State(initialValue: meetup.neighborhood)
        _borough = State(initialValue: meetup.borough)
        _capacity = State(initialValue: meetup.capacity)
        _lookingFor = State(initialValue: meetup.lookingFor)
        _about = State(initialValue: meetup.about)
    }

    // MARK: Derived

    /// Start: the picked day at the picked time.
    private var startsAt: Date { Self.combine(day, startTime) }

    /// End: the picked time on the start's day — or the next day if it's
    /// not after the start (a night that runs past midnight).
    private var endsAt: Date {
        let sameDay = Self.combine(day, endTime)
        return sameDay > startsAt ? sameDay : MeetupTime.calendar.date(byAdding: .day, value: 1, to: sameDay) ?? sameDay
    }

    private var started: Bool { meetup.startsAt <= .now }

    /// Who's already going: capacity can't drop below it.
    private var going: Int { model.goingCount(meetup) }

    private var missingHint: String? {
        if started { return "This meetup has started, so it can't be edited" }
        if title.trimmingCharacters(in: .whitespaces).isEmpty { return "Add a title" }
        if venue.trimmingCharacters(in: .whitespaces).isEmpty { return "Add the venue" }
        if neighborhood.trimmingCharacters(in: .whitespaces).isEmpty { return "Add the neighborhood" }
        if startsAt <= .now { return "Pick a time in the future" }
        if endsAt.timeIntervalSince(startsAt) > 24 * 3600 { return "A meetup can run 24 hours at most" }
        return nil
    }

    private var changed: Bool {
        title != meetup.title || startsAt != meetup.startsAt || endsAt != meetup.endsAt
            || venue != meetup.venue || street != meetup.street || neighborhood != meetup.neighborhood
            || borough != meetup.borough || capacity != meetup.capacity
            || lookingFor != meetup.lookingFor || about != meetup.about
    }

    // MARK: Body

    var body: some View {
        VStack(spacing: 0) {
            UploadFlowHeader(icon: .squarePen, title: "Edit meetup",
                             subtitle: "You can edit until it starts") { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    UploadTextField(label: "Title", text: $title, prompt: "Name your meetup", limit: 80)
                    whenFields
                    whereFields
                    capacityField
                    lookingForField
                    VStack(alignment: .leading, spacing: 8) {
                        UploadFieldLabel("About")
                        UploadDescriptionField(text: $about, prompt: "What happens, who it's for, what to bring",
                                               limit: 1500)
                    }
                }
                .padding(.horizontal, ViewConst.screenPaddings)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .disabled(started)
            }
            .scrollDismissesKeyboard(.interactively)
            UploadBottomBar(error: error, hint: missingHint) {
                PrimaryButton("Save changes", busy: saving, enabled: missingHint == nil && changed) { save() }
            }
        }
        .background(Color.vBase.ignoresSafeArea())
    }

    private var whenFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            UploadFieldLabel("When")
            VStack(spacing: 0) {
                pickerRow("Date") {
                    DatePicker("", selection: $day, in: MeetupTime.calendar.startOfDay(for: .now)...,
                               displayedComponents: .date)
                }
                Rectangle().fill(Color.vDivider).frame(height: 1)
                pickerRow("Starts") { DatePicker("", selection: $startTime, displayedComponents: .hourAndMinute) }
                Rectangle().fill(Color.vDivider).frame(height: 1)
                pickerRow(!MeetupTime.calendar.isDate(endsAt, inSameDayAs: startsAt)
                          ? "Ends (next day)" : "Ends") {
                    DatePicker("", selection: $endTime, displayedComponents: .hourAndMinute)
                }
            }
            .padding(.horizontal, 14)
            .background(Color.vSurface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
    }

    private func pickerRow(_ label: String, @ViewBuilder picker: () -> some View) -> some View {
        HStack {
            Text(label)
                .font(.appSubheadline)
                .foregroundStyle(Color.vText)
            Spacer(minLength: 8)
            picker()
                .labelsHidden()
                .datePickerStyle(.compact)
                .environment(\.timeZone, MeetupTime.zone)
                .environment(\.calendar, MeetupTime.calendar)
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var whereFields: some View {
        UploadTextField(label: "Venue", text: $venue, prompt: "e.g. Loft 47", limit: 80)
        UploadTextField(label: "Street", text: $street, prompt: "e.g. Orchard St", limit: 80)
        UploadTextField(label: "Neighborhood", text: $neighborhood, prompt: "e.g. Lower East Side", limit: 60)
        VStack(alignment: .leading, spacing: 10) {
            UploadFieldLabel("Borough")
            ChipFlowLayout(spacing: 8) {
                ForEach(Borough.allCases, id: \.self) { b in
                    FilterChip(b.label, isOn: borough == b) { borough = b }
                }
            }
        }
    }

    private var capacityField: some View {
        VStack(alignment: .leading, spacing: 8) {
            UploadFieldLabel("Capacity")
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(capacity) spots")
                        .font(.appSubheadlineSemibold)
                        .foregroundStyle(Color.vText)
                    Text(going == 0 ? "No one's going yet" : "\(going) already going")
                        .font(.appFootnote)
                        .foregroundStyle(Color.vText3)
                }
                Spacer(minLength: 8)
                Stepper("", value: $capacity, in: max(going, 1)...1000)
                    .labelsHidden()
            }
            .padding(14)
            .background(Color.vSurface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
    }

    private var lookingForField: some View {
        VStack(alignment: .leading, spacing: 10) {
            UploadFieldLabel("Who it's for")
            ChipFlowLayout(spacing: 8) {
                ForEach(lookingFor, id: \.self) { tag in
                    FilterChip(tag, icon: .x, isOn: true) { lookingFor.removeAll { $0 == tag } }
                }
            }
            if lookingFor.count < 8 {
                HStack(spacing: 8) {
                    TextField("Add (e.g. Vocalists)", text: $newTag)
                        .font(.appSubheadline)
                        .charLimited($newTag, 30, singleLine: true)
                        .submitLabel(.done)
                        .onSubmit(addTag)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.vSurface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    SecondaryButton("Add", size: .inline, expands: false,
                                    enabled: !newTag.trimmingCharacters(in: .whitespaces).isEmpty) { addTag() }
                }
            }
        }
    }

    // MARK: Actions

    private func addTag() {
        let tag = newTag.trimmingCharacters(in: .whitespaces)
        guard !tag.isEmpty, lookingFor.count < 8,
              !lookingFor.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) else { return }
        lookingFor.append(tag)
        newTag = ""
    }

    private func save() {
        guard !saving, missingHint == nil else { return }
        saving = true
        error = nil
        Task {
            defer { saving = false }
            let coordinate = await coordinateForAddress()
            do {
                try await model.update(
                    meetup, title: title.trimmingCharacters(in: .whitespaces), about: about,
                    lookingFor: lookingFor, capacity: capacity, startsAt: startsAt, endsAt: endsAt,
                    venue: venue.trimmingCharacters(in: .whitespaces),
                    street: street.trimmingCharacters(in: .whitespaces),
                    neighborhood: neighborhood.trimmingCharacters(in: .whitespaces),
                    borough: borough, latitude: coordinate.latitude, longitude: coordinate.longitude)
                Haptics.success()
                ToastCenter.shared.show("Meetup updated")
                dismiss()
            } catch {
                self.error = Self.message(for: error)
            }
        }
    }

    /// The pin: unchanged address → where it was; otherwise the address
    /// looked up in NYC (falling back to where it was).
    private func coordinateForAddress() async -> CLLocationCoordinate2D {
        let old = CLLocationCoordinate2D(latitude: meetup.latitude, longitude: meetup.longitude)
        guard street != meetup.street || neighborhood != meetup.neighborhood || borough != meetup.borough
            || venue != meetup.venue else { return old }
        let parts = [street, neighborhood, borough.label, "New York, NY"]
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let found = try? await CLGeocoder().geocodeAddressString(parts.joined(separator: ", "))
        return found?.first?.location?.coordinate ?? old
    }

    private static func message(for error: Error) -> String {
        let text = "\(error)"
        if text.contains("meetup_locked") { return "This meetup has started, so it can't be edited." }
        if text.contains("capacity_below_going") { return "Capacity can't be lower than the number of people going." }
        if text.contains("starts_in_past") { return "Pick a start time in the future." }
        if text.contains("invalid_times") { return "Check the start and end times." }
        return "Couldn't save your changes. Try again."
    }

    private static func combine(_ day: Date, _ time: Date) -> Date {
        let cal = MeetupTime.calendar
        let t = cal.dateComponents([.hour, .minute], from: time)
        return cal.date(bySettingHour: t.hour ?? 0, minute: t.minute ?? 0, second: 0, of: day) ?? day
    }
}
