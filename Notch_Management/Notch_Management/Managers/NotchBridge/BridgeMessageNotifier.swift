import Foundation
import UserNotifications

// MARK: - 텍스트 도착 알림(v0.1.3 B11)
//
// 받은 텍스트는 노치가 접혀 있어도 알린다. 알림에는 보낸 기기와 크기만 싣는다 — 본문은 싣지 않는다
// (잠금 화면·화면 공유에 원문이 보이지 않게). 내용은 파일 트레이의 "텍스트" 창에서 본다.
// 알림 권한은 이미 타이머가 요청하는 것과 같은 권한이다 — 거부돼 있으면 조용히 넘어간다(텍스트는 그대로 저장돼 있다).

@MainActor
enum BridgeMessageNotifier {
    static func content(from peer: String, bytes: Int) -> (title: String, body: String) {
        ("텍스트를 받았습니다", "\(peer)에서 받음 · \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) — 파일 트레이의 '텍스트'에서 봅니다")
    }

    static func notify(from peer: String, bytes: Int) {
        guard LaunchPolicy.current == .app else { return }
        let text = content(from: peer, bytes: bytes)
        // 알림 센터 객체를 클로저로 넘기지 않는다(Sendable이 아니다) — 필요한 곳에서 다시 얻는다.
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                post(title: text.title, body: text.body)
            case .notDetermined:
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { post(title: text.title, body: text.body) }
                }
            default:
                break
            }
        }
    }

    nonisolated private static func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "notchbridge-message-\(UUID().uuidString)", content: content, trigger: nil))
    }
}
