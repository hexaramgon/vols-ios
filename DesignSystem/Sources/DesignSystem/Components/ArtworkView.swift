//
//  ArtworkView.swift
//  Volspire
//
//

import AVFoundation
import Kingfisher
import SharedUtilities
import SwiftUI

public struct ArtworkView: View {
    let artwork: Artwork
    let cornerRadius: CGFloat
    var background: Color
    /// When true, video keeps its native aspect ratio centered within the square
    /// (letterboxed) instead of cropping to fill.
    var videoAspectFit: Bool
    /// When true, a remote cover still downloading shows a shimmering
    /// placeholder instead of the plain background (the Now Playing cover,
    /// where skipping quickly outruns the downloads).
    var loadingPlaceholder: Bool
    /// Crossfade a cover in as it loads from disk/network. Off for the Now
    /// Playing cover: a disk-cached cover fading in from transparent showed
    /// as a blank beat at every track change.
    var fadeIn: Bool

    /// The view's measured side length (points, quantized) used to downsample
    /// remote covers to their display size instead of decoding them full-res —
    /// the difference between ~1.5MB and ~35MB of memory per cover.
    @State private var measuredSide: CGFloat

    /// `side`: the display size. Pass it whenever the frame is a known number —
    /// the very first frame then asks the cache for the right downsampled copy
    /// (no placeholder flash when a cover another view already loaded
    /// remounts). Without it, loading waits until the view has been measured.
    public init(_ artwork: Artwork, cornerRadius: CGFloat = 8, background: Color = Color(.palette.artworkBackground), videoAspectFit: Bool = false, loadingPlaceholder: Bool = false, fadeIn: Bool = true, side: CGFloat? = nil) {
        self.artwork = artwork
        self.cornerRadius = cornerRadius
        self.background = background
        self.videoAspectFit = videoAspectFit
        self.loadingPlaceholder = loadingPlaceholder
        self.fadeIn = fadeIn
        _measuredSide = State(initialValue: side.map(Self.stepped) ?? 0)
    }

    /// Warms the cache with exactly the downsampled copy an ArtworkView of
    /// `side` will ask for, so it shows on its first frame. (Prefetching only
    /// the original left the view to downsample it itself — a loading-tile
    /// blink before the cover popped in.)
    public static func prefetch(_ urls: [URL], side: CGFloat) {
        guard !urls.isEmpty else { return }
        let px = min(stepped(side) * UIScreen.displayScale, 1400)
        ImagePrefetcher(
            urls: urls,
            options: [.processor(ThumbnailProcessor(pixels: px)), .cacheOriginalImage]
        ).start()
    }

    /// Quantized to 80pt steps so the downsample target (and its cache key)
    /// stays stable across minor layout changes — no repeated re-decoding.
    private static func stepped(_ side: CGFloat) -> CGFloat {
        max(80, (side / 80).rounded(.up) * 80)
    }

    public var body: some View {
        let border = UIScreen.hairlineWidth
        ZStack {
            if !isAspectFitVideo {
                background
                    .aspectRatio(contentMode: .fit)
            }
            switch artwork {
            case .placeholder:
                placeholderIcon

            case let .webImage(url):
                if let cached = memoryCachedImage(url) {
                    // Already decoded at this size: draw it on the FIRST frame.
                    // A fresh KFImage shows its loading placeholder for a beat
                    // even on a memory hit — the grey box that blinked over
                    // the Now Playing cover on every skip.
                    Image(uiImage: cached)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .aspectRatio(1.0, contentMode: .fit)
                } else if measuredSide > 0 {
                    // Not before the size is known: loading at a guessed size
                    // first fetched and decoded every cover twice, and kept
                    // the copy nobody saw.
                    webImage(url)
                }

            case .album:
                Image(lucide: .listVideo)
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .aspectRatio(1.0, contentMode: .fit)
                    .scaleEffect(0.9)
                    .foregroundStyle(Color.iconSecondary)

            case let .videoPlayer(player):
                if videoAspectFit {
                    // Fill the (possibly non-square) container; resizeAspect keeps the
                    // video's native ratio centered within it — no cropping, no box.
                    PlayerVideoView(player: player, gravity: .resizeAspect)
                } else {
                    PlayerVideoView(player: player)
                        .aspectRatio(1.0, contentMode: .fill)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            max(proxy.size.width, proxy.size.height)
        } action: { side in
            let stepped = Self.stepped(side)
            if abs(stepped - measuredSide) > 1 { measuredSide = stepped }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            // No cover box for an aspect-fit video — show just the video, letting the
            // player's own background fill the space around it.
            if !isAspectFitVideo {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .inset(by: border / 2)
                    .stroke(Color(.palette.artworkBorder), lineWidth: border)
            }
        }
    }

    /// The cover already decoded at this view's size, straight from the
    /// memory cache (nil if it still has to load). With `loadingPlaceholder`
    /// (the Now Playing cover) a memory miss also reads the disk cache right
    /// here, synchronously — a prefetched cover that had dropped out of
    /// memory otherwise still blinked the loading tile for a frame on skip.
    private func memoryCachedImage(_ url: URL) -> UIImage? {
        guard measuredSide > 0 else { return nil }
        let processor = ThumbnailProcessor(pixels: targetPx)
        let cache = KingfisherManager.shared.cache
        if let image = cache.retrieveImageInMemoryCache(
            forKey: url.cacheKey,
            options: KingfisherParsedOptionsInfo([.processor(processor)])
        ) { return image }
        guard loadingPlaceholder else { return nil }
        final class Found: @unchecked Sendable { var image: UIImage? }
        let found = Found()
        // `.loadDiskFileSynchronously` + `.untouch`: the lookup and its
        // callback run inline, before this returns (and promote the image
        // into memory for next time).
        cache.retrieveImage(
            forKey: url.cacheKey,
            options: KingfisherParsedOptionsInfo([.processor(processor), .loadDiskFileSynchronously]),
            callbackQueue: .untouch
        ) { result in
            if case let .success(value) = result { found.image = value.image }
        }
        return found.image
    }

    /// Loads a remote cover. While it's in flight, the ZStack's solid
    /// `background` shows through (or the shimmer, with `loadingPlaceholder`).
    private func webImage(_ url: URL) -> some View {
        let image = KFImage.url(url)
            .placeholder {
                if loadingPlaceholder {
                    ZStack {
                        Color.white.opacity(0.12)
                        placeholderIcon.opacity(0.5)
                    }
                    .shimmering()
                }
            }
            .setProcessor(ThumbnailProcessor(pixels: targetPx))
            // Keep the original cached too, so a prefetched (un-processed)
            // cover is reused here and downsampled from disk — no second
            // network fetch when the cell scrolls in.
            .cacheOriginalImage()
            // Together these two put disk-cached covers on the FIRST frame:
            // KFImage normally starts loading in onAppear (after the first
            // frame committed), so even a synchronous disk read arrived a
            // beat late — the covers visibly trailed animated content swaps
            // (profile tab slides), because a view materializing mid-
            // animation gets no animation. Starting the load during body
            // evaluation + reading the disk synchronously makes covers
            // ordinary members of the sliding subtree from frame 0. Cheap:
            // the downsample target keeps decodes at ~240–720px.
            .startLoadingBeforeViewAppear()
            .loadDiskFileSynchronously()
        // Crossfade in when loaded from network/disk (memory hits never get
        // here). Off = no transition at all: `.fade(duration: 0)` still
        // configures one.
        return (fadeIn ? image.fade(duration: 0.25) : image)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .aspectRatio(1.0, contentMode: .fit)
    }

    /// The coverless-track icon, also used while a web cover loads.
    private var placeholderIcon: some View {
        Image(lucide: .radio)
            .renderingMode(.template)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .aspectRatio(1.0, contentMode: .fit)
            .scaleEffect(0.6)
            .foregroundStyle(Color.iconSecondary)
    }

    /// Target decode size in pixels: the measured side times the screen scale,
    /// hard-capped so even the full-screen now-playing cover never decodes more
    /// than it can display.
    private var targetPx: CGFloat { min(measuredSide * UIScreen.displayScale, 1400) }

    /// A video rendered at its native aspect ratio — no square cover background/border.
    private var isAspectFitVideo: Bool {
        if videoAspectFit, case .videoPlayer = artwork { return true }
        return false
    }
}

#Preview {
    VStack {
        ArtworkView(
            .placeholder(name: "Sample")
        )
        ArtworkView(.placeholder(name: "Rock"))
        ArtworkView(.placeholder())
        ArtworkView(.album)
    }
}
