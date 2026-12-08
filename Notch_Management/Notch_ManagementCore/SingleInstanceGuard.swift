import Darwin
import Foundation

enum SingleInstancePolicy {
    /// 단일 인스턴스 락을 강제할지 판단한다. 현재 프로세스 판정을 그대로 쓴다.
    ///
    /// 런타임 판정(환경 변수·XCTest 런타임 조회)은 `LaunchPolicy`가 유일하게 소유한다.
    /// 이 타입은 호출부 편의를 위한 얇은 위임 계층이다.
    static func shouldEnforce(mode: RuntimeMode = LaunchPolicy.current) -> Bool {
        LaunchPolicy.enforcesSingleInstance(mode)
    }

    /// 판정 입력을 직접 주입하는 경로 — 테스트에서 사용한다.
    static func shouldEnforce(
        environment: [String: String],
        isXCTestRuntimeLoaded: Bool
    ) -> Bool {
        LaunchPolicy.enforcesSingleInstance(
            LaunchPolicy.mode(
                environment: environment,
                isXCTestRuntimeLoaded: isXCTestRuntimeLoaded
            )
        )
    }
}

final class SingleInstanceGuard {
    private let fileDescriptor: Int32

    convenience init?(identifier: String) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotchIsland", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.init(lockURL: folder.appendingPathComponent("\(identifier).lock"))
    }

    init?(lockURL: URL) {
        let descriptor = Darwin.open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(descriptor)
            return nil
        }

        fileDescriptor = descriptor
        let pidText = "\(ProcessInfo.processInfo.processIdentifier)\n"
        ftruncate(descriptor, 0)
        _ = pidText.withCString { pointer in
            Darwin.write(descriptor, pointer, strlen(pointer))
        }
    }

    deinit {
        flock(fileDescriptor, LOCK_UN)
        Darwin.close(fileDescriptor)
    }
}
