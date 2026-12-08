import SwiftUI

// MARK: - 새 백업 위치(지시서 §5.1·§5.2) — 외장 볼륨 → 폴더(기본 "<볼륨>/NotchManager_Backup") → 평가 → 명시적 확인 → 만들기

struct DestinationSetupSheet: View {
    @ObservedObject var backup: SmartBackupController
    @Environment(\.dismiss) private var dismiss
    @State private var volume: SmartBackupVolume?
    @State private var candidate: SmartBackupDestinationCandidate?
    @State private var evaluating = false
    @State private var confirm = false
    @State private var creating = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            Text("새 백업 위치").font(DS.Typography.labelLarge)
            Text("외장 저장매체(USB 메모리·외장 SSD/HDD — APFS·exFAT·FAT32)만 고를 수 있습니다. 시동 디스크·내장 디스크·홈 폴더·네트워크 볼륨은 제외합니다.")
                .font(DS.Typography.caption).foregroundStyle(DS.Color.secondary)
            volumeList
            if let volume, volume.eligible { folderChoice(volume) }
            if evaluating { ProgressView("확인 중…").controlSize(.small) }
            if let candidate { candidateCard(candidate) }
            if let failure { SmartBackupNotice(text: failure, icon: "xmark.octagon", color: DS.Color.destructive) }
            Spacer(minLength: 0)
            HStack {
                Button("볼륨 새로 고침") { backup.refreshStatus() }.font(DS.Typography.caption)
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(candidate?.existingIdentity == nil ? "이 위치에 백업 루트 만들기…" : "기존 백업 루트에 연결…") { confirm = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!(candidate?.canProceed ?? false) || creating || backup.isBusy)
            }
        }
        .padding(DS.Spacing.xl)
        .frame(width: 560, height: 520)
        .onAppear { backup.refreshStatus() }
        .confirmationDialog(confirmTitle, isPresented: $confirm) {
            Button(candidate?.existingIdentity == nil ? "만들기" : "연결") { create() }
            Button("취소", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
    }

    private var volumeList: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            Text("저장매체").font(DS.Typography.captionSemibold)
            if backup.volumes.isEmpty { Text("마운트된 볼륨을 읽는 중…").font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary) }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(backup.volumes) { v in
                        Button { select(v) } label: {
                            HStack(spacing: DS.Spacing.s) {
                                Image(systemName: volume?.id == v.id ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(v.eligible ? DS.Color.accent : DS.Color.tertiary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(v.info.name) — \(v.info.fileSystemDescription)").font(DS.Typography.caption)
                                    Text(v.eligible ? "남은 공간 \(SmartBackupFormat.bytes(v.info.availableBytes)) / \(SmartBackupFormat.bytes(v.info.totalBytes))" + (v.info.maxFileSize.map { $0 < (Int64(1) << 40) ? " · 파일 하나 최대 \(SmartBackupFormat.bytes($0))" : "" } ?? "")
                                                    : (v.reason ?? "대상 아님"))
                                        .font(DS.Typography.caption).foregroundStyle(v.eligible ? DS.Color.tertiary : DS.Color.warning)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!v.eligible)
                    }
                }
            }
            .frame(maxHeight: 150)
        }
    }

    private func folderChoice(_ v: SmartBackupVolume) -> some View {
        HStack(spacing: DS.Spacing.s) {
            Button("기본 위치(\(SmartBackupController.defaultRootFolderName))") { evaluate(SmartBackupController.defaultRoot(for: v.info)) }
            Button("다른 폴더 고르기…") {
                if let url = backup.chooseFolder(on: v.info, prompt: "백업 위치로 쓰기") { evaluate(url) }
            }
            Spacer()
        }
        .font(DS.Typography.caption)
    }

    private func candidateCard(_ c: SmartBackupDestinationCandidate) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            SmartBackupStatRow(label: "백업 루트", value: c.root.path)
            if let v = c.volume {
                SmartBackupStatRow(label: "볼륨", value: "\(v.name) · \(v.fileSystemDescription)")
                SmartBackupStatRow(label: "남은 공간", value: SmartBackupFormat.bytes(v.availableBytes))
            }
            if let existing = c.existingIdentity {
                SmartBackupNotice(text: "이미 백업 루트입니다(루트 id \(existing.backupRootID.prefix(8))…, \(SmartBackupFormat.date(existing.createdAt))) — 새로 만들지 않고 연결합니다." + (c.savedDestinationID != nil ? " 이 Mac에 이미 저장된 위치입니다." : ""),
                                  icon: "link", color: DS.Color.accent)
            }
            ForEach(c.problems, id: \.self) { SmartBackupNotice(text: $0, icon: "xmark.octagon", color: DS.Color.destructive) }
        }
        .padding(DS.Spacing.s)
        .glassSurface(cornerRadius: DS.Radius.surface)
    }

    private var confirmTitle: String { candidate?.existingIdentity == nil ? "이 위치에 백업 루트를 만들까요?" : "기존 백업 루트에 연결할까요?" }

    private var confirmMessage: String {
        guard let c = candidate else { return "" }
        let base = "\(c.root.path)\n\n먼저 작은 검사 파일을 써서 쓰기·이름 바꾸기·다시 읽기·동기화를 확인하고 지웁니다. 쓸 수 없으면 거부합니다."
        return c.existingIdentity == nil ? base + " 확인되면 BackupMetadata/backup_root.json(루트 id)을 만듭니다 — 이름이 같은 다른 매체와 구분하는 데 씁니다."
            : base + " 기존 루트 id는 덮어쓰지 않습니다."
    }

    private func select(_ v: SmartBackupVolume) {
        volume = v
        candidate = nil
        failure = nil
    }

    private func evaluate(_ url: URL) {
        evaluating = true
        failure = nil
        backup.evaluateDestination(url) { result in
            candidate = result
            evaluating = false
        }
    }

    private func create() {
        guard let c = candidate else { return }
        creating = true
        backup.createDestination(c, confirmed: true) { result in
            creating = false
            switch result {
            case .success: dismiss()
            case .failure(let f): failure = f.message
            }
        }
    }
}
