import CoreLocation
import Foundation
import Testing
@testable import Notch_Management

// MARK: - 공용 헬퍼

private func makeWeatherDefaults() -> UserDefaults {
    let suite = "weather-location-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

/// 실제 `CLLocationManager` 대신 주입한다 — 생성 자체가 locationd 등록이므로 테스트는 실제 관리자를 만들지 않는다.
private final class FakeLocationClient: LocationAuthorizationClient {
    var authorizationStatus: CLAuthorizationStatus
    weak var delegate: CLLocationManagerDelegate?
    var desiredAccuracy: CLLocationAccuracy = kCLLocationAccuracyBest
    private(set) var authorizationRequests = 0
    private(set) var locationRequests = 0

    init(status: CLAuthorizationStatus) {
        authorizationStatus = status
    }

    func requestWhenInUseAuthorization() { authorizationRequests += 1 }
    func requestLocation() { locationRequests += 1 }
}

// MARK: - 위치 권한 상태 머신

@Suite("위치 권한 — 날씨 opt-in과 중복 요청 차단")
struct WeatherLocationPermissionTests {

    @Test("기본값은 꺼짐이며 시작 갱신·갱신 요청 모두 위치 관리자를 만들지 않는다")
    func disabledByDefaultCreatesNoLocationClient() {
        var created = 0
        let manager = WeatherManager(defaults: makeWeatherDefaults()) {
            created += 1
            return FakeLocationClient(status: .notDetermined)
        }
        manager.refreshIfAuthorized()
        manager.requestWeatherUpdate()

        #expect(!manager.isEnabled)
        #expect(created == 0)
        #expect(manager.permission == nil)
        #expect(manager.requestState == .idle)
    }

    @Test("켜면 미결정 상태에서 권한 요청은 세션당 한 번뿐이다 — 재호출·재토글도 새 프롬프트를 만들지 않는다")
    func enablingRequestsAuthorizationOncePerSession() {
        let fake = FakeLocationClient(status: .notDetermined)
        let manager = WeatherManager(defaults: makeWeatherDefaults()) { fake }

        manager.setEnabled(true)
        manager.requestWeatherUpdate()
        manager.refreshIfAuthorized()
        manager.setEnabled(false)
        manager.setEnabled(true)

        #expect(fake.authorizationRequests == 1)
        #expect(manager.permission == .notDetermined)
        #expect(manager.requestState == .requesting)
    }

    @Test("허용하면 요청이 완료되고 위치는 중복 콜백에도 한 번만 가져온다")
    func allowCompletesRequestAndFetchesLocationOnce() {
        let fake = FakeLocationClient(status: .notDetermined)
        let manager = WeatherManager(defaults: makeWeatherDefaults()) { fake }
        manager.setEnabled(true)

        fake.authorizationStatus = .authorizedAlways
        manager.handleAuthorizationChange(.authorizedAlways)
        manager.handleAuthorizationChange(.authorizedAlways)
        manager.requestWeatherUpdate()

        #expect(manager.permission == .authorized)
        #expect(manager.authorized)
        #expect(manager.requestState == .completed)
        #expect(fake.authorizationRequests == 1)
        #expect(fake.locationRequests == 1)
    }

    @Test("거부하면 다시 요청하지 않고 시스템 설정 안내만 남긴다")
    func denialNeverRequestsAgain() {
        let fake = FakeLocationClient(status: .notDetermined)
        let manager = WeatherManager(defaults: makeWeatherDefaults()) { fake }
        manager.setEnabled(true)

        fake.authorizationStatus = .denied
        manager.handleAuthorizationChange(.denied)
        manager.requestWeatherUpdate()
        manager.refreshIfAuthorized()
        manager.setEnabled(false)
        manager.setEnabled(true)

        #expect(manager.permission == .denied)
        #expect(manager.requestState == .completed)
        #expect(fake.authorizationRequests == 1)
        #expect(fake.locationRequests == 0)
        #expect(manager.errorMessage?.contains("시스템 설정") == true)
    }

    @Test("제한된 기기에서는 요청하지 않는다")
    func restrictedNeverRequests() {
        let fake = FakeLocationClient(status: .restricted)
        let manager = WeatherManager(defaults: makeWeatherDefaults()) { fake }
        manager.setEnabled(true)

        #expect(manager.permission == .restricted)
        #expect(fake.authorizationRequests == 0)
        #expect(fake.locationRequests == 0)
    }

    @Test("재실행하면 켜짐 설정과 기존 허용 상태를 프롬프트 없이 반영한다")
    func relaunchRestoresSettingAndAuthorizationWithoutPrompt() {
        let defaults = makeWeatherDefaults()
        WeatherManager(defaults: defaults) { FakeLocationClient(status: .notDetermined) }.setEnabled(true)

        let fake = FakeLocationClient(status: .authorizedAlways)
        let relaunched = WeatherManager(defaults: defaults) { fake }
        relaunched.refreshIfAuthorized()

        #expect(relaunched.isEnabled)
        #expect(relaunched.permission == .authorized)
        #expect(fake.authorizationRequests == 0)
        #expect(fake.locationRequests == 1)
    }

    @Test("재실행 후 권한이 미결정이면 시작 갱신은 프롬프트를 띄우지 않는다")
    func relaunchWithUndeterminedPermissionDoesNotPrompt() {
        let defaults = makeWeatherDefaults()
        defaults.set(true, forKey: WeatherManager.enabledKey)
        let fake = FakeLocationClient(status: .notDetermined)
        let manager = WeatherManager(defaults: defaults) { fake }

        manager.refreshIfAuthorized()

        #expect(manager.permission == .notDetermined)
        #expect(manager.requestState == .idle)
        #expect(fake.authorizationRequests == 0)
    }

    @Test("끄면 날씨 표시를 기본값으로 되돌리되, 위치 관리자는 세션 동안 유지해 다시 켜도 재등록하지 않는다")
    func disablingResetsWeatherButKeepsClient() {
        var created = 0
        let fake = FakeLocationClient(status: .authorizedAlways)
        let manager = WeatherManager(defaults: makeWeatherDefaults()) { created += 1; return fake }
        manager.setEnabled(true)
        manager.condition = .rain
        manager.temperature = 12

        manager.setEnabled(false)

        #expect(manager.displayState == .off)
        #expect(manager.condition == .clear)
        #expect(manager.temperature == nil)
        #expect(manager.errorMessage == nil)
        #expect(fake.delegate === manager)

        manager.setEnabled(true)
        #expect(created == 1)
    }

    /// 2026-10-31 실측: 권한 대화상자가 떠 있는 동안 토글을 껐다 켜 관리자를 새로 만들자, 사용자의 "허용" 응답이
    /// 사라진 관리자 앞으로 가 locationd가 적용하지 않았다(응답 1 수신 → 권한 미결정 유지).
    @Test("권한 대화상자 응답 대기 중 토글을 껐다 켜도 같은 관리자가 응답을 받는다")
    func pendingAuthorizationSurvivesToggleOffAndOn() {
        var created = 0
        let fake = FakeLocationClient(status: .notDetermined)
        let manager = WeatherManager(defaults: makeWeatherDefaults()) { created += 1; return fake }
        manager.setEnabled(true)
        manager.setEnabled(false)

        // 꺼진 동안 허용 응답이 도착해도 권한은 기록하고, 위치는 가져오지 않는다
        fake.authorizationStatus = .authorizedAlways
        manager.handleAuthorizationChange(.authorizedAlways)
        #expect(manager.permission == .authorized)
        #expect(manager.requestState == .completed)
        #expect(fake.locationRequests == 0)

        manager.setEnabled(true)
        #expect(created == 1)
        #expect(fake.authorizationRequests == 1)
        #expect(fake.locationRequests == 1)
        #expect(manager.displayState == .loading)
    }

    @MainActor
    @Test("패널 컨트롤러 생성은 위치 관리자를 만들지 않는다 — 생성만으로 locationd에 등록되기 때문")
    func notchControllerCreationDoesNotRegisterLocationClient() {
        let controller = NotchWindowController()
        if !controller.weatherManager.isEnabled {
            #expect(controller.weatherManager.permission == nil)
        }
    }
}

// MARK: - 시스템 탭 표시 상태 · 갱신 주기

@Suite("날씨 표시 상태 — 시스템 탭 토글 행")
struct WeatherDisplayStateTests {

    @Test("꺼짐 → 켬(미결정) → 거부 순으로 표시 상태가 바뀐다")
    func displayStateFollowsPermission() {
        let fake = FakeLocationClient(status: .notDetermined)
        let manager = WeatherManager(defaults: makeWeatherDefaults()) { fake }
        #expect(manager.displayState == .off)

        manager.setEnabled(true)
        #expect(manager.displayState == .awaitingResponse)

        fake.authorizationStatus = .denied
        manager.handleAuthorizationChange(.denied)
        #expect(manager.displayState == .denied)
    }

    @Test("허용 후 날씨가 오기 전은 불러오는 중, 받으면 날씨·기온을 보여 준다")
    func displayStateShowsWeatherWhenAuthorized() {
        let fake = FakeLocationClient(status: .authorizedAlways)
        let manager = WeatherManager(defaults: makeWeatherDefaults()) { fake }
        manager.setEnabled(true)
        #expect(manager.displayState == .loading)

        manager.condition = .rain
        manager.temperature = 12.4
        #expect(manager.displayState == .ready(.rain, temperature: 12.4))
    }

    @Test("재실행 후 미결정이면 요청 버튼을 보여 주고, 누르면 그때 한 번 요청한다")
    func relaunchNeedsExplicitPermissionRequest() {
        let defaults = makeWeatherDefaults()
        defaults.set(true, forKey: WeatherManager.enabledKey)
        let fake = FakeLocationClient(status: .notDetermined)
        let manager = WeatherManager(defaults: defaults) { fake }
        manager.refreshIfAuthorized()
        #expect(manager.displayState == .needsPermission)
        #expect(fake.authorizationRequests == 0)

        manager.requestWeatherUpdate()
        #expect(manager.displayState == .awaitingResponse)
        #expect(fake.authorizationRequests == 1)
    }

    @Test("위치를 못 가져오면 실패 문구를 보여 주고 다시 시도할 수 있다")
    func locationFailureIsReportedAndRetryable() {
        let fake = FakeLocationClient(status: .authorizedAlways)
        let manager = WeatherManager(defaults: makeWeatherDefaults()) { fake }
        manager.setEnabled(true)
        manager.locationRequestDidFail()
        #expect(manager.displayState == .failed("위치를 가져오지 못했습니다."))

        manager.requestWeatherUpdate()
        #expect(fake.locationRequests == 2)
    }

    @Test("시스템 탭을 열 때 갱신은 주기(maxAge) 안이면 건너뛴다")
    func refreshIsThrottledByMaxAge() {
        let fake = FakeLocationClient(status: .authorizedAlways)
        let manager = WeatherManager(defaults: makeWeatherDefaults()) { fake }
        let start = Date()
        manager.setEnabled(true)   // 첫 시도 — 지금 시각으로 기록된다
        manager.locationRequestDidFail()

        manager.refreshIfAuthorized(maxAge: 1800, now: start.addingTimeInterval(60))
        #expect(fake.locationRequests == 1)   // 60초 전에 시도 — 건너뜀
        manager.refreshIfAuthorized(maxAge: 1800, now: start.addingTimeInterval(2000))
        #expect(fake.locationRequests == 2)
        manager.locationRequestDidFail()
        manager.refreshIfAuthorized(maxAge: 1800, now: start.addingTimeInterval(2060))
        #expect(fake.locationRequests == 2)
    }
}

// MARK: - 계절

@Suite("계절 — 위치 없이도 결정된다")
struct SeasonWithoutLocationTests {

    @Test("지역 설정 국가 코드로 반구를 추정한다")
    func hemisphereFromRegionCode() {
        #expect(Season.defaultIsNorthernHemisphere(regionCode: "KR"))
        #expect(Season.defaultIsNorthernHemisphere(regionCode: "us"))
        #expect(!Season.defaultIsNorthernHemisphere(regionCode: "AU"))
        #expect(!Season.defaultIsNorthernHemisphere(regionCode: "NZ"))
        #expect(Season.defaultIsNorthernHemisphere(regionCode: nil))
    }

    @Test("반구와 월로 계절을 정하고 위도 경로와 일치한다")
    func seasonFromHemisphereAndMonth() {
        let july = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 7, day: 1).date!
        let january = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 1, day: 15).date!
        #expect(Season.current(isNorthernHemisphere: true, date: july) == .summer)
        #expect(Season.current(isNorthernHemisphere: false, date: july) == .winter)
        #expect(Season.current(isNorthernHemisphere: true, date: january) == .winter)
        #expect(Season.current(latitude: 37.5) == Season.current(isNorthernHemisphere: true))
        #expect(Season.current(latitude: -33.9) == Season.current(isNorthernHemisphere: false))
    }
}

// MARK: - QA / Release 번들 분리

@Suite("QA 번들 분리 — 데이터 루트 재지정은 QA Bundle ID에서만")
struct QABundleSeparationTests {

    @Test("실제 Bundle ID는 QA 데이터 루트 환경 변수를 무시한다")
    func releaseBundleIgnoresQADataRoot() {
        let env = [SecureFolderStorage.qaDataRootEnvironmentKey: "/tmp/qa-root"]
        let release = SecureFolderStorage.applicationSupportURL(
            appending: "NotchIsland/TextMemory", environment: env, bundleIdentifier: "NTS.Notch-Management")
        #expect(!release.path.hasPrefix("/tmp/qa-root"))
        #expect(release.path.hasSuffix("Application Support/NotchIsland/TextMemory"))
    }

    @Test("QA Bundle ID는 데이터 루트를 격리 폴더로 옮긴다 — 비어 있으면 기본 경로")
    func qaBundleUsesIsolatedDataRoot() {
        let env = [SecureFolderStorage.qaDataRootEnvironmentKey: "/tmp/qa-root"]
        let qa = SecureFolderStorage.applicationSupportURL(
            appending: "NotchIsland/TextMemory", environment: env, bundleIdentifier: "NTS.Notch-Management.qa")
        #expect(qa.path == "/tmp/qa-root/NotchIsland/TextMemory")

        let unset = SecureFolderStorage.applicationSupportURL(
            appending: "NotchIsland/TextMemory", environment: [:], bundleIdentifier: "NTS.Notch-Management.qa")
        #expect(unset.path.hasSuffix("Application Support/NotchIsland/TextMemory"))
    }

    @Test("테스트 호스트(실제 앱 번들)는 QA ID가 아니다")
    func hostBundleIsReleaseIdentifier() {
        #expect(Bundle.main.bundleIdentifier == "NTS.Notch-Management")
    }
}
