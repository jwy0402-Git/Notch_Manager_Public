import Foundation
import Testing

// MARK: - Phase 5 · Agent Interop 아키텍처 가드

/// "Agent Interop 계층은 OS API를 직접 부르지 않는다"는 규약을 **소스 트리를 훑어** 강제한다.
///
/// # 왜 소스를 읽는가
/// 기존 `RuntimeModeOwnershipTests`와 같은 이유다. 규칙을 함수 테스트로 검증할 수는 없다.
/// PromptTemplate이 `{clipboard}`를 렌더링할 때 `ClipboardProvider`를 쓰는지
/// `NSPasteboard.general`을 몰래 부르는지는 **반환값이 똑같아서** 구별되지 않는다.
/// 그런데 후자가 되는 순간 다음이 전부 무너진다.
///
/// - 순수 Unit Test가 실제 클립보드를 오염시킨다.
/// - Public/Personal Edition 분기가 호출 지점마다 흩어진다.
/// - 호스트 프리 테스트 타깃에서 권한 대화상자를 만난다.
///
/// # 세 층의 검사
/// 1. **금지 API** — `NSPasteboard`·`AXUIElement` 같은 호출이 본문에 등장하는지.
/// 2. **금지 import** — `AppKit`·`ApplicationServices` 같은 프레임워크를 들이는지.
///    API 이름 검사만으로는 부족하다. 프레임워크를 import한 순간 그 안의 **모든** 심볼이
///    사정거리에 들어오고, 금지 목록에 이름을 적지 않은 API는 그냥 통과한다.
///    게다가 `import AppKit`은 이 계층을 UI 프로세스에 묶어 호스트 프리 실행을 깨뜨린다.
/// 3. **import 허용목록** — 위 둘은 "알고 있는 위험"만 막는다. 허용목록은 **모르는 위험**을 막는다.
///    새 프레임워크를 들이면 금지 목록에 없어도 걸린다.
///
/// 어댑터가 필요해지면 `allowedOwners`에 **명시적으로** 파일을 추가해야 한다.
/// 그 편집 자체가 "여기서 OS를 만진다"는 의도적 선언이 된다.
///
/// 소스 트리를 찾지 못하면(배포된 번들만 실행하는 환경) 조용히 통과한다.
@Suite("아키텍처 가드 — Agent Interop은 Provider만 통과한다")
struct AgentInteropArchitectureGuardTests {

    /// 이 파일 위치에서 프로젝트 루트(Notch_Management/)를 유도한다.
    /// `.../Notch_ManagementCoreTests/AgentInterop/x.swift` → 두 단계 위.
    private static let projectRoot: URL? = {
        let thisFile = URL(fileURLWithPath: #filePath)
        let root = thisFile
            .deletingLastPathComponent()   // AgentInterop/
            .deletingLastPathComponent()   // Notch_ManagementCoreTests/
            .deletingLastPathComponent()   // Notch_Management/
        return FileManager.default.fileExists(
            atPath: root.appendingPathComponent("Notch_ManagementCore").path
        ) ? root : nil
    }()

    /// 가드 대상 디렉터리.
    private static let guardedDirectory = "Notch_ManagementCore/AgentInterop"

    // MARK: 금지 목록

    /// 금지 API 토큰 → 예외적으로 허용되는 파일 이름.
    ///
    /// 빈 집합은 "이 계층 어디에도 등장해선 안 된다"는 뜻이다.
    /// Task 5(CaptureService)·Task 7(AgentCLI)에서 어댑터를 추가할 때
    /// 해당 파일명을 여기에 등록하게 된다.
    private static let allowedOwners: [String: Set<String>] = [
        // 클립보드 — ClipboardProvider 경유
        "NSPasteboard": [],
        // 선택/창 접근 — SelectionProvider 경유
        "AXUIElement": [],
        "AXIsProcessTrusted": [],
        // 화면 캡처 — Task 5의 CaptureService 경유
        "SCShareableContent": [],
        "SCStream": [],
        "SCContentFilter": [],
        "CGWindowListCopyWindowInfo": [],
        // 디스플레이 — WorkspaceProvider.displayTopology 경유
        "NSScreen": [],
        "CGDisplay": [],
        // 앱 실행/활성화 — Platform Layer 책임
        "NSWorkspace": [],
        "NSRunningApplication": [],
        // 외부 프로세스 — Task 7의 주입된 실행기 경유
        "Process(": [],
        // 현재 시각 — 결정론 확보를 위해 SystemDateProvider만 허용
        "Date()": ["SystemDateProvider.swift"]
    ]

    /// 이 계층에 들여선 안 되는 프레임워크.
    ///
    /// # 왜 ApplicationServices가 위험한가
    /// Accessibility(`AXUIElement`)와 Quartz Event Services가 이 우산 아래 있다.
    /// `import AppKit`만 막으면 `import ApplicationServices`로 같은 API에 도달한다.
    /// 실제로 이 프로젝트의 `AccessibilityWindowResolver`가 그 경로를 쓴다 —
    /// 앱 타깃에서는 정당하지만 Core에서는 아니다.
    private static let forbiddenImports: Set<String> = [
        "AppKit",           // UI 프로세스 전제 — 호스트 프리 실행이 깨진다
        "Cocoa",            // AppKit + Foundation 우산
        "SwiftUI",          // Core는 뷰를 모른다
        "ApplicationServices",  // Accessibility·Quartz Event Services 우산
        "CoreGraphics",     // 디스플레이/창 목록 조회 경로
        "Quartz",
        "QuartzCore",
        "ScreenCaptureKit", // 캡처는 Task 5의 어댑터 책임
        "AVFoundation",     // 카메라·마이크
        "Speech",
        "Vision",
        "CoreImage",
        "IOKit",
        "Carbon",           // 구형 핫키 API
        "UIKit",
        "WebKit",
        "UserNotifications",
        "ServiceManagement",
        "CoreServices",
        "XCTest"            // 프로덕션 코드에 테스트 프레임워크가 들어오면 배포가 깨진다
    ]

    /// 허용되는 import. 이 목록 밖의 무엇도 들어올 수 없다.
    ///
    /// `Darwin`/`Dispatch`를 허용하는 이유: 순수 값 계산과 동기화 프리미티브는
    /// UI 프로세스도 권한도 요구하지 않는다. `os`는 로깅용이다.
    private static let allowedImports: Set<String> = [
        "Foundation", "Darwin", "Dispatch", "os"
    ]

    /// Prompt 계층 파일에 등장해선 안 되는 토큰.
    ///
    /// # 왜 capability 판정을 금지하는가
    /// Edition 분기는 `EditionCapabilities.gated`에서 **끝나야** 한다.
    /// Prompt 계층이 다시 `supports(...)`를 물으면 판정이 두 곳에 생기고,
    /// 두 곳이 어긋나는 순간 어느 쪽이 진실인지 알 수 없다. 게이팅된 Provider가
    /// `editionRestricted`를 던지는 것으로 정책은 이미 전달돼 있다.
    ///
    /// # 왜 Provider 타입 이름도 금지하는가
    /// Prompt 계층은 `AgentContext` 하나만 받는다. 개별 Provider 타입을 알기 시작하면
    /// 토큰이 늘 때마다 생성자 시그니처가 바뀌고, 모든 호출 지점이 깨진다.
    private static let forbiddenInPromptLayer: [String] = [
        // capability 판정
        "EditionCapabilities", "EditionCapability", ".supports(", "PERSONAL_EDITION",
        // 개별 Provider 주입
        "ClipboardProvider", "SelectionProvider", "ScreenshotProvider",
        "RepositoryProvider", "WorkspaceProvider", "DateProvider", "ContextProviders"
    ]

    // MARK: 소스 수집

    /// 가드 대상 Swift 파일 목록.
    private static func guardedSources() -> [(name: String, text: String)] {
        guard let root = projectRoot else { return [] }
        let base = root.appendingPathComponent(guardedDirectory, isDirectory: true)
        guard let walker = FileManager.default.enumerator(
            at: base, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var results: [(String, String)] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            results.append((url.lastPathComponent, text))
        }
        return results
    }

    /// Prompt 계층 파일. 이름에 `Prompt`가 들어간 파일이 그 계층이다.
    private static func promptLayerSources() -> [(name: String, text: String)] {
        guardedSources().filter { $0.name.contains("Prompt") }
    }

    /// 주석과 문자열 리터럴을 제거한 코드 본문.
    ///
    /// # 왜 필요한가
    /// 이 계층의 파일은 "`NSPasteboard`를 직접 부르지 않는다"는 설명을 주석에 담고 있다.
    /// 주석을 지우지 않으면 문서화가 가드 위반으로 잡히고, 결국 개발자는 설명을 지우게 된다.
    /// 규칙을 지키는 이유를 적을 수 없는 가드는 오래 살지 못한다.
    private static func strippingCommentsAndStrings(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.count)

        var inLineComment = false
        var blockDepth = 0
        var inString = false
        var escaped = false

        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            let pair: String? = next < text.endIndex ? String([character, text[next]]) : nil

            if inLineComment {
                if character == "\n" { inLineComment = false; output.append(character) }
                index = next
                continue
            }
            if blockDepth > 0 {
                if pair == "*/" { blockDepth -= 1; index = text.index(after: next); continue }
                if pair == "/*" { blockDepth += 1; index = text.index(after: next); continue }
                index = next
                continue
            }
            if inString {
                if escaped { escaped = false; index = next; continue }
                if character == "\\" { escaped = true; index = next; continue }
                if character == "\"" { inString = false }
                index = next
                continue
            }
            if pair == "//" { inLineComment = true; index = text.index(after: next); continue }
            if pair == "/*" { blockDepth = 1; index = text.index(after: next); continue }
            if character == "\"" { inString = true; index = next; continue }

            output.append(character)
            index = next
        }
        return output
    }

    /// 코드 본문에서 import된 모듈 이름을 뽑는다. `import os.log` → `os`.
    ///
    /// 서브모듈까지 구별하지 않는 이유: 우산 프레임워크의 서브모듈을 들이는 것도
    /// 우산 전체를 들이는 것과 같은 결과를 낳는다.
    private static func importedModules(in strippedText: String) -> Set<String> {
        var modules: Set<String> = []
        for rawLine in strippedText.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("import ") else { continue }
            let remainder = line.dropFirst("import ".count).trimmingCharacters(in: .whitespaces)
            // `import class Foundation.NSNumber` 같은 선택적 종류 지정을 건너뛴다.
            let kinds: Set<String> = ["class", "struct", "enum", "protocol", "typealias", "func", "var", "let"]
            var components = remainder.split(separator: " ").map(String.init)
            if let first = components.first, kinds.contains(first) { components.removeFirst() }
            guard let path = components.first else { continue }
            guard let module = path.split(separator: ".").first else { continue }
            modules.insert(String(module))
        }
        return modules
    }

    // MARK: 가드가 살아 있는지

    @Test("가드 대상 디렉터리를 찾을 수 있어야 의미를 갖는다")
    func guardedDirectoryIsReachable() throws {
        try #require(Self.projectRoot != nil, "소스 트리 없음 — 가드가 무력화된 환경")
        let sources = Self.guardedSources()
        #expect(!sources.isEmpty, "AgentInterop/ 에 Swift 파일이 없다 — 계층이 사라졌다")
    }

    @Test("주석/문자열 제거기가 실제로 동작한다")
    func stripperWorks() {
        let sample = """
        // NSPasteboard 를 쓰지 않는다
        let a = "NSPasteboard"
        /* NSScreen 도 금지 */
        let b = 1
        """
        let stripped = Self.strippingCommentsAndStrings(sample)
        #expect(!stripped.contains("NSPasteboard"))
        #expect(!stripped.contains("NSScreen"))
        #expect(stripped.contains("let b = 1"))
    }

    @Test("import 추출기가 실제로 동작한다")
    func importExtractorWorks() {
        let sample = """
        import Foundation
        import os.log
        import class Foundation.NSNumber
          import AppKit
        let text = "import SwiftUI"
        """
        let modules = Self.importedModules(in: Self.strippingCommentsAndStrings(sample))
        #expect(modules == ["Foundation", "os", "AppKit"],
                "추출 결과가 예상과 다르다: \(modules.sorted())")
    }

    @Test("금지 목록과 허용 목록이 겹치지 않는다")
    func listsDoNotContradict() {
        let overlap = Self.forbiddenImports.intersection(Self.allowedImports)
        #expect(overlap.isEmpty, "같은 모듈이 금지이자 허용이다: \(overlap.sorted())")
        #expect(!Self.forbiddenImports.isEmpty)
        #expect(Self.allowedImports.contains("Foundation"), "Foundation을 막으면 계층이 컴파일되지 않는다")
    }

    // MARK: 금지 API

    @Test("금지된 OS API가 AgentInterop 코드 본문에 등장하지 않는다", arguments: [
        "NSPasteboard", "AXUIElement", "AXIsProcessTrusted",
        "SCShareableContent", "SCStream", "SCContentFilter",
        "CGWindowListCopyWindowInfo", "NSScreen", "CGDisplay",
        "NSWorkspace", "NSRunningApplication", "Process(", "Date()"
    ])
    func forbiddenTokenIsAbsent(token: String) throws {
        try #require(Self.projectRoot != nil)
        let allowed = Self.allowedOwners[token] ?? []

        let offenders = Self.guardedSources()
            .filter { !allowed.contains($0.name) }
            .filter { Self.strippingCommentsAndStrings($0.text).contains(token) }
            .map(\.name)

        #expect(offenders.isEmpty, """
            '\(token)' 을(를) 직접 사용하는 파일: \(offenders)
            Provider 경유로 바꾸거나, 의도적 어댑터라면 allowedOwners에 등록하라.
            """)
    }

    @Test("검사 대상 API 목록이 allowedOwners와 일치한다")
    func apiListMatchesAllowedOwners() {
        // `arguments:`에 적은 목록과 예외 표가 갈라지면, 예외만 등록하고 검사는 안 되는
        // 토큰이 생긴다. 두 목록이 같은 집합인지 확인한다.
        let checked: Set<String> = [
            "NSPasteboard", "AXUIElement", "AXIsProcessTrusted",
            "SCShareableContent", "SCStream", "SCContentFilter",
            "CGWindowListCopyWindowInfo", "NSScreen", "CGDisplay",
            "NSWorkspace", "NSRunningApplication", "Process(", "Date()"
        ]
        #expect(checked == Set(Self.allowedOwners.keys),
                "검사 목록과 예외 표가 어긋난다: \(checked.symmetricDifference(Set(Self.allowedOwners.keys)).sorted())")
    }

    @Test("가드가 실제로 동작한다 — 허용된 소유자에는 토큰이 존재한다")
    func allowedOwnerActuallyUsesToken() throws {
        try #require(Self.projectRoot != nil)
        let sources = Self.guardedSources()

        for (token, owners) in Self.allowedOwners where !owners.isEmpty {
            for owner in owners {
                guard let file = sources.first(where: { $0.name == owner }) else {
                    Issue.record("허용 소유자 \(owner) 가 사라졌다 — allowedOwners를 정리하라")
                    continue
                }
                #expect(Self.strippingCommentsAndStrings(file.text).contains(token),
                        "\(owner) 는 더 이상 '\(token)' 을 쓰지 않는다 — 예외를 제거하라")
            }
        }
    }

    // MARK: 금지 import

    @Test("금지된 프레임워크를 import하지 않는다", arguments: [
        "AppKit", "Cocoa", "SwiftUI", "ApplicationServices", "CoreGraphics",
        "Quartz", "QuartzCore", "ScreenCaptureKit", "AVFoundation", "Speech",
        "Vision", "CoreImage", "IOKit", "Carbon", "UIKit", "WebKit",
        "UserNotifications", "ServiceManagement", "CoreServices", "XCTest"
    ])
    func forbiddenImportIsAbsent(module: String) throws {
        try #require(Self.projectRoot != nil)
        try #require(Self.forbiddenImports.contains(module), "\(module) 이 금지 목록에 없다")

        let offenders = Self.guardedSources()
            .filter { Self.importedModules(in: Self.strippingCommentsAndStrings($0.text)).contains(module) }
            .map(\.name)

        #expect(offenders.isEmpty, """
            '\(module)' 을 import하는 파일: \(offenders)
            이 프레임워크를 들이면 Core가 UI 프로세스/권한을 전제하게 된다.
            어댑터가 필요하면 앱 타깃(Platform Layer)에 두고 Provider로 주입하라.
            """)
    }

    @Test("허용 목록 밖의 모듈은 import되지 않는다 — 모르는 위험까지 막는다")
    func onlyAllowedModulesAreImported() throws {
        try #require(Self.projectRoot != nil)

        var violations: [String: Set<String>] = [:]
        for source in Self.guardedSources() {
            let modules = Self.importedModules(in: Self.strippingCommentsAndStrings(source.text))
            let unexpected = modules.subtracting(Self.allowedImports)
            if !unexpected.isEmpty { violations[source.name] = unexpected }
        }

        #expect(violations.isEmpty, """
            허용되지 않은 import: \(violations.mapValues { $0.sorted() })
            Core가 알아야 하는 것은 Foundation뿐이다. 새 의존을 들이려면
            allowedImports에 근거와 함께 등록하라.
            """)
    }

    @Test("모든 파일이 Foundation을 import한다 — 계층이 실제로 컴파일되는 형태다")
    func everyFileImportsFoundation() throws {
        try #require(Self.projectRoot != nil)
        let offenders = Self.guardedSources()
            .filter { !Self.importedModules(in: Self.strippingCommentsAndStrings($0.text)).contains("Foundation") }
            .map(\.name)
        #expect(offenders.isEmpty, "Foundation import가 없는 파일: \(offenders)")
    }

    // MARK: Prompt 계층 순수성

    @Test("Prompt 계층이 존재한다 — 가드가 헛돌지 않는다")
    func promptLayerExists() throws {
        try #require(Self.projectRoot != nil)
        let sources = Self.promptLayerSources()
        #expect(sources.count >= 4, "Prompt 계층 파일이 \(sources.count)개뿐이다: \(sources.map(\.name))")
        let combined = sources.map(\.text).joined(separator: "\n")
        for required in ["struct PromptTemplate", "enum PromptTemplateParser",
                         "struct PromptTemplateRenderer", "struct PromptTokenRegistry"] {
            #expect(combined.contains(required), "누락: \(required)")
        }
    }

    @Test("Prompt 계층은 capability를 판단하지 않고 Provider를 개별로 알지 않는다", arguments: [
        "EditionCapabilities", "EditionCapability", ".supports(", "PERSONAL_EDITION",
        "ClipboardProvider", "SelectionProvider", "ScreenshotProvider",
        "RepositoryProvider", "WorkspaceProvider", "DateProvider", "ContextProviders"
    ])
    func promptLayerStaysPure(token: String) throws {
        try #require(Self.projectRoot != nil)
        try #require(Self.forbiddenInPromptLayer.contains(token))

        let offenders = Self.promptLayerSources()
            .filter { Self.strippingCommentsAndStrings($0.text).contains(token) }
            .map(\.name)

        #expect(offenders.isEmpty, """
            Prompt 계층에서 '\(token)' 을 사용하는 파일: \(offenders)
            Edition 분기는 Provider Layer(EditionCapabilities.gated)에서 끝난다.
            Prompt 계층은 AgentContext 하나만 받고, 던져진 오류로만 정책을 적용한다.
            """)
    }

    // MARK: 계층 완결성

    @Test("Provider 6종이 모두 정의돼 있다")
    func allSixProvidersExist() throws {
        try #require(Self.projectRoot != nil)
        let combined = Self.guardedSources().map(\.text).joined(separator: "\n")
        let required = [
            "protocol ClipboardProvider",
            "protocol SelectionProvider",
            "protocol ScreenshotProvider",
            "protocol DateProvider",
            "protocol RepositoryProvider",
            "protocol WorkspaceProvider"
        ]
        let missing = required.filter { !combined.contains($0) }
        #expect(missing.isEmpty, "누락된 Provider 정의: \(missing)")
    }

    @Test("모든 Provider에 Null Object 구현이 있다")
    func everyProviderHasNullObject() throws {
        try #require(Self.projectRoot != nil)
        let combined = Self.guardedSources().map(\.text).joined(separator: "\n")
        let required = [
            "UnavailableClipboardProvider",
            "UnavailableSelectionProvider",
            "UnavailableScreenshotProvider",
            "UnavailableRepositoryProvider",
            "UnavailableWorkspaceProvider"
        ]
        let missing = required.filter { !combined.contains($0) }
        #expect(missing.isEmpty, """
            Null Object가 없는 Provider: \(missing)
            없으면 호출 지점이 옵셔널 분기로 오염된다.
            """)
    }

    @Test("AgentContext가 유일한 주입 단위로 존재한다")
    func agentContextExists() throws {
        try #require(Self.projectRoot != nil)
        let combined = Self.guardedSources().map(\.text).joined(separator: "\n")
        #expect(combined.contains("struct AgentContext"))
        // 게이팅이 생성 시점에 적용되는지 — 이 호출이 사라지면 Public 빌드에서
        // 닫혀야 할 Provider가 그대로 새어 나간다.
        #expect(combined.contains("capabilities.gated(providers)"),
                "AgentContext가 생성 시점에 게이팅하지 않는다")
    }
}
