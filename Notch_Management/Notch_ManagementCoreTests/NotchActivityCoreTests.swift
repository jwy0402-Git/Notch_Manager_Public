import Foundation
import Testing

// v0.1.2 Build 4 — Activity Glow 순수 계산: 기본 프로필, 설정 복원(모르는 값·누락 키), 순환 구간 경계, 실패 경고 횟수 제한, 완료 사라짐.

@Suite("Activity Glow 계산 (v0.1.2 Build 4)")
struct NotchActivityCoreTests {
    @Test("기본 프로필: 전송 청록/순환 · Auto-Review 보라/호흡 · 보관·격리·복원 민트/순환 · 검토 대기 호박/전체 · 완료 민트 · 실패 빨강")
    func defaultProfiles() {
        let s = NotchGlowSettings()
        #expect(s.profile(for: .fileSending) == .init(color: .cyan, mode: .orbit))
        #expect(s.profile(for: .fileReceiving) == .init(color: .cyan, mode: .orbit))
        #expect(s.profile(for: .autoReviewAnalyzing) == .init(color: .violet, mode: .pulse))
        #expect(s.profile(for: .archiving) == .init(color: .mint, mode: .orbit))
        #expect(s.profile(for: .duplicateQuarantining) == .init(color: .mint, mode: .orbit))
        #expect(s.profile(for: .restoring) == .init(color: .mint, mode: .orbit))
        #expect(s.profile(for: .awaitingUserReview) == .init(color: .amber, mode: .steady))
        #expect(s.profile(for: .completed).color == .mint)
        #expect(s.profile(for: .failed).color == .red)
        #expect(NotchActivityKind.failed.priority > NotchActivityKind.awaitingUserReview.priority)
        #expect(NotchActivityKind.awaitingUserReview.priority > NotchActivityKind.fileSending.priority)
        #expect(NotchActivityKind.fileReceiving.priority > NotchActivityKind.duplicateQuarantining.priority)
        #expect(NotchActivityKind.restoring.priority > NotchActivityKind.autoReviewAnalyzing.priority)
        #expect(NotchActivityKind.autoReviewAnalyzing.priority > NotchActivityKind.completed.priority)
        #expect(!NotchActivityKind.configurable.contains(.idle))
    }

    @Test("설정 복원: 누락 키는 기본값, 모르는 작업 키는 버림, 손상 데이터는 기본 설정, 밝기 10–100% 보정")
    func settingsDecoding() throws {
        let partial = Data(#"{"intensity":0.02,"overrides":{"fileSending":{"color":"blue","mode":"steady"},"futureKind":{"color":"red","mode":"orbit"}}}"#.utf8)
        let s = NotchGlowSettings.load(partial)
        #expect(s.enabled && s.speed == .normal && !s.reduceMotion)
        #expect(s.intensity == 0.1)
        #expect(s.overrides.count == 1 && s.profile(for: .fileSending) == .init(color: .blue, mode: .steady))
        #expect(NotchGlowSettings.load(Data("garbage".utf8)) == NotchGlowSettings())
        #expect(NotchGlowSettings.load(nil) == NotchGlowSettings())
        var custom = NotchGlowSettings()
        custom.speed = .slow
        custom.reduceMotion = true
        custom.overrides[.idle] = .init(color: .white, mode: .orbit)
        custom.overrides[.restoring] = .init(color: .amber, mode: .pulse)
        let round = NotchGlowSettings.load(try #require(custom.encoded))
        #expect(round.speed == .slow && round.reduceMotion)
        #expect(round.overrides[.idle] == nil && round.overrides[.restoring] == .init(color: .amber, mode: .pulse))
    }

    @Test("순환 구간: 경로 끝을 넘으면 두 조각(0…1 안), 위상은 주기로 반복")
    func orbitSegments() {
        #expect(NotchGlowMath.orbitSegments(phase: 0.1, length: 0.25).count == 1)
        let wrapped = NotchGlowMath.orbitSegments(phase: 0.9, length: 0.25)
        #expect(wrapped.count == 2)
        #expect(abs(wrapped[0].from - 0.9) < 1e-9 && wrapped[0].to == 1)
        #expect(wrapped[1].from == 0 && abs(wrapped[1].to - 0.15) < 1e-9)
        #expect(abs(NotchGlowMath.phase(elapsed: 5.0, period: 2.0) - 0.5) < 1e-9)
        #expect(NotchGlowMath.phase(elapsed: 1, period: 0) == 0)
        for p in stride(from: 0.0, through: 1.0, by: 0.05) {
            let total = NotchGlowMath.orbitSegments(phase: p).reduce(0) { $0 + ($1.to - $1.from) }
            #expect(abs(total - NotchGlowMath.orbitLength) < 1e-9 || p + NotchGlowMath.orbitLength <= 1)
        }
    }

    @Test("밝기: 호흡 0.35–1.0, 실패는 3회만 호흡 후 고정, 완료는 끝으로 갈수록 사라짐, 정적 점등은 다시 그리지 않음")
    func levels() {
        #expect(abs(NotchGlowMath.pulseLevel(phase: 0) - 0.35) < 1e-9)
        #expect(abs(NotchGlowMath.pulseLevel(phase: 0.5) - 1.0) < 1e-9)
        let period = NotchGlowSpeed.normal.period
        #expect(NotchGlowMath.level(kind: .failed, mode: .pulse, elapsed: 3 * period + 0.1, period: period) == 0.55)
        #expect(NotchGlowMath.level(kind: .failed, mode: .pulse, elapsed: 0.5 * period, period: period) > 0.9)
        #expect(NotchGlowMath.level(kind: .completed, mode: .steady, elapsed: 0.5, period: period) == 1)
        #expect(NotchGlowMath.level(kind: .completed, mode: .steady, elapsed: NotchActivityResolver.completedDuration, period: period) == 0)
        #expect(NotchGlowMath.level(kind: .awaitingUserReview, mode: .steady, elapsed: 100, period: period) == 1)
        #expect(!NotchGlowMath.animates(kind: .awaitingUserReview, mode: .steady))
        #expect(NotchGlowMath.animates(kind: .completed, mode: .steady))
        #expect(NotchGlowMath.animates(kind: .archiving, mode: .orbit))
    }

    @Test("만료 규칙과 같은 우선순위에서는 최근 작업")
    func resolver() {
        let t0 = Date(timeIntervalSince1970: 0)
        let a = NotchActivityEntry(id: "a", kind: .archiving, startedAt: t0, expiresAt: nil, progress: nil, detail: "")
        let b = NotchActivityEntry(id: "b", kind: .restoring, startedAt: t0.addingTimeInterval(1), expiresAt: nil, progress: nil, detail: "")
        let done = NotchActivityEntry(id: "c", kind: .completed, startedAt: t0, expiresAt: t0.addingTimeInterval(2.5), progress: nil, detail: "")
        #expect(NotchActivityResolver.current([a, b, done], now: t0.addingTimeInterval(2))?.id == "b")
        #expect(NotchActivityResolver.current([done], now: t0.addingTimeInterval(3)) == nil)
        #expect(NotchActivityResolver.nextExpiry([a, done], now: t0) == t0.addingTimeInterval(2.5))
        #expect(NotchActivityResolver.expiry(for: .archiving, from: t0) == nil)
        #expect(NotchActivityResolver.expiry(for: .awaitingUserReview, from: t0) == t0.addingTimeInterval(600))
        let p = NotchActivityEntry(id: "p", kind: .autoReviewAnalyzing, startedAt: t0, expiresAt: nil, progress: 1.7, detail: "")
        #expect(p.progressText == "100%")
    }
}
