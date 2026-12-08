import AppKit

// MARK: - 경계 프로토콜
//
// AutomationEngine은 두 가지를 동시에 하고 있었다.
//   (a) 스텝 순차 실행과 이벤트 게시 — 순수한 조율 로직
//   (b) 앱 실행 / 활성화 / 창 이동 / 대기 — 시스템 부작용
//
// 둘이 한 타입에 있으면 (a)를 검증하려면 (b)가 실제로 일어나야 한다. 그래서
// 커버리지가 0%였다. 워크플로 실행은 외부 앱을 띄우고 사용자의 창을 옮기는
// 코드이므로, 순서·중단·실패 전파가 검증되지 않은 상태로 두기에 부작용이 크다.
//
// (b)를 프로토콜 뒤로 밀어내면 (a)는 동기적이고 결정론적으로 검증된다.

protocol WorkflowStepPerforming {
    func launchApp(bundleID: String?, completion: @escaping (Bool) -> Void)
    func activateApp(bundleID: String?)
    func positionWindow(bundleID: String?, frame: WorkflowFrame?) -> Bool
    func wait(seconds: TimeInterval, completion: @escaping () -> Void)
}

protocol WorkflowProviding {
    func workflow(id: String) -> WorkflowDefinition?
}

struct BundleWorkflowProvider: WorkflowProviding {
    let bundle: Bundle

    init(bundle: Bundle = .main) { self.bundle = bundle }

    func workflow(id: String) -> WorkflowDefinition? {
        WorkflowLoader.load(id: id, bundle: bundle)
    }
}

// MARK: - 실제 구현

/// 시스템에 실제로 작용하는 스텝 구현.
///
/// AutomationEngine에서 그대로 옮겨온 로직이다. 동작을 바꾸지 않았고,
/// LaunchPolicy 게이트도 원래 위치를 유지한다.
struct SystemWorkflowStepPerformer: WorkflowStepPerforming {

    private let mode: RuntimeMode

    init(mode: RuntimeMode = LaunchPolicy.current) { self.mode = mode }

    func launchApp(bundleID: String?, completion: @escaping (Bool) -> Void) {
        // 외부 앱 실행은 앱 모드에서만 허용한다 (LaunchPolicy 단일 소유자).
        guard LaunchPolicy.allowsApplicationLaunching(mode) else {
            NSLog("[Automation] App launch blocked by LaunchPolicy")
            completion(false)
            return
        }
        guard let bundleID else {
            NSLog("[Automation] Workflow failed: launchApp missing bundleID")
            completion(false)
            return
        }
        NSLog("[Automation] App launch requested: %@", bundleID)
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            NSLog("[Automation] Workflow failed: app not found %@", bundleID)
            completion(false)
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            DispatchQueue.main.async {
                if let error {
                    NSLog("[Automation] Workflow failed: %@", error.localizedDescription)
                    completion(false)
                } else {
                    NSLog("[Automation] App launched: %@", bundleID)
                    completion(true)
                }
            }
        }
    }

    func activateApp(bundleID: String?) {
        guard LaunchPolicy.allowsApplicationLaunching(mode) else { return }
        guard let bundleID else { return }
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }) {
            if app.activate() {
                NSLog("[Automation] App activated: %@", bundleID)
            } else {
                NSLog("[Automation] App activation warning: activate() returned false for %@", bundleID)
            }
        } else {
            NSLog("[Automation] App not running for activation: %@", bundleID)
        }
    }

    func positionWindow(bundleID: String?, frame: WorkflowFrame?) -> Bool {
        guard let bundleID else {
            NSLog("[Automation] positionWindow missing bundleID")
            return false
        }
        guard let frame else {
            NSLog("[Automation] positionWindow missing frame for %@", bundleID)
            return false
        }
        return WindowPositioningService.shared.moveWindow(bundleID: bundleID, to: frame.cgRect)
    }

    func wait(seconds: TimeInterval, completion: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: completion)
    }
}
