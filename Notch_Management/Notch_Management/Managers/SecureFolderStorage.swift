import Foundation

// Phase C1 — Security-Scoped Bookmark 공통 유틸.
// CameraManager / FileTrayStore / ScreenshotStore에 3중복돼 있던
// "북마크 복원 → 실패 시 기본 경로" 패턴과 applicationSupportDirectory
// force unwrap을 한 곳으로 통합한다.

enum SecureFolderStorage {

    /// QA 번들 전용 데이터 루트 환경 변수 — 비샌드박스라 QA 앱도 실제 앱과 같은 Application Support를 쓰므로,
    /// GUI QA가 사용자 텍스트·스크린샷·파일 목록을 화면에 띄우거나 바꾸지 않게 격리한다.
    static let qaDataRootEnvironmentKey = "NOTCH_QA_DATA_ROOT"

    /// 안전한 Application Support 하위 경로. force unwrap 없이 홈 디렉토리로 폴백.
    /// `NOTCH_QA_DATA_ROOT`는 Bundle ID가 `.qa`로 끝날 때만 따른다 — 실제 앱은 무시한다.
    static func applicationSupportURL(
        appending path: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> URL {
        if bundleIdentifier?.hasSuffix(".qa") == true,
           let root = environment[qaDataRootEnvironmentKey], !root.isEmpty {
            return URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(path, isDirectory: true)
        }
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent(path, isDirectory: true)
    }

    /// UserDefaults에 저장된 security-scoped bookmark를 복원한다.
    /// 복원 실패(미저장/stale/권한 거부) 시 fallback 반환.
    static func resolveOrFallback(key: String, fallback: URL) -> URL {
        guard let bm = UserDefaults.standard.data(forKey: key) else { return fallback }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bm,
                                 options: .withSecurityScope,
                                 relativeTo: nil,
                                 bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else {
            return fallback
        }
        return url
    }

    /// 사용자가 선택한 폴더를 security-scoped bookmark로 저장한다.
    static func saveBookmark(for url: URL, key: String) throws {
        let bm = try url.bookmarkData(options: .withSecurityScope,
                                      includingResourceValuesForKeys: nil,
                                      relativeTo: nil)
        UserDefaults.standard.set(bm, forKey: key)
    }
}
