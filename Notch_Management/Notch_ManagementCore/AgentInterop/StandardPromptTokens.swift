import Foundation

// MARK: - Task 1 · 표준 토큰 집합

/// 이 계층이 기본으로 제공하는 토큰들.
///
/// # 설계 원칙
/// 1. **Provider가 돌려준 값만 쓴다.** 값이 없으면 만들어내지 않는다.
/// 2. **capability를 묻지 않는다.** 닫힌 Provider는 오류를 던지고, 그 오류가 정책의 입력이 된다.
/// 3. **여러 토큰이 한 Provider 호출을 공유한다.** `{branch}`·`{repo}`·`{worktree}`는
///    `RepositoryProvider.current()` 하나에서 나온다. 중복 조회는 `PromptResolutionScope`가 막는다.
/// 4. **표준 토큰은 모두 휘발성이다**(`supportsCaching == false`). 전부 "지금의 무엇"을
///    가리키기 때문이다. `{capture.path}`조차 *가장 최근* 캡처를 뜻하므로, 새 캡처가
///    생기는 순간 낡는다. 고정된 캡처에 묶인 토큰은 캐시 가능해지는데, 그것은
///    표준 레지스트리가 아니라 `HandoffArtifact`가 얹는 오버레이의 성질이다.
extension PromptTokenRegistry {

    /// 프로덕션 기본 레지스트리. 사용자의 현재 시간대를 쓴다.
    static let standard = makeStandard()

    /// 시각 표기를 지정해 표준 레지스트리를 만든다.
    ///
    /// 테스트는 `.utc`를 넘겨 실행 기계의 시간대와 무관한 결과를 얻는다.
    static func makeStandard(dateStyle: PromptDateStyle = .localTime) -> PromptTokenRegistry {
        PromptTokenRegistry(
            clipboardTokens() + selectionTokens() + dateTokens(dateStyle)
                + repositoryTokens() + captureTokens() + workspaceTokens()
        )
    }

    // MARK: 클립보드 · 선택

    private static func clipboardTokens() -> [PromptToken] {
        [
            PromptToken(
                name: "clipboard",
                source: .clipboard,
                summary: "클립보드의 평문 텍스트"
            ) { scope in
                PromptTokenValue.nonBlank(try await scope.clipboardText())
            }
        ]
    }

    private static func selectionTokens() -> [PromptToken] {
        [
            PromptToken(
                name: "selection",
                source: .selection,
                summary: "최전면 앱에서 선택된 텍스트"
            ) { scope in
                PromptTokenValue.nonBlank(try await scope.selectedText())
            }
        ]
    }

    // MARK: 시각

    private static func dateTokens(_ style: PromptDateStyle) -> [PromptToken] {
        [
            PromptToken(name: "date", source: .date, summary: "오늘 날짜 (2026-07-31)") { scope in
                style.date(scope.now)
            },
            PromptToken(name: "time", source: .date, summary: "현재 시각 (14:05)") { scope in
                style.time(scope.now)
            },
            PromptToken(name: "datetime", source: .date, summary: "날짜와 시각 (2026-07-31 14:05)") { scope in
                style.dateTime(scope.now)
            },
            PromptToken(
                name: "timestamp",
                source: .date,
                summary: "ISO 8601 시각, UTC 오프셋 포함"
            ) { scope in
                style.iso8601(scope.now)
            }
        ]
    }

    // MARK: 리포지터리

    private static func repositoryTokens() -> [PromptToken] {
        [
            PromptToken(
                name: "branch",
                source: .repository,
                summary: "체크아웃된 브랜치 (detached HEAD면 비어 있다)"
            ) { scope in
                PromptTokenValue.nonBlank(try await scope.repositoryContext()?.branch)
            },
            PromptToken(
                name: "repo",
                source: .repository,
                summary: "리포지터리 이름 (경로의 마지막 성분)"
            ) { scope in
                guard let path = try await scope.repositoryContext()?.repoPath else { return nil }
                return PromptTokenValue.nonBlank(URL(fileURLWithPath: path).lastPathComponent)
            },
            PromptToken(
                name: "repo.path",
                source: .repository,
                summary: "리포지터리 루트 절대 경로"
            ) { scope in
                PromptTokenValue.nonBlank(try await scope.repositoryContext()?.repoPath)
            },
            PromptToken(
                name: "worktree",
                source: .repository,
                summary: "worktree 식별자 (단일 체크아웃이면 비어 있다)"
            ) { scope in
                PromptTokenValue.nonBlank(try await scope.repositoryContext()?.worktreeID)
            },
            PromptToken(
                name: "worktree.path",
                source: .repository,
                summary: "worktree 절대 경로"
            ) { scope in
                PromptTokenValue.nonBlank(try await scope.repositoryContext()?.worktreePath)
            }
        ]
    }

    // MARK: 캡처

    private static func captureTokens() -> [PromptToken] {
        [
            PromptToken(
                name: "capture.path",
                source: .screenshot,
                summary: "가장 최근 캡처 이미지의 파일 경로"
            ) { scope in
                guard let capture = try await scope.latestCapture() else { return nil }
                return PromptTokenValue.nonBlank(capture.imagePath.path)
            },
            PromptToken(
                name: "capture.id",
                source: .screenshot,
                summary: "가장 최근 캡처의 식별자"
            ) { scope in
                PromptTokenValue.nonBlank(try await scope.latestCapture()?.id)
            },
            PromptToken(
                name: "annotations",
                source: .screenshot,
                summary: "캡처 주석을 읽기 순서(위→아래, 좌→우)로 번호 매긴 목록"
            ) { scope in
                guard let capture = try await scope.latestCapture() else { return nil }
                return PromptTokenValue.numberedList(
                    AnnotationOrdering.sorted(capture.annotations).map(\.text)
                )
            }
        ]
    }

    // MARK: 워크스페이스

    private static func workspaceTokens() -> [PromptToken] {
        [
            PromptToken(
                name: "workspace",
                source: .workspace,
                summary: "현재 데스크톱 배치의 제목"
            ) { scope in
                guard let workspace = try await scope.currentWorkspace() else { return nil }
                return PromptTokenValue.nonBlank(workspace.title) ?? workspace.id
            },
            PromptToken(
                name: "snapshot",
                source: .workspace,
                summary: "가장 최근 저장된 스냅샷의 제목"
            ) { scope in
                guard let snapshot = try await scope.latestSnapshot() else { return nil }
                return PromptTokenValue.nonBlank(snapshot.title) ?? snapshot.id
            },
            PromptToken(
                name: "displays",
                source: .workspace,
                summary: "연결된 디스플레이 요약"
            ) { scope in
                let topology = try await scope.displayTopology()
                return PromptTokenValue.displaySummary(topology)
            }
        ]
    }
}

// MARK: - 값 정규화

/// 토큰 값이 "있다"고 볼 수 있는지 판정하고, 여러 값을 한 문자열로 접는 규칙.
///
/// # 왜 공백만 있는 값을 결측으로 보는가
/// 클립보드에 개행 하나만 남아 있는 상황은 흔하다. 그것을 값으로 인정하면
/// 프롬프트에 빈 줄이 삽입되고, 결측 정책(자리표시자 등)은 발동하지 않는다.
/// 사용자는 "왜 아무 일도 안 일어났지"를 묻게 된다.
///
/// **판정에만 트리밍을 쓰고 값은 원본을 유지한다.** 코드 조각의 들여쓰기처럼
/// 앞쪽 공백이 의미를 갖는 경우가 있기 때문이다.
enum PromptTokenValue {

    /// 공백/개행만 남는 값은 결측(`nil`)으로 환원한다. 통과하는 값은 원본 그대로다.
    static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
    }

    /// 여러 항목을 `1. …` 형태의 줄 목록으로. 빈 목록은 결측이다.
    ///
    /// 번호를 붙이는 이유: 에이전트가 "두 번째 주석"을 참조할 수 있어야 한다.
    /// 번호가 없으면 순서가 있다는 사실 자체가 전달되지 않는다.
    static func numberedList(_ items: [String]) -> String? {
        let usable = items.compactMap { nonBlank($0) }
        guard !usable.isEmpty else { return nil }
        return usable.enumerated()
            .map { "\($0.offset + 1). \($0.element)" }
            .joined(separator: "\n")
    }

    /// 디스플레이 토폴로지를 한 줄로. 화면이 하나도 없으면 결측이다.
    static func displaySummary(_ topology: DisplayTopologySummary) -> String? {
        guard !topology.displays.isEmpty else { return nil }
        return topology.displays.map { display -> String in
            var text = "\(display.identifier) \(dimension(display.widthPoints))x\(dimension(display.heightPoints))"
            if display.scale != 1 {
                text += "@\(dimension(display.scale))x"
            }
            if display.isMain {
                text += " (main)"
            }
            return text
        }.joined(separator: ", ")
    }

    /// 정수로 딱 떨어지면 소수점을 남기지 않는다. `1512.0` 대신 `1512`.
    private static func dimension(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }
}
