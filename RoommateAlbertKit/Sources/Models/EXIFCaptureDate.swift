import Foundation
import ImageIO

/// EXIF `DateTimeOriginal` from an image's properties, with `OffsetTimeOriginal` when present.
///
/// `.folder` and the meter form read it here, so a file and a picked reference photo get the same
/// date.
public func exifCaptureDate(in properties: [CFString: Any]) -> Date? {
    let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
    guard let dateTime = exif?[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
    let offset = exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String
    // EXIF writes `2025:11:16 10:53:44` plus an optional offset like `+01:00`; without the offset the
    // time is the camera's wall clock, read here in the current time zone.
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    guard let offset else {
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        formatter.timeZone = .current
        return formatter.date(from: dateTime)
    }
    formatter.dateFormat = "yyyy:MM:dd HH:mm:ssZZZZZ"
    return formatter.date(from: dateTime + offset)
}
