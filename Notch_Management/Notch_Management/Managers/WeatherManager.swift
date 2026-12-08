import Foundation
import CoreLocation
import Combine

// MARK: - WeatherCondition

enum WeatherCondition: String {
    case clear         // 맑음
    case partlyCloudy  // 구름 조금
    case cloudy        // 흐림
    case fog           // 안개
    case drizzle       // 이슬비
    case rain          // 비
    case heavyRain     // 폭우
    case snow          // 눈
    case thunderstorm  // 천둥번개
    case unknown

    /// SF Symbol 이름
    var sfSymbol: String {
        switch self {
        case .clear:        return "sun.max.fill"
        case .partlyCloudy: return "cloud.sun.fill"
        case .cloudy:       return "cloud.fill"
        case .fog:          return "cloud.fog.fill"
        case .drizzle:      return "cloud.drizzle.fill"
        case .rain:         return "cloud.rain.fill"
        case .heavyRain:    return "cloud.heavyrain.fill"
        case .snow:         return "cloud.snow.fill"
        case .thunderstorm: return "cloud.bolt.rain.fill"
        case .unknown:      return "questionmark.circle"
        }
    }

    /// 한국어 설명
    var label: String {
        switch self {
        case .clear:        return "맑음"
        case .partlyCloudy: return "구름 조금"
        case .cloudy:       return "흐림"
        case .fog:          return "안개"
        case .drizzle:      return "이슬비"
        case .rain:         return "비"
        case .heavyRain:    return "폭우"
        case .snow:         return "눈"
        case .thunderstorm: return "천둥번개"
        case .unknown:      return "알 수 없음"
        }
    }

    /// WMO Weather Interpretation Code (Open-Meteo) → WeatherCondition 변환
    static func from(wmoCode: Int) -> WeatherCondition {
        switch wmoCode {
        case 0:           return .clear
        case 1, 2:        return .partlyCloudy
        case 3:           return .cloudy
        case 45, 48:      return .fog
        case 51, 53, 55:  return .drizzle
        case 61, 63:      return .rain
        case 65, 80, 81, 82: return .heavyRain
        case 71, 73, 75, 77, 85, 86: return .snow
        case 95, 96, 99: return .thunderstorm
        default:          return .unknown
        }
    }
}

// MARK: - Season

enum Season: String, Codable, CaseIterable {
    case spring = "봄"
    case summer = "여름"
    case autumn = "가을"
    case winter = "겨울"

    var sfSymbol: String {
        switch self {
        case .spring: return "leaf.fill"
        case .summer: return "sun.max.fill"
        case .autumn: return "wind"
        case .winter: return "snowflake"
        }
    }

    /// 위도(latitude)와 월(month) 기준 계절 결정
    static func current(latitude: Double) -> Season {
        current(isNorthernHemisphere: latitude >= 0)
    }

    /// 반구와 월 기준 계절 결정 — 위치 권한 없이도 쓸 수 있다.
    static func current(isNorthernHemisphere isNorthern: Bool, date: Date = Date()) -> Season {
        let month = Calendar.current.component(.month, from: date)
        switch month {
        case 3, 4, 5:    return isNorthern ? .spring : .autumn
        case 6, 7, 8:    return isNorthern ? .summer : .winter
        case 9, 10, 11:  return isNorthern ? .autumn : .spring
        default:         return isNorthern ? .winter : .summer
        }
    }

    /// 위치 없이 쓰는 기본 반구 — 지역 설정 국가 코드로 추정한다(남반구 국가만 구분, 모르면 북반구).
    static func defaultIsNorthernHemisphere(
        regionCode: String? = (Locale.current as NSLocale).object(forKey: .countryCode) as? String
    ) -> Bool {
        guard let code = regionCode?.uppercased() else { return true }
        return !southernHemisphereRegions.contains(code)
    }

    private static let southernHemisphereRegions: Set<String> = [
        "AU", "NZ", "AR", "CL", "UY", "PY", "BO", "PE", "BR", "ZA", "NA", "BW",
        "ZW", "MZ", "MG", "LS", "SZ", "ZM", "MW", "AO", "FJ", "PG",
    ]
}

// MARK: - Open-Meteo Response Model

private struct OpenMeteoResponse: Codable {
    struct Current: Codable {
        let temperature_2m: Double
        let weather_code: Int
    }
    let current: Current
}

// MARK: - Location Authorization

/// 위치 권한 조회·요청 경계. `CLLocationManager`는 생성하는 순간 locationd에 클라이언트로 등록되고,
/// 서명 요구사항(designated requirement)이 바뀐 빌드가 등록하면 저장된 권한이 초기화된다 —
/// 그래서 관리자는 사용자가 날씨를 켰을 때만 만들고, 테스트는 가짜를 주입한다.
protocol LocationAuthorizationClient: AnyObject {
    var authorizationStatus: CLAuthorizationStatus { get }
    var delegate: CLLocationManagerDelegate? { get set }
    var desiredAccuracy: CLLocationAccuracy { get set }
    func requestWhenInUseAuthorization()
    func requestLocation()
}

extension CLLocationManager: LocationAuthorizationClient {}

/// OS가 결정한 위치 권한 — 앱 내부 요청 진행 상태(`LocationRequestState`)와 구분한다.
enum LocationPermission: Equatable {
    case notDetermined, authorized, denied, restricted

    init(_ status: CLAuthorizationStatus) {
        switch status {
        case .authorizedAlways, .authorizedWhenInUse: self = .authorized
        case .denied:                                 self = .denied
        case .restricted:                             self = .restricted
        default:                                      self = .notDetermined
        }
    }
}

/// 이번 실행 세션에서 앱이 권한 요청을 보냈는지 — 같은 세션에서 프롬프트를 다시 띄우지 않는다.
enum LocationRequestState: Equatable {
    case idle        // 요청한 적 없음
    case requesting  // 프롬프트 응답 대기 중
    case completed   // 사용자가 허용 또는 거부함
}

/// 시스템 탭 날씨 행에 보여 줄 상태 — 권한·요청·데이터를 한 값으로 묶는다.
enum WeatherDisplayState: Equatable {
    case off
    case needsPermission    // 켜져 있지만 이번 실행에서 아직 요청하지 않음(재실행 후 미결정) — 요청 버튼
    case awaitingResponse   // 권한 대화상자 응답 대기
    case denied
    case restricted
    case loading
    case ready(WeatherCondition, temperature: Double)
    case failed(String)
}

// MARK: - WeatherManager

/// 날씨·계절 상태. 위치 권한은 사용자가 날씨 반영을 켰을 때만 요청한다(기본 꺼짐) —
/// 앱 실행이나 화면 표시만으로는 위치 관리자를 만들지도, 권한을 요청하지도 않는다.
class WeatherManager: NSObject, ObservableObject, CLLocationManagerDelegate {

    static let enabledKey = "weather.locationEnabled"

    @Published var condition:    WeatherCondition = .clear
    @Published var temperature:  Double?           = nil   // °C
    @Published var season:       Season            = .current(isNorthernHemisphere: Season.defaultIsNorthernHemisphere())
    @Published var isLoading:    Bool              = false
    @Published var authorized:   Bool              = false
    @Published var errorMessage: String?           = nil
    @Published private(set) var isEnabled: Bool
    /// 위치 관리자를 만들기 전에는 nil — 조회 자체가 등록이므로 꺼져 있으면 알 수 없는 상태로 둔다.
    @Published private(set) var permission: LocationPermission?
    @Published private(set) var requestState: LocationRequestState = .idle

    private let defaults: UserDefaults
    private let makeClient: () -> LocationAuthorizationClient
    private var client: LocationAuthorizationClient?
    private var isFetchingLocation = false
    /// 마지막 위치 요청 시각 — 시스템 탭을 열 때마다 위치·네트워크를 쓰지 않도록 갱신 주기를 둔다.
    private var lastLocationAttempt: Date?

    init(defaults: UserDefaults = .standard,
         makeClient: @escaping () -> LocationAuthorizationClient = { CLLocationManager() }) {
        self.defaults = defaults
        self.makeClient = makeClient
        self.isEnabled = defaults.bool(forKey: Self.enabledKey)
        super.init()
    }

    // MARK: 사용자 opt-in

    /// 사용자가 날씨 반영을 켜거나 끈다. 켤 때만 위치 권한을 요청한다.
    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        if enabled {
            requestWeatherUpdate()
        } else {
            resetWeatherData()
        }
    }

    /// 앱 시작·시스템 탭 표시 때 호출 — 켜져 있고 이미 허용된 경우에만 갱신한다. 프롬프트를 띄우지 않는다.
    /// `maxAge` 안에 이미 시도했으면 건너뛴다.
    func refreshIfAuthorized(maxAge: TimeInterval = 0, now: Date = Date()) {
        guard isEnabled else { return }
        if maxAge > 0, let last = lastLocationAttempt, now.timeIntervalSince(last) < maxAge { return }
        let client = ensureClient()
        updatePermission(client.authorizationStatus)
        if permission == .authorized { fetchLocation(using: client, now: now) }
    }

    var displayState: WeatherDisplayState {
        guard isEnabled else { return .off }
        switch permission {
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        case .notDetermined, nil:
            return requestState == .requesting ? .awaitingResponse : .needsPermission
        case .authorized:
            if let temperature { return .ready(condition, temperature: temperature) }
            if let errorMessage, !isLoading { return .failed(errorMessage) }
            return .loading
        }
    }

    /// 사용자 동작(토글·다시 시도)에서만 호출한다. 미결정이면 세션당 한 번만 요청하고,
    /// 거부·제한이면 다시 요청하지 않는다(시스템 설정 안내만 남김).
    func requestWeatherUpdate() {
        guard isEnabled else { return }
        let client = ensureClient()
        updatePermission(client.authorizationStatus)
        switch permission {
        case .notDetermined:
            guard requestState == .idle else { return }
            requestState = .requesting
            client.requestWhenInUseAuthorization()
        case .authorized:
            fetchLocation(using: client)
        case .denied, .restricted, nil:
            break
        }
    }

    // MARK: 권한 상태

    /// 권한 변경 수신 — 꺼져 있어도 결정은 기록하고(대기 중이던 요청의 응답), 켜져 있을 때만 위치를 가져온다.
    func handleAuthorizationChange(_ status: CLAuthorizationStatus) {
        guard let client else { return }
        updatePermission(status)
        if isEnabled, permission == .authorized { fetchLocation(using: client) }
    }

    private func updatePermission(_ status: CLAuthorizationStatus) {
        let next = LocationPermission(status)
        permission = next
        authorized = next == .authorized
        if next != .notDetermined, requestState == .requesting {
            requestState = .completed
        }
        switch next {
        case .denied:
            errorMessage = "위치 권한이 거부되어 있습니다. 시스템 설정 › 개인정보 보호 및 보안 › 위치 서비스에서 허용할 수 있습니다."
        case .restricted:
            errorMessage = "이 Mac에서는 위치 서비스가 제한되어 있습니다."
        case .notDetermined, .authorized:
            break
        }
    }

    private func ensureClient() -> LocationAuthorizationClient {
        if let client { return client }
        let created = makeClient()
        created.desiredAccuracy = kCLLocationAccuracyKilometer
        created.delegate = self
        client = created
        return created
    }

    /// 끄면 날씨 표시만 기본값으로 되돌린다. 위치 관리자는 세션 동안 유지한다 — 권한 대화상자가 떠 있는 동안
    /// 관리자를 놓으면 사용자의 응답이 사라진 클라이언트 앞으로 가 적용되지 않는다(2026-10-31 실측).
    private func resetWeatherData() {
        isFetchingLocation = false
        isLoading = false
        condition = .clear
        temperature = nil
        errorMessage = nil
    }

    private func fetchLocation(using client: LocationAuthorizationClient, now: Date = Date()) {
        guard !isFetchingLocation else { return }
        isFetchingLocation = true
        lastLocationAttempt = now
        isLoading = true
        errorMessage = nil
        client.requestLocation()
    }

    /// 위치 요청 실패 — 다음 사용자 동작이나 갱신 주기에 다시 시도할 수 있게 진행 상태를 푼다.
    func locationRequestDidFail() {
        isFetchingLocation = false
        isLoading = false
        errorMessage = "위치를 가져오지 못했습니다."
    }

    // MARK: CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        handleAuthorizationChange(manager.authorizationStatus)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        isFetchingLocation = false
        guard isEnabled, let loc = locations.last else { return }
        season = Season.current(latitude: loc.coordinate.latitude)
        fetchWeather(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.locationRequestDidFail()
        }
    }
    // MARK: Open-Meteo 무료 API (API 키 불필요)

    private func fetchWeather(lat: Double, lon: Double) {
        let urlStr = "https://api.open-meteo.com/v1/forecast"
            + "?latitude=\(lat)&longitude=\(lon)"
            + "&current=temperature_2m,weather_code"
            + "&timezone=auto"

        guard let url = URL(string: urlStr) else { return }

        isLoading = true
        errorMessage = nil

        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isEnabled else { return }
                self.isLoading = false

                if let error = error {
                    self.errorMessage = "날씨 데이터 오류: \(error.localizedDescription)"
                    return
                }
                guard let data = data,
                      let resp = try? JSONDecoder().decode(OpenMeteoResponse.self, from: data)
                else {
                    self.errorMessage = "날씨 데이터 파싱 실패"
                    return
                }
                self.temperature = resp.current.temperature_2m
                self.condition   = WeatherCondition.from(wmoCode: resp.current.weather_code)
            }
        }.resume()
    }
}
