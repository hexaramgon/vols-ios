//
//  ImageHosts.swift
//  DesignSystem
//
//  Where the app loads images from: our own storage, plus the two stock-photo
//  sites the web app also allows (next.config `remotePatterns`). A profile row
//  is written by its owner, so its photo URL can point anywhere — loading it
//  would tell that server who is looking, when, and from which address.
//

import Foundation
import Kingfisher

public enum ImageHosts {
    private static let trusted: Set<String> = [
        "api.volspire.com",
        // The same project's own address (older rows).
        "xkznkdxhynzrmwupufay.supabase.co",
        "images.unsplash.com",
        "upload.wikimedia.org",
    ]

    public static func allows(_ url: URL) -> Bool {
        if url.isFileURL { return true }
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
        return trusted.contains(host)
    }

    /// Applies the rule to every image download in the app (banners and covers
    /// too), redirects included. Call once at launch.
    public static func enforce() {
        KingfisherManager.shared.defaultOptions += [
            .requestModifier(AnyModifier { request in
                request.url.map(allows) == true ? request : nil
            }),
            .redirectHandler(AnyRedirectHandler { _, _, request, completion in
                completion(request.url.map(allows) == true ? request : nil)
            }),
        ]
    }
}
