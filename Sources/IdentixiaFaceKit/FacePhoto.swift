import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A photo prepared for the SDK: upright, at most `maxSide` pixels on its long side, and JPEG-encoded.
public struct FacePhoto: Equatable {
    public let picture: CGImage
    public let jpeg: Data
    /// The file name without its extension, when the photo came from a file.
    public var name: String?
    public var base64: String { jpeg.base64EncodedString() }
    public var size: CGSize { CGSize(width: picture.width, height: picture.height) }
    /// The value an `image` field of a request takes.
    public var requestImage: JSONObject { ["base64": base64] }

    public init?(data: Data, maxSide: CGFloat = 1600, quality: CGFloat = 0.92) {
        guard let upright = ImageCodec.decode(data, maxSide: maxSide), let jpeg = ImageCodec.jpeg(upright, quality: quality) else { return nil }
        picture = upright
        self.jpeg = jpeg
    }

    public init?(image: CGImage, quality: CGFloat = 0.9) {
        guard let jpeg = ImageCodec.jpeg(image, quality: quality) else { return nil }
        picture = image
        self.jpeg = jpeg
    }

    /// A small JPEG for lists, as base64.
    public func thumbnail(_ side: CGFloat = 160) -> String {
        FacePhoto(data: jpeg, maxSide: side, quality: 0.8)?.base64 ?? ""
    }

    /// A square crop around `box`, widened by `margin` of the box on every side and clamped to the photo.
    public func crop(_ box: CGRect, margin: CGFloat = 0.4, maxSide: CGFloat = 480) -> FacePhoto? {
        let side = max(box.width, box.height) * (1 + 2 * margin)
        let rect = CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side).integral
            .intersection(CGRect(origin: .zero, size: size))
        guard !rect.isNull, rect.width >= 1, rect.height >= 1, let cropped = picture.cropping(to: rect),
              let jpeg = ImageCodec.jpeg(cropped, quality: 0.92) else { return nil }
        return FacePhoto(data: jpeg, maxSide: maxSide)
    }

    public static func == (a: FacePhoto, b: FacePhoto) -> Bool { a.jpeg == b.jpeg }
}

public enum ImageCodec {
    /// Decodes an image upright, with its long side at most `maxSide` pixels.
    public static func decode(_ data: Data, maxSide: CGFloat? = nil) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let longest = max(width, height)
        let side = min(maxSide ?? longest, longest > 0 ? longest : maxSide ?? 4096)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(side.rounded()),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    public static func jpeg(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
