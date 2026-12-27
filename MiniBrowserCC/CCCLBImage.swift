import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum CCCLBImage {
    static func decode(_ base64: String) -> (jpeg: Data, frame: CGImage)? {
        guard base64.utf8.count <= 2_000_000,
              let jpeg = Data(base64Encoded: base64), (4...1_500_000).contains(jpeg.count),
              jpeg.starts(with: [0xff, 0xd8]), jpeg.suffix(2).elementsEqual([0xff, 0xd9]),
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height), width * height <= 3_500_000,
              let frame = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            return nil
        }
        return (jpeg, frame)
    }
}
