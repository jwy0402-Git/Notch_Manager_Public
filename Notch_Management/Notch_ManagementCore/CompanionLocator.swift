import Foundation

/// Dust companion 디렉터리 위치를 결정하는 순수 정책.
///
/// # Release 경로 위생
/// Release 빌드는 **앱 번들 리소스만** 허용한다.
/// 개발 소스 트리 경로는 `DustCompanionController.developmentRepoRoot`에서
/// `#if DEBUG`로 격리되므로, Release 바이너리에는 `#filePath` 문자열조차 포함되지 않는다.
///
/// 이 타입은 파일시스템에 직접 접근하지 않는다. 존재 확인을 `markerExists` 클로저로
/// 주입받으므로 실제 디스크 없이 전체 우선순위 정책을 검증할 수 있다.
enum CompanionLocator {

    /// 컴패니언 디렉터리로 인정하기 위해 반드시 존재해야 하는 마커 파일.
    /// 임의 디렉터리를 컴패니언으로 오인해 실행하는 것을 막는다.
    static let markerFileName = "package.json"

    private static let vendorDirectoryName  = "Dust_Desktop_Pet"
    private static let packageDirectoryName = "dust-desktop-pet"

    /// 주어진 루트 아래의 컴패니언 디렉터리 경로를 만든다.
    static func companionPath(under root: URL) -> URL {
        root
            .appendingPathComponent(vendorDirectoryName,  isDirectory: true)
            .appendingPathComponent(packageDirectoryName, isDirectory: true)
    }

    /// 탐색할 후보 경로를 우선순위 순으로 반환한다. 앞쪽이 우선.
    ///
    /// 번들이 항상 개발 경로보다 앞선다 — Release에서 개발 경로가 존재하더라도
    /// 번들 리소스가 있으면 번들을 쓴다. `developmentRoot`가 `nil`인 Release에서는
    /// 후보가 번들 하나뿐이므로 "검증된 명시 경로 외 허용 없음"이 성립한다.
    static func candidates(bundleResourceURL: URL?, developmentRoot: URL?) -> [URL] {
        var result: [URL] = []
        if let bundleResourceURL { result.append(companionPath(under: bundleResourceURL)) }
        if let developmentRoot   { result.append(companionPath(under: developmentRoot)) }
        return result
    }

    /// 마커 파일이 존재하는 첫 후보를 반환한다. 없으면 `nil`.
    static func resolve(
        bundleResourceURL: URL?,
        developmentRoot: URL?,
        markerExists: (URL) -> Bool
    ) -> URL? {
        candidates(bundleResourceURL: bundleResourceURL, developmentRoot: developmentRoot)
            .first { markerExists($0.appendingPathComponent(markerFileName)) }
    }
}
