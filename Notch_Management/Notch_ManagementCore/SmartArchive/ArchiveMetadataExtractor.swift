import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Smart Archive — 메타데이터 추출
//
// 이미지: ImageIO 헤더만 읽는다(디코딩 없음) — EXIF 촬영 시각·OffsetTime·GPS·크기 (Travel Atlas probeImage를 옮김).
// 영상: AVFoundation 메타데이터만 비동기로 읽는다(파일 전체를 읽지 않음). MKV처럼 지원하지 않는 형식은 "알 수 없음"으로 남는다.
// 촬영 시각 우선순위: EXIF+Offset > EXIF(시간대 없음) > QuickTime > 파일명 > 알 수 없음. 수정일로 대신하지 않는다.

nonisolated enum ArchiveMetadataExtractor {
    static func extract(from url: URL) async -> ArchiveMetadata {
        var metadata = basic(url)
        let type = metadata.uti.flatMap(UTType.init) ?? UTType(filenameExtension: metadata.ext)
        if let type, type.conforms(to: .image) {
            applyImage(url, to: &metadata)
        } else if let type, type.conforms(to: .audiovisualContent) {
            await applyVideo(url, to: &metadata)
        }
        if metadata.captureDate == nil, let local = ArchiveFilenameHint.parse(url.lastPathComponent).captureLocal,
           let date = ArchiveFilenameHint.localDate(local) {
            metadata.captureDate = date
            metadata.captureSource = .filename
        }
        return metadata
    }

    static func basic(_ url: URL) -> ArchiveMetadata {
        let values = try? url.resourceValues(forKeys: [.typeIdentifierKey, .creationDateKey, .contentModificationDateKey])
        return ArchiveMetadata(uti: values?.typeIdentifier, ext: url.pathExtension.lowercased(),
                               fsCreated: values?.creationDate, fsModified: values?.contentModificationDate)
    }

    // MARK: 이미지

    static func applyImage(_ url: URL, to metadata: inout ArchiveMetadata) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any] else { return }
        metadata.width = props[kCGImagePropertyPixelWidth] as? Int
        metadata.height = props[kCGImagePropertyPixelHeight] as? Int
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let original = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let offset = exif["OffsetTimeOriginal" as CFString] as? String
            if let date = exifDate(original, offset: offset) {
                metadata.captureDate = date
                metadata.captureOffset = offset
                metadata.captureSource = offset == nil ? .exifLocal : .exifWithOffset
            }
        }
        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           let lat = gps[kCGImagePropertyGPSLatitude] as? Double, let lon = gps[kCGImagePropertyGPSLongitude] as? Double {
            let latitude = (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -lat : lat
            let longitude = (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -lon : lon
            if ArchiveGeo.isValid(latitude: latitude, longitude: longitude) {
                metadata.latitude = latitude
                metadata.longitude = longitude
            }
        }
    }

    /// "2026:10:07 10:15:30" + "+09:00". 오프셋이 없으면 현재 시간대로 해석한다(captureSource = exif로 구분).
    static func exifDate(_ text: String, offset: String?, fallbackTimeZone: TimeZone = .current) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.isLenient = false
        if let offset, let zone = timeZone(fromOffset: offset) {
            formatter.timeZone = zone
        } else {
            formatter.timeZone = fallbackTimeZone
        }
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: String(text.prefix(19)))
    }

    static func timeZone(fromOffset offset: String) -> TimeZone? {
        let trimmed = offset.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 5, let sign = trimmed.first, sign == "+" || sign == "-" else { return nil }
        let digits = trimmed.dropFirst().replacingOccurrences(of: ":", with: "")
        guard digits.count == 4, let hours = Int(digits.prefix(2)), let minutes = Int(digits.suffix(2)) else { return nil }
        return TimeZone(secondsFromGMT: (sign == "-" ? -1 : 1) * (hours * 3600 + minutes * 60))
    }

    // MARK: 영상

    static func applyVideo(_ url: URL, to metadata: inout ArchiveMetadata) async {
        let asset = AVURLAsset(url: url)
        if let duration = try? await asset.load(.duration), duration.isNumeric {
            metadata.duration = CMTimeGetSeconds(duration)
        }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let size = try? await track.load(.naturalSize), let transform = try? await track.load(.preferredTransform) {
            let rect = CGRect(origin: .zero, size: size).applying(transform)
            metadata.width = Int(abs(rect.width).rounded())
            metadata.height = Int(abs(rect.height).rounded())
        }
        if let item = try? await asset.load(.creationDate), let date = try? await item.load(.dateValue) {
            metadata.captureDate = date
            metadata.captureSource = .quickTime
        }
        if let items = try? await asset.load(.metadata) {
            for item in items where item.identifier?.rawValue.hasSuffix("location.ISO6709") == true || item.commonKey?.rawValue == "location" {
                if let text = try? await item.load(.stringValue), let point = parseISO6709(text) {
                    metadata.latitude = point.lat
                    metadata.longitude = point.lon
                }
            }
        }
    }

    /// "+37.5665+126.9780+010.000/" → (37.5665, 126.9780). 범위 밖·null island는 버린다.
    static func parseISO6709(_ text: String) -> (lat: Double, lon: Double)? {
        guard let regex = try? NSRegularExpression(pattern: #"^([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let latRange = Range(match.range(at: 1), in: text), let lonRange = Range(match.range(at: 2), in: text),
              let lat = Double(text[latRange]), let lon = Double(text[lonRange]),
              ArchiveGeo.isValid(latitude: lat, longitude: lon) else { return nil }
        return (lat, lon)
    }
}
