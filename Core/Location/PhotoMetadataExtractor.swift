import CoreLocation
import Foundation
import ImageIO
import UIKit

public struct PhotoMetadata: Equatable, Sendable {
    public let coordinate: CLLocationCoordinate2D?
    public let capturedAt: Date?

    public init(coordinate: CLLocationCoordinate2D?, capturedAt: Date?) {
        self.coordinate = coordinate
        self.capturedAt = capturedAt
    }

    public static func == (lhs: PhotoMetadata, rhs: PhotoMetadata) -> Bool {
        let sameCoord: Bool
        switch (lhs.coordinate, rhs.coordinate) {
        case (nil, nil):
            sameCoord = true
        case let (a?, b?):
            sameCoord = abs(a.latitude - b.latitude) < 1e-6 && abs(a.longitude - b.longitude) < 1e-6
        default:
            sameCoord = false
        }
        return sameCoord && lhs.capturedAt == rhs.capturedAt
    }
}

/// Reads EXIF GPS coordinates and capture timestamps directly from raw photo bytes (`ImageIO`)
/// and prepares resized JPEG payloads for Gemini vision and local thumbnail storage.
public enum PhotoMetadataExtractor {
    private static let exifDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return f
    }()

    public static func extractMetadata(from imageData: Data) -> PhotoMetadata {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return PhotoMetadata(coordinate: nil, capturedAt: nil)
        }

        let coordinate = extractCoordinate(from: props)
        let capturedAt = extractCapturedDate(from: props)
        return PhotoMetadata(coordinate: coordinate, capturedAt: capturedAt)
    }

    private static func extractCoordinate(from props: [CFString: Any]) -> CLLocationCoordinate2D? {
        guard let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              var lat = (gps[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue,
              var lon = (gps[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue else {
            return nil
        }

        if let latRef = gps[kCGImagePropertyGPSLatitudeRef] as? String, latRef.uppercased() == "S" {
            lat = -abs(lat)
        }
        if let lonRef = gps[kCGImagePropertyGPSLongitudeRef] as? String, lonRef.uppercased() == "W" {
            lon = -abs(lon)
        }

        let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        return CLLocationCoordinate2DIsValid(coord) ? coord : nil
    }

    private static func extractCapturedDate(from props: [CFString: Any]) -> Date? {
        guard let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let rawDate = (exif[kCGImagePropertyExifDateTimeOriginal] as? String)
                ?? (exif[kCGImagePropertyExifDateTimeDigitized] as? String) else {
            return nil
        }
        let formatter = exifDateFormatter.copy() as! DateFormatter
        formatter.timeZone = .current
        return formatter.date(from: rawDate)
    }

    /// Downscales an image to `maxDimension` and encodes as JPEG for fast, low-token Gemini vision calls.
    public static func prepareJPEG(
        from imageData: Data,
        maxDimension: Double = AppConfig.Media.uploadMaxDimensionPx,
        quality: Double = AppConfig.Media.uploadJPEGQuality
    ) -> Data? {
        guard let image = UIImage(data: imageData) else { return nil }
        return prepareJPEG(from: image, maxDimension: maxDimension, quality: quality)
    }

    public static func prepareJPEG(
        from image: UIImage,
        maxDimension: Double = AppConfig.Media.uploadMaxDimensionPx,
        quality: Double = AppConfig.Media.uploadJPEGQuality
    ) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let maxSide = max(size.width, size.height)
        let targetScale = min(1.0, CGFloat(maxDimension) / maxSide)
        let targetSize = CGSize(
            width: max(1, (size.width * targetScale).rounded()),
            height: max(1, (size.height * targetScale).rounded())
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return resized.jpegData(compressionQuality: CGFloat(quality))
    }
}

/// Manages compressed on-device meal thumbnails under `Application Support/CalorieCounter/meal_photos/`.
public final class MealPhotoStore: Sendable {
    private let baseDirectory: URL

    public init(baseDirectory: URL) throws {
        self.baseDirectory = baseDirectory
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }

    public static func makeDefault() throws -> MealPhotoStore {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let photosDir = appSupport
            .appendingPathComponent("CalorieCounter", isDirectory: true)
            .appendingPathComponent("meal_photos", isDirectory: true)
        return try MealPhotoStore(baseDirectory: photosDir)
    }

    /// Saves a compressed 320px JPEG thumbnail and returns its relative filename for SQLite persistence.
    public func saveThumbnail(from rawImageData: Data, mealID: String) throws -> String? {
        guard let thumbData = PhotoMetadataExtractor.prepareJPEG(
            from: rawImageData,
            maxDimension: AppConfig.Media.thumbnailMaxDimensionPx,
            quality: AppConfig.Media.thumbnailJPEGQuality
        ) else {
            return nil
        }
        let filename = "\(mealID).jpg"
        let url = baseDirectory.appendingPathComponent(filename)
        try thumbData.write(to: url, options: [.atomic])
        return filename
    }

    public func loadThumbnailData(filename: String) -> Data? {
        let url = baseDirectory.appendingPathComponent(filename)
        return try? Data(contentsOf: url)
    }

    public func deleteThumbnail(filename: String) {
        let url = baseDirectory.appendingPathComponent(filename)
        try? FileManager.default.removeItem(at: url)
    }
}
