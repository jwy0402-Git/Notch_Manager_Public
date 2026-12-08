import SwiftUI
import ApplicationServices

// MARK: - Date helpers (module-scoped)
// Phase C5: phase별 하위 뷰 파일(WorkspaceRestoreBrowser/Preview)에서 공유하므로 internal.

let snapshotFileFmt: DateFormatter = {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"; return f
}()

let snapshotDisplayFmt: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "ko_KR")
    f.dateStyle = .short; f.timeStyle = .medium
    return f
}()

func dateFromSnapshotURL(_ url: URL) -> Date? {
    let name = url.deletingPathExtension().lastPathComponent
    guard name.hasPrefix("snapshot_") else { return nil }
    return snapshotFileFmt.date(from: String(name.dropFirst(9)))
}

// MARK: - WorkspaceRestoreView
// 복원 phase에 따라 하위 뷰로 라우팅하는 진입점.
// 각 phase별 뷰는 WorkspaceRestore{Browser,Preview,Progress,Result}.swift로 분리되어 있다.

struct WorkspaceRestoreView: View {
    @ObservedObject var vm: RestoreViewModel

    var body: some View {
        Group {
            switch vm.phase {
            case .idle, .saving:
                SnapshotBrowserView(vm: vm)
            case .previewing(let snap, let plan):
                SnapshotPreviewView(vm: vm, snapshot: snap, plan: plan)
            case .preparing(_, _, let progress):
                PreparationProgressView(progress: progress)
            case .executing:
                RestoreProgressView(vm: vm)
            case .completed(let plan):
                RestoreResultView(vm: vm, plan: plan)
            }
        }
        .onAppear {
            vm.loadSnapshots()
            Task { await vm.checkScreenRecording() }
        }
    }
}
