import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
public struct Thumbnailer: Sendable {
    public init() {}
    public func jpeg(_ url: URL) async throws -> Data {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 160)
        let result = try await generator.image(at: .zero)
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw GoatlingError.invalid("Cannot encode thumbnail.") }
        CGImageDestinationAddImage(dest, result.image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw GoatlingError.invalid("Cannot finish thumbnail.") }
        return data as Data
    }
}
