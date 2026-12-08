import AppKit
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {

    var notchWindowController: NotchWindowController?
    private var instanceGuard: SingleInstanceGuard?
    private var shouldStart = true
    /// Finder 서비스 제공자 — `NSApp.servicesProvider`는 약한 참조가 아니지만 수명을 여기서 분명히 쥔다.
    private var finderSend: FinderSendService?

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard SingleInstancePolicy.shouldEnforce() else { return }
        guard let guardToken = SingleInstanceGuard(identifier: "NTS.Notch-Management") else {
            shouldStart = false
            NSLog("[App] duplicate instance blocked")
            NSApp.terminate(nil)
            return
        }
        instanceGuard = guardToken
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard shouldStart else { return }
        // 일반 macOS 앱처럼 Dock과 앱 전환기에 표시합니다.
        NSApp.setActivationPolicy(.regular)

        // 노치 패널 초기화
        notchWindowController = NotchWindowController()
        notchWindowController?.showPanel()

        // Finder 우클릭 › 서비스 › "NotchBridge로 보내기"(v0.1.3 B10)
        let finderSend = FinderSendService(bridge: { [weak self] in self?.notchWindowController?.notchBridge })
        finderSend.register()
        self.finderSend = finderSend

        // 전역 단축키는 Carbon RegisterEventHotKey 를 사용하므로
        // Accessibility 권한이 필요 없습니다.
        // → HotkeyManager 가 NotchRootView.onAppear 에서 registerAll() 호출
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Dust 동반 프로세스까지 함께 정리 (잔존/중복 프로세스 방지)
        notchWindowController?.teardown()
    }
}
