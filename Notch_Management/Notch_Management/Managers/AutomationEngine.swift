import AppKit

// Phase 4A: 워크플로우 JSON → 순차 스텝 실행기
// DustEventBus를 통해 성공/실패 이벤트를 게시. UI/CommandDispatcher와 직접 결합 없음.
//
// 시스템 부작용(앱 실행·활성화·창 이동·대기)은 WorkflowStepPerforming 뒤로
// 분리했다. 이 타입에 남은 것은 조율뿐이다 — 순서, 중단, 실패 전파, 이벤트 게시.
final class AutomationEngine {

    static let shared = AutomationEngine()

    private let steps: WorkflowStepPerforming
    private let workflows: WorkflowProviding

    /// wait 스텝의 기본 대기 시간. JSON에 seconds가 없을 때 쓴다.
    static let defaultWaitSeconds: TimeInterval = 1.0

    init(steps: WorkflowStepPerforming = SystemWorkflowStepPerformer(),
         workflows: WorkflowProviding = BundleWorkflowProvider()) {
        self.steps = steps
        self.workflows = workflows
    }

    // MARK: - Public API

    @discardableResult
    func execute(workflowID: String) -> UUID {
        let executionID = UUID()
        NSLog("[Automation] Loading workflow: %@", workflowID)
        guard let workflow = workflows.workflow(id: workflowID) else {
            NSLog("[Automation] Workflow load failed: %@", workflowID)
            DustEventBus.shared.post(.commandFailure)
            // started를 실패보다 먼저 게시한다. 대시보드는 started로 항목을 만들고
            // failed로 상태를 바꾸므로, 순서가 뒤집히면 실패한 실행이 목록에 남지 않는다.
            AssistantEventBus.shared.post(.workflowStarted(
                id: executionID, workflowID: workflowID, title: workflowID
            ))
            AssistantEventBus.shared.post(.workflowFailed(
                id: executionID, reason: "Workflow를 불러오지 못했습니다."
            ))
            return executionID
        }
        AssistantEventBus.shared.post(.workflowStarted(
            id: executionID, workflowID: workflow.id, title: workflow.name
        ))
        runStep(in: workflow.steps, at: 0, executionID: executionID)
        return executionID
    }

    // MARK: - Sequential Step Runner

    private func runStep(in steps: [WorkflowStepDefinition],
                         at index: Int,
                         executionID: UUID) {
        guard index < steps.count else {
            NSLog("[Automation] Workflow success")
            AssistantEventBus.shared.post(.workflowCompleted(id: executionID))
            return
        }
        let step = steps[index]
        NSLog("[Automation] Step started: %@", step.type)

        performStep(step) { [weak self] ok in
            guard ok else {
                NSLog("[Automation] Workflow failed: %@", step.type)
                DustEventBus.shared.post(.commandFailure)
                AssistantEventBus.shared.post(.workflowFailed(
                    id: executionID, reason: "\(step.type) 단계 실행에 실패했습니다."
                ))
                return
            }
            self?.runStep(in: steps, at: index + 1, executionID: executionID)
        }
    }

    // MARK: - Step Dispatch

    private func performStep(_ step: WorkflowStepDefinition, completion: @escaping (Bool) -> Void) {
        switch step.type {
        case "launchApp":
            steps.launchApp(bundleID: step.bundleID, completion: completion)
        case "wait":
            steps.wait(seconds: step.seconds ?? Self.defaultWaitSeconds) { completion(true) }
        case "activateApp":
            steps.activateApp(bundleID: step.bundleID)
            completion(true)
        case "positionWindow":
            completion(steps.positionWindow(bundleID: step.bundleID, frame: step.frame))
        case "postEvent":
            postDustEvent(name: step.event)
            completion(true)
        default:
            NSLog("[Automation] Unknown step type: %@", step.type)
            completion(false)
        }
    }

    // MARK: - 이벤트 이름 매핑

    /// 워크플로 JSON의 문자열을 DustEvent로 옮긴다.
    /// 미지의 이름은 nil — 워크플로를 실패시키지는 않는다(표시용 이벤트일 뿐이다).
    static func dustEvent(named name: String) -> DustEvent? {
        switch name {
        case "commandSuccess":   return .commandSuccess
        case "commandFailure":   return .commandFailure
        case "commandExecuting": return .commandExecuting
        case "listeningActive":  return .listeningActive
        default:                 return nil
        }
    }

    private func postDustEvent(name: String?) {
        guard let name else { return }
        guard let event = Self.dustEvent(named: name) else {
            NSLog("[Automation] Unknown event name: %@", name)
            return
        }
        DustEventBus.shared.post(event)
    }
}
