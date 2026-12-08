import Foundation
import Testing

// Handoff 도구는 외부 에이전트가 사용자 디스크에 무언가를 남기는 **첫 경로**다.
// 그래서 여기서 검증하는 것은 "저장이 되는가"보다 "쓰지 말아야 할 때 쓰지 않는가"다.
//   - 확인 없이 쓰지 않는가
//   - 이미 있는 산출물을 덮어쓰지 않는가
//   - 저장소 디렉터리를 벗어나지 않는가
//   - 캡처가 없을 때 빈 아티팩트를 남기지 않는가

private func temporaryStore() -> (HandoffArtifactStore, URL) {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("handoff-tool-tests-\(UUID().uuidString)", isDirectory: true)
    return (HandoffArtifactStore(directory: directory), directory)
}

private func runtime(
    store: HandoffArtifactStore,
    gate: any ToolConfirmationGate = ApprovingToolConfirmationGate()
) -> ToolRuntime {
    let value = ToolRuntime(confirmationGate: gate)
    try! value.register(contentsOf: ToolRuntime.handoffTools(store: store))
    return value
}

private func context(
    capture: CaptureReference? = ProviderFixture.capture(),
    byID: [String: CaptureReference] = [:]
) -> AgentContext {
    AgentContext.personalEdition(
        providers: ProviderFixture.fullyStubbed().replacing(
            screenshot: MockScreenshotProvider(latest: capture, byID: byID)
        )
    )
}

// MARK: - 광고

@Suite("Handoff 도구 — 무엇을 광고하는가")
struct HandoffToolAdvertisementTests {

    @Test("두 도구가 등록되고 handoff 범주로 광고된다")
    func toolsAreAdvertised() {
        let (store, _) = temporaryStore()
        let descriptors = runtime(store: store).tools(availableIn: .personalEdition)

        #expect(Set(descriptors.map(\.name)) == ["handoff.save", "handoff.list"])
        #expect(descriptors.allSatisfy { $0.category == .handoff })
    }

    @Test("저장은 확인을 요구하고 조회는 요구하지 않는다")
    func onlyWritingConfirms() {
        let (store, _) = temporaryStore()
        let byName = Dictionary(
            uniqueKeysWithValues: runtime(store: store)
                .tools(availableIn: .personalEdition).map { ($0.name, $0) }
        )

        #expect(byName["handoff.save"]?.confirmationPolicy == .oncePerSession)
        #expect(byName["handoff.list"]?.confirmationPolicy == .notRequired)
    }

    @Test("Handoff 읽기·쓰기 모두 샌드박스와 양립한다 — 앱 전용 디렉터리에만 쌓인다")
    func handoffCapabilitiesAreSandboxCompatible() {
        #expect(EditionCapability.handoffWrite.isSandboxCompatible)
        #expect(EditionCapability.handoffRead.isSandboxCompatible)
        #expect(EditionCapabilities.publicEdition.supports(.handoffWrite))
    }

    @Test("조회와 저장은 다른 capability 를 요구한다 — 읽기만 허용하는 형상이 가능해야 한다")
    func readAndWriteAreSeparateCapabilities() {
        let (store, _) = temporaryStore()
        let byName = Dictionary(
            uniqueKeysWithValues: runtime(store: store)
                .tools(availableIn: .personalEdition).map { ($0.name, $0) }
        )

        #expect(byName["handoff.save"]?.requiredCapability == .handoffWrite)
        #expect(byName["handoff.list"]?.requiredCapability == .handoffRead)
    }
}

// MARK: - 저장

@Suite("Handoff 저장 — 남길 것을 남긴다")
struct HandoffSaveToolTests {

    @Test("캡처와 메모를 아티팩트로 남긴다")
    func savesArtifact() async throws {
        let (store, _) = temporaryStore()
        let outcome = try await runtime(store: store).invoke(
            "handoff.save",
            arguments: ["id": .string("result-1"), "note": .string("버튼 정렬을 고쳤다")],
            in: context()
        )

        #expect(outcome.isError == false)
        #expect(outcome.value.objectValue?["id"]?.stringValue == "result-1")
        #expect(store.exists(id: "result-1"))

        let saved = try store.load(id: "result-1")
        #expect(saved.note == "버튼 정렬을 고쳤다")
        #expect(saved.capture.id == "cap-1")
    }

    @Test("captureID 를 주면 그 캡처를 남긴다")
    func savesRequestedCapture() async throws {
        let (store, _) = temporaryStore()
        let wanted = ProviderFixture.capture(id: "wanted", path: "/tmp/wanted.png")

        _ = try await runtime(store: store).invoke(
            "handoff.save",
            arguments: ["id": .string("a1"), "captureID": .string("wanted")],
            in: context(capture: ProviderFixture.capture(id: "latest"), byID: ["wanted": wanted])
        )

        #expect(try store.load(id: "a1").capture.id == "wanted")
    }

    @Test("저장된 파일은 보관 디렉터리 안에 있다")
    func savesInsideStoreDirectory() async throws {
        let (store, directory) = temporaryStore()
        let outcome = try await runtime(store: store).invoke(
            "handoff.save", arguments: ["id": .string("inside")], in: context()
        )

        let path = outcome.value.objectValue?["path"]?.stringValue ?? ""
        #expect(path.hasPrefix(directory.standardizedFileURL.path))
    }
}

// MARK: - 쓰지 말아야 할 때

@Suite("Handoff 저장 — 쓰지 말아야 할 때 쓰지 않는다")
struct HandoffSaveRefusalTests {

    @Test("사용자가 승인하지 않으면 파일을 만들지 않는다")
    func deniedConfirmationWritesNothing() async throws {
        let (store, _) = temporaryStore()
        let outcome = try await runtime(store: store, gate: DenyingToolConfirmationGate()).invoke(
            "handoff.save", arguments: ["id": .string("denied")], in: context()
        )

        #expect(outcome.isError)
        #expect(store.exists(id: "denied") == false)
    }

    @Test("이미 있는 식별자는 덮어쓰지 않는다 — 앞선 산출물이 조용히 사라지면 안 된다")
    func refusesOverwrite() async throws {
        let (store, _) = temporaryStore()
        let engine = runtime(store: store)
        _ = try await engine.invoke(
            "handoff.save",
            arguments: ["id": .string("dup"), "note": .string("첫 번째")],
            in: context()
        )

        let second = try await engine.invoke(
            "handoff.save",
            arguments: ["id": .string("dup"), "note": .string("두 번째")],
            in: context()
        )

        #expect(second.isError)
        #expect(try store.load(id: "dup").note == "첫 번째")
    }

    @Test("경로를 벗어나는 식별자는 거부된다", arguments: [
        "../escape", "a/../../b", ".hidden", "", "위험한이름"
    ])
    func refusesUnsafeIdentifiers(id: String) async throws {
        let (store, directory) = temporaryStore()
        let outcome = try await runtime(store: store).invoke(
            "handoff.save", arguments: ["id": .string(id)], in: context()
        )

        #expect(outcome.isError)
        let contents = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect((contents ?? []).isEmpty)
    }

    @Test("캡처가 없으면 빈 아티팩트를 남기지 않는다")
    func refusesWithoutCapture() async throws {
        let (store, _) = temporaryStore()
        let outcome = try await runtime(store: store).invoke(
            "handoff.save", arguments: ["id": .string("no-capture")],
            in: context(capture: nil)
        )

        #expect(outcome.isError)
        #expect(store.exists(id: "no-capture") == false)
    }

    @Test("없는 캡처를 지목해도 남기지 않는다")
    func refusesUnknownCapture() async throws {
        let (store, _) = temporaryStore()
        let outcome = try await runtime(store: store).invoke(
            "handoff.save",
            arguments: ["id": .string("x"), "captureID": .string("없음")],
            in: context(capture: ProviderFixture.capture(), byID: [:])
        )

        #expect(outcome.isError)
        #expect(store.exists(id: "x") == false)
    }

    @Test("id 없이 부르면 스키마 검증에서 걸린다")
    func requiresIdentifier() async {
        let (store, _) = temporaryStore()

        await #expect(throws: ToolInvocationFailure.self) {
            _ = try await runtime(store: store).invoke(
                "handoff.save", arguments: [:], in: context()
            )
        }
    }
}

// MARK: - 조회

@Suite("Handoff 조회")
struct HandoffListToolTests {

    @Test("저장한 아티팩트가 목록에 나온다")
    func listsSavedArtifacts() async throws {
        let (store, _) = temporaryStore()
        let engine = runtime(store: store)
        _ = try await engine.invoke(
            "handoff.save", arguments: ["id": .string("one")], in: context()
        )
        _ = try await engine.invoke(
            "handoff.save", arguments: ["id": .string("two")], in: context()
        )

        let outcome = try await engine.invoke("handoff.list", arguments: [:], in: context())
        let artifacts = outcome.value.objectValue?["artifacts"]?.arrayValue ?? []

        #expect(artifacts.count == 2)
        #expect(outcome.value.objectValue?["skippedCount"]?.integerValue == 0)
    }

    @Test("비어 있으면 빈 목록 — 실패가 아니다")
    func emptyStoreListsNothing() async throws {
        let (store, _) = temporaryStore()
        let outcome = try await runtime(store: store).invoke(
            "handoff.list", arguments: [:], in: context()
        )

        #expect(outcome.isError == false)
        #expect(outcome.value.objectValue?["artifacts"]?.arrayValue?.isEmpty == true)
    }

    @Test("목록 항목에 캡처와 지시문이 함께 실린다 — 왕복을 줄인다")
    func listCarriesCaptureAndInstructions() async throws {
        let (store, _) = temporaryStore()
        let annotated = ProviderFixture.capture(
            annotations: [ProviderFixture.annotation("여기를 확인", x: 0.1, y: 0.2)]
        )
        let engine = runtime(store: store)
        _ = try await engine.invoke(
            "handoff.save", arguments: ["id": .string("with-note")], in: context(capture: annotated)
        )

        let outcome = try await engine.invoke("handoff.list", arguments: [:], in: context())
        let first = outcome.value.objectValue?["artifacts"]?.arrayValue?.first?.objectValue

        #expect(first?["capture"]?.objectValue?["id"]?.stringValue == "cap-1")
        #expect(first?["instructions"]?.arrayValue?.first?.stringValue == "여기를 확인")
    }
}
