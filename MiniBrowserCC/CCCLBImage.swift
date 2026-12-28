import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum CCCLBImage {
    static func decode(_ base64: String) -> (jpeg: Data, frame: CGImage)? {
        guard base64.utf8.count <= 2_000_000, let jpeg = Data(base64Encoded: base64),
              let (source, _, _) = jpegSource(jpeg),
              let frame = image(source) else { return nil }
        return (jpeg, frame)
    }

    static func validatedJPEG(_ jpeg: Data, width: Int, height: Int) -> Bool {
        guard let (source, measuredWidth, measuredHeight) = jpegSource(jpeg),
              measuredWidth == width, measuredHeight == height else { return false }
        return image(source) != nil
    }

    static func thumbnail(_ jpeg: Data, maxDimension: Int) -> CGImage? {
        guard let (source, _, _) = jpegSource(jpeg) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func jpegSource(_ jpeg: Data) -> (CGImageSource, Int, Int)? {
        guard (4...1_500_000).contains(jpeg.count), jpeg.starts(with: [0xff, 0xd8]),
              jpeg.suffix(2).elementsEqual([0xff, 0xd9]),
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height), width * height <= 3_500_000 else { return nil }
        return (source, width, height)
    }

    private static func image(_ source: CGImageSource) -> CGImage? {
        guard let frame = CGImageSourceCreateImageAtIndex(source, 0, [
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary), CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        return frame
    }
}
