import Foundation

// MARK: - DustVariant

enum DustVariant: String, Equatable {
    case curious
    case sunnyHappy
    case beachCool
    case surfing
    case gym
    case windy
    case rainyUmbrella
    case rainyRest
    case rainySerious

    var imageName: String {
        switch self {
        case .curious:       return "dust_curious"
        case .sunnyHappy:    return "dust_sunny_happy"
        case .beachCool:     return "dust_beach_cool"
        case .surfing:       return "dust_surfing"
        case .gym:           return "dust_gym"
        case .windy:         return "dust_windy"
        case .rainyUmbrella: return "dust_rainy_umbrella"
        case .rainyRest:     return "dust_rainy_rest"
        case .rainySerious:  return "dust_rainy_serious"
        }
    }

    var label: String {
        switch self {
        case .curious:       return "궁금해요"
        case .sunnyHappy:    return "신나요!"
        case .beachCool:     return "여유로워요"
        case .surfing:       return "타고 있어요!"
        case .gym:           return "힘들어요..."
        case .windy:         return "위험해요!"
        case .rainyUmbrella: return "비와도 괜찮아요"
        case .rainyRest:     return "비가 좋아요"
        case .rainySerious:  return "조심해요..."
        }
    }

    var sublabel: String {
        switch self {
        case .curious:       return "뭔가 재밌을 것 같아!"
        case .sunnyHappy:    return "맑은 날, 메모리 여유"
        case .beachCool:     return "완전 편안한 상태"
        case .surfing:       return "메모리 열심히 쓰는 중"
        case .gym:           return "메모리 압박 주의"
        case .windy:         return "메모리 부족 경고"
        case .rainyUmbrella: return "비 와도 메모리 정상"
        case .rainyRest:     return "비 속에서 여유 있음"
        case .rainySerious:  return "폭우 + 메모리 주의"
        }
    }
}

// MARK: - DustEvent

enum DustEvent: Equatable {
    case hover
    // AI 인터랙션 이벤트
    case clapDetected       // 박수 감지 → 귀 기울이는 표정
    case listeningActive    // 음성 대기 중 → 긴장한 표정
    case commandExecuting   // 자동화 실행 중 → 신난 표정
    case commandSuccess     // 실행 성공 → 밝은 표정
    case commandFailure     // 실행 실패 → 당황한 표정
    // 워크스페이스 복원 이벤트
    case restoreAvailable   // 복원 가능(미리보기) → 궁금한 표정 + Open Restore Panel
    case restoring          // 복원 진행 중 → 집중한 표정
    case restoreCompleted   // 복원 완료 → 밝은 표정
}

// MARK: - DustVariantResolver

struct DustVariantResolver {

    static func resolve(
        ramState: DustState,
        weather: WeatherCondition,
        event: DustEvent?
    ) -> DustVariant {

        // 1순위: 이벤트 (transient)
        if let event {
            switch event {
            case .hover:             return .curious
            case .clapDetected:      return .curious
            case .listeningActive:   return .curious
            case .commandExecuting:  return .surfing
            case .commandSuccess:    return .sunnyHappy
            case .commandFailure:    return .gym
            case .restoreAvailable:  return .curious
            case .restoring:         return .surfing
            case .restoreCompleted:  return .sunnyHappy
            }
        }

        // 2순위: RAM 압박 (날씨 무관)
        switch ramState {
        case .panic:    return .windy
        case .stressed: return .gym
        case .busy:     return .surfing
        default:        break   // serene / idle → 날씨로 결정
        }

        // 3순위: 날씨 × RAM (serene/idle)
        switch weather {
        case .thunderstorm, .heavyRain:
            return .rainySerious
        case .rain, .drizzle, .snow:
            return ramState == .serene ? .rainyRest : .rainyUmbrella
        case .clear, .partlyCloudy:
            return ramState == .serene ? .beachCool : .sunnyHappy
        default:    // cloudy, fog, unknown
            return .sunnyHappy
        }
    }
}

// MARK: - DustVariant + 프레임 애니메이션

extension DustVariant {

    /// 프레임 이미지 배열. 1장이면 호흡 애니메이션, 2장 이상이면 순차 재생.
    /// 모션 이미지 제공 후 해당 case의 배열에 에셋 이름을 추가하면 자동으로 전환됨.
    var frameNames: [String] {
        switch self {
        // case .gym: return ["dust_gym_f1", "dust_gym_f2", "dust_gym_f3"]
        default: return [imageName]
        }
    }

    /// 프레임 재생 속도 (FPS)
    var animationFPS: Double {
        switch self {
        case .windy:         return 10.0
        case .gym, .surfing: return 8.0
        default:             return 6.0
        }
    }
}
