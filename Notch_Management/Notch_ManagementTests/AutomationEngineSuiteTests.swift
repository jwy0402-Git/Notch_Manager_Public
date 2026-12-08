import Combine
import CoreGraphics
import Foundation
import Testing
@testable import Notch_Management

// AutomationEngine은 워크플로 JSON을 받아 외부 앱을 띄우고 사용자의 창을 옮긴다.
// 감사(2026-07-30) 기준 커버리지 0%였고, "부작용의 파괴력과 검증 수준의 격차가
// 코드베이스에서 가장 크다"고 지목된 두 파일 중 하나였다.
//
// 여기서 검증하는 것은 부작용 자체가 아니라 **조율**이다 — 스텝이 순서대로
// 실행되는가, 실패가 이후 스텝을 막는가, 실패가 이벤트로 전파되는가.
// 그 셋이 틀리면 워크플로가 중간 상태에서 멈추고, 사용자의 작업 환경은
// 절반만 재구성된 채 남는다.

// MARK: - 페이크

/// 스텝 호출을 순서대로 기록하고, 지정된 스텝에서 실패를 주입한다.
private final class RecordingStepPerformer: WorkflowStepPerforming, @unchecked Sendable {

    enum Call: Equatable {
        case launchApp(bundleID: String?)
        case activateApp(bundleID: String?)
        case positionWindow(bundleID: String?, frame: CGRect?)
        case wait(seconds: TimeInterval)
    }

    private(set) var calls: [Call] = []

    /// launchApp이 돌려줄 결과. 앞에서부터 꺼내 쓰고, 소진되면 true.
    var launchResults: [Bool] = []
    /// positionWindow가 돌려줄 결과. 소진되면 true.
    var positionResults: [Bool] = []

    func launchApp(bundleID: String?, completion: @escaping (Bool) -> Void) {
        calls.append(.launchApp(bundleID: bundleID))
        completion(launchResults.isEmpty ? true : launchResults.removeFirst())
    }

    func activateApp(bundleID: String?) {
        calls.append(.activateApp(bundleID: bundleID))
    }

    func positionWindow(bundleID: String?, frame: WorkflowFrame?) -> Bool {
        calls.append(.positionWindow(bundleID: bundleID, frame: frame?.cgRect))
        return positionResults.isEmpty ? true : positionResults.removeFirst()
    }

    /// 실제 지연 없이 즉시 이어간다. 요청된 시간은 기록에 남는다.
    func wait(seconds: TimeInterval, completion: @escaping () -> Void) {
        calls.append(.wait(seconds: seconds))
        completion()
    }
}

private struct StubWorkflowProvider: WorkflowProviding {
    var workflows: [String: WorkflowDefinition] = [:]
    func workflow(id: String) -> WorkflowDefinition? { workflows[id] }
}

private func step(_ type: String,
                  bundleID: String? = nil,
                  seconds: Double? = nil,
                  event: String? = nil,
                  frame: WorkflowFrame? = nil) -> WorkflowStepDefinition {
    WorkflowStepDefinition(type: type, bundleID: bundleID, seconds: seconds,
                           event: event, frame: frame)
}

/// AssistantEventBus는 싱글턴이므로 게시된 이벤트를 구독해 관찰한다.
@MainActor
private final class EventRecorder {
    private(set) var events: [AssistantRuntimeEvent] = []
    private var cancellable: AnyCancellable?

    init() {
        cancellable = AssistantEventBus.shared.publisher.sink { [weak self] in
            self?.events.append($0)
        }
    }

    var workflowIDsStarted: [String] {
        events.compactMap {
            if case .workflowStarted(_, let workflowID, _) = $0 { return workflowID }
            return nil
        }
    }

    var failureReasons: [String] {
        events.compactMap {
            if case .workflowFailed(_, let reason) = $0 { return reason }
            return nil
        }
    }

    var completedCount: Int {
        events.filter { if case .workflowCompleted = $0 { return true }; return false }.count
    }
}

@MainActor
private func makeEngine(
    _ definition: WorkflowDefinition?,
    id: String = "test-workflow",
    performer: RecordingStepPerformer = RecordingStepPerformer()
) -> (AutomationEngine, RecordingStepPerformer) {
    var provider = StubWorkflowProvider()
    if let definition { provider.workflows[id] = definition }
    return (AutomationEngine(steps: performer, workflows: provider), performer)
}

// MARK: - 순차 실행

@MainActor
@Suite("AutomationEngine — 스텝 순차 실행", .serialized)
struct WorkflowSequencingTests {

    @Test("스텝이 정의 순서대로 실행된다")
    func stepsRunInOrder() {
        let definition = WorkflowDefinition(id: "w", name: "W", steps: [
            step("launchApp", bundleID: "com.apple.Safari"),
            step("wait", seconds: 0.5),
            step("activateApp", bundleID: "com.apple.Safari")
        ])
        let (engine, performer) = makeEngine(definition)

        engine.execute(workflowID: "test-workflow")

        #expect(performer.calls == [
            .launchApp(bundleID: "com.apple.Safari"),
            .wait(seconds: 0.5),
            .activateApp(bundleID: "com.apple.Safari")
        ])
    }

    @Test("모든 스텝이 성공하면 workflowCompleted를 게시한다")
    func successPostsCompleted() {
        let recorder = EventRecorder()
        let definition = WorkflowDefinition(id: "w", name: "W", steps: [
            step("activateApp", bundleID: "a")
        ])
        let (engine, _) = makeEngine(definition)

        engine.execute(workflowID: "test-workflow")

        #expect(recorder.completedCount == 1)
        #expect(recorder.failureReasons.isEmpty)
    }

    @Test("스텝이 없는 워크플로는 즉시 성공으로 끝난다")
    func emptyWorkflowCompletes() {
        let recorder = EventRecorder()
        let (engine, performer) = makeEngine(
            WorkflowDefinition(id: "w", name: "W", steps: [])
        )

        engine.execute(workflowID: "test-workflow")

        #expect(performer.calls.isEmpty)
        #expect(recorder.completedCount == 1)
    }

    @Test("execute는 호출마다 다른 실행 ID를 돌려준다")
    func executionIDsAreUnique() {
        let (engine, _) = makeEngine(WorkflowDefinition(id: "w", name: "W", steps: []))

        let first  = engine.execute(workflowID: "test-workflow")
        let second = engine.execute(workflowID: "test-workflow")

        #expect(first != second)
    }

    @Test("seconds가 없는 wait은 기본 대기 시간을 쓴다")
    func waitFallsBackToDefault() {
        let (engine, performer) = makeEngine(
            WorkflowDefinition(id: "w", name: "W", steps: [step("wait")])
        )

        engine.execute(workflowID: "test-workflow")

        #expect(performer.calls == [.wait(seconds: AutomationEngine.defaultWaitSeconds)])
    }
}

// MARK: - 실패 전파

@MainActor
@Suite("AutomationEngine — 실패는 즉시 중단시킨다", .serialized)
struct WorkflowFailurePropagationTests {

    /// 이것이 이 파일의 핵심 테스트다. 중간 실패가 이후 스텝을 막지 못하면
    /// 앱은 띄웠는데 창은 엉뚱한 곳에 배치된 상태로 워크플로가 "진행"된다.
    @Test("중간 스텝이 실패하면 이후 스텝은 실행되지 않는다")
    func failureStopsSubsequentSteps() {
        let performer = RecordingStepPerformer()
        performer.launchResults = [false]
        let definition = WorkflowDefinition(id: "w", name: "W", steps: [
            step("launchApp", bundleID: "com.apple.Safari"),
            step("activateApp", bundleID: "com.apple.Safari"),
            step("wait", seconds: 1)
        ])
        let (engine, _) = makeEngine(definition, performer: performer)

        engine.execute(workflowID: "test-workflow")

        #expect(performer.calls == [.launchApp(bundleID: "com.apple.Safari")],
                "실패 이후 스텝이 실행됐다")
    }

    @Test("실패 사유에 실패한 스텝 타입이 담긴다")
    func failureReasonNamesTheStep() {
        let recorder = EventRecorder()
        let performer = RecordingStepPerformer()
        performer.positionResults = [false]
        let (engine, _) = makeEngine(
            WorkflowDefinition(id: "w", name: "W", steps: [
                step("positionWindow", bundleID: "a",
                     frame: WorkflowFrame(x: 0, y: 0, width: 100, height: 100))
            ]),
            performer: performer
        )

        engine.execute(workflowID: "test-workflow")

        #expect(recorder.failureReasons.count == 1)
        #expect(recorder.failureReasons.first?.contains("positionWindow") == true)
        #expect(recorder.completedCount == 0, "실패했는데 완료 이벤트가 게시됐다")
    }

    @Test("알 수 없는 스텝 타입은 실패로 처리한다 — 조용히 건너뛰지 않는다")
    func unknownStepTypeFails() {
        let recorder = EventRecorder()
        let (engine, performer) = makeEngine(
            WorkflowDefinition(id: "w", name: "W", steps: [
                step("teleportWindow"),
                step("activateApp", bundleID: "a")
            ])
        )

        engine.execute(workflowID: "test-workflow")

        #expect(performer.calls.isEmpty)
        #expect(recorder.failureReasons.first?.contains("teleportWindow") == true)
    }

    @Test("실패는 DustEventBus에도 전파된다")
    func failurePostsDustEvent() {
        let performer = RecordingStepPerformer()
        performer.launchResults = [false]
        let (engine, _) = makeEngine(
            WorkflowDefinition(id: "w", name: "W", steps: [step("launchApp", bundleID: "a")]),
            performer: performer
        )

        engine.execute(workflowID: "test-workflow")

        #expect(DustEventBus.shared.currentEvent == .commandFailure)
    }

    @Test("첫 스텝이 성공하고 두 번째가 실패하면 딱 거기서 멈춘다")
    func stopsAtSecondStep() {
        let performer = RecordingStepPerformer()
        performer.launchResults = [true]
        performer.positionResults = [false]
        let (engine, _) = makeEngine(
            WorkflowDefinition(id: "w", name: "W", steps: [
                step("launchApp", bundleID: "a"),
                step("positionWindow", bundleID: "a",
                     frame: WorkflowFrame(x: 1, y: 2, width: 3, height: 4)),
                step("activateApp", bundleID: "a")
            ]),
            performer: performer
        )

        engine.execute(workflowID: "test-workflow")

        #expect(performer.calls.count == 2)
        #expect(performer.calls.last == .positionWindow(
            bundleID: "a", frame: CGRect(x: 1, y: 2, width: 3, height: 4)))
    }
}

// MARK: - 워크플로 로드 실패

@MainActor
@Suite("AutomationEngine — 워크플로를 못 찾은 경우", .serialized)
struct WorkflowLoadFailureTests {

    @Test("로드 실패해도 started를 먼저 게시한다 — 대시보드가 항목을 만들 수 있게")
    func loadFailureStillPostsStarted() {
        let recorder = EventRecorder()
        let (engine, performer) = makeEngine(nil)

        engine.execute(workflowID: "does-not-exist")

        #expect(performer.calls.isEmpty)
        #expect(recorder.workflowIDsStarted == ["does-not-exist"])
        #expect(recorder.failureReasons.count == 1)
        #expect(recorder.completedCount == 0)
    }

    @Test("started가 failed보다 먼저 게시된다")
    func startedPrecedesFailed() {
        let recorder = EventRecorder()
        let (engine, _) = makeEngine(nil)

        engine.execute(workflowID: "missing")

        let startedIndex = recorder.events.firstIndex {
            if case .workflowStarted = $0 { return true }; return false
        }
        let failedIndex = recorder.events.firstIndex {
            if case .workflowFailed = $0 { return true }; return false
        }
        #expect(startedIndex != nil && failedIndex != nil)
        if let startedIndex, let failedIndex { #expect(startedIndex < failedIndex) }
    }

    @Test("started 이벤트는 워크플로 정의의 id/name을 쓴다")
    func startedUsesDefinitionMetadata() {
        let recorder = EventRecorder()
        let (engine, _) = makeEngine(
            WorkflowDefinition(id: "internal-id", name: "표시 이름", steps: [])
        )

        engine.execute(workflowID: "test-workflow")

        #expect(recorder.workflowIDsStarted == ["internal-id"])
    }
}

// MARK: - postEvent 매핑

@Suite("AutomationEngine — DustEvent 이름 매핑")
struct DustEventMappingTests {

    @Test("알려진 이름이 이벤트로 매핑된다", arguments: [
        ("commandSuccess",   DustEvent.commandSuccess),
        ("commandFailure",   DustEvent.commandFailure),
        ("commandExecuting", DustEvent.commandExecuting),
        ("listeningActive",  DustEvent.listeningActive)
    ])
    func knownNamesMap(pair: (String, DustEvent)) {
        #expect(AutomationEngine.dustEvent(named: pair.0) == pair.1)
    }

    @Test("미지의 이름은 nil", arguments: ["", "CommandSuccess", "unknown", "commandsuccess"])
    func unknownNamesReturnNil(name: String) {
        #expect(AutomationEngine.dustEvent(named: name) == nil)
    }

    @MainActor
    @Test("미지의 이벤트 이름이 워크플로를 실패시키지는 않는다", .serialized)
    func unknownEventDoesNotFailWorkflow() {
        let recorder = EventRecorder()
        let (engine, _) = makeEngine(
            WorkflowDefinition(id: "w", name: "W", steps: [
                step("postEvent", event: "nonexistent"),
                step("activateApp", bundleID: "a")
            ])
        )

        engine.execute(workflowID: "test-workflow")

        #expect(recorder.completedCount == 1, "표시용 이벤트 이름 오타로 워크플로가 죽었다")
    }
}

// MARK: - 런타임 모드 게이트

@Suite("AutomationEngine — 테스트 모드에서는 앱을 실행하지 않는다")
struct WorkflowLaunchPolicyTests {

    @Test("unitTest / uiTest 모드에서 실 performer의 launchApp은 즉시 실패한다",
          arguments: [RuntimeMode.unitTest, .uiTest])
    func launchBlockedInTestModes(mode: RuntimeMode) async {
        let performer = SystemWorkflowStepPerformer(mode: mode)

        let launched: Bool = await withCheckedContinuation { continuation in
            performer.launchApp(bundleID: "com.apple.Safari") { continuation.resume(returning: $0) }
        }

        #expect(launched == false, "\(mode)에서 외부 앱 실행이 허용됐다")
    }

    @Test("positionWindow는 bundleID나 frame이 없으면 실패한다")
    func positionWindowRequiresBothInputs() {
        let performer = SystemWorkflowStepPerformer(mode: .unitTest)
        let frame = WorkflowFrame(x: 0, y: 0, width: 10, height: 10)

        #expect(performer.positionWindow(bundleID: nil, frame: frame) == false)
        #expect(performer.positionWindow(bundleID: "a", frame: nil) == false)
    }
}
