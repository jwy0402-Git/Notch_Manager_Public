import Foundation

// MARK: - Phase 5 · Provider 값 타입

/// Provider가 주고받는 값은 **Foundation 타입만** 사용한다.
///
/// # 왜 AppKit 타입을 쓰지 않는가
/// `Notch_ManagementCore`는 호스트 앱 없이 실행되는 테스트 타깃에 그대로 컴파일된다
/// (`HostFreeRuntimeTests` 참고). 여기에 `NSImage`/`NSScreen`/`NSPasteboard`가 등장하면
/// Core가 UI 프로세스를 전제하게 되고, 순수 Unit Test로 Provider를 대체할 수 없다.
///
/// 그래서 경계를 넘는 값은 전부 `String`/`Double`/`Date`/`URL`로 환원한다.
/// 실제 `NSImage` ↔ 파일 경로 변환은 Platform Layer(앱 타깃)의 어댑터 책임이다.

// MARK: - 캡처

/// 캡처 이미지 위에 사용자가 남긴 주석 한 개.
///
/// 좌표는 **정규화(0...1)** 값이다. 픽셀/포인트 좌표를 쓰면 Retina 배율과
/// 다중 디스플레이 오프셋에 따라 같은 주석이 다른 값을 갖게 되고,
/// 정렬 규칙(위→아래, 좌→우) 테스트가 해상도에 의존해버린다.
struct CaptureAnnotation: Equatable, Codable, Sendable {
    /// 사용자가 적은 지시문. 이 텍스트가 프롬프트의 지시로 승격된다.
    let text: String
    /// 이미지 좌상단 기준 정규화 X (0...1).
    let normalizedX: Double
    /// 이미지 좌상단 기준 정규화 Y (0...1).
    let normalizedY: Double

    init(text: String, normalizedX: Double, normalizedY: Double) {
        self.text = text
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
    }
}

/// 캡처된 이미지 한 장에 대한 참조.
///
/// 이미지 바이트가 아니라 **경로**를 넘긴다. 에이전트는 파일을 직접 읽을 수 있고,
/// MCP 응답에 수 MB짜리 base64를 실어 보내면 컨텍스트를 통째로 낭비한다.
struct CaptureReference: Equatable, Codable, Sendable {
    let id: String
    /// 디스크에 저장된 이미지 경로.
    let imagePath: URL
    /// 사용자 주석. 정렬은 소비 측(`AnnotationOrdering`)이 담당한다.
    let annotations: [CaptureAnnotation]
    /// 캡처 대상 앱의 번들 ID. 전체 화면 캡처 등 특정할 수 없으면 nil.
    let sourceBundleID: String?
    let capturedAt: Date

    init(
        id: String,
        imagePath: URL,
        annotations: [CaptureAnnotation] = [],
        sourceBundleID: String? = nil,
        capturedAt: Date
    ) {
        self.id = id
        self.imagePath = imagePath
        self.annotations = annotations
        self.sourceBundleID = sourceBundleID
        self.capturedAt = capturedAt
    }
}

// MARK: - 리포지터리

/// 현재 활성 작업의 리포지터리 컨텍스트.
///
/// 에이전트 관련 정보(세션 ID·모델·쿼터)는 여기 넣지 않는다. 그것은 리포지터리의
/// 사실이 아니라 실행 주체의 사실이고, 수명 주기가 다르다.
struct RepositoryContext: Equatable, Codable, Sendable {
    /// 리포지터리 루트 절대 경로.
    let repoPath: String
    /// 체크아웃된 브랜치. detached HEAD 등 판별 불가면 nil.
    let branch: String?
    /// worktree 식별자. 단일 체크아웃이면 nil.
    let worktreeID: String?
    /// worktree 절대 경로. 메인 체크아웃이면 `repoPath`와 같을 수 있다.
    let worktreePath: String?

    init(repoPath: String, branch: String? = nil, worktreeID: String? = nil, worktreePath: String? = nil) {
        self.repoPath = repoPath
        self.branch = branch
        self.worktreeID = worktreeID
        self.worktreePath = worktreePath
    }
}

// MARK: - 워크스페이스

/// 저장된 워크스페이스(스냅샷) 또는 현재 데스크톱 배치에 대한 요약 참조.
///
/// 앱 타깃의 `WorkspaceSnapshot`을 Core가 직접 참조하지 않기 위한 DTO다.
/// 스냅샷 스키마가 확장되어도 이 경계는 흔들리지 않는다.
struct WorkspaceReference: Equatable, Codable, Sendable {
    let id: String
    /// 사용자가 붙인 제목. 없으면 nil (표시 측에서 타임스탬프로 대체).
    let title: String?
    let capturedAt: Date
    /// 포함된 앱/창 항목 수.
    let itemCount: Int

    init(id: String, title: String? = nil, capturedAt: Date, itemCount: Int) {
        self.id = id
        self.title = title
        self.capturedAt = capturedAt
        self.itemCount = itemCount
    }
}

// MARK: - 디스플레이

/// 디스플레이 토폴로지 요약.
///
/// `DisplayMapper`/`DisplaySignature`의 판정 로직을 복제하지 않는다. 여기서는
/// 에이전트에게 읽기 전용으로 보여줄 최소 사실만 담고, 토폴로지 일치/불일치 판정은
/// 계속 기존 소유자(`DisplayPreparationEngine`)가 한다.
struct DisplayTopologySummary: Equatable, Codable, Sendable {

    struct Display: Equatable, Codable, Sendable {
        let identifier: String
        let widthPoints: Double
        let heightPoints: Double
        let scale: Double
        let isMain: Bool

        init(identifier: String, widthPoints: Double, heightPoints: Double, scale: Double, isMain: Bool) {
            self.identifier = identifier
            self.widthPoints = widthPoints
            self.heightPoints = heightPoints
            self.scale = scale
            self.isMain = isMain
        }
    }

    let displays: [Display]

    init(displays: [Display]) {
        self.displays = displays
    }

    static let empty = DisplayTopologySummary(displays: [])
}

// MARK: - 주석 정렬

/// 주석 → 지시문 변환 시의 정렬 규칙.
///
/// # 왜 별도 타입인가
/// "위→아래, 좌→우"는 Task 2(HandoffArtifact)와 Task 4(MCP read tool) 두 곳에서 쓰인다.
/// 두 번 구현하면 두 곳의 프롬프트가 미묘하게 달라지고, 사용자는 "왜 순서가 바뀌었나"를
/// 추적할 수 없다. 규칙을 한 지점에 고정한다.
enum AnnotationOrdering {

    /// 같은 줄로 볼 Y 허용 오차. 사람이 손으로 찍은 주석은 정확히 같은 Y를 갖지 않는다.
    /// 이 값이 없으면 시각적으로 나란한 두 주석이 미세한 차이로 뒤집힌다.
    static let rowTolerance: Double = 0.04

    /// 읽기 순서(위→아래, 좌→우)로 정렬한다. 동률은 입력 순서를 유지한다.
    ///
    /// # 왜 허용오차를 비교자에 직접 넣지 않는가
    /// `abs(a.y - b.y) > tolerance ? a.y < b.y : a.x < b.x` 형태의 비교자는
    /// **추이성이 깨진다.** y가 0.00 / 0.03 / 0.06인 세 주석에서 (A,B)와 (B,C)는
    /// 같은 행으로 보이지만 (A,C)는 다른 행으로 보인다. 이런 비교자를 `sorted(by:)`에
    /// 넘기면 결과가 입력 순서에 따라 달라지고, 그 차이는 재현하기 어려운 버그로 남는다.
    ///
    /// 그래서 두 단계로 나눈다.
    /// 1. Y로 안정 정렬 — 여기서는 순수 `<` 비교만 쓰므로 추이성이 보장된다.
    /// 2. 정렬된 순서를 훑어 행을 **클러스터링**한다. 행의 시작 Y에서 허용오차를
    ///    벗어나면 새 행을 시작한다.
    /// 3. 각 행 안에서만 X로 안정 정렬한다.
    static func sorted(_ annotations: [CaptureAnnotation]) -> [CaptureAnnotation] {
        guard annotations.count > 1 else { return annotations }

        // 1) Y 안정 정렬 (동률은 원래 순서 유지)
        let byRow = annotations.enumerated().sorted { lhs, rhs in
            lhs.element.normalizedY != rhs.element.normalizedY
                ? lhs.element.normalizedY < rhs.element.normalizedY
                : lhs.offset < rhs.offset
        }

        // 2) 행 클러스터링 + 3) 행 내 X 안정 정렬
        var result: [CaptureAnnotation] = []
        result.reserveCapacity(annotations.count)

        var row: [(offset: Int, element: CaptureAnnotation)] = []
        var rowStartY: Double = byRow[0].element.normalizedY

        func flushRow() {
            let ordered = row.sorted { lhs, rhs in
                lhs.element.normalizedX != rhs.element.normalizedX
                    ? lhs.element.normalizedX < rhs.element.normalizedX
                    : lhs.offset < rhs.offset
            }
            result.append(contentsOf: ordered.map(\.element))
            row.removeAll(keepingCapacity: true)
        }

        for item in byRow {
            if !row.isEmpty, item.element.normalizedY - rowStartY > rowTolerance {
                flushRow()
                rowStartY = item.element.normalizedY
            }
            row.append(item)
        }
        flushRow()

        return result
    }
}
