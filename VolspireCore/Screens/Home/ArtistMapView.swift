//
//  ArtistMapView.swift
//  Volspire
//
//  The Collab tab's artist map: a (muted, flat) Apple map picture with each
//  city's artists pinned as an avatar and the viewer's own city pinging.
//  Static — no pan/zoom — so it's drawn once as a snapshot, not a live map
//  (a live MapKit view hitched the scrolling page); a picture of who's
//  around you. Centres on `center` (the viewer's city) at a
//  regional span; with no centre it fits every pin. Purely presentational:
//  the Collab tab owns the data and the selection.
//

import DesignSystem
import MapKit
import SwiftUI

struct MapCluster: Identifiable, Hashable {
    let city: String
    let coords: LatLng
    /// Biggest-first, so the lead avatar is the best-known face there.
    let artists: [ExploreArtistItem]
    var id: String { city }
}

private extension LatLng {
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
}

/// Pins pop in the first time a map shows in a session only (tabs remount).
@MainActor private enum ArtistMapSession {
    static var pinsHaveAnimated = false
}

struct ArtistMapView<Overlay: View>: View {
    let clusters: [MapCluster]
    /// The viewer's own city, pinned as "you".
    let viewer: LatLng?
    /// What the frame centres on; nil fits every pin.
    let center: LatLng?
    let selected: String?
    let onSelect: (String?) -> Void
    @ViewBuilder let overlay: () -> Overlay

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var animatePins = !ArtistMapSession.pinsHaveAnimated
    @State private var pinsIn = false
    @State private var size: CGSize = .zero
    /// The map as a picture (see `MapSnapshots`), and what it was drawn for.
    @State private var snapshot: MKMapSnapshotter.Snapshot?
    @State private var snapshotKey: MapSnapshotKey?

    /// Degrees of latitude shown around the viewer's city — regional, so
    /// nearby cities land on screen too.
    private static var nearbySpan: Double { 14 }

    /// The frame: the viewer's region, else every pin (padded), else the world.
    private var region: MKCoordinateRegion {
        if let center {
            return MKCoordinateRegion(center: center.coordinate,
                                      span: .init(latitudeDelta: Self.nearbySpan, longitudeDelta: Self.nearbySpan * 1.33))
        }
        let pts = clusters.map(\.coords)
        guard let minLat = pts.map(\.lat).min(), let maxLat = pts.map(\.lat).max(),
              let minLng = pts.map(\.lng).min(), let maxLng = pts.map(\.lng).max()
        else {
            return MKCoordinateRegion(center: .init(latitude: 25, longitude: 0),
                                      span: .init(latitudeDelta: 120, longitudeDelta: 160))
        }
        return MKCoordinateRegion(
            center: .init(latitude: (minLat + maxLat) / 2, longitude: (minLng + maxLng) / 2),
            span: .init(latitudeDelta: min(150, max(20, (maxLat - minLat) * 1.5)),
                        longitudeDelta: min(340, max(28, (maxLng - minLng) * 1.4)))
        )
    }

    /// Smaller pins once the frame is continent-wide.
    private var compact: Bool { region.span.latitudeDelta > 40 }

    /// What the picture is drawn for — a new key draws (or reuses) another.
    private var key: MapSnapshotKey? {
        guard size.width > 0, size.height > 0 else { return nil }
        return MapSnapshotKey(region: region, size: size, dark: colorScheme == .dark, scale: displayScale)
    }

    // A static picture of the map, not a live `Map`: the map never pans or
    // zooms, and a live MapKit view in the scrolling page spun up its whole
    // engine (and streamed tiles) as it scrolled into view — the page hitched
    // there. The snapshot is drawn off the main thread, once per frame/theme,
    // and reused across remounts; the pins are plain views placed on it.
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.vCardSolid

            if let snapshot {
                Image(uiImage: snapshot.image)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                    .id(ObjectIdentifier(snapshot))
                    .transition(.opacity)
                    // Tapping open map clears the city selection.
                    .onTapGesture { onSelect(nil) }

                pins(on: snapshot)
            }

            overlay()

            // Apple's attribution — a snapshot doesn't carry the live map's.
            if snapshot != nil {
                MapAttribution()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(8)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .clipShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
                .strokeBorder(Color.vDivider, lineWidth: 1)
        }
        .task(id: key) {
            guard let key else { return }
            if let cached = MapSnapshots.cached(key) {
                show(cached, for: key)
                return
            }
            guard let drawn = await MapSnapshots.draw(key), !Task.isCancelled else { return }
            show(drawn, for: key)
        }
    }

    /// Swaps the picture in (a crossfade when the frame changes; the first
    /// one pops the pins in).
    private func show(_ new: MKMapSnapshotter.Snapshot, for key: MapSnapshotKey) {
        let first = snapshot == nil
        withAnimation(first ? nil : .smooth(duration: 0.35)) {
            snapshot = new
            snapshotKey = key
        }
        if first {
            ArtistMapSession.pinsHaveAnimated = true
            if animatePins { pinsIn = true }
        }
    }

    /// The viewer and every city, placed where the picture draws them.
    @ViewBuilder
    private func pins(on snapshot: MKMapSnapshotter.Snapshot) -> some View {
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -24, dy: -24)
        if let viewer {
            let p = snapshot.point(for: viewer.coordinate)
            if bounds.contains(p) {
                ViewerPin().position(p)
            }
        }
        ForEach(Array(clusters.enumerated()), id: \.element.id) { i, c in
            let p = snapshot.point(for: c.coords.coordinate)
            if bounds.contains(p) {
                pin(c, index: i).position(p)
            }
        }
    }

    private func pin(_ c: MapCluster, index: Int) -> some View {
        let isSelected = selected == c.city
        let lead = c.artists.first
        let shown = !animatePins || pinsIn
        return Button {
            onSelect(isSelected ? nil : c.city)
        } label: {
            AvatarView(url: lead?.avatarURL, name: lead?.username, size: compact ? 24 : 32)
                .padding(2)
                .background(isSelected ? Color.vAccent : Color.vCardSolid, in: Capsule())
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                .overlay(alignment: .topTrailing) {
                    if c.artists.count > 1 {
                        Text("\(c.artists.count)")
                            .font(.appMicroBold)
                            .monospacedDigit()
                            .foregroundStyle(Color.vOnInverse)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Color.vInverse, in: Capsule())
                            .offset(x: 6, y: -4)
                    }
                }
                .overlay(alignment: .bottom) {
                    if isSelected {
                        Text(c.city.split(separator: ",").first.map(String.init) ?? c.city)
                            .font(.appCaption)
                            .foregroundStyle(Color.vText)
                            .fixedSize()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.vSurface, in: Capsule())
                            .offset(y: 26)
                    }
                }
                .scaleEffect(shown ? (isSelected ? 1.15 : 1) : 0)
                .opacity(shown ? 1 : 0)
                .animation(.interpolatingSpring(stiffness: 400, damping: 24).delay(Double(min(index, 12)) * 0.03), value: pinsIn)
                .animation(.interpolatingSpring(stiffness: 400, damping: 24), value: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(c.city): \(c.artists.count) \(c.artists.count == 1 ? "artist" : "artists")")
    }
}

/// The viewer's own city: an ink dot with a soft ring and a ping.
private struct ViewerPin: View {
    @State private var ping = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.ink(0.4))
                .frame(width: 12, height: 12)
                .scaleEffect(ping ? 2.2 : 1)
                .opacity(ping ? 0 : 1)
            Circle()
                .fill(Color.vInverse)
                .frame(width: 12, height: 12)
                .padding(4)
                .background(Color.ink(0.2), in: Circle())
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1).repeatForever(autoreverses: false)) { ping = true }
        }
    }
}

/// What a map picture is drawn for. Regions round to ~0.01°, so the same
/// frame from a fresh load hits the cache.
struct MapSnapshotKey: Hashable {
    let lat: Int, lng: Int, latSpan: Int, lngSpan: Int
    let width: Int, height: Int
    let dark: Bool
    let scale: Int

    init(region: MKCoordinateRegion, size: CGSize, dark: Bool, scale: CGFloat) {
        lat = Int((region.center.latitude * 100).rounded())
        lng = Int((region.center.longitude * 100).rounded())
        latSpan = Int((region.span.latitudeDelta * 100).rounded())
        lngSpan = Int((region.span.longitudeDelta * 100).rounded())
        width = Int(size.width.rounded())
        height = Int(size.height.rounded())
        self.dark = dark
        self.scale = Int(scale.rounded())
    }

    var region: MKCoordinateRegion {
        MKCoordinateRegion(center: .init(latitude: Double(lat) / 100, longitude: Double(lng) / 100),
                           span: .init(latitudeDelta: Double(latSpan) / 100, longitudeDelta: Double(lngSpan) / 100))
    }
}

/// Drawn map pictures, kept for the session (tabs remount the map).
@MainActor enum MapSnapshots {
    private static var cache: [MapSnapshotKey: MKMapSnapshotter.Snapshot] = [:]

    static func cached(_ key: MapSnapshotKey) -> MKMapSnapshotter.Snapshot? { cache[key] }

    /// The muted, flat map with no points of interest — the old live map's look.
    static func draw(_ key: MapSnapshotKey) async -> MKMapSnapshotter.Snapshot? {
        let options = MKMapSnapshotter.Options()
        options.region = key.region
        options.size = CGSize(width: key.width, height: key.height)
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = config
        options.traitCollection = UITraitCollection { traits in
            traits.userInterfaceStyle = key.dark ? .dark : .light
            traits.displayScale = CGFloat(key.scale)
        }
        guard let snapshot = try? await MKMapSnapshotter(options: options).start() else { return nil }
        if cache.count > 12 { cache.removeAll() }
        cache[key] = snapshot
        return snapshot
    }
}

/// The Apple Maps logo + Legal link a live map shows (required with snapshots).
private struct MapAttribution: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 1) {
                Image(systemName: "apple.logo")
                Text("Maps")
            }
            .font(.system(size: 10, weight: .semibold))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Apple Maps")
            Button("Legal") {
                if let url = URL(string: "https://gspe21-ssl.ls.apple.com/html/attribution-279.html") { openURL(url) }
            }
            .font(.system(size: 9))
            .buttonStyle(.plain)
        }
        .foregroundStyle(Color.vText2)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.ultraThinMaterial, in: Capsule())
    }
}
