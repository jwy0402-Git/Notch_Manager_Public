import AppKit
import Foundation

// MARK: - Smart Backup 주입 가능한 의존성
//
// 앱은 실제 볼륨·NSWorkspace 알림·휴지통을 쓰고, 시험은 임시 폴더를 "외장 볼륨"으로 보이게 바꿔 끼운다
// (임시 폴더는 내장 디스크라 실제 자격 검사·루트 찾기가 거부하기 때문). 모든 클로저는 작업 큐에서도 부른다(@Sendable).

nonisolated struct SmartBackupEnvironment: @unchecked Sendable {
    /// 마운트된 볼륨.
    var volumes: @Sendable () -> [BackupVolumeInfo]
    /// 볼륨이 백업 대상이 될 수 있는지(이유).
    var eligibility: @Sendable (BackupVolumeInfo) -> (eligible: Bool, reason: String?)
    /// 고른 폴더(아직 없어도 됨)가 백업 루트·검사 대상이 될 수 있는지(홈 폴더 안·내장 디스크 제외).
    var rootEligibility: @Sendable (URL) -> (eligible: Bool, reason: String?)
    /// 경로를 담은 볼륨.
    var volumeInfo: @Sendable (URL) -> BackupVolumeInfo?
    /// 대상 찾기 + 루트 id 확인 + 볼륨 변경 경고.
    var check: @Sendable (BackupDestination, [BackupVolumeInfo]?) -> BackupDestinationCheck
    /// 대상 폴더에 실제로 써 보는 능력 검사.
    var probe: @Sendable (URL, BackupVolumeInfo) -> BackupCapabilities
    /// 휴지통(정리·복원 덮어쓰기).
    var trash: any BackupTrash
    /// 마운트·분리 알림(NSWorkspace의 알림 센터).
    var workspaceCenter: NotificationCenter
    var now: @Sendable () -> Date
    /// 루트 id 파일의 createdBy.
    var deviceName: String

    @MainActor static var live: SmartBackupEnvironment {
        SmartBackupEnvironment(
            volumes: { BackupVolumes.mounted() },
            eligibility: { BackupVolumes.eligibility($0) },
            rootEligibility: { BackupVolumes.eligibility(destinationRoot: $0) },
            volumeInfo: { BackupVolumes.info(for: $0) },
            check: { BackupRootIdentityStore.check(destination: $0, volumes: $1) },
            probe: { BackupCapabilityProbe.probe(root: $0, volume: $1) },
            trash: SystemBackupTrash(),
            workspaceCenter: NSWorkspace.shared.notificationCenter,
            now: { Date() },
            deviceName: Host.current().localizedName ?? "Mac")
    }
}
