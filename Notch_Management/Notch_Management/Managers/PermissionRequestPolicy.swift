import Foundation

enum PermissionAuthorizationState: Equatable {
    case authorized
    case denied
    case restricted
    case notDetermined
}

enum PermissionRequestPolicy {
    static func shouldRequest(_ state: PermissionAuthorizationState) -> Bool {
        state == .notDetermined
    }
}
