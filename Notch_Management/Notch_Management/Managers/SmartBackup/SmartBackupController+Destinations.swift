import AppKit

// MARK: - 백업 위치(대상) 고르기·만들기 (지시서 §5)
//
// 순서: 폴더 고르기 → 평가(자격·볼륨·기존 루트 id·겹침, 쓰지 않음) → 사용자 확인 → 능력 검사(실제로 써 봄) → 루트 id 만들기(없을 때만)
// → 대상 레코드(Bookmark·볼륨 UUID) 저장. 쓸 수 없는 매체는 거부한다. 이미 루트 id가 있는 폴더는 덮어쓰지 않고 그 루트에 연결한다.

/// 고른 폴더의 평가 결과(아직 아무것도 쓰지 않음).
nonisolated struct SmartBackupDestinationCandidate: Equatable, Sendable {
    var root: URL
    var volume: BackupVolumeInfo?
    var eligible: Bool
    var reason: String?
    /// 이미 백업 루트(루트 id 파일이 있음) — 새로 만들지 않고 연결한다.
    var existingIdentity: BackupRootIdentity?
    /// 이 Mac에 이미 저장한 같은 루트.
    var savedDestinationID: String?
    var overlapProblem: String?

    var canProceed: Bool { eligible && volume != nil && overlapProblem == nil }
    var problems: [String] { [reason, overlapProblem, volume == nil ? "볼륨 정보를 읽을 수 없습니다." : nil].compactMap { $0 } }
}

extension SmartBackupController {
    nonisolated static let defaultRootFolderName = "NotchManager_Backup"

    /// 볼륨의 기본 백업 루트("<볼륨>/NotchManager_Backup").
    nonisolated static func defaultRoot(for volume: BackupVolumeInfo) -> URL {
        URL(fileURLWithPath: volume.mountPath, isDirectory: true).appendingPathComponent(defaultRootFolderName, isDirectory: true)
    }

    /// 폴더를 평가한다(읽기만). 완료는 메인에서.
    func evaluateDestination(_ root: URL, completion: @escaping (SmartBackupDestinationCandidate) -> Void) {
        let env = self.env
        let sources = shelfLocations
        let saved = destinations.map(\.destination)
        statusQueue.async {
            let candidate = Self.evaluate(root: root, env: env, sources: sources, saved: saved)
            Self.onMain { completion(candidate) }
        }
    }

    nonisolated static func evaluate(root: URL, env: SmartBackupEnvironment, sources: [URL], saved: [BackupDestination]) -> SmartBackupDestinationCandidate {
        let resolved = URL(fileURLWithPath: BackupRealPath.resolve(root), isDirectory: true)
        let volume = env.volumeInfo(resolved)
        let eligibility = env.rootEligibility(resolved)
        let identity = BackupRootIdentityStore.read(at: resolved)
        let savedID = identity.flatMap { id in saved.first { $0.backupRootID == id.backupRootID }?.id }
        let overlap = BackupOverlap.problem(sources: sources, destinationRoot: resolved)
        return SmartBackupDestinationCandidate(root: resolved, volume: volume, eligible: eligibility.eligible, reason: eligibility.reason,
                                               existingIdentity: identity, savedDestinationID: savedID, overlapProblem: overlap)
    }

    /// 확인 뒤에만: 능력 검사 → (없으면) 루트 id 만들기 → 대상 저장 → 선택. 쓸 수 없으면 거부(루트 id를 만들지 않는다).
    func createDestination(_ candidate: SmartBackupDestinationCandidate, confirmed: Bool,
                           completion: ((Result<BackupDestination, SmartBackupFailure>) -> Void)? = nil) {
        guard confirmed else {
            completion?(.failure(SmartBackupFailure("백업 위치를 만들기 전에 확인이 필요합니다.")))
            return
        }
        guard let store else {
            completion?(.failure(SmartBackupFailure("백업 기록 저장소가 열리지 않았습니다.")))
            return
        }
        guard let started = beginJob(.destination, state: .created, root: candidate.root, cancellable: false, message: "백업 위치 확인 중") else {
            completion?(.failure(SmartBackupFailure("다른 작업이 진행 중입니다.")))
            return
        }
        let env = self.env
        let sources = shelfLocations
        let saved = destinations.map(\.destination)
        queue.async {
            let result = Self.makeDestination(candidate.root, env: env, store: store, sources: sources, saved: saved)
            Self.onMain {
                switch result {
                case .success(let destination):
                    self.finishJob(started.id, state: .completed, message: "백업 위치를 준비했습니다: \(destination.lastKnownVolumeName)/\(destination.rootRelativePath)")
                    self.selectDestination(destination.id)
                    self.refreshStatus()
                case .failure(let failure):
                    self.finishJob(started.id, state: .failed, message: failure.message)
                    self.lastError = failure.message
                }
                completion?(result)
            }
        }
    }

    /// 작업 큐에서: 다시 평가(화면의 판단을 그대로 믿지 않음) → 능력 검사 → 루트 id → 저장.
    nonisolated static func makeDestination(_ root: URL, env: SmartBackupEnvironment, store: BackupStore, sources: [URL],
                                            saved: [BackupDestination]) -> Result<BackupDestination, SmartBackupFailure> {
        let candidate = evaluate(root: root, env: env, sources: sources, saved: saved)
        guard candidate.canProceed, let volume = candidate.volume else {
            return .failure(SmartBackupFailure(candidate.problems.first ?? "이 위치는 백업 대상으로 쓸 수 없습니다."))
        }
        let caps = env.probe(candidate.root, volume)
        guard caps.isUsable else {
            return .failure(SmartBackupFailure("이 매체에는 백업할 수 없습니다: " + (caps.problems.isEmpty ? "쓰기 검사 실패" : caps.problems.joined(separator: " · "))))
        }
        let identity: BackupRootIdentity
        if let existing = candidate.existingIdentity {
            identity = existing
        } else {
            do {
                identity = try BackupRootIdentityStore.create(at: candidate.root, volumeUUID: volume.uuid, createdBy: env.deviceName, now: env.now())
            } catch BackupRootIdentityError.alreadyExists {
                guard let existing = BackupRootIdentityStore.read(at: candidate.root) else {
                    return .failure(SmartBackupFailure("이 폴더의 루트 id 파일을 읽을 수 없습니다 — 덮어쓰지 않습니다."))
                }
                identity = existing
            } catch {
                return .failure(SmartBackupFailure("백업 루트를 만들 수 없습니다: \(describe(error))"))
            }
        }
        let existingID = saved.first { $0.backupRootID == identity.backupRootID }?.id
        let destination = BackupRootIdentityStore.makeDestination(root: candidate.root, identity: identity, volume: volume, capabilities: caps,
                                                                  id: existingID ?? UUID().uuidString, now: env.now())
        do { try store.save(destination, now: env.now()) } catch {
            return .failure(SmartBackupFailure("백업 위치를 저장하지 못했습니다: \(describe(error))"))
        }
        return .success(destination)
    }

    // MARK: 폴더 고르기(NSOpenPanel)

    /// 볼륨 안의 폴더를 고른다(새 폴더 만들기 가능). 다른 볼륨의 폴더를 고르면 nil + 오류.
    func chooseFolder(on volume: BackupVolumeInfo, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: volume.mountPath, isDirectory: true)
        panel.prompt = prompt
        panel.message = "\(volume.name) 안의 폴더를 고르세요."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard BackupRealPath.isSameOrInside(BackupRealPath.resolve(url), volume.mountPath) else {
            lastError = "\(volume.name) 밖의 폴더는 고를 수 없습니다."
            return nil
        }
        return url
    }

    /// /Volumes 아래 폴더를 고른다(검사·복원 원본). 외장 매체 자격은 호출자가 확인한다.
    func chooseVolumeFolder(prompt: String, message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        panel.prompt = prompt
        panel.message = message
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url
    }
}

/// 화면에 그대로 보일 실패 문구.
nonisolated struct SmartBackupFailure: Error, Equatable, Sendable {
    var message: String
    init(_ message: String) { self.message = message }
}
