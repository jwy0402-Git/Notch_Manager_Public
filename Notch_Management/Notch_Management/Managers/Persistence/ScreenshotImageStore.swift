import AppKit
import Foundation

/// 스크린샷 이미지 파일의 영속화 경계.
///
/// # 왜 별도 타입인가
/// 이전에는 `AnnotationEditorView`(뷰)가 직접 `NSBitmapImageRep` 인코딩과
/// `Data.write(to:)`를 수행했다. 뷰가 파일시스템을 직접 만지면
/// 원자성 규약을 강제할 지점이 없고, 인코딩 로직도 스토어와 중복된다.
/// 모든 이미지 저장을 이 타입으로 모아 `FileStore`의 원자적 쓰기를 강제한다.
struct ScreenshotImageStore {

    /// 저장 형식. 확장자에서 유도한다.
    enum Format: Equatable {
        case png
        case jpeg(quality: Double)

        static func inferred(from url: URL, jpegQuality: Double = 0.92) -> Format {
            switch url.pathExtension.lowercased() {
            case "jpg", "jpeg": return .jpeg(quality: jpegQuality)
            default:            return .png
            }
        }
    }

    enum StoreError: Error, Equatable {
        /// `NSImage`에서 `CGImage`를 얻지 못했다.
        case cgImageUnavailable
        /// 비트맵을 해당 형식으로 인코딩하지 못했다.
        case encodingFailed(Format)
    }

    private let fileStore: FileStore

    init(fileStore: FileStore = FileStore()) {
        self.fileStore = fileStore
    }

    /// 이미지를 지정 형식으로 인코딩한다. 파일시스템에 접근하지 않으므로 단독 테스트가 가능하다.
    func encode(_ image: NSImage, as format: Format) throws -> Data {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw StoreError.cgImageUnavailable
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        let data: Data?
        switch format {
        case .png:
            data = rep.representation(using: .png, properties: [:])
        case .jpeg(let quality):
            data = rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
        }
        guard let data else { throw StoreError.encodingFailed(format) }
        return data
    }

    /// 이미지를 **원자적으로** 저장한다. 도중에 실패해도 부분 기록 파일이 남지 않는다.
    func save(_ image: NSImage, to url: URL, format: Format? = nil) throws {
        let resolved = format ?? Format.inferred(from: url)
        try fileStore.write(try encode(image, as: resolved), to: url)
    }

    /// 이미 인코딩된 데이터를 원자적으로 저장한다.
    func save(data: Data, to url: URL) throws {
        try fileStore.write(data, to: url)
    }
}
