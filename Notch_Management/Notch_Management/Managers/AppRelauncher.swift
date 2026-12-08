import AppKit

/// ad-hoc 서명 빌드는 재빌드마다 CDHash가 바뀌어, 손쉬운 사용 권한을 시스템 설정에서
/// 다시 켜도 이미 실행 중인 프로세스는 새 신뢰 상태를 반영하지 못하는 경우가 있다.
/// 이 앱은 SingleInstanceGuard(flock)로 중복 실행을 막으므로, 새 인스턴스를 곧바로
/// 띄우면 아직 잠금이 안 풀려 즉시 종료될 수 있다 — 짧은 지연 후 재실행한다.
enum AppRelauncher {
    static func relaunch() {
        let bundlePath = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.6; exec open -a \"$1\"", "_", bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }
}
