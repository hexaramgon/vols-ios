//
//  ThumbnailProcessor.swift
//  SharedUtilities
//
//  The app's image downsampler. The same result as Kingfisher's own
//  `DownsamplingImageProcessor`, and the same cache names, so copies either
//  one made are shared — but making another size of an image that's already
//  cached doesn't go through a PNG: Kingfisher's turns the whole original into
//  a PNG and decodes that, one image at a time, for every new size.
//
//  Use this one everywhere; don't bring `DownsamplingImageProcessor` back.
//

import Kingfisher
import UIKit

public struct ThumbnailProcessor: ImageProcessor {
    /// The longest side of the result, in pixels.
    private let side: CGFloat
    public let identifier: String

    public init(pixels side: CGFloat) {
        self.side = side
        identifier = DownsamplingImageProcessor(size: CGSize(width: side, height: side)).identifier
    }

    public func process(item: ImageProcessItem, options: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
        let size = CGSize(width: side, height: side)
        switch item {
        case let .data(data):
            return KingfisherWrapper<UIImage>.downsampledImage(data: data, to: size, scale: options.scaleFactor)
        case let .image(image):
            // Never larger than the original, like the data path.
            let full = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
            let longest = max(full.width, full.height)
            guard longest > 0 else { return nil }
            let ratio = min(1, side * options.scaleFactor / longest)
            let target = CGSize(width: max(1, (full.width * ratio).rounded()), height: max(1, (full.height * ratio).rounded()))
            if let thumbnail = image.preparingThumbnail(of: target) { return thumbnail }
            return DownsamplingImageProcessor(size: size).process(item: item, options: options)
        }
    }
}
