import Foundation

// MARK: - NotchBridge 오류 코드 (계약 §7)

nonisolated enum BridgeErrorCode: String, Codable, CaseIterable, Sendable {
    case deviceNotFound = "DEVICE_NOT_FOUND"
    case deviceOffline = "DEVICE_OFFLINE"
    case networkUnreachable = "NETWORK_UNREACHABLE"
    case permissionDenied = "PERMISSION_DENIED"
    case connectionRejected = "CONNECTION_REJECTED"
    case tlsVerificationFailed = "TLS_VERIFICATION_FAILED"
    case protocolIncompatible = "PROTOCOL_INCOMPATIBLE"
    case transferInterrupted = "TRANSFER_INTERRUPTED"
    case transferCancelled = "TRANSFER_CANCELLED"
    case fileNotFound = "FILE_NOT_FOUND"
    case fileAccessRevoked = "FILE_ACCESS_REVOKED"
    case storageInsufficient = "STORAGE_INSUFFICIENT"
    case checksumMismatch = "CHECKSUM_MISMATCH"
    case portConflict = "PORT_CONFLICT"
    case signingFailed = "SIGNING_FAILED"
    case buildFailed = "BUILD_FAILED"

    /// 사용자에게 보여 줄 설명.
    var message: String {
        switch self {
        case .deviceNotFound:        return "기기를 찾지 못했습니다"
        case .deviceOffline:         return "기기가 응답하지 않습니다"
        case .networkUnreachable:    return "같은 Wi-Fi에 연결되어 있지 않습니다"
        case .permissionDenied:      return "로컬 네트워크 또는 파일 접근 권한이 없습니다"
        case .connectionRejected:    return "상대 기기가 전송을 거절했습니다"
        case .tlsVerificationFailed: return "기기 인증서가 등록된 지문과 다릅니다"
        case .protocolIncompatible:  return "지원하지 않는 프로토콜 버전입니다"
        case .transferInterrupted:   return "전송이 중간에 끊겼습니다"
        case .transferCancelled:     return "전송을 취소했습니다"
        case .fileNotFound:          return "원본 파일이 없습니다"
        case .fileAccessRevoked:     return "파일 접근 권한이 만료되었습니다"
        case .storageInsufficient:   return "저장 공간이 부족합니다"
        case .checksumMismatch:      return "받은 파일이 원본과 다릅니다(SHA-256 불일치)"
        case .portConflict:          return "수신 포트를 열 수 없습니다"
        case .signingFailed:         return "서명에 실패했습니다"
        case .buildFailed:           return "빌드에 실패했습니다"
        }
    }

    /// 사용자가 할 수 있는 다음 행동.
    var recovery: String {
        switch self {
        case .deviceNotFound, .deviceOffline:
            return "두 기기가 같은 Wi-Fi인지, Galaxy에서 NotchBridge 수신이 켜져 있는지 확인하세요"
        case .networkUnreachable:
            return "Wi-Fi 연결을 확인한 뒤 다시 시도하세요"
        case .permissionDenied:
            return "시스템 설정 › 개인정보 보호 및 보안 › 로컬 네트워크에서 허용하세요"
        case .connectionRejected:
            return "상대 기기에서 수락한 뒤 다시 보내세요"
        case .tlsVerificationFailed:
            return "기기 신뢰를 해제하고 다시 연결해 지문을 확인하세요"
        case .protocolIncompatible:
            return "상대 앱을 최신 버전으로 업데이트하세요"
        case .transferInterrupted, .checksumMismatch:
            return "다시 시도를 누르면 실패한 파일만 다시 보냅니다"
        case .transferCancelled:
            return "필요하면 다시 보내세요"
        case .fileNotFound, .fileAccessRevoked:
            return "파일을 다시 추가한 뒤 보내세요"
        case .storageInsufficient:
            return "저장 공간을 확보한 뒤 다시 시도하세요"
        case .portConflict:
            return "같은 포트를 쓰는 앱(LocalSend 데스크톱 등)을 종료하세요"
        case .signingFailed, .buildFailed:
            return "빌드 로그를 확인하세요"
        }
    }

    /// 수신기 HTTP 상태 → 송신 측 오류.
    static func fromReceiverStatus(_ status: Int) -> BridgeErrorCode? {
        switch status {
        case 200, 204: return nil
        case 401, 403: return .connectionRejected
        case 400, 404, 405: return .protocolIncompatible
        case 409:      return .connectionRejected
        case 422:      return .checksumMismatch
        case 429:      return .connectionRejected
        case 500:      return .storageInsufficient
        default:       return .transferInterrupted
        }
    }
}

nonisolated struct BridgeError: Error, Equatable, Sendable {
    let code: BridgeErrorCode
    let detail: String?

    init(_ code: BridgeErrorCode, detail: String? = nil) {
        self.code = code
        self.detail = detail
    }

    /// URL 오류를 계약 코드로 바꾼다.
    static func from(urlError: URLError) -> BridgeError {
        switch urlError.code {
        case .cancelled:
            return BridgeError(.transferCancelled)
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return BridgeError(.networkUnreachable, detail: urlError.code.rawValue.description)
        case .cannotConnectToHost, .cannotFindHost, .timedOut, .dnsLookupFailed:
            return BridgeError(.deviceOffline, detail: urlError.code.rawValue.description)
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired,
             .secureConnectionFailed:
            return BridgeError(.tlsVerificationFailed, detail: urlError.code.rawValue.description)
        case .fileDoesNotExist, .noPermissionsToReadFile:
            return BridgeError(.fileNotFound)
        default:
            return BridgeError(.transferInterrupted, detail: urlError.code.rawValue.description)
        }
    }
}
