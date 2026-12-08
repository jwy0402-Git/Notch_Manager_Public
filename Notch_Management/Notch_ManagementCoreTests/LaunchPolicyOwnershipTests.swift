import Foundation
import Testing

// MARK: - Phase 2-A · LaunchPolicy 단일 소유자

/// "런타임 모드 판정은 LaunchPolicy만 한다"는 규약을 **소스 트리를 직접 훑어** 강제한다.
///
/// # 왜 소스를 읽는가
/// 규칙 자체는 함수 테스트로 검증할 수 있지만, 어떤 매니저가 몰래
/// `ProcessInfo.processInfo.environment["XCTest..."]`를 다시 읽는 것은 함수 테스트로
/// 잡히지 않는다. 판정이 두 곳으로 갈라지는 순간 "테스트에서는 왜 다르게 도는가"를
/// 추적할 지점이 늘어난다. 그 회귀를 컴파일된 코드가 아니라 텍스트 수준에서 막는다.
///
/// 소스 트리를 찾지 못하면(배포된 번들만 실행하는 환경) 조용히 통과한다.
@Suite("아키텍처 가드 — 런타임 판정 단일 소유자")
struct RuntimeModeOwnershipTests {

    /// 이 파일 위치에서 프로젝트 루트(Notch_Management/)를 유도한다.
    private static let projectRoot: URL? = {
        let thisFile = URL(fileURLWithPath: #filePath)          // .../Notch_ManagementCoreTests/x.swift
        let root = thisFile.deletingLastPathComponent().deletingLastPathComponent()
        return FileManager.default.fileExists(atPath: root.appendingPathComponent("Notch_ManagementCore").path)
            ? root : nil
    }()

    /// 판정 근거를 소유하는 유일한 파일.
    private static let ownerFileName = "LaunchPolicy.swift"

    /// 프로덕션 소스 디렉터리.
    private static let sourceDirectories = ["Notch_Management", "Notch_ManagementCore"]

    /// 어떤 프로덕션 파일에도 있어서는 안 되는 판정 토큰.
    private static let ownedTokens = [
        "XCTestConfigurationFilePath",
        "XCTestBundlePath",
        "XCTestSessionIdentifier",
        "XCInjectBundleInto",
        "NOTCH_UI_TESTING",
        "DUST_COMPANION_DISABLED",
        "NSClassFromString(\"XCTestCase\")"
    ]

    /// 프로덕션 Swift 파일 목록. (파일명, 내용)
    private static func productionSources() -> [(name: String, path: String, text: String)] {
        guard let root = projectRoot else { return [] }
        var results: [(String, String, String)] = []
        for directory in sourceDirectories {
            let base = root.appendingPathComponent(directory, isDirectory: true)
            guard let walker = FileManager.default.enumerator(
                at: base, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in walker where url.pathExtension == "swift" {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                results.append((url.lastPathComponent, url.path, text))
            }
        }
        return results
    }

    @Test("소스 트리를 찾을 수 있어야 이 가드가 의미를 갖는다")
    func sourceTreeIsReachable() throws {
        try #require(Self.projectRoot != nil, "소스 트리 없음 — 가드가 무력화된 환경")
        #expect(!Self.productionSources().isEmpty)
    }

    @Test("판정 토큰은 LaunchPolicy.swift 밖에 등장하지 않는다", arguments: [
        "XCTestConfigurationFilePath",
        "XCTestBundlePath",
        "XCTestSessionIdentifier",
        "XCInjectBundleInto",
        "NOTCH_UI_TESTING",
        "DUST_COMPANION_DISABLED",
        "NSClassFromString(\"XCTestCase\")"
    ])
    func tokenAppearsOnlyInOwner(token: String) throws {
        try #require(Self.projectRoot != nil)
        let offenders = Self.productionSources()
            .filter { $0.name != Self.ownerFileName && $0.text.contains(token) }
            .map(\.name)
        #expect(offenders.isEmpty,
                "\(token) 을(를) LaunchPolicy 밖에서 읽는 파일: \(offenders)")
    }

    @Test("가드가 실제로 동작한다 — 소유자 파일에는 모든 토큰이 있다")
    func ownerFileActuallyOwnsTokens() throws {
        try #require(Self.projectRoot != nil)
        guard let owner = Self.productionSources().first(where: { $0.name == Self.ownerFileName }) else {
            Issue.record("LaunchPolicy.swift를 찾지 못했다 — 가드 대상이 사라졌다")
            return
        }
        let missing = Self.ownedTokens.filter { !owner.text.contains($0) }
        #expect(missing.isEmpty, "소유자가 더 이상 다루지 않는 토큰: \(missing)")
    }
}

// MARK: - Phase 2-A · 컴패니언 spawn 판정

@Suite("LaunchPolicy — 컴패니언 spawn 환경 오버라이드")
struct CompanionLaunchPolicyTests {

    @Test("app 모드 + 환경 변수 없음 → 허용")
    func appModeAllows() {
        #expect(LaunchPolicy.allowsCompanionProcess(.app, environment: [:]))
    }

    @Test("DUST_COMPANION_DISABLED=1이면 app 모드에서도 거부")
    func environmentOverrideBlocks() {
        #expect(!LaunchPolicy.allowsCompanionProcess(
            .app, environment: [LaunchPolicy.disableCompanionEnvironmentKey: "1"]))
    }

    @Test("1 이외의 값은 비활성으로 보지 않는다 — 오탈자로 컴패니언이 죽지 않게")
    func onlyExactlyOneDisables() {
        for value in ["0", "", "true", "yes", "2"] {
            #expect(LaunchPolicy.allowsCompanionProcess(
                .app, environment: [LaunchPolicy.disableCompanionEnvironmentKey: value]),
                    "값 '\(value)'은 비활성 조건이 아니다")
        }
    }

    @Test("테스트 모드는 환경 변수와 무관하게 거부", arguments: [RuntimeMode.unitTest, .uiTest])
    func testModesAlwaysBlocked(mode: RuntimeMode) {
        #expect(!LaunchPolicy.allowsCompanionProcess(mode, environment: [:]))
        #expect(!LaunchPolicy.allowsCompanionProcess(
            mode, environment: [LaunchPolicy.disableCompanionEnvironmentKey: "0"]))
    }
}
