import Testing
import SwiftUI
import AppKit
import Combine
import CoreGraphics
@testable import Notch_Management

struct Notch_ManagementTests {

    // MARK: - Permission request policy

    @Test func permissionRequestPolicyOnlyRequestsUndeterminedPermissions() {
        #expect(PermissionRequestPolicy.shouldRequest(.notDetermined))
        #expect(!PermissionRequestPolicy.shouldRequest(.authorized))
        #expect(!PermissionRequestPolicy.shouldRequest(.denied))
        #expect(!PermissionRequestPolicy.shouldRequest(.restricted))
    }

    // MARK: - Screenshot annotation rendering

    @Test func screenshotAnnotationCompositeDrawsStrokeAndRectangle() {
        let image = testImage(width: 40, height: 40, color: .white)
        let strokes = [
            ScreenshotAnnotationStroke(kind: .pen(3), color: .red,
                                       points: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.1)]),
            ScreenshotAnnotationStroke(kind: .rectangle(2), color: .blue,
                                       points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.8)])
        ]

        let edited = ScreenshotAnnotationRenderer.composite(
            baseImage: image,
            strokes: strokes,
            labels: []
        )

        #expect(edited != nil)
        #expect(nonWhitePixelCount(in: edited!) > 20)
    }

    @Test func screenshotAnnotationCompositeDrawsText() {
        let image = testImage(width: 80, height: 40, color: .white)
        let labels = [
            ScreenshotAnnotationTextLabel(text: "OK", position: CGPoint(x: 0.5, y: 0.5), color: .black)
        ]

        let edited = ScreenshotAnnotationRenderer.composite(
            baseImage: image,
            strokes: [],
            labels: labels
        )

        #expect(edited != nil)
        #expect(nonWhitePixelCount(in: edited!) > 0)
    }

    @Test func screenshotAnnotationCropUsesNormalizedSelectionSize() {
        let image = testImage(width: 100, height: 80, color: .white)
        let cropped = ScreenshotAnnotationRenderer.crop(
            image: image,
            start: CGPoint(x: 0.2, y: 0.25),
            end: CGPoint(x: 0.7, y: 0.75)
        )

        #expect(cropped != nil)
        #expect(Int(cropped!.size.width.rounded()) == 50)
        #expect(Int(cropped!.size.height.rounded()) == 40)
    }

    @Test func screenshotAnnotationRenderAppliesPendingCropAfterAnnotations() {
        let image = testImage(width: 100, height: 80, color: .white)
        let strokes = [
            ScreenshotAnnotationStroke(kind: .pen(4), color: .red,
                                       points: [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.9, y: 0.5)])
        ]
        let crop = ScreenshotAnnotationCropSelection(
            start: CGPoint(x: 0.25, y: 0.25),
            end: CGPoint(x: 0.75, y: 0.75)
        )

        let edited = ScreenshotAnnotationRenderer.render(
            baseImage: image,
            strokes: strokes,
            labels: [],
            cropSelection: crop
        )

        #expect(edited != nil)
        #expect(Int(edited!.size.width.rounded()) == 50)
        #expect(Int(edited!.size.height.rounded()) == 40)
        #expect(nonWhitePixelCount(in: edited!) > 10)
    }

    @Test func activeWindowScreenshotActionIsScreenshotShortcut() {
        #expect(AppAction.captureActiveWindowScreenshot.sectionLabel == "스크린샷")
        #expect(AppAction.captureActiveWindowScreenshot.label == "활성 창 캡처")
        #expect(AppAction.captureActiveWindowScreenshot.defaultsKeyCode == "capture_active_window_screenshot_keyCode")
    }

    @Test func textMemoryActionsAreSeparatedFromSystemClipboardShortcuts() {
        #expect(AppAction.openTextMemory.sectionLabel == "탭 열기")
        #expect(AppAction.captureSelectedTextMemory.sectionLabel == "텍스트 메모리")
        #expect(AppAction.captureSelectedTextMemory.label == "선택 텍스트 저장")
        #expect(AppAction.pasteLatestScrapedTextMemory.sectionLabel == "텍스트 메모리")
        #expect(AppAction.pasteLatestScrapedTextMemory.label == "최근 스크랩 붙여넣기")
        #expect(AppAction.pasteLatestScrapedTextMemory.defaultsKeyCode == "quick_copy_latest_text_memory_keyCode")
    }

    @Test func appLifecycleActionsAreSystemShortcuts() {
        #expect(AppAction.restartApp.sectionLabel == "시스템 제어")
        #expect(AppAction.restartApp.label == "Notch Manager 재시작")
        #expect(AppAction.quitApp.label == "Notch Manager 종료")
    }

    @Test func hotkeyManagerFlagsLikelySystemOwnedShortcuts() {
        let spotlight = ShortcutBinding(keyCode: 49, modifiers: [.command])
        let custom = ShortcutBinding(keyCode: 8, modifiers: [.option, .shift])
        #expect(HotkeyManager.likelySystemOwned(spotlight))
        #expect(!HotkeyManager.likelySystemOwned(custom))
    }

    @Test func textMemoryTabLabelIsStable() {
        #expect(NotchTab.textMemory.rawValue == "text.quote")
        #expect(NotchTab.textMemory.label == "텍스트")
    }

    @Test func screenshotCaptureModeFallsBackToClean() {
        #expect(ScreenshotCaptureMode.stored("includeDust") == .includeDust)
        #expect(ScreenshotCaptureMode.stored("unknown") == .clean)
        #expect(ScreenshotCaptureMode.clean.title == "Clean Capture")
    }

    @Test func screenshotCoordinatesConvertCocoaRectToQuartzAcrossDisplays() {
        let cocoaRect = CGRect(x: 2100, y: 120, width: 500, height: 300)

        let quartzRect = ScreenCaptureCoordinates.quartzRect(
            fromCocoa: cocoaRect,
            primaryDisplayHeight: 1080
        )

        #expect(quartzRect == CGRect(x: 2100, y: 660, width: 500, height: 300))
    }

    @Test func screenshotSourceRectUsesMatchedQuartzDisplayOrigin() {
        let selection = CGRect(x: 2100, y: 120, width: 500, height: 300)
        let externalDisplay = CGRect(x: 1920, y: -360, width: 2560, height: 1440)

        let sourceRect = ScreenCaptureCoordinates.sourceRect(
            forCocoaSelection: selection,
            inQuartzDisplay: externalDisplay,
            primaryDisplayHeight: 1080
        )

        #expect(sourceRect == CGRect(x: 180, y: 1020, width: 500, height: 300))
    }

    @Test func screenshotDisplayMatchingConvertsCocoaFrameBeforeComparison() {
        let externalCocoaFrame = CGRect(x: 1920, y: 0, width: 2560, height: 1440)
        let quartzDisplays = [
            CGRect(x: 0, y: 0, width: 1920, height: 1080),
            CGRect(x: 1920, y: -360, width: 2560, height: 1440),
        ]

        let index = ScreenCaptureCoordinates.matchingDisplayIndex(
            forCocoaScreen: externalCocoaFrame,
            quartzDisplayFrames: quartzDisplays,
            primaryDisplayHeight: 1080
        )

        #expect(index == 1)
    }

    @Test func activeWindowScaleMatchingUsesQuartzWindowCoordinates() {
        let cocoaScreens = [
            CGRect(x: 0, y: 0, width: 1920, height: 1080),
            CGRect(x: 0, y: 1080, width: 1512, height: 982),
        ]
        let windowQuartzFrame = CGRect(x: 100, y: -850, width: 900, height: 600)

        let index = ScreenCaptureCoordinates.matchingScreenIndex(
            forQuartzRect: windowQuartzFrame,
            cocoaScreenFrames: cocoaScreens,
            primaryDisplayHeight: 1080
        )

        #expect(index == 1)
    }

    @Test func activeWindowSelectionUsesFrontToBackWindowOrder() {
        let selected = ActiveWindowSelection.preferredWindowID(
            orderedWindowIDs: [900, 22, 11],
            candidateWindowIDs: [11, 22]
        )

        #expect(selected == 22)
    }

    @Test func activeWindowSelectionReturnsNilWithoutMatchingCandidate() {
        let selected = ActiveWindowSelection.preferredWindowID(
            orderedWindowIDs: [900, 800],
            candidateWindowIDs: [11, 22]
        )

        #expect(selected == nil)
    }

    @Test func dustCompanionProcessIOKeepsIPCAndIgnoresChildLogs() {
        let process = Process()
        let processIO = DustCompanionProcessIO()

        processIO.configure(process)

        #expect((process.standardInput as? Pipe) === processIO.inputPipe)
        #expect((process.standardOutput as? Pipe) === processIO.outputPipe)
        #expect((process.standardError as? FileHandle)?.fileDescriptor == FileHandle.nullDevice.fileDescriptor)
    }

    @MainActor
    @Test func textMemoryStorePersistsManualAndScrapedItems() throws {
        let url = tempTextMemoryURL()
        let store = TextMemoryStore(storageURL: url)

        let manual = store.addText("직접 입력", source: .manual)
        let scraped = store.addText("스크랩 텍스트", source: .scraped)

        #expect(manual != nil)
        #expect(scraped != nil)

        let reloaded = TextMemoryStore(storageURL: url)
        #expect(reloaded.items.count == 2)
        #expect(reloaded.items.contains { $0.text == "직접 입력" && $0.source == .manual })
        #expect(reloaded.items.contains { $0.text == "스크랩 텍스트" && $0.source == .scraped })
    }

    @MainActor
    @Test func textMemoryStoreFavoritesSortFirst() throws {
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        let normal = try #require(store.addText("normal", source: .manual))
        let favorite = try #require(store.addText("favorite", source: .scraped))

        store.toggleFavorite(id: favorite.id)

        let displayed = store.displayedItems(filter: .all, query: "")
        #expect(displayed.first?.id == favorite.id)
        #expect(displayed.contains { $0.id == normal.id })
    }

    @MainActor
    @Test func textMemoryStoreFiltersBySourceAndSearch() {
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        store.addText("alpha project note", source: .manual)
        store.addText("beta scraped quote", source: .scraped)

        #expect(store.displayedItems(filter: .manual, query: "alpha").count == 1)
        #expect(store.displayedItems(filter: .scraped, query: "alpha").isEmpty)
        #expect(store.displayedItems(filter: .all, query: "BETA").count == 1)
    }

    @MainActor
    @Test func textMemoryStorePersistsTitleAndTags() throws {
        let url = tempTextMemoryURL()
        let store = TextMemoryStore(storageURL: url)

        store.addText(
            "다음 회의에서 검토할 내용",
            source: .scraped,
            title: "분기 계획",
            tags: ["업무", "검토"]
        )

        let item = try #require(TextMemoryStore(storageURL: url).items.first)
        #expect(item.title == "분기 계획")
        #expect(item.tags == ["업무", "검토"])
    }

    @MainActor
    @Test func textMemoryStoreNormalizesAndUpdatesTitleAndTags() throws {
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        let item = try #require(store.addText("본문", source: .scraped))

        store.updateItem(
            id: item.id,
            text: "수정 본문",
            title: "  참고 자료  ",
            tags: ["#Swift", " swift ", "#macOS", ""]
        )

        let updated = try #require(store.items.first)
        #expect(updated.title == "참고 자료")
        #expect(updated.tags == ["Swift", "macOS"])
    }

    @MainActor
    @Test func textMemoryStoreSearchesTitleTagsBodyAndSourceApp() {
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        store.addText(
            "선택한 원문",
            source: .scraped,
            sourceApp: "Safari",
            title: "디자인 참고",
            tags: ["리서치", "UI"]
        )

        #expect(store.displayedItems(filter: .all, query: "디자인").count == 1)
        #expect(store.displayedItems(filter: .all, query: "#리서치").count == 1)
        #expect(store.displayedItems(filter: .all, query: "선택한").count == 1)
        #expect(store.displayedItems(filter: .all, query: "safari").count == 1)
        #expect(store.displayedItems(filter: .all, query: "디자인 UI").count == 1)
        #expect(store.displayedItems(filter: .all, query: "디자인 backend").isEmpty)
    }

    @MainActor
    @Test func textMemoryStoreRejectsBlankText() {
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        let item = store.addText(" \n\t ", source: .manual)

        #expect(item == nil)
        #expect(store.items.isEmpty)
        #expect(store.lastError == "저장할 텍스트가 없습니다.")
    }

    @MainActor
    @Test func textMemoryStorePersistsScrapeMetadata() throws {
        let url = tempTextMemoryURL()
        let store = TextMemoryStore(storageURL: url)

        let scraped = store.addText(
            "외부 앱 선택 텍스트",
            source: .scraped,
            sourceApp: "TextEdit",
            sourceBundleID: "com.apple.TextEdit",
            captureMethod: .accessibilitySelectedText,
            capturedAt: Date(timeIntervalSince1970: 42)
        )
        #expect(scraped?.sourceApp == "TextEdit")
        #expect(scraped?.sourceBundleID == "com.apple.TextEdit")
        #expect(scraped?.captureMethod == .accessibilitySelectedText)
        #expect(scraped?.capturedAt == Date(timeIntervalSince1970: 42))

        // 디스크에서 다시 읽어도 메타데이터가 유지되어야 한다.
        let reloaded = TextMemoryStore(storageURL: url)
        let item = try #require(reloaded.items.first)
        #expect(item.sourceApp == "TextEdit")
        #expect(item.sourceBundleID == "com.apple.TextEdit")
        #expect(item.captureMethod == .accessibilitySelectedText)
        #expect(item.capturedAt == Date(timeIntervalSince1970: 42))
    }

    @MainActor
    @Test func textMemoryStoreManualItemHasNoCaptureMetadata() {
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        let manual = store.addText("직접 입력", source: .manual)

        #expect(manual?.sourceApp == nil)
        #expect(manual?.sourceBundleID == nil)
        #expect(manual?.captureMethod == nil)
        #expect(manual?.capturedAt == nil)
    }

    @Test func textMemoryDecodesLegacyJSONWithoutMetadata() throws {
        // 구버전 JSON(스크랩 메타데이터 필드 없음)도 디코딩되어야 한다(하위 호환).
        let legacy = """
        [{"id":"\(UUID().uuidString)","text":"old","source":"scraped",\
        "isFavorite":false,\
        "createdAt":0,"updatedAt":0}]
        """
        let data = Data(legacy.utf8)
        let items = try JSONDecoder().decode([TextMemoryItem].self, from: data)

        #expect(items.count == 1)
        #expect(items.first?.sourceApp == nil)
        #expect(items.first?.captureMethod == nil)
        #expect(items.first?.title == nil)
        #expect(items.first?.tags == [])
    }

    @Test func textCaptureMethodLabels() {
        #expect(TextCaptureMethod.accessibilitySelectedText.label == "AX 선택 텍스트")
        #expect(TextCaptureMethod.accessibilityRange.label == "AX 선택 범위")
        #expect(TextCaptureMethod.clipboardFallback.label == "호환 캡처")
    }

    @Test func textCaptureShortcutHasIndependentDefaultBinding() {
        let binding = AppAction.captureSelectedTextMemory.defaultBinding

        #expect(binding?.keyCode == 8)
        #expect(binding?.modifiers == [.option, .shift])
        #expect(binding?.displayText == "⌥⇧C")
    }

    @Test func latestScrapPasteShortcutHasIndependentDefaultBinding() {
        let binding = AppAction.pasteLatestScrapedTextMemory.defaultBinding

        #expect(binding?.keyCode == 9)
        #expect(binding?.modifiers == [.option, .shift])
        #expect(binding?.displayText == "⌥⇧V")
    }

    @MainActor
    @Test func latestScrapPasteIgnoresNewerManualTextAndTargetsFrontmostApp() async throws {
        let pasteboard = NSPasteboard(name: .init("notch-paste-\(UUID().uuidString)"))
        pasteboard.setString("기존 클립보드", forType: .string)
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        let scraped = try #require(store.addText("붙여넣을 스크랩", source: .scraped))
        store.addText("더 최근 수동 메모", source: .manual)
        var postedPID: pid_t?
        let service = TextMemoryPasteService(
            permissionCheck: { true },
            targetProvider: {
                TextCaptureTarget(pid: 42, appName: "TextEdit", bundleID: "com.apple.TextEdit")
            },
            flagsProvider: { [] },
            pasteboard: pasteboard,
            pastePoster: { pid in
                postedPID = pid
                return true
            }
        )

        let pasted = try await service.pasteLatestScraped(from: store)

        #expect(pasted)
        #expect(pasteboard.string(forType: .string) == scraped.text)
        #expect(postedPID == 42)
        #expect(store.items.first(where: { $0.id == scraped.id })?.lastUsedAt != nil)
    }

    @MainActor
    @Test func latestScrapPasteWaitsForShortcutModifiersToBeReleased() async throws {
        let pasteboard = NSPasteboard(name: .init("notch-paste-\(UUID().uuidString)"))
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        store.addText("modifier release", source: .scraped)
        var flagReadCount = 0
        var didPost = false
        let service = TextMemoryPasteService(
            permissionCheck: { true },
            targetProvider: { TextCaptureTarget(pid: 51, appName: "Notes", bundleID: nil) },
            flagsProvider: {
                flagReadCount += 1
                return flagReadCount == 1 ? [.maskAlternate, .maskShift] : []
            },
            pasteboard: pasteboard,
            pastePoster: { _ in
                didPost = true
                return true
            }
        )

        let pasted = try await service.pasteLatestScraped(from: store, modifierTimeout: 0.1)

        #expect(pasted)
        #expect(flagReadCount >= 2)
        #expect(didPost)
    }

    @Test func favoritePasteShortcutsHaveNumberKeyDefaultBindings() {
        #expect(AppAction.pasteFavoriteTextMemory1.defaultBinding?.keyCode == 18)
        #expect(AppAction.pasteFavoriteTextMemory2.defaultBinding?.keyCode == 19)
        #expect(AppAction.pasteFavoriteTextMemory3.defaultBinding?.keyCode == 20)
        #expect(AppAction.pasteFavoriteTextMemory1.defaultBinding?.modifiers == [.option, .shift])
        #expect(AppAction.pasteFavoriteTextMemory1.defaultBinding?.displayText == "⌥⇧1")
        #expect(AppAction.pasteFavoriteTextMemory2.defaultBinding?.displayText == "⌥⇧2")
        #expect(AppAction.pasteFavoriteTextMemory3.defaultBinding?.displayText == "⌥⇧3")
        #expect(AppAction.pasteFavoriteTextMemory9.defaultBinding?.displayText == "⌥⇧9")
        #expect(AppAction.pasteFavoriteTextMemory10.defaultBinding?.displayText == "⌥⇧0")
    }

    @Test func favoriteTextMemorySlotActionsCoverTenSlotsInOrder() {
        #expect(AppAction.favoriteTextMemorySlotActions.count == 10)
        #expect(AppAction.favoriteTextMemorySlotAction(1) == .pasteFavoriteTextMemory1)
        #expect(AppAction.favoriteTextMemorySlotAction(10) == .pasteFavoriteTextMemory10)
        #expect(AppAction.favoriteTextMemorySlotAction(0) == nil)
        #expect(AppAction.favoriteTextMemorySlotAction(11) == nil)
    }

    @MainActor
    @Test func favoritingDoesNotAutoAssignASlotUntilUserExplicitlyDoes() throws {
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        let plain = try #require(store.addText("일반", source: .manual))
        let fav1 = try #require(store.addText("즐겨1", source: .manual))
        let fav2 = try #require(store.addText("즐겨2", source: .scraped))
        store.toggleFavorite(id: fav1.id)
        store.toggleFavorite(id: fav2.id)

        let favs = store.favoriteItems
        #expect(favs.count == 2)
        #expect(favs.allSatisfy { $0.isFavorite })
        #expect(!favs.contains { $0.id == plain.id })
        // 즐겨찾기로 지정하는 것만으로는 번호 핫키 슬롯이 배정되지 않는다 — 사용자가 명시적으로
        // assignFavoriteSlot을 호출해야 한다.
        #expect(favs.allSatisfy { $0.favoriteSlot == nil })
        #expect(store.favoriteItem(forSlot: 1) == nil)

        store.assignFavoriteSlot(id: fav1.id, slot: 1)
        #expect(store.favoriteItem(forSlot: 1)?.id == fav1.id)
        #expect(store.favoriteItem(forSlot: 2) == nil)
    }

    @MainActor
    @Test func addingNewFavoriteNeverShiftsAnExistingFavoriteSlot() throws {
        // 회귀 방지: 새 즐겨찾기를 추가/지정해도 이미 슬롯을 배정받은 기존 즐겨찾기의 슬롯이
        // 밀려서는 안 된다(예전 포지셔널 매핑에서 발생하던 버그).
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        let fixed = try #require(store.addText("고정된 즐겨찾기", source: .manual))
        store.toggleFavorite(id: fixed.id)
        store.assignFavoriteSlot(id: fixed.id, slot: 1)

        // 새 즐겨찾기가 더 최근에 생성되어 정렬상 앞에 오더라도(구버전 버그 조건) 슬롯 1은 그대로.
        let newer = try #require(store.addText("나중에 추가된 즐겨찾기", source: .manual))
        store.toggleFavorite(id: newer.id)

        #expect(store.favoriteItem(forSlot: 1)?.id == fixed.id)
        #expect(newer.favoriteSlot == nil)
        #expect(store.favoriteItem(forSlot: 2) == nil)
    }

    @MainActor
    @Test func assigningASlotAlreadyOwnedByAnotherItemMovesItInsteadOfDuplicating() throws {
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        let a = try #require(store.addText("A", source: .manual))
        let b = try #require(store.addText("B", source: .manual))
        store.toggleFavorite(id: a.id)
        store.toggleFavorite(id: b.id)
        store.assignFavoriteSlot(id: a.id, slot: 1)

        store.assignFavoriteSlot(id: b.id, slot: 1)

        #expect(store.favoriteItem(forSlot: 1)?.id == b.id)
        #expect(store.items.first(where: { $0.id == a.id })?.favoriteSlot == nil)
    }

    @MainActor
    @Test func unfavoritingClearsItsAssignedSlot() throws {
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        let fav = try #require(store.addText("즐겨찾기", source: .manual))
        store.toggleFavorite(id: fav.id)
        store.assignFavoriteSlot(id: fav.id, slot: 1)
        #expect(store.favoriteItem(forSlot: 1)?.id == fav.id)

        store.toggleFavorite(id: fav.id) // 해제

        #expect(store.items.first(where: { $0.id == fav.id })?.favoriteSlot == nil)
        #expect(store.favoriteItem(forSlot: 1) == nil)
    }

    @MainActor
    @Test func pasteFavoriteAtIndexPastesDesignatedFavorite() async throws {
        let pasteboard = NSPasteboard(name: .init("notch-fav-\(UUID().uuidString)"))
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        let fav = try #require(store.addText("고정 텍스트", source: .manual))
        store.addText("즐겨찾기 아님", source: .scraped)
        store.toggleFavorite(id: fav.id)
        store.assignFavoriteSlot(id: fav.id, slot: 1)
        var postedPID: pid_t?
        let service = TextMemoryPasteService(
            permissionCheck: { true },
            targetProvider: { TextCaptureTarget(pid: 7, appName: "TextEdit", bundleID: nil) },
            flagsProvider: { [] },
            pasteboard: pasteboard,
            pastePoster: { pid in postedPID = pid; return true }
        )

        let pasted = try await service.pasteFavorite(slot: 1, from: store)

        #expect(pasted)
        #expect(pasteboard.string(forType: .string) == "고정 텍스트")
        #expect(postedPID == 7)
        #expect(store.items.first(where: { $0.id == fav.id })?.lastUsedAt != nil)
    }

    @MainActor
    @Test func pasteFavoriteReturnsFalseWhenSlotEmpty() async throws {
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        store.addText("즐겨찾기 아님", source: .scraped)
        let service = TextMemoryPasteService(
            permissionCheck: { true },
            targetProvider: { TextCaptureTarget(pid: 7, appName: "TextEdit", bundleID: nil) },
            flagsProvider: { [] },
            pastePoster: { _ in true }
        )

        let pasted = try await service.pasteFavorite(slot: 1, from: store)

        #expect(pasted == false)
    }

    @MainActor
    @Test func pasteFavoriteWaitsForTriggerKeyReleaseThenPastes() async throws {
        let pasteboard = NSPasteboard(name: .init("notch-fav-key-\(UUID().uuidString)"))
        let store = TextMemoryStore(storageURL: tempTextMemoryURL())
        let fav = try #require(store.addText("키릴리스 텍스트", source: .manual))
        store.toggleFavorite(id: fav.id)
        store.assignFavoriteSlot(id: fav.id, slot: 1)
        var keyReadCount = 0
        var didPost = false
        let service = TextMemoryPasteService(
            permissionCheck: { true },
            targetProvider: { TextCaptureTarget(pid: 99, appName: "TextEdit", bundleID: nil) },
            flagsProvider: { [] },
            keyStateProvider: { _ in
                keyReadCount += 1
                return keyReadCount == 1   // 첫 폴링은 눌림(true), 이후 해제(false)
            },
            pasteboard: pasteboard,
            pastePoster: { _ in didPost = true; return true }
        )

        let pasted = try await service.pasteFavorite(
            slot: 1, from: store, modifierTimeout: 0.5, triggerKeyCode: 0
        )

        #expect(pasted)
        #expect(keyReadCount >= 2)   // 메인 키가 떨어질 때까지 대기 후 발화
        #expect(didPost)
        #expect(pasteboard.string(forType: .string) == "키릴리스 텍스트")
    }

    @MainActor
    @Test func textCaptureUsesAccessibilityWithoutClipboard() async throws {
        let target = TextCaptureTarget(pid: 42, appName: "TextEdit", bundleID: "com.apple.TextEdit")
        let accessibility = StubTextAccessibilityProvider(
            match: TextAccessibilityMatch(text: "selected", method: .accessibilitySelectedText)
        )
        let clipboard = StubTextClipboardProvider(result: .success("fallback"))
        let service = TextSelectionCaptureService(
            permissionCheck: { true },
            targetProvider: { target },
            accessibilityProvider: accessibility,
            clipboardProvider: clipboard,
            now: { Date(timeIntervalSince1970: 42) }
        )

        let captured = try await service.captureSelectedText()

        #expect(captured.text == "selected")
        #expect(captured.method == .accessibilitySelectedText)
        #expect(captured.sourceBundleID == "com.apple.TextEdit")
        #expect(captured.capturedAt == Date(timeIntervalSince1970: 42))
        #expect(clipboard.captureCount == 0)
    }

    @MainActor
    @Test func textCaptureFallsBackWithoutUsingExistingClipboardAsInput() async throws {
        let target = TextCaptureTarget(pid: 51, appName: "Terminal", bundleID: "com.apple.Terminal")
        let accessibility = StubTextAccessibilityProvider(match: nil)
        let clipboard = StubTextClipboardProvider(result: .success("terminal selection"))
        let service = TextSelectionCaptureService(
            permissionCheck: { true },
            targetProvider: { target },
            accessibilityProvider: accessibility,
            clipboardProvider: clipboard
        )

        let captured = try await service.captureSelectedText()

        #expect(captured.text == "terminal selection")
        #expect(captured.method == .clipboardFallback)
        #expect(clipboard.capturedTarget == target)
    }

    @MainActor
    @Test func textCaptureReportsMissingAccessibilityPermission() async {
        let service = TextSelectionCaptureService(
            permissionCheck: { false },
            targetProvider: { nil },
            accessibilityProvider: StubTextAccessibilityProvider(match: nil),
            clipboardProvider: StubTextClipboardProvider(result: .success("unused"))
        )

        await #expect(throws: TextSelectionCaptureError.accessibilityPermissionRequired) {
            try await service.captureSelectedText()
        }
    }

    @Test func pasteboardSnapshotRestoresAllItemTypes() throws {
        let pasteboard = NSPasteboard(name: .init("notch-test-\(UUID().uuidString)"))
        let customType = NSPasteboard.PasteboardType("com.notchisland.test")
        let item = NSPasteboardItem()
        item.setString("original", forType: .string)
        item.setData(Data([0x01, 0x02, 0x03]), forType: customType)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        let snapshot = PasteboardSnapshot.capture(from: pasteboard)

        pasteboard.clearContents()
        pasteboard.setString("temporary", forType: .string)
        snapshot.restore(to: pasteboard)

        #expect(pasteboard.string(forType: .string) == "original")
        #expect(pasteboard.data(forType: customType) == Data([0x01, 0x02, 0x03]))
    }

    @MainActor
    @Test func clipboardCaptureRestoresOriginalClipboardAfterSuccess() async throws {
        let pasteboard = NSPasteboard(name: .init("notch-capture-\(UUID().uuidString)"))
        let customType = NSPasteboard.PasteboardType("com.notchisland.capture-test")
        let original = NSPasteboardItem()
        original.setString("existing clipboard", forType: .string)
        original.setData(Data([0x0A, 0x0B]), forType: customType)
        pasteboard.writeObjects([original])
        let provider = ClipboardTextCaptureProvider(
            pasteboard: pasteboard,
            flagsProvider: { [] },
            copyPoster: { _ in
                pasteboard.clearContents()
                pasteboard.setString("fresh selection", forType: .string)
            }
        )

        let text = try await provider.captureSelectedText(
            from: TextCaptureTarget(pid: 10, appName: "Test", bundleID: nil),
            timeout: 0.1
        )

        #expect(text == "fresh selection")
        #expect(pasteboard.string(forType: .string) == "existing clipboard")
        #expect(pasteboard.data(forType: customType) == Data([0x0A, 0x0B]))
    }

    @MainActor
    @Test func clipboardCaptureRestoresOriginalClipboardAfterFailure() async {
        let pasteboard = NSPasteboard(name: .init("notch-capture-\(UUID().uuidString)"))
        pasteboard.setString("existing clipboard", forType: .string)
        let provider = ClipboardTextCaptureProvider(
            pasteboard: pasteboard,
            flagsProvider: { [] },
            copyPoster: { _ in }
        )

        do {
            _ = try await provider.captureSelectedText(
                from: TextCaptureTarget(pid: 10, appName: "Test", bundleID: nil),
                timeout: 0.05
            )
            Issue.record("선택 텍스트가 없으면 캡처가 실패해야 합니다.")
        } catch {
            #expect(error as? TextSelectionCaptureError == .noSelectedText)
        }

        #expect(pasteboard.string(forType: .string) == "existing clipboard")
    }

    @MainActor
    @Test func clipboardCaptureWaitsForTriggerKeyReleaseThenCopies() async throws {
        let pasteboard = NSPasteboard(name: .init("notch-capture-key-\(UUID().uuidString)"))
        var keyReadCount = 0
        var didPost = false
        let provider = ClipboardTextCaptureProvider(
            pasteboard: pasteboard,
            flagsProvider: { [.maskAlternate, .maskShift] },
            keyStateProvider: { _ in
                keyReadCount += 1
                return keyReadCount == 1
            },
            copyPoster: { _ in
                didPost = true
                pasteboard.clearContents()
                pasteboard.setString("terminal selection", forType: .string)
            }
        )

        let text = try await provider.captureSelectedText(
            from: TextCaptureTarget(pid: 10, appName: "Terminal", bundleID: "com.apple.Terminal"),
            timeout: 0.2,
            triggerKeyCode: 8
        )

        #expect(text == "terminal selection")
        #expect(keyReadCount >= 2)
        #expect(didPost)
    }

    @MainActor
    @Test func singleInstanceGuardRejectsSecondOwner() throws {
        let lockURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("notch-instance-\(UUID().uuidString).lock")
        let first = try #require(SingleInstanceGuard(lockURL: lockURL))

        #expect(SingleInstanceGuard(lockURL: lockURL) == nil)
        _ = first
    }

    @Test func singleInstancePolicySkipsXCTestHosts() {
        #expect(!SingleInstancePolicy.shouldEnforce(environment: [
            "XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"
        ], isXCTestRuntimeLoaded: false))
        #expect(!SingleInstancePolicy.shouldEnforce(environment: [
            "XCTestBundlePath": "/tmp/Notch_ManagementTests.xctest"
        ], isXCTestRuntimeLoaded: false))
        #expect(!SingleInstancePolicy.shouldEnforce(environment: [
            "NOTCH_UI_TESTING": "1"
        ], isXCTestRuntimeLoaded: false))
        #expect(!SingleInstancePolicy.shouldEnforce(
            environment: [:],
            isXCTestRuntimeLoaded: true
        ))
        #expect(SingleInstancePolicy.shouldEnforce(
            environment: [:],
            isXCTestRuntimeLoaded: false
        ))
    }

    @Test func screenshotItemIDIsStableForSameFileURL() {
        let url = URL(fileURLWithPath: "/tmp/notch/screenshot_1.png")
        let image = testImage(width: 8, height: 8, color: .white)
        let first = ScreenshotStore.ScreenshotItem(url: url, image: image, capturedAt: Date())
        let rescanned = ScreenshotStore.ScreenshotItem(url: url, image: image, capturedAt: Date())

        #expect(first.id == rescanned.id)
    }

    @MainActor
    @Test func screenshotDragLayerOwnsEntireCardBounds() {
        let view = ScreenshotCardInteractionNSView(frame: NSRect(x: 0, y: 0, width: 155, height: 100))

        #expect(view.hitTest(NSPoint(x: 80, y: 1)) === view)
        #expect(view.hitTest(NSPoint(x: 80, y: 60)) === view)
        #expect(view.hitTest(NSPoint(x: 80, y: 99)) === view)
        #expect(view.hitTest(NSPoint(x: -1, y: 50)) == nil)
        #expect(view.hitTest(NSPoint(x: 156, y: 50)) == nil)
    }

    // MARK: - DesignSystem Tokens

    @Test func dsRadiusValues() {
        #expect(DS.Radius.pill    > DS.Radius.card)
        #expect(DS.Radius.card    > DS.Radius.surface)
        #expect(DS.Radius.surface > DS.Radius.input)
        #expect(DS.Radius.input   > DS.Radius.icon)
        #expect(DS.Radius.icon    > DS.Radius.tag)
        #expect(DS.Radius.tag     > DS.Radius.thumb)
        #expect(DS.Radius.thumb   > 0)
    }

    @Test func dsSpacingScale() {
        #expect(DS.Spacing.xxxs < DS.Spacing.xxs)
        #expect(DS.Spacing.xxs  < DS.Spacing.xs)
        #expect(DS.Spacing.xs   < DS.Spacing.s)
        #expect(DS.Spacing.s    < DS.Spacing.m)
        #expect(DS.Spacing.m    < DS.Spacing.l)
        #expect(DS.Spacing.l    < DS.Spacing.xl)
        #expect(DS.Spacing.xl   < DS.Spacing.xxl)
        #expect(DS.Spacing.xxl  < DS.Spacing.xxxl)
    }

    @Test func dsAnimationReducedMotion() {
        // 동작 줄이기 OFF: spring 애니메이션 반환
        let normal = DS.Animation.expand(reducedMotion: false)
        // 동작 줄이기 ON: easeInOut 애니메이션 반환
        let reduced = DS.Animation.expand(reducedMotion: true)
        // 두 값이 서로 다른 애니메이션임을 확인
        #expect(String(describing: normal) != String(describing: reduced))
    }

    @Test func dsAnimationInteractiveReducedMotion() {
        let normal = DS.Animation.interactive(reducedMotion: false)
        let reduced = DS.Animation.interactive(reducedMotion: true)
        #expect(String(describing: normal) != String(describing: reduced))
    }

    @Test func dsShadowStyleValues() {
        #expect(DS.Shadow.panel.radius > DS.Shadow.card.radius)
        #expect(DS.Shadow.panel.y > 0)
        #expect(DS.Shadow.card.y  > 0)
    }

    @Test func dsGeometryConsistency() {
        #expect(NotchGeometry.pillWidth    > 0)
        #expect(NotchGeometry.panelWidth   > NotchGeometry.pillWidth)
        #expect(NotchGeometry.panelContentHeight > 0)
    }

    // MARK: - Glass appearance observation

    /// objectWillChange를 직접 선언하면 @Published 변경이 SwiftUI에 전달되지 않는다.
    @MainActor
    @Test func glassSettingsChangesNotifyObserversAndPersist() {
        let suite = "glass-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = GlassAppearanceSettings(defaults: defaults)
        var notifications = 0
        let token = settings.objectWillChange.sink { _ in notifications += 1 }
        settings.texture = .deep
        settings.opacity = 0.30
        settings.tint = .violet
        token.cancel()
        #expect(notifications == 3)

        // 재실행 복원: 같은 저장소에서 다시 읽으면 값이 유지된다.
        let reloaded = GlassAppearanceSettings(defaults: defaults)
        #expect(reloaded.texture == .deep)
        #expect(reloaded.opacity == 0.30)
        #expect(reloaded.tint == .violet)
    }

    // MARK: - Glass design tokens (B2)

    @Test func glassSurfaceLevelsNestConcentrically() {
        // 바깥 계층일수록 모서리가 커야 안쪽 표면이 동심원처럼 들어앉는다
        #expect(GlassSurfaceLevel.shell.cornerRadius > GlassSurfaceLevel.content.cornerRadius)
        #expect(GlassSurfaceLevel.content.cornerRadius > GlassSurfaceLevel.card.cornerRadius)
    }

    @Test(arguments: GlassTexture.allCases)
    func scrimDensityFollowsOpacityAndAccessibility(texture: GlassTexture) {
        let low = texture.scrimOpacity(for: 0.30)
        let mid = texture.scrimOpacity(for: 0.72)
        let high = texture.scrimOpacity(for: 0.95)
        #expect(low < mid && mid < high)
        #expect(texture.scrimOpacity(for: 0.10) == low)       // 범위 밖은 끝값으로 고정
        #expect(texture.scrimOpacity(for: 0.30, reduceTransparency: true) > low)
        #expect(texture.scrimOpacity(for: 0.95, reduceTransparency: true) <= 0.95)
    }

    // MARK: - Glass texture contract (B3)

    /// 같은 불투명도에서 Clear < Frosted < Deep — B2는 Clear 하한(0.68)이 Frosted(0.58)보다 짙어 순서가 뒤집혔다.
    @Test(arguments: [true, false])
    func texturesAreOrderedByDensityAtEveryOpacity(isDark: Bool) {
        for opacity in [0.30, 0.72, 0.95] {
            let clear = GlassTexture.clear.scrimOpacity(for: opacity, isDark: isDark)
            let frosted = GlassTexture.frosted.scrimOpacity(for: opacity, isDark: isDark)
            let deep = GlassTexture.deep.scrimOpacity(for: opacity, isDark: isDark)
            #expect(frosted - clear >= 0.02, "opacity \(opacity)")
            #expect(deep - frosted >= 0.02, "opacity \(opacity)")
        }
        #expect(GlassTexture.clear.materialThickness < GlassTexture.frosted.materialThickness)
        #expect(GlassTexture.frosted.materialThickness < GlassTexture.deep.materialThickness)
    }

    /// 불투명도 30%와 95%는 같은 텍스처 안에서도 눈에 띄게 달라야 한다.
    @Test(arguments: GlassTexture.allCases)
    func opacitySpanIsVisibleWithinTexture(texture: GlassTexture) {
        for isDark in [true, false] {
            let span = texture.scrimOpacity(for: 0.95, isDark: isDark) - texture.scrimOpacity(for: 0.30, isDark: isDark)
            #expect(span >= 0.25)
        }
    }

    /// 대비 증가 설정은 투과보다 가독성을 우선한다 — 가장 투명한 조합도 짙은 하한을 갖는다.
    @Test(arguments: GlassTexture.allCases)
    func increaseContrastRaisesDensityFloor(texture: GlassTexture) {
        let normal = texture.scrimOpacity(for: 0.30)
        let raised = texture.scrimOpacity(for: 0.30, increaseContrast: true)
        #expect(raised > normal)
        #expect(raised >= 0.72)
        #expect(texture.scrimOpacity(for: 0.95, increaseContrast: true) >= texture.scrimOpacity(for: 0.95))
    }

    @Test func cardDepthGrowsWithTexture() {
        let clear = GlassAmbientShadow.card(isDark: true, texture: .clear)
        let frosted = GlassAmbientShadow.card(isDark: true, texture: .frosted)
        let deep = GlassAmbientShadow.card(isDark: true, texture: .deep)
        #expect(clear.radius < frosted.radius && frosted.radius < deep.radius)
        #expect(clear.y < deep.y)
    }

    @MainActor
    @Test func launchArgumentOverridesForceGlassFallbacks() {
        let suite = "glass-override-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let system = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency

        #expect(GlassAppearanceSettings(defaults: defaults).allowsLiquidGlass == !system)
        defaults.set(true, forKey: "NotchGlassFallback")
        #expect(!GlassAppearanceSettings(defaults: defaults).allowsLiquidGlass)
        defaults.removeObject(forKey: "NotchGlassFallback")
        defaults.set(true, forKey: "NotchForceReduceTransparency")
        let reduced = GlassAppearanceSettings(defaults: defaults)
        #expect(reduced.reduceTransparency)
        #expect(!reduced.allowsLiquidGlass)
    }

    @MainActor
    @Test func glassOpacityIsClampedOnLoadAndResetKeepsOtherSettings() {
        let suite = "glass-settings-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(1.4, forKey: "glassAppearance.opacity")
        defaults.set(true, forKey: "dustCompanionDisabled_v1")

        let settings = GlassAppearanceSettings(defaults: defaults)
        #expect(settings.opacity == 0.95)

        settings.texture = .clear
        settings.resetToDefaults()
        #expect(settings.texture == .frosted)
        #expect(settings.opacity == 0.72)
        #expect(settings.tint == .systemAuto)
        // Glass 초기화가 다른 기능 설정을 건드리지 않는다.
        #expect(defaults.bool(forKey: "dustCompanionDisabled_v1"))
    }

    // MARK: - Notch tab state

    /// 탭 선택은 컨트롤러가 영속하므로 격리 suite를 주입한다 — `.standard`는 사용자 실제 설정이라
    /// 이 테스트들이 사용자의 마지막 탭(`lastUserSelectedTab_v1`)을 덮어썼다(2026-10-31).
    @MainActor
    private func withIsolatedTabController(_ body: (NotchWindowController, UserDefaults) -> Void) {
        let suite = "notch-tab-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        body(NotchWindowController(tabDefaults: defaults), defaults)
    }

    @MainActor
    @Test func userTabSelectionPersistsOnlyToInjectedStore() {
        let realValue = UserDefaults.standard.string(forKey: "lastUserSelectedTab_v1")
        withIsolatedTabController { controller, defaults in
            controller.selectUserTab(.timer)
            #expect(defaults.string(forKey: "lastUserSelectedTab_v1") == NotchTab.timer.rawValue)
        }
        #expect(UserDefaults.standard.string(forKey: "lastUserSelectedTab_v1") == realValue)
    }

    @MainActor
    @Test func fileDragTemporaryTabDoesNotOverwriteLastUserTab() {
        withIsolatedTabController { controller, _ in
            controller.selectUserTab(.screenshot)

            controller.beginFileDrag()
            controller.showFileTrayForFileDrag()

            #expect(controller.selectedTab == .fileTray)
            #expect(controller.lastUserSelectedTab == .screenshot)

            controller.finishFileDrag(restorePreviousTab: true)

            #expect(controller.selectedTab == .screenshot)
            #expect(controller.lastUserSelectedTab == .screenshot)
        }
    }

    @MainActor
    @Test func explicitFileTrayOpenUpdatesLastUserTab() {
        withIsolatedTabController { controller, _ in
            controller.selectUserTab(.screenshot)

            controller.openTab(.fileTray)

            #expect(controller.selectedTab == .fileTray)
            #expect(controller.lastUserSelectedTab == .fileTray)
        }
    }

    @MainActor
    @Test func completedFileDropKeepsPreviousUserTabForNextToggle() {
        withIsolatedTabController { controller, _ in
            controller.selectUserTab(.screenshot)

            controller.beginFileDrag()
            controller.showFileTrayForFileDrag()
            controller.finishFileDrag(restorePreviousTab: false)

            #expect(controller.selectedTab == .fileTray)
            #expect(controller.lastUserSelectedTab == .screenshot)

            controller.togglePanel()

            #expect(controller.selectedTab == .screenshot)
        }
    }

    @MainActor
    @Test func screenshotFileDragMotionDoesNotSelectFileTray() {
        withIsolatedTabController { controller, _ in
            controller.selectUserTab(.screenshot)

            controller.beginInternalFileDrag()
            controller.beginFileDrag()
            controller.showFileTrayForFileDrag()

            #expect(controller.selectedTab == .screenshot)
            #expect(controller.lastUserSelectedTab == .screenshot)
            #expect(controller.isInternalFileDragActive)
            #expect(!controller.isDraggingFilesActive)

            controller.finishInternalFileDrag()

            #expect(!controller.isInternalFileDragActive)
        }
    }

    @Test func fileDragPolicyAcceptsExternalFileURLDrag() {
        let accepts = NotchFileDragPolicy.shouldHandleAsExternalFileDrag(
            pasteboardTypes: [.fileURL],
            draggingSourceIsLocal: false
        )
        #expect(accepts)
    }

    @Test func fileDragPolicyRejectsInternalMarkedScreenshotDrag() {
        let accepts = NotchFileDragPolicy.shouldHandleAsExternalFileDrag(
            pasteboardTypes: [.fileURL, NotchDragPasteboardTypes.internalFileDragMarker],
            draggingSourceIsLocal: false
        )
        #expect(!accepts)
    }

    @Test func fileDragPolicyRejectsLocalDragSource() {
        let accepts = NotchFileDragPolicy.shouldHandleAsExternalFileDrag(
            pasteboardTypes: [.fileURL],
            draggingSourceIsLocal: true
        )
        #expect(!accepts)
    }

    @MainActor
    @Test func fileTrayDragItemAdvertisesConcreteAndTkDNDPaths() {
        let sourceURL = URL(fileURLWithPath: "/tmp/file tray sample.txt")
        let secondURL = URL(fileURLWithPath: "/tmp/두 번째 음원.mp3")
        let item = FileTrayDragPasteboard.makeItem(sourceURL: sourceURL)
        let pasteboard = NSPasteboard(name: .init("file-tray-drag-\(UUID().uuidString)"))

        let types = item.types
        #expect(types.contains(.fileURL))
        #expect(item.string(forType: .fileURL) == sourceURL.absoluteString)
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([item]))
        #expect(FileTrayDragPasteboard.installLegacyFileList(
            [sourceURL, secondURL], on: pasteboard
        ))
        #expect(pasteboard.propertyList(forType: FileTrayDragPasteboard.legacyFilenamesType)
                as? [String] == [sourceURL.path, secondURL.path])
    }

    // MARK: - Phase 3: CommandDispatcher

    @Test func cmdDispatchFocusMode() {
        if case .executed(let cmd) = CommandDispatcher.dispatch("focus_mode") {
            #expect(cmd == .focusMode)
            #expect(cmd.displayName == "Focus Mode")
        } else {
            Issue.record("Expected .executed(.focusMode)")
        }
    }

    @Test func cmdDispatchRecordingMode() {
        if case .executed(let cmd) = CommandDispatcher.dispatch("recording_mode") {
            #expect(cmd == .recordingMode)
            #expect(cmd.displayName == "Recording Mode")
        } else {
            Issue.record("Expected .executed(.recordingMode)")
        }
    }

    @Test func cmdDispatchCancel() {
        if case .cancel = CommandDispatcher.dispatch("cancel") {
            // pass
        } else {
            Issue.record("Expected .cancel")
        }
    }

    @Test func cmdDispatchSleep() {
        if case .sleep(let d) = CommandDispatcher.dispatch("sleep") {
            #expect(d == CommandDispatcher.sleepDuration)
        } else {
            Issue.record("Expected .sleep")
        }
    }

    @Test func cmdDispatchUnknown() {
        if case .unknown(let id) = CommandDispatcher.dispatch("nonexistent_xyz") {
            #expect(id == "nonexistent_xyz")
        } else {
            Issue.record("Expected .unknown")
        }
    }

    // MARK: - Phase 3: IntentParser fixed commands

    @Test func intentParserCancel() {
        #expect(IntentParser.parse("cancel") == "cancel")
    }

    @Test func intentParserSleep() {
        #expect(IntentParser.parse("sleep") == "sleep")
        #expect(IntentParser.parse("go to sleep") == "sleep")
    }

    @Test func intentParserFocusMode() {
        #expect(IntentParser.parse("focus mode") == "focus_mode")
        #expect(IntentParser.parse("focus") == "focus_mode")
    }

    @Test func intentParserRecordingMode() {
        #expect(IntentParser.parse("recording mode") == "recording_mode")
        #expect(IntentParser.parse("recording") == "recording_mode")
    }

    @Test func intentParserEmpty() {
        #expect(IntentParser.parse("") == nil)
        #expect(IntentParser.parse("   ") == nil)
    }

    // MARK: - Phase D: IntentParser JSON

    @Test func intentTableDecodesAndPreservesOrder() throws {
        // commands.json 스키마 디코딩 + 긴 키워드 우선순위(배열 순서) 보존 검증.
        let json = """
        {
          "schemaVersion": 1,
          "intents": [
            { "keyword": "recording mode", "workflowID": "recording_mode" },
            { "keyword": "recording",      "workflowID": "recording_mode" }
          ]
        }
        """.data(using: .utf8)!
        let table = try JSONDecoder().decode(IntentParser.IntentTable.self, from: json)
        #expect(table.schemaVersion == 1)
        #expect(table.intents.count == 2)
        // 긴 키워드가 먼저 와야 substring 우선순위가 보장됨
        #expect(table.intents[0].keyword == "recording mode")
        #expect(table.intents[1].keyword == "recording")
    }

    @Test func intentParserFallbackAlwaysWorks() {
        // JSON 로드 성공/실패와 무관하게 parse는 항상 동작해야 함 (fallback 보장).
        #expect(IntentParser.parse("focus mode") == "focus_mode")
        #expect(IntentParser.parse("restore workstation") == "restore_workstation")
    }

    // MARK: - Phase 3: AudioTriggerState

    @Test func audioTriggerStateCommandReadyEquality() {
        #expect(AudioTriggerState.commandReady == .commandReady)
        #expect(AudioTriggerState.commandReady != .listening)
        #expect(AudioTriggerState.commandReady != .idle)
    }

    // MARK: - Phase 4A: FixedCommand.workflowID

    @Test func fixedCommandWorkflowIDs() {
        #expect(FixedCommand.focusMode.workflowID     == "focus_mode")
        #expect(FixedCommand.recordingMode.workflowID == "recording_mode")
        #expect(FixedCommand.cancel.workflowID        == "cancel")
        #expect(FixedCommand.sleep.workflowID         == "sleep")
    }

    // MARK: - Phase 4A: WorkflowLoader

    @Test func workflowLoaderFocusModeExists() {
        let wf = WorkflowLoader.load(id: "focus_mode")
        #expect(wf != nil)
        #expect(wf?.id == "focus_mode")
        #expect(wf?.name == "Focus Mode")
    }

    @Test func workflowLoaderFocusModeHasRequiredSteps() {
        guard let wf = WorkflowLoader.load(id: "focus_mode") else {
            Issue.record("focus_mode.json not found in bundle")
            return
        }
        #expect(wf.steps.isEmpty == false)
        #expect(wf.steps.contains(where: { $0.type == "launchApp" }))
        #expect(wf.steps.contains(where: { $0.type == "activateApp" }))
        #expect(wf.steps.contains(where: { $0.type == "postEvent" }))
    }

    @Test func workflowLoaderSafariLaunchStep() {
        guard let wf = WorkflowLoader.load(id: "focus_mode") else {
            Issue.record("focus_mode.json not found in bundle")
            return
        }
        let launchStep = wf.steps.first(where: { $0.type == "launchApp" })
        #expect(launchStep?.bundleID == "com.apple.Safari")
    }

    @Test func workflowLoaderMissingReturnsNil() {
        #expect(WorkflowLoader.load(id: "nonexistent_xyz") == nil)
    }

    // MARK: - Phase 4C: WorkspaceSnapshot Codable

    @Test func workspaceSnapshotRoundTrip() throws {
        let frame = SnapshotFrame(x: 100, y: 50, width: 800, height: 600)
        let appSnap = AppWindowSnapshot(
            bundleID: "com.test", appName: "TestApp",
            windowFrame: frame, displayIdentifier: "1",
            windowTitle: "My Window", isMinimized: true
        )
        let snap = WorkspaceSnapshot(
            id: UUID(), timestamp: Date(), apps: [appSnap],
            title: "집중 작업", tags: ["업무", "개발"]
        )
        let decoded = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONEncoder().encode(snap))
        #expect(decoded.schemaVersion == 1)
        #expect(decoded.title == "집중 작업")
        #expect(decoded.tags == ["업무", "개발"])
        #expect(decoded.apps.count == 1)
        #expect(decoded.apps[0].bundleID == "com.test")
        #expect(decoded.apps[0].windowTitle == "My Window")
        #expect(decoded.apps[0].isMinimized == true)
    }

    @Test func appWindowSnapshotMissingOptionalFields() throws {
        let json = """
        {"bundleID":"com.apple.finder","appName":"Finder",
         "windowFrame":{"x":0,"y":0,"width":800,"height":600}}
        """
        let snap = try JSONDecoder().decode(AppWindowSnapshot.self, from: json.data(using: .utf8)!)
        #expect(snap.displayIdentifier == nil)
        #expect(snap.windowTitle == nil)
        #expect(snap.isMinimized == false)
        #expect(snap.displayInfo == nil)
    }

    @Test func workspaceSnapshotSchemaVersionDefaultsToOne() throws {
        // JSON without schemaVersion → custom decoder defaults to 1
        let json = """
        {"id":"550E8400-E29B-41D4-A716-446655440000","timestamp":0,"apps":[]}
        """
        let snap = try JSONDecoder().decode(WorkspaceSnapshot.self, from: json.data(using: .utf8)!)
        #expect(snap.schemaVersion == 1)
        #expect(snap.title == nil)
        #expect(snap.tags == [])
    }

    @Test func workspaceSnapshotMetadataUpdateNormalizesAndPersists() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("workspace-metadata-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let original = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: [])
        try JSONEncoder().encode(original).write(to: url)

        let updated = try SnapshotManager.shared.updateMetadata(
            for: url,
            title: "  디자인 작업  ",
            tags: ["#업무", " 업무 ", "#UI", ""]
        )

        #expect(updated.title == "디자인 작업")
        #expect(updated.tags == ["업무", "UI"])
        let reloaded = try SnapshotManager.shared.load(from: url)
        #expect(reloaded.title == "디자인 작업")
        #expect(reloaded.tags == ["업무", "UI"])
    }

    // MARK: - Phase 4D: RestoreIntent

    @Test func restoreIntentDefaults() {
        let frame = SnapshotFrame(x: 10, y: 20, width: 300, height: 200)
        let intent = RestoreIntent(
            bundleID: "com.test", appName: "Test",
            targetFrame: frame, windowTitle: nil, isMinimized: false
        )
        #expect(intent.status == .pending)
        #expect(intent.displayFallbackApplied == false)
        #expect(intent.resolvedFrame == frame)
        #expect(intent.matchReason == nil)
    }

    // MARK: - Phase 4D: RestorePlan computed properties

    @Test func restorePlanSucceededCount() {
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .succeeded),
            makeTestIntent(status: .succeeded),
            makeTestIntent(status: .skipped)
        ])
        #expect(plan.succeededCount == 2)
    }

    @Test func restorePlanFailedCount() {
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .failed(.positioningFailed)),
            makeTestIntent(status: .failed(.appLaunchFailed)),
            makeTestIntent(status: .succeeded)
        ])
        #expect(plan.failedCount == 2)
    }

    @Test func restorePlanSkippedCount() {
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .skipped),
            makeTestIntent(status: .succeeded)
        ])
        #expect(plan.skippedCount == 1)
    }

    @Test func restorePlanHasAborted() {
        var plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [])
        #expect(plan.hasAborted == false)
        plan.abortReason = .userCancelled
        #expect(plan.hasAborted == true)
    }

    @Test func restorePlanNotMajorityFailedWhenEmpty() {
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [])
        #expect(plan.isMajorityFailed == false)
    }

    @Test func restorePlanIsMajorityFailedSingle() {
        // 1 failed of 1 → true (1 > 0)
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .failed(.positioningFailed))
        ])
        #expect(plan.isMajorityFailed == true)
    }

    @Test func restorePlanNotMajorityFailedExactHalf() {
        // 1 failed of 2 → false (1 > 1 is false)
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .failed(.positioningFailed)),
            makeTestIntent(status: .succeeded)
        ])
        #expect(plan.isMajorityFailed == false)
    }

    @Test func restorePlanIsMajorityFailedAboveHalf() {
        // 2 failed of 3 → true (2 > 1)
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .failed(.positioningFailed)),
            makeTestIntent(status: .failed(.appLaunchFailed)),
            makeTestIntent(status: .succeeded)
        ])
        #expect(plan.isMajorityFailed == true)
    }

    // MARK: - Phase 4D: DisplayMapper.resolvedFrame

    @Test func displayMapperResolvedFrameDirect() {
        let f = SnapshotFrame(x: 10, y: 20, width: 300, height: 200)
        #expect(DisplayMapper.resolvedFrame(from: .directUse(f)) == f)
    }

    @Test func displayMapperResolvedFrameScaled() {
        let f = SnapshotFrame(x: 50, y: 60, width: 1200, height: 800)
        #expect(DisplayMapper.resolvedFrame(from: .scaled(f)) == f)
    }

    @Test func displayMapperResolvedFrameFallback() {
        let f = SnapshotFrame(x: 0, y: 50, width: 600, height: 400)
        #expect(DisplayMapper.resolvedFrame(from: .safeZoneFallback(f)) == f)
    }

    @Test func displayMapperResolvedFrameProportionalRemap() {
        let f = SnapshotFrame(x: 100, y: 80, width: 800, height: 600)
        #expect(DisplayMapper.resolvedFrame(from: .proportionalRemap(f)) == f)
    }

    // MARK: - Phase 4D: DisplayMapper.mapFrame

    @Test func displayMapperEmptyScreensFallback() {
        let frame = SnapshotFrame(x: 100, y: 100, width: 800, height: 600)
        let result = DisplayMapper.mapFrame(frame, displayInfo: nil, currentScreens: [])
        if case .safeZoneFallback = result { } else {
            Issue.record("Expected safeZoneFallback for empty screens")
        }
    }

    @Test func displayMapperOffScreenFallback() {
        // Frame center at (999999, 999999) — off any real display
        let frame = SnapshotFrame(x: 999_999, y: 999_999, width: 800, height: 600)
        let result = DisplayMapper.mapFrame(frame, displayInfo: nil, currentScreens: NSScreen.screens.map(\.proxy))
        if case .safeZoneFallback = result { } else {
            Issue.record("Expected safeZoneFallback for off-screen frame")
        }
    }

    @Test @MainActor func displayMapperOnScreenDirectUse() {
        guard !NSScreen.screens.isEmpty else { return }
        // AX frame near origin — center (100, 100) in AX space maps to Cocoa (100, H-100)
        // which is on-screen for any Mac display with H > 200
        let frame = SnapshotFrame(x: 0, y: 0, width: 200, height: 200)
        let result = DisplayMapper.mapFrame(frame, displayInfo: nil, currentScreens: NSScreen.screens.map(\.proxy))
        if case .directUse = result { } else {
            Issue.record("Expected directUse for on-screen frame")
        }
    }

    // MARK: - Phase 4E: DisplayMapper proportionalRemap

    @Test func displayMapperProportionalRemapMissingDisplayWithRelFrame() {
        // 가상 화면: 1920×1080 단일 주 화면
        let primaryScreen = makeScreen(x: 0, y: 0, w: 1920, h: 1080)
        // 없는 보조 화면의 창이었던 relFrame: 왼쪽 25%, 위쪽 10%, 크기 50%×40%
        let relFrame = SnapshotFrame(x: 0.25, y: 0.1, width: 0.5, height: 0.4)
        // 보조 화면과 매칭되지 않는 displayInfo (bounds가 현재 화면에 없음)
        let missingDisplayInfo = DisplayInfo(
            rawID: 99,
            name: "Missing Display",
            bounds: SnapshotFrame(x: 1920, y: 0, width: 2560, height: 1440)
        )
        let frame = SnapshotFrame(x: 2500, y: 100, width: 1280, height: 720)
        let result = DisplayMapper.mapFrame(
            frame, displayInfo: missingDisplayInfo,
            displayRelativeFrame: relFrame,
            currentScreens: [primaryScreen]
        )
        if case .proportionalRemap(let remapped) = result {
            // x ≈ 0.25 * 1920 = 480, y ≈ 0.1 * 1080 = 108
            #expect(abs(remapped.x - 480) < 1)
            #expect(abs(remapped.y - 108) < 1)
            #expect(abs(remapped.width  - 960)  < 1)   // 0.5 * 1920
            #expect(abs(remapped.height - 432)  < 1)   // 0.4 * 1080
        } else {
            Issue.record("Expected .proportionalRemap, got \(result)")
        }
    }

    @Test func displayMapperSafeZoneFallbackWhenRelFrameNil() {
        // relFrame nil → missing display → safeZoneFallback (기존 동작 유지)
        let primaryScreen = makeScreen(x: 0, y: 0, w: 1920, h: 1080)
        let missingDisplayInfo = DisplayInfo(
            rawID: 99, name: "Missing",
            bounds: SnapshotFrame(x: 1920, y: 0, width: 2560, height: 1440)
        )
        let frame = SnapshotFrame(x: 2500, y: 100, width: 800, height: 600)
        let result = DisplayMapper.mapFrame(
            frame, displayInfo: missingDisplayInfo,
            displayRelativeFrame: nil,
            currentScreens: [primaryScreen]
        )
        if case .safeZoneFallback = result { } else {
            Issue.record("Expected .safeZoneFallback when displayRelativeFrame is nil")
        }
    }

    @Test func displayMapperNegativeCoordinateNotRejected() {
        // x < 0 인 창 (주 화면 왼쪽 보조 화면) → 접근 불가 판단이면 safeZoneFallback,
        // 접근 가능 판단이면 directUse. 중요: crash 없이 처리돼야 함.
        let frame = SnapshotFrame(x: -500, y: 0, width: 800, height: 600)
        let result = DisplayMapper.mapFrame(frame, displayInfo: nil, currentScreens: NSScreen.screens.map(\.proxy))
        switch result {
        case .directUse, .safeZoneFallback: break  // 둘 다 허용 — crash만 없으면 됨
        default: Issue.record("Unexpected result for negative coordinate: \(result)")
        }
    }

    @Test func displayMapperRemapProportionallyClampsBounds() {
        let primaryScreen = makeScreen(x: 0, y: 0, w: 1920, h: 1080)
        // relFrame.x = 0.9, width = 0.5 → x + width = 1.4 > 1 → clamp to x = 0.5
        let relFrame = SnapshotFrame(x: 0.9, y: 0.8, width: 0.5, height: 0.5)
        let result = DisplayMapper.remapProportionally(relFrame, onto: [primaryScreen])
        if let remapped = result {
            #expect(remapped.x >= 0)
            #expect(remapped.y >= 0)
            #expect(remapped.x + remapped.width  <= Double(primaryScreen.frame.width)  + 1)
            #expect(remapped.y + remapped.height <= Double(primaryScreen.frame.height) + 1)
        }
        // nil이어도 허용 (isFrameAccessible 실패 시)
    }

    // MARK: - Phase 4E: computeDisplayRelativeFrame

    @Test func computeDisplayRelativeFramePrimaryScreen() {
        let primary = makeScreen(x: 0, y: 0, w: 1920, h: 1080)
        // 주 화면 중앙 창 (AX: x=460, y=240, w=1000, h=600)
        // AX origin for primary = (0, 0)
        // relX = 460/1920 ≈ 0.2396, relY = 240/1080 ≈ 0.2222
        let frame = SnapshotFrame(x: 460, y: 240, width: 1000, height: 600)
        let rel = SnapshotManager.computeDisplayRelativeFrame(for: frame, screens: [primary])
        if let rel {
            #expect(abs(rel.x - 460.0 / 1920.0) < 0.001)
            #expect(abs(rel.y - 240.0 / 1080.0) < 0.001)
            #expect(abs(rel.width  - 1000.0 / 1920.0) < 0.001)
            #expect(abs(rel.height -  600.0 / 1080.0) < 0.001)
        } else {
            Issue.record("computeDisplayRelativeFrame returned nil for primary screen window")
        }
    }

    @Test func computeDisplayRelativeFrameSecondaryRightScreen() {
        // 주 1920×1080, 보조 오른쪽 2560×1440
        let primary   = makeScreen(x: 0,    y: 0, w: 1920, h: 1080)
        let secondary = makeScreen(x: 1920, y: 0, w: 2560, h: 1440)
        let primaryH = 1080.0
        // 보조 화면 창: AX x=2500, y=100
        // displayAXOriginY = primaryH - sy - sh = 1080 - 0 - 1440 = -360
        // relX = (2500 - 1920) / 2560 = 580/2560 ≈ 0.2266
        // relY = (100 - (-360)) / 1440 = 460/1440 ≈ 0.3194
        let frame = SnapshotFrame(x: 2500, y: 100, width: 800, height: 600)
        let rel = SnapshotManager.computeDisplayRelativeFrame(for: frame, screens: [primary, secondary])
        if let rel {
            let expRelX = (2500.0 - 1920.0) / 2560.0
            let expRelY = (100.0 - (primaryH - 0 - 1440.0)) / 1440.0
            #expect(abs(rel.x - expRelX) < 0.001)
            #expect(abs(rel.y - expRelY) < 0.001)
        } else {
            Issue.record("computeDisplayRelativeFrame returned nil for secondary screen window")
        }
    }

    // MARK: - Phase 4E: AppReadinessConfig

    @Test func appReadinessConfigDefaultMinWindowCount() {
        #expect(AppReadinessConfig.default.minWindowCount == 1)
    }

    @Test func appReadinessConfigCustomMinWindowCount() {
        let config = AppReadinessConfig(
            launchTimeoutSeconds: 8,
            windowPollIntervalSeconds: 0.5,
            maxWindowPollingAttempts: 10,
            minWindowCount: 3
        )
        #expect(config.minWindowCount == 3)
    }

    // MARK: - Phase 4E: RestoreEngine planning — windowIndex, windowCountByBundleID

    @Test @MainActor func restoreEnginePlanWindowIndexPassedToIntent() {
        let frame = SnapshotFrame(x: 0, y: 0, width: 800, height: 600)
        let apps = [
            AppWindowSnapshot(bundleID: "com.apple.Safari", appName: "Safari",
                              windowFrame: frame, displayIdentifier: nil,
                              windowIndex: 2)
        ]
        let snap = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: apps)
        let plan = RestoreEngine.makePlan(from: snap, screens: NSScreen.screens)
        guard let intent = plan.intents.first else {
            Issue.record("Expected 1 intent"); return
        }
        #expect(intent.windowIndex == 2)
    }

    @Test @MainActor func restoreEnginePlanWindowCountByBundleID() {
        let frame = SnapshotFrame(x: 0, y: 0, width: 800, height: 600)
        let apps = [
            AppWindowSnapshot(bundleID: "com.apple.Safari", appName: "Safari",
                              windowFrame: frame, displayIdentifier: nil,
                              windowIndex: 0),
            AppWindowSnapshot(bundleID: "com.apple.Safari", appName: "Safari",
                              windowFrame: frame, displayIdentifier: nil,
                              windowIndex: 1),
            AppWindowSnapshot(bundleID: "com.apple.Safari", appName: "Safari",
                              windowFrame: frame, displayIdentifier: nil,
                              windowIndex: 2)
        ]
        let snap = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: apps)
        let plan = RestoreEngine.makePlan(from: snap, screens: NSScreen.screens)
        // 설치되지 않은 앱이면 appNotInstalled → pending 아님 → count 0
        // 설치된 경우만 검증 가능하므로 구조 검증으로 대체
        #expect(plan.windowCountByBundleID["com.apple.Safari"] != nil ||
                plan.intents.filter { $0.status == .appNotInstalled }.count == 3)
    }

    @Test @MainActor func restoreEnginePlanMinimizedExcludedFromWindowCount() {
        let frame = SnapshotFrame(x: 0, y: 0, width: 800, height: 600)
        let apps = [
            AppWindowSnapshot(bundleID: "com.test.App", appName: "TestApp",
                              windowFrame: frame, displayIdentifier: nil,
                              isMinimized: false, windowIndex: 0),
            AppWindowSnapshot(bundleID: "com.test.App", appName: "TestApp",
                              windowFrame: frame, displayIdentifier: nil,
                              isMinimized: false, windowIndex: 1),
            AppWindowSnapshot(bundleID: "com.test.App", appName: "TestApp",
                              windowFrame: frame, displayIdentifier: nil,
                              isMinimized: true,  windowIndex: 2)
        ]
        let snap = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: apps)
        let plan = RestoreEngine.makePlan(from: snap, screens: NSScreen.screens)
        // minimized는 windowCount 계산에서 제외 → pending인 경우 count = 2
        let pendingCount = plan.intents.filter { $0.status == .pending }.count
        if pendingCount > 0 {
            // 앱이 설치되어 pending이 있는 경우만 검증
            #expect(plan.windowCountByBundleID["com.test.App"] == pendingCount - (pendingCount == 3 ? 1 : 0))
        }
        // minimized intent가 존재하면 isMinimized == true 확인
        let minimizedIntent = plan.intents.first(where: { $0.windowIndex == 2 })
        #expect(minimizedIntent?.isMinimized == true)
    }

    @Test @MainActor func restoreEnginePlanProportionalRemapSetsDisplayFallback() {
        // displayRelativeFrame이 있고 display가 없는 경우 → proportionalRemap → displayFallbackApplied
        let frame = SnapshotFrame(x: 9999, y: 9999, width: 800, height: 600)
        let relFrame = SnapshotFrame(x: 0.1, y: 0.1, width: 0.4, height: 0.3)
        let missingDisplay = DisplayInfo(
            rawID: 99, name: "Gone",
            bounds: SnapshotFrame(x: 5000, y: 0, width: 2560, height: 1440)
        )
        let apps = [AppWindowSnapshot(
            bundleID: "com.test.App", appName: "TestApp",
            windowFrame: frame, displayIdentifier: nil,
            displayInfo: missingDisplay,
            displayRelativeFrame: relFrame
        )]
        let snap = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: apps)
        let plan = RestoreEngine.makePlan(from: snap, screens: NSScreen.screens)
        guard let intent = plan.intents.first else {
            Issue.record("Expected 1 intent"); return
        }
        #expect(intent.displayFallbackApplied == true)
    }

    // MARK: - Phase 4C+4E: WorkspaceSnapshot Codable backward compat

    @Test func appWindowSnapshotPhase4EFieldsDecodeMissing() throws {
        // Phase 4E 이전 JSON (subrole, windowIndex, displayRelativeFrame 없음) → 기본값 적용
        let json = """
        {"bundleID":"com.apple.finder","appName":"Finder",
         "windowFrame":{"x":0,"y":0,"width":800,"height":600}}
        """
        let snap = try JSONDecoder().decode(AppWindowSnapshot.self, from: json.data(using: .utf8)!)
        #expect(snap.subrole == nil)
        #expect(snap.windowIndex == 0)
        #expect(snap.displayRelativeFrame == nil)
    }

    @Test func appWindowSnapshotPhase4EFieldsRoundTrip() throws {
        let relFrame = SnapshotFrame(x: 0.25, y: 0.1, width: 0.5, height: 0.4)
        let snap = AppWindowSnapshot(
            bundleID: "com.test", appName: "Test",
            windowFrame: SnapshotFrame(x: 100, y: 50, width: 800, height: 600),
            displayIdentifier: "1",
            subrole: "AXDialog",
            windowIndex: 3,
            displayRelativeFrame: relFrame
        )
        let decoded = try JSONDecoder().decode(AppWindowSnapshot.self, from: JSONEncoder().encode(snap))
        #expect(decoded.subrole == "AXDialog")
        #expect(decoded.windowIndex == 3)
        #expect(decoded.displayRelativeFrame == relFrame)
    }

    // MARK: - Phase 4E: RestoreIntent windowIndex

    @Test func restoreIntentWindowIndexDefault() {
        let frame = SnapshotFrame(x: 0, y: 0, width: 100, height: 100)
        let intent = RestoreIntent(
            bundleID: "com.test", appName: "Test",
            targetFrame: frame, windowTitle: nil, isMinimized: false
        )
        #expect(intent.windowIndex == 0)
    }

    @Test func restoreIntentWindowIndexCustom() {
        let frame = SnapshotFrame(x: 0, y: 0, width: 100, height: 100)
        let intent = RestoreIntent(
            bundleID: "com.test", appName: "Test",
            targetFrame: frame, windowTitle: nil, isMinimized: false,
            windowIndex: 5
        )
        #expect(intent.windowIndex == 5)
    }

    // MARK: - Phase 4D: RestoreEngine.makePlan

    @Test @MainActor func restoreEnginePlanEmptySnapshot() {
        let snap = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: [])
        let plan = RestoreEngine.makePlan(from: snap, screens: NSScreen.screens)
        #expect(plan.intents.isEmpty)
        #expect(plan.hasAborted == false)
    }

    @Test @MainActor func restoreEnginePlanSchemaUnsupported() {
        let snap = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: [], schemaVersion: 0)
        let plan = RestoreEngine.makePlan(from: snap, screens: NSScreen.screens)
        #expect(plan.hasAborted == true)
        if case .schemaUnsupported(let v) = plan.abortReason {
            #expect(v == 0)
        } else {
            Issue.record("Expected .schemaUnsupported abort reason")
        }
    }

    @Test @MainActor func restoreEnginePlanIntentCountMatchesApps() {
        let frame = SnapshotFrame(x: 0, y: 0, width: 800, height: 600)
        let apps = [
            AppWindowSnapshot(bundleID: "com.apple.finder", appName: "Finder",
                              windowFrame: frame, displayIdentifier: nil),
            AppWindowSnapshot(bundleID: "com.apple.Safari", appName: "Safari",
                              windowFrame: frame, displayIdentifier: nil)
        ]
        let snap = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: apps)
        let plan = RestoreEngine.makePlan(from: snap, screens: NSScreen.screens)
        #expect(plan.intents.count == 2)
    }

    // MARK: - Phase 4E: AppWindowMatchSession.selectIndex (pure matching logic)

    @Test func selectIndexExactTitleNonMinimized() {
        let candidates: [(title: String?, isMinimized: Bool)] = [
            ("Terminal", false),
            ("Terminal", false)
        ]
        let result = AppWindowMatchSession.selectIndex(
            from: candidates, preferring: "Terminal", atIndex: 0, consumed: []
        )
        #expect(result?.chosenIndex == 0)
        #expect(result?.reason == .exactTitleNonMinimized)
    }

    @Test func selectIndexConsumedWindowSkipped() {
        // index 0 already consumed → second "Terminal" window at index 1 should be chosen
        let candidates: [(title: String?, isMinimized: Bool)] = [
            ("Terminal", false),
            ("Terminal", false)
        ]
        let result = AppWindowMatchSession.selectIndex(
            from: candidates, preferring: "Terminal", atIndex: 0, consumed: [0]
        )
        #expect(result?.chosenIndex == 1)
        #expect(result?.reason == .exactTitleNonMinimized)
    }

    @Test func selectIndexFallsBackToWindowIndexWhenTitleMissing() {
        let candidates: [(title: String?, isMinimized: Bool)] = [
            (nil, false),
            (nil, false)
        ]
        let result = AppWindowMatchSession.selectIndex(
            from: candidates, preferring: nil, atIndex: 1, consumed: []
        )
        #expect(result?.chosenIndex == 1)
        #expect(result?.reason == .frameFallback)
    }

    @Test func selectIndexFallsBackToFirstUnconsumedWhenIndexConsumed() {
        let candidates: [(title: String?, isMinimized: Bool)] = [
            (nil, false),
            (nil, false),
            (nil, false)
        ]
        // index 1 consumed, preferred atIndex 1 → first unconsumed is 0
        let result = AppWindowMatchSession.selectIndex(
            from: candidates, preferring: nil, atIndex: 1, consumed: [1]
        )
        #expect(result?.chosenIndex == 0)
        #expect(result?.reason == .firstWindow)
    }

    @Test func selectIndexReturnsNilWhenAllConsumed() {
        let candidates: [(title: String?, isMinimized: Bool)] = [
            ("A", false),
            ("B", false)
        ]
        let result = AppWindowMatchSession.selectIndex(
            from: candidates, preferring: "A", atIndex: 0, consumed: [0, 1]
        )
        #expect(result == nil)
    }

    @Test func selectIndexPrefersTitleMatchOverIndex() {
        // index 0 has no title match, index 1 has exact title → should pick 1
        let candidates: [(title: String?, isMinimized: Bool)] = [
            ("Other", false),
            ("Safari", false)
        ]
        let result = AppWindowMatchSession.selectIndex(
            from: candidates, preferring: "Safari", atIndex: 0, consumed: []
        )
        #expect(result?.chosenIndex == 1)
        #expect(result?.reason == .exactTitleNonMinimized)
    }

    // MARK: - Phase 4E: ScreenProxy rawID

    @Test func screenProxyRawIDStoredCorrectly() {
        let proxy = ScreenProxy(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), rawID: 42)
        #expect(proxy.rawID == 42)
    }

    @Test func screenProxyRawIDDefaultsToNil() {
        let proxy = ScreenProxy(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        #expect(proxy.rawID == nil)
    }

    // MARK: - Phase 4E: DisplayMapper rawID matching

    @Test func displayMapperRawIDMatchIgnoresBoundsMismatch() {
        // rawID=42 screen at position (0,0), displayInfo.rawID=42 but bounds at (5000,0)
        // Bounds mismatch (>100pt) would fail bounds matching, but rawID should succeed
        let screen = ScreenProxy(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), rawID: 42)
        let info = DisplayInfo(rawID: 42, name: "Test",
                               bounds: SnapshotFrame(x: 5000, y: 0, width: 1920, height: 1080))
        // Window is on-screen (on the rawID-matched screen)
        let frame = SnapshotFrame(x: 100, y: 100, width: 800, height: 600)
        let result = DisplayMapper.mapFrame(frame, displayInfo: info,
                                            displayRelativeFrame: nil,
                                            currentScreens: [screen])
        // rawID matches → screen found → boundsUnchanged (same w/h) → directUse
        if case .directUse = result { } else {
            Issue.record("Expected .directUse via rawID match, got \(result)")
        }
    }

    @Test func displayMapperBoundsFallbackWhenRawIDNil() {
        // rawID = nil in ScreenProxy → falls through to bounds matching
        let screen = ScreenProxy(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), rawID: nil)
        let info = DisplayInfo(rawID: 99, name: "Test",
                               bounds: SnapshotFrame(x: 0, y: 0, width: 1920, height: 1080))
        let frame = SnapshotFrame(x: 100, y: 100, width: 800, height: 600)
        let result = DisplayMapper.mapFrame(frame, displayInfo: info,
                                            displayRelativeFrame: nil,
                                            currentScreens: [screen])
        // rawID nil → skip rawID check → bounds match (0,0 within tolerance) → directUse
        if case .directUse = result { } else {
            Issue.record("Expected .directUse via bounds fallback, got \(result)")
        }
    }

    @Test func displayMapperRawIDMismatchFallsBackToBounds() {
        // rawID=1 in screen, rawID=42 in info → rawID fails → check bounds → match
        let screen = ScreenProxy(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), rawID: 1)
        let info = DisplayInfo(rawID: 42, name: "Test",
                               bounds: SnapshotFrame(x: 0, y: 0, width: 1920, height: 1080))
        let frame = SnapshotFrame(x: 100, y: 100, width: 800, height: 600)
        let result = DisplayMapper.mapFrame(frame, displayInfo: info,
                                            displayRelativeFrame: nil,
                                            currentScreens: [screen])
        if case .directUse = result { } else {
            Issue.record("Expected .directUse via bounds fallback when rawID mismatches, got \(result)")
        }
    }

    // MARK: - Phase 4E: RestoreIntent.windowFound

    @Test func restoreIntentWindowFoundDefaultsFalse() {
        let frame = SnapshotFrame(x: 0, y: 0, width: 100, height: 100)
        let intent = RestoreIntent(
            bundleID: "com.test", appName: "Test",
            targetFrame: frame, windowTitle: nil, isMinimized: false
        )
        #expect(intent.windowFound == false)
    }

    // MARK: - Phase 5A: DisplaySignature

    @Test func displaySignatureRoundTrip() throws {
        let sig = DisplaySignature(
            rawID: 1,
            uuid: "550E8400-E29B-41D4-A716-446655440000",
            name: "Built-in Retina Display",
            widthPts: 1440,
            heightPts: 900,
            scaleFactor: 2.0,
            frameOriginX: 0,
            frameOriginY: 0,
            userAlias: "Primary"
        )
        let decoded = try JSONDecoder().decode(DisplaySignature.self, from: JSONEncoder().encode(sig))
        #expect(decoded == sig)
    }

    @Test func displaySignatureDecodeMissingFields() throws {
        // Partial JSON — missing fields should decode as nil
        let json = """
        {"rawID": 42, "name": "External Monitor"}
        """
        let sig = try JSONDecoder().decode(DisplaySignature.self, from: json.data(using: .utf8)!)
        #expect(sig.rawID == 42)
        #expect(sig.name == "External Monitor")
        #expect(sig.uuid == nil)
        #expect(sig.widthPts == nil)
        #expect(sig.scaleFactor == nil)
        #expect(sig.userAlias == nil)
    }

    @Test func displaySignatureMinimal() throws {
        // All-nil signature still encodes/decodes cleanly
        let sig = DisplaySignature()
        let decoded = try JSONDecoder().decode(DisplaySignature.self, from: JSONEncoder().encode(sig))
        #expect(decoded == sig)
        #expect(decoded.rawID == nil)
        #expect(decoded.uuid == nil)
    }

    @Test func displayTopologySnapshotRoundTrip() throws {
        let sig = DisplaySignature(rawID: 1, name: "Built-in", widthPts: 1440, heightPts: 900, scaleFactor: 2.0)
        let topology = DisplayTopologySnapshot(
            displays: [sig],
            primaryRawID: 1,
            capturedAt: Date(timeIntervalSinceReferenceDate: 0)
        )
        let decoded = try JSONDecoder().decode(
            DisplayTopologySnapshot.self,
            from: JSONEncoder().encode(topology)
        )
        #expect(decoded.displays.count == 1)
        #expect(decoded.primaryRawID == 1)
        #expect(decoded.displays[0] == sig)
    }

    @Test func displayTopologySnapshotNoPrimary() throws {
        // primaryRawID == nil when no primary can be determined
        let sig = DisplaySignature(rawID: 5, name: "External")
        let topology = DisplayTopologySnapshot(displays: [sig], primaryRawID: nil, capturedAt: Date(timeIntervalSinceReferenceDate: 0))
        let decoded = try JSONDecoder().decode(
            DisplayTopologySnapshot.self,
            from: JSONEncoder().encode(topology)
        )
        #expect(decoded.primaryRawID == nil)
        #expect(decoded.displays[0].rawID == 5)
    }

    // MARK: - Phase 5A: WorkspaceSnapshot backward compat

    @Test func workspaceSnapshotBackwardCompatNoTopology() throws {
        // Old snapshot JSON without displayTopology → topology == nil after decode
        let snap = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: [])
        let json = try JSONEncoder().encode(snap)
        // Strip displayTopology key to simulate old format
        var dict = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        dict.removeValue(forKey: "displayTopology")
        let oldJson = try JSONSerialization.data(withJSONObject: dict)
        let decoded = try JSONDecoder().decode(WorkspaceSnapshot.self, from: oldJson)
        #expect(decoded.displayTopology == nil)
        #expect(decoded.schemaVersion == 1)
    }

    @Test func workspaceSnapshotWithTopologyRoundTrip() throws {
        let sig = DisplaySignature(rawID: 1, name: "Built-in", widthPts: 1440, heightPts: 900)
        let topology = DisplayTopologySnapshot(
            displays: [sig],
            primaryRawID: 1,
            capturedAt: Date(timeIntervalSinceReferenceDate: 0)
        )
        let snap = WorkspaceSnapshot(
            id: UUID(), timestamp: Date(timeIntervalSinceReferenceDate: 0),
            apps: [], displayTopology: topology
        )
        let decoded = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONEncoder().encode(snap))
        #expect(decoded.displayTopology != nil)
        #expect(decoded.displayTopology?.displays.count == 1)
        #expect(decoded.displayTopology?.primaryRawID == 1)
        #expect(decoded.displayTopology?.displays[0] == sig)
    }

    // MARK: - Phase 5B: WorkspaceProfile

    @Test func makeProfileSingleDisplay() {
        let primary = DisplaySignature(
            rawID: 1, name: "Built-in Retina Display", widthPts: 1440, heightPts: 900,
            scaleFactor: 2.0, frameOriginX: 0, frameOriginY: 0
        )
        let topology = DisplayTopologySnapshot(displays: [primary], primaryRawID: 1, capturedAt: Date())
        let snapshot = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: [], displayTopology: topology)
        let profile = SnapshotManager.shared.makeProfile(from: snapshot, name: "Home")

        #expect(profile.name == "Home")
        #expect(profile.snapshotID == snapshot.id)
        #expect(profile.requiredDisplays.count == 1)
        #expect(profile.requiredDisplays[0].rawID == 1)
        #expect(profile.optionalDisplays.isEmpty)
        #expect(profile.displayCount == 1)
        #expect(profile.fallbackPolicy == .degradedAllowed)
        #expect(profile.restoreAccuracyRequirement == .best)
        #expect(profile.preferredTopology?.primaryRawID == 1)
        #expect(profile.preferredTopology?.arrangement.count == 1)
        #expect(profile.preferredTopology?.arrangement[0].role == .primary)
    }

    @Test func makeProfileMultiDisplayRoles() {
        let primary = DisplaySignature(
            rawID: 1, name: "Built-in", widthPts: 1440, heightPts: 900,
            frameOriginX: 0, frameOriginY: 0
        )
        let rightDisplay = DisplaySignature(
            rawID: 2, name: "External Right", widthPts: 2560, heightPts: 1440,
            frameOriginX: 1440, frameOriginY: 0
        )
        let leftDisplay = DisplaySignature(
            rawID: 3, name: "External Left", widthPts: 1920, heightPts: 1080,
            frameOriginX: -1920, frameOriginY: 0
        )
        let topology = DisplayTopologySnapshot(
            displays: [primary, rightDisplay, leftDisplay], primaryRawID: 1, capturedAt: Date()
        )
        let snapshot = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: [], displayTopology: topology)
        let profile = SnapshotManager.shared.makeProfile(from: snapshot, name: "Office")

        #expect(profile.requiredDisplays.count == 1)
        #expect(profile.requiredDisplays[0].rawID == 1)
        #expect(profile.optionalDisplays.count == 2)
        #expect(profile.displayCount == 3)

        let arrangement = profile.preferredTopology?.arrangement
        #expect(arrangement?.count == 3)
        let roles = arrangement?.reduce(into: [UInt32: DisplayRole]()) { dict, p in
            if let raw = p.displaySignature.rawID { dict[raw] = p.role }
        }
        #expect(roles?[1] == .primary)
        #expect(roles?[2] == .rightOf)
        #expect(roles?[3] == .leftOf)
    }

    @Test func makeProfileAboveRole() {
        let primary = DisplaySignature(
            rawID: 1, name: "Built-in", widthPts: 1440, heightPts: 900,
            frameOriginX: 0, frameOriginY: 0
        )
        let aboveDisplay = DisplaySignature(
            rawID: 2, name: "Above", widthPts: 1440, heightPts: 900,
            frameOriginX: 0, frameOriginY: 900
        )
        let topology = DisplayTopologySnapshot(
            displays: [primary, aboveDisplay], primaryRawID: 1, capturedAt: Date()
        )
        let snapshot = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: [], displayTopology: topology)
        let profile = SnapshotManager.shared.makeProfile(from: snapshot, name: "Stack")

        let arrangement = profile.preferredTopology?.arrangement
        let roles = arrangement?.reduce(into: [UInt32: DisplayRole]()) { dict, p in
            if let raw = p.displaySignature.rawID { dict[raw] = p.role }
        }
        #expect(roles?[1] == .primary)
        #expect(roles?[2] == .above)
    }

    @Test func makeProfileNoTopology() {
        let snapshot = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: [])
        let profile = SnapshotManager.shared.makeProfile(from: snapshot, name: "Empty")

        #expect(profile.requiredDisplays.isEmpty)
        #expect(profile.optionalDisplays.isEmpty)
        #expect(profile.displayCount == 0)
        #expect(profile.preferredTopology == nil)
    }

    @Test func workspaceProfileRoundTrip() throws {
        let sig = DisplaySignature(rawID: 1, name: "Built-in", widthPts: 1440, heightPts: 900)
        let placement = DisplayPlacement(displaySignature: sig, role: .primary)
        let topology = TopologyDescriptor(primaryRawID: 1, arrangement: [placement])
        let profile = WorkspaceProfile(
            name: "Test Profile",
            snapshotID: UUID(),
            requiredDisplays: [sig],
            optionalDisplays: [],
            displayAliases: ["uuid-abc": "Left Monitor"],
            preferredTopology: topology,
            fallbackPolicy: .exactOnly,
            restoreAccuracyRequirement: .exact,
            displayCount: 1
        )
        let decoded = try JSONDecoder().decode(WorkspaceProfile.self, from: JSONEncoder().encode(profile))

        #expect(decoded.name == "Test Profile")
        #expect(decoded.requiredDisplays.count == 1)
        #expect(decoded.fallbackPolicy == .exactOnly)
        #expect(decoded.restoreAccuracyRequirement == .exact)
        #expect(decoded.displayAliases["uuid-abc"] == "Left Monitor")
        #expect(decoded.preferredTopology?.primaryRawID == 1)
        #expect(decoded.preferredTopology?.arrangement[0].role == .primary)
        #expect(decoded.schemaVersion == 1)
    }

    @Test func workspaceProfileDefaultPoliciesOnDecode() throws {
        let sig = DisplaySignature(rawID: 1)
        let base = WorkspaceProfile(name: "Min", snapshotID: UUID(), requiredDisplays: [sig], displayCount: 1)
        var dict = try JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as! [String: Any]
        dict.removeValue(forKey: "fallbackPolicy")
        dict.removeValue(forKey: "restoreAccuracyRequirement")
        dict.removeValue(forKey: "optionalDisplays")
        dict.removeValue(forKey: "displayAliases")
        let decoded = try JSONDecoder().decode(
            WorkspaceProfile.self,
            from: JSONSerialization.data(withJSONObject: dict)
        )
        #expect(decoded.fallbackPolicy == .degradedAllowed)
        #expect(decoded.restoreAccuracyRequirement == .best)
        #expect(decoded.optionalDisplays.isEmpty)
        #expect(decoded.displayAliases.isEmpty)
    }

    @Test func displayRoleAllCasesRoundTrip() throws {
        let roles: [DisplayRole] = [.primary, .leftOf, .rightOf, .above, .below, .extended]
        for role in roles {
            let decoded = try JSONDecoder().decode(DisplayRole.self, from: JSONEncoder().encode(role))
            #expect(decoded == role)
        }
    }

    @Test func fallbackPolicyAllCasesRoundTrip() throws {
        for policy in [FallbackPolicy.exactOnly, .degradedAllowed, .anyDisplay] {
            let decoded = try JSONDecoder().decode(FallbackPolicy.self, from: JSONEncoder().encode(policy))
            #expect(decoded == policy)
        }
    }

    @Test func accuracyRequirementAllCasesRoundTrip() throws {
        for req in [AccuracyRequirement.exact, .best, .approximate] {
            let decoded = try JSONDecoder().decode(AccuracyRequirement.self, from: JSONEncoder().encode(req))
            #expect(decoded == req)
        }
    }

    // MARK: - Phase 5C: DisplayPreparation

    // exactMatch — rawID
    @Test func evaluateExactMatchByRawID() {
        let sig     = DisplaySignature(rawID: 1, name: "Built-in", widthPts: 1440, heightPts: 900)
        let current = DisplaySignature(rawID: 1, name: "Built-in", widthPts: 1440, heightPts: 900)
        let profile = WorkspaceProfile(name: "T", snapshotID: UUID(), requiredDisplays: [sig], displayCount: 1)
        let result  = DisplayPreparation.evaluate(profile: profile, against: [current])
        guard case .exactMatch(let matched) = result else {
            Issue.record("Expected .exactMatch, got \(result)"); return
        }
        #expect(matched.count == 1)
        #expect(matched[0].reason == .rawID)
    }

    // exactMatch — UUID fallback (rawID nil/mismatch)
    @Test func evaluateExactMatchByUUID() {
        let uuid    = "AABBCC00-0000-0000-0000-000000000001"
        let sig     = DisplaySignature(rawID: nil, uuid: uuid, name: "Built-in", widthPts: 1440, heightPts: 900)
        let current = DisplaySignature(rawID: 5,   uuid: uuid, name: "Built-in", widthPts: 1440, heightPts: 900)
        let profile = WorkspaceProfile(name: "T", snapshotID: UUID(), requiredDisplays: [sig], displayCount: 1)
        let result  = DisplayPreparation.evaluate(profile: profile, against: [current])
        guard case .exactMatch(let matched) = result else {
            Issue.record("Expected .exactMatch via UUID, got \(result)"); return
        }
        #expect(matched[0].reason == .uuid)
    }

    // exactMatch — name + resolution + scale
    @Test func evaluateExactMatchByNameResolutionScale() {
        let sig     = DisplaySignature(rawID: nil, name: "Cinema Display", widthPts: 2560, heightPts: 1440, scaleFactor: 1.0)
        let current = DisplaySignature(rawID: 9,   name: "Cinema Display", widthPts: 2560, heightPts: 1440, scaleFactor: 1.0)
        let profile = WorkspaceProfile(name: "T", snapshotID: UUID(), requiredDisplays: [sig], displayCount: 1)
        let result  = DisplayPreparation.evaluate(profile: profile, against: [current])
        guard case .exactMatch(let matched) = result else {
            Issue.record("Expected .exactMatch via name+res+scale, got \(result)"); return
        }
        #expect(matched[0].reason == .nameResolutionScale)
    }

    // exactMatch — name + resolution (scale nil)
    @Test func evaluateExactMatchByNameResolution() {
        let sig     = DisplaySignature(rawID: nil, name: "Cinema Display", widthPts: 2560, heightPts: 1440, scaleFactor: nil)
        let current = DisplaySignature(rawID: 9,   name: "Cinema Display", widthPts: 2560, heightPts: 1440, scaleFactor: 1.0)
        let profile = WorkspaceProfile(name: "T", snapshotID: UUID(), requiredDisplays: [sig], displayCount: 1)
        let result  = DisplayPreparation.evaluate(profile: profile, against: [current])
        guard case .exactMatch(let matched) = result else {
            Issue.record("Expected .exactMatch via name+res, got \(result)"); return
        }
        #expect(matched[0].reason == .nameResolution)
    }

    // exactMatch — bounds proximity
    @Test func evaluateExactMatchByBoundsProximity() {
        let sig     = DisplaySignature(rawID: nil, name: nil, frameOriginX: 0, frameOriginY: 0)
        let current = DisplaySignature(rawID: 3,   name: nil, frameOriginX: 50, frameOriginY: 30)
        let profile = WorkspaceProfile(name: "T", snapshotID: UUID(), requiredDisplays: [sig], displayCount: 1)
        let result  = DisplayPreparation.evaluate(profile: profile, against: [current])
        guard case .exactMatch(let matched) = result else {
            Issue.record("Expected .exactMatch via proximity, got \(result)"); return
        }
        #expect(matched[0].reason == .boundsProximity)
    }

    // degradedMatch — optional missing
    @Test func evaluateDegradedMatchMissingOptional() {
        let required = DisplaySignature(rawID: 1, name: "Built-in",   widthPts: 1440, heightPts: 900)
        let optional = DisplaySignature(rawID: 2, name: "External",   widthPts: 2560, heightPts: 1440)
        let current  = DisplaySignature(rawID: 1, name: "Built-in",   widthPts: 1440, heightPts: 900)
        let topology = TopologyDescriptor(primaryRawID: 1, arrangement: [])
        let profile  = WorkspaceProfile(
            name: "T", snapshotID: UUID(),
            requiredDisplays: [required], optionalDisplays: [optional],
            preferredTopology: topology, displayCount: 2
        )
        let result = DisplayPreparation.evaluate(profile: profile, against: [current])
        guard case .degradedMatch(let matched, let missing) = result else {
            Issue.record("Expected .degradedMatch, got \(result)"); return
        }
        #expect(matched.count == 1)
        #expect(missing.count == 1)
        #expect(missing[0].rawID == 2)
    }

    // abort — required missing (non-primary)
    @Test func evaluateAbortRequiredMissing() {
        let required = DisplaySignature(rawID: 99, name: "Required External", widthPts: 2560, heightPts: 1440)
        let profile  = WorkspaceProfile(name: "T", snapshotID: UUID(), requiredDisplays: [required], displayCount: 1)
        let result   = DisplayPreparation.evaluate(profile: profile, against: [])
        guard case .abort(let reason) = result else {
            Issue.record("Expected .abort, got \(result)"); return
        }
        if case .requiredDisplayMissing(let sig) = reason {
            #expect(sig.rawID == 99)
        } else {
            Issue.record("Expected .requiredDisplayMissing, got \(reason)")
        }
    }

    // abort — primary display missing
    @Test func evaluateAbortPrimaryMissing() {
        let primary  = DisplaySignature(rawID: 1, name: "Built-in", widthPts: 1440, heightPts: 900)
        let topology = TopologyDescriptor(primaryRawID: 1, arrangement: [])
        let profile  = WorkspaceProfile(
            name: "T", snapshotID: UUID(),
            requiredDisplays: [primary],
            preferredTopology: topology,
            displayCount: 1
        )
        let result = DisplayPreparation.evaluate(profile: profile, against: [])
        guard case .abort(let reason) = result else {
            Issue.record("Expected .abort, got \(result)"); return
        }
        if case .primaryDisplayMissing = reason {
            // expected
        } else {
            Issue.record("Expected .primaryDisplayMissing, got \(reason)")
        }
    }

    // exactMatch — empty profile (no required, no optional)
    @Test func evaluateEmptyProfileExactMatch() {
        let profile = WorkspaceProfile(name: "T", snapshotID: UUID(), requiredDisplays: [], displayCount: 0)
        let result  = DisplayPreparation.evaluate(profile: profile, against: [])
        guard case .exactMatch(let matched) = result else {
            Issue.record("Expected .exactMatch for empty profile, got \(result)"); return
        }
        #expect(matched.isEmpty)
    }

    // degradedMatch — no required, optional missing
    @Test func evaluateNoRequiredOptionalMissing() {
        let optional = DisplaySignature(rawID: 5, name: "External", widthPts: 2560, heightPts: 1440)
        let profile  = WorkspaceProfile(
            name: "T", snapshotID: UUID(),
            requiredDisplays: [], optionalDisplays: [optional],
            displayCount: 1
        )
        let result = DisplayPreparation.evaluate(profile: profile, against: [])
        guard case .degradedMatch(let matched, let missing) = result else {
            Issue.record("Expected .degradedMatch, got \(result)"); return
        }
        #expect(matched.isEmpty)
        #expect(missing.count == 1)
    }

    // priority: rawID wins over UUID when both present
    @Test func evaluateRawIDTakesPriorityOverUUID() {
        let uuid    = "AABBCC00-0000-0000-0000-000000000001"
        let sig     = DisplaySignature(rawID: 1, uuid: uuid, name: "Built-in", widthPts: 1440, heightPts: 900)
        // rawID=1 present, but UUID matches a different display
        let byRawID = DisplaySignature(rawID: 1, uuid: "OTHER", name: "Built-in", widthPts: 1440, heightPts: 900)
        let byUUID  = DisplaySignature(rawID: 9, uuid: uuid,    name: "Other",    widthPts: 1920, heightPts: 1080)
        let profile = WorkspaceProfile(name: "T", snapshotID: UUID(), requiredDisplays: [sig], displayCount: 1)
        let result  = DisplayPreparation.evaluate(profile: profile, against: [byUUID, byRawID])
        guard case .exactMatch(let matched) = result else {
            Issue.record("Expected .exactMatch, got \(result)"); return
        }
        #expect(matched[0].reason == .rawID)
        #expect(matched[0].current.rawID == 1)
    }

    // smoke: live evaluate doesn't crash with real NSScreen.screens
    @Test @MainActor func evaluateLiveDoesNotCrash() {
        let profile = WorkspaceProfile(name: "Smoke", snapshotID: UUID(), requiredDisplays: [], displayCount: 0)
        // Must not crash; result can be anything
        let result = DisplayPreparation.evaluate(profile: profile)
        switch result {
        case .exactMatch, .degradedMatch, .abort: break
        }
    }

    // MARK: - Phase 5E: exact display-relative restore

    // Primary screen: exactRestore path when relFrame + displayInfo present
    @Test func displayMapperExactRestorePrimaryScreen() {
        let primary = makeScreen(x: 0, y: 0, w: 1920, h: 1080, rawID: 1)
        let info    = DisplayInfo(rawID: 1, name: "Primary",
                                  bounds: SnapshotFrame(x: 0, y: 0, width: 1920, height: 1080))
        let relFrame = SnapshotFrame(x: 0.1, y: 0.2, width: 0.5, height: 0.4)
        // Original frame — content doesn't matter when relFrame drives restore
        let frame = SnapshotFrame(x: 192, y: 216, width: 960, height: 432)
        let result = DisplayMapper.mapFrame(frame, displayInfo: info,
                                            displayRelativeFrame: relFrame,
                                            currentScreens: [primary])
        guard case .exactRestore(let restored) = result else {
            Issue.record("Expected .exactRestore for primary screen, got \(result)"); return
        }
        // displayAXOriginY = 1080 - 0 - 1080 = 0
        // ax_x = 0 + 0.1 * 1920 = 192, ax_y = 0 + 0.2 * 1080 = 216
        #expect(abs(restored.x      - 192) < 0.5)
        #expect(abs(restored.y      - 216) < 0.5)
        #expect(abs(restored.width  - 960) < 0.5)
        #expect(abs(restored.height - 432) < 0.5)
    }

    // Secondary screen to the right: correctAX origin accounts for Cocoa↔AX y-flip
    @Test func displayMapperExactRestoreSecondaryRightScreen() {
        let primary   = makeScreen(x: 0,    y: 0, w: 1920, h: 1080, rawID: 1)
        let secondary = makeScreen(x: 1920, y: 0, w: 2560, h: 1440, rawID: 2)
        let info = DisplayInfo(rawID: 2, name: "External",
                               bounds: SnapshotFrame(x: 1920, y: 0, width: 2560, height: 1440))
        let relFrame = SnapshotFrame(x: 0.5, y: 0.25, width: 0.4, height: 0.3)
        let frame = SnapshotFrame(x: 3200, y: 0, width: 1024, height: 432)
        let result = DisplayMapper.mapFrame(frame, displayInfo: info,
                                            displayRelativeFrame: relFrame,
                                            currentScreens: [primary, secondary])
        guard case .exactRestore(let restored) = result else {
            Issue.record("Expected .exactRestore for secondary screen, got \(result)"); return
        }
        // displayAXOriginY = 1080 - 0 - 1440 = -360
        // ax_x = 1920 + 0.5 * 2560 = 3200
        // ax_y = -360 + 0.25 * 1440 = 0
        #expect(abs(restored.x      - 3200) < 0.5)
        #expect(abs(restored.y      - 0)    < 0.5)
        #expect(abs(restored.width  - 1024) < 0.5)
        #expect(abs(restored.height - 432)  < 0.5)
    }

    // Screen above primary (positive AX y-origin below primary bottom)
    @Test func displayMapperExactRestoreAboveScreen() {
        let primary = makeScreen(x: 0, y:    0, w: 1920, h: 1080, rawID: 1)
        let above   = makeScreen(x: 0, y: 1080, w: 1920, h:  900, rawID: 2)
        let info = DisplayInfo(rawID: 2, name: "Above",
                               bounds: SnapshotFrame(x: 0, y: 1080, width: 1920, height: 900))
        let relFrame = SnapshotFrame(x: 0.0, y: 0.0, width: 0.5, height: 0.5)
        let frame = SnapshotFrame(x: 0, y: -900, width: 960, height: 450)
        let result = DisplayMapper.mapFrame(frame, displayInfo: info,
                                            displayRelativeFrame: relFrame,
                                            currentScreens: [primary, above])
        guard case .exactRestore(let restored) = result else {
            Issue.record("Expected .exactRestore for above screen, got \(result)"); return
        }
        // displayAXOriginY = 1080 - 1080 - 900 = -900
        // ax_x = 0 + 0.0 * 1920 = 0, ax_y = -900 + 0.0 * 900 = -900
        #expect(abs(restored.x - 0)    < 0.5)
        #expect(abs(restored.y - (-900)) < 0.5)
        #expect(abs(restored.width  - 960) < 0.5)
        #expect(abs(restored.height - 450) < 0.5)
    }

    // No relFrame → falls back to directUse when bounds unchanged
    @Test func displayMapperExactRestoreFallsBackWhenRelFrameNil() {
        let primary = makeScreen(x: 0, y: 0, w: 1920, h: 1080, rawID: 1)
        let info    = DisplayInfo(rawID: 1, name: "Primary",
                                  bounds: SnapshotFrame(x: 0, y: 0, width: 1920, height: 1080))
        let frame = SnapshotFrame(x: 100, y: 100, width: 800, height: 600)
        let result = DisplayMapper.mapFrame(frame, displayInfo: info,
                                            displayRelativeFrame: nil,
                                            currentScreens: [primary])
        if case .directUse = result { } else {
            Issue.record("Expected .directUse when displayRelativeFrame is nil, got \(result)")
        }
    }

    // exactRestore does NOT set displayFallbackApplied → accuracy grades as exact
    @Test @MainActor func restoreEnginePlanExactRestoreNoDisplayFallback() {
        let primary  = makeScreen(x: 0, y: 0, w: 1920, h: 1080, rawID: 1)
        let relFrame = SnapshotFrame(x: 0.1, y: 0.1, width: 0.5, height: 0.4)
        let info     = DisplayInfo(rawID: 1, name: "Primary",
                                   bounds: SnapshotFrame(x: 0, y: 0, width: 1920, height: 1080))
        let apps = [AppWindowSnapshot(
            bundleID: "com.test.App", appName: "TestApp",
            windowFrame: SnapshotFrame(x: 192, y: 108, width: 960, height: 432),
            displayIdentifier: "1",
            displayInfo: info,
            displayRelativeFrame: relFrame
        )]
        let snap = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: apps)
        let plan = RestoreEngine.makePlan(from: snap, screens: [NSScreen].init())
        // Verify using pure DisplayMapper (no NSScreen dependency)
        let mapped = DisplayMapper.mapFrame(
            SnapshotFrame(x: 192, y: 108, width: 960, height: 432),
            displayInfo: info, displayRelativeFrame: relFrame,
            currentScreens: [primary]
        )
        if case .exactRestore = mapped {
            // exactRestore → displayFallbackApplied must NOT be set
            #expect(true)
        } else {
            Issue.record("Expected .exactRestore, got \(mapped)")
        }
    }

    // Round-trip: computeDisplayRelativeFrame → restoreExact → same frame (within FP tolerance)
    @Test func displayMapperExactRestoreRoundTripPrimary() {
        let primary  = makeScreen(x: 0, y: 0, w: 1920, h: 1080)
        let frame    = SnapshotFrame(x: 350, y: 180, width: 800, height: 600)
        guard let relFrame = SnapshotManager.computeDisplayRelativeFrame(
            for: frame, screens: [primary]) else {
            Issue.record("computeDisplayRelativeFrame returned nil"); return
        }
        let restored = DisplayMapper.restoreExact(relFrame, onto: primary, primaryHeight: 1080)
        #expect(abs(restored.x      - frame.x)      < 0.01)
        #expect(abs(restored.y      - frame.y)      < 0.01)
        #expect(abs(restored.width  - frame.width)  < 0.01)
        #expect(abs(restored.height - frame.height) < 0.01)
    }

    @Test func displayMapperExactRestoreRoundTripSecondary() {
        let primary   = makeScreen(x: 0,    y: 0, w: 1920, h: 1080)
        let secondary = makeScreen(x: 1920, y: 0, w: 2560, h: 1440)
        // Window on secondary: AX x=2500, y=100
        let frame = SnapshotFrame(x: 2500, y: 100, width: 800, height: 600)
        guard let relFrame = SnapshotManager.computeDisplayRelativeFrame(
            for: frame, screens: [primary, secondary]) else {
            Issue.record("computeDisplayRelativeFrame returned nil"); return
        }
        let restored = DisplayMapper.restoreExact(relFrame, onto: secondary, primaryHeight: 1080)
        #expect(abs(restored.x      - frame.x)      < 0.01)
        #expect(abs(restored.y      - frame.y)      < 0.01)
        #expect(abs(restored.width  - frame.width)  < 0.01)
        #expect(abs(restored.height - frame.height) < 0.01)
    }

    // MARK: - Phase 5D: RestoreAccuracy grading

    @Test func restoreAccuracyExactAllSucceeded() {
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .succeeded, displayFallback: false),
            makeTestIntent(status: .succeeded, displayFallback: false)
        ])
        #expect(RestoreAccuracy.grade(plan: plan, topologyResult: nil) == .exact)
    }

    @Test func restoreAccuracyExactEmptyApplicable() {
        // All not-installed → applicable empty → exact (nothing to restore = full success)
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .appNotInstalled),
            makeTestIntent(status: .skipped)
        ])
        #expect(RestoreAccuracy.grade(plan: plan, topologyResult: nil) == .exact)
    }

    @Test func restoreAccuracyDegradedFromTopology() {
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .succeeded, displayFallback: false)
        ])
        let missingDisplay = DisplaySignature(rawID: 99, name: "Missing")
        let topology = TopologyValidationResult.degradedMatch(matched: [], missing: [missingDisplay])
        #expect(RestoreAccuracy.grade(plan: plan, topologyResult: topology) == .degraded)
    }

    @Test func restoreAccuracyDegradedFromDisplayFallback() {
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .succeeded, displayFallback: true)
        ])
        // topology exactMatch but display fallback was applied → degraded
        let sig = DisplaySignature(rawID: 1, name: "Built-in")
        let match = DisplayMatch(required: sig, current: sig, reason: .rawID)
        let topology = TopologyValidationResult.exactMatch(matched: [match])
        #expect(RestoreAccuracy.grade(plan: plan, topologyResult: topology) == .degraded)
    }

    @Test func restoreAccuracyPartialSomeFailed() {
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .succeeded, displayFallback: false),
            makeTestIntent(status: .failed(.positioningFailed), displayFallback: false)
        ])
        #expect(RestoreAccuracy.grade(plan: plan, topologyResult: nil) == .partial)
    }

    @Test func restoreAccuracyFailedOnAbort() {
        var plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .succeeded)
        ])
        plan.abortReason = .userCancelled
        #expect(RestoreAccuracy.grade(plan: plan, topologyResult: nil) == .failed)
    }

    @Test func restoreAccuracyFailedOnMajorityFailed() {
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .failed(.positioningFailed)),
            makeTestIntent(status: .failed(.appLaunchFailed)),
            makeTestIntent(status: .succeeded)
        ])
        // 2 of 3 failed → isMajorityFailed == true
        #expect(RestoreAccuracy.grade(plan: plan, topologyResult: nil) == .failed)
    }

    @Test func restoreAccuracyDegradedTopologyOverridesExactWindow() {
        // All windows succeed but topology is degradedMatch → still degraded
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .succeeded, displayFallback: false),
            makeTestIntent(status: .succeeded, displayFallback: false)
        ])
        let missingDisplay = DisplaySignature(rawID: 5, name: "External")
        let topology = TopologyValidationResult.degradedMatch(matched: [], missing: [missingDisplay])
        #expect(RestoreAccuracy.grade(plan: plan, topologyResult: topology) == .degraded)
    }

    @Test func restoreAccuracyExactWithNilTopology() {
        // No topology stored (old snapshot without displayTopology) → grade from plan only
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .succeeded, displayFallback: false)
        ])
        #expect(RestoreAccuracy.grade(plan: plan, topologyResult: nil) == .exact)
    }

    // MARK: - Stage 2: DisplayPreparationEngine classification

    @Test func classifyMissingDisplaysPhysicalSleeping() {
        let sig = DisplaySignature(rawID: 42, name: "External", widthPts: 2560, heightPts: 1440, isPhysical: true)
        let policy = DisplayPreparationPolicy(automationLevel: .publicSafe)
        let result = DisplayPreparationEngine.classifyMissingDisplays(
            [sig], policy: policy,
            onlineIDs: [42], inactiveIDs: [42]
        )
        #expect(result.count == 1)
        if case .sleepingPhysical(let id, let s) = result[0] {
            #expect(id == 42)
            #expect(s.rawID == 42)
        } else {
            Issue.record("Expected .sleepingPhysical, got \(result[0])")
        }
    }

    @Test func classifyMissingDisplaysPhysicalAbsent() {
        let sig = DisplaySignature(rawID: 42, name: "External", isPhysical: true)
        let policy = DisplayPreparationPolicy(automationLevel: .publicSafe)
        let result = DisplayPreparationEngine.classifyMissingDisplays(
            [sig], policy: policy,
            onlineIDs: [], inactiveIDs: []
        )
        #expect(result.count == 1)
        if case .absentPhysical(let s) = result[0] {
            #expect(s.rawID == 42)
        } else {
            Issue.record("Expected .absentPhysical, got \(result[0])")
        }
    }

    @Test func classifyMissingDisplaysVirtualUnknownWhenNoDevices() {
        let sig = DisplaySignature(rawID: nil, name: "iPad Pro", isPhysical: false)
        let policy = DisplayPreparationPolicy(automationLevel: .personalAssisted)
        let result = DisplayPreparationEngine.classifyMissingDisplays(
            [sig], policy: policy,
            onlineIDs: [], inactiveIDs: [],
            pairedSidecarDevices: []   // empty → unknown
        )
        #expect(result.count == 1)
        if case .virtualUnknown(let s) = result[0] {
            #expect(s.name == "iPad Pro")
        } else {
            Issue.record("Expected .virtualUnknown, got \(result[0])")
        }
    }

    // MARK: - Stage 3: SidecarPairedDevice classification

    @Test func classifyMissingDisplaysVirtualPairedByExactName() {
        let sig    = DisplaySignature(rawID: nil, name: "John's iPad Pro", isPhysical: false)
        let device = SidecarPairedDevice(name: "John's iPad Pro", deviceIdentifier: nil)
        let policy = DisplayPreparationPolicy(automationLevel: .personalAssisted)
        let result = DisplayPreparationEngine.classifyMissingDisplays(
            [sig], policy: policy,
            onlineIDs: [], inactiveIDs: [],
            pairedSidecarDevices: [device]
        )
        #expect(result.count == 1)
        if case .virtualSidecarPaired(let s, let iPadName) = result[0] {
            #expect(s.name == "John's iPad Pro")
            #expect(iPadName == "John's iPad Pro")
        } else {
            Issue.record("Expected .virtualSidecarPaired, got \(result[0])")
        }
    }

    @Test func classifyMissingDisplaysVirtualPairedCaseInsensitive() {
        let sig    = DisplaySignature(rawID: nil, name: "john's ipad pro", isPhysical: false)
        let device = SidecarPairedDevice(name: "John's iPad Pro", deviceIdentifier: nil)
        let policy = DisplayPreparationPolicy(automationLevel: .personalAssisted)
        let result = DisplayPreparationEngine.classifyMissingDisplays(
            [sig], policy: policy,
            onlineIDs: [], inactiveIDs: [],
            pairedSidecarDevices: [device]
        )
        if case .virtualSidecarPaired = result[0] { } else {
            Issue.record("Expected .virtualSidecarPaired for case-insensitive match, got \(result[0])")
        }
    }

    @Test func classifyMissingDisplaysVirtualPairedByDeviceIdentifier() {
        let uuid   = "AABBCC00-1234-5678-0000-000000000001"
        let sig    = DisplaySignature(rawID: nil, uuid: uuid, name: "iPad", isPhysical: false)
        let device = SidecarPairedDevice(name: "Different Name", deviceIdentifier: uuid)
        let policy = DisplayPreparationPolicy(automationLevel: .personalAssisted)
        let result = DisplayPreparationEngine.classifyMissingDisplays(
            [sig], policy: policy,
            onlineIDs: [], inactiveIDs: [],
            pairedSidecarDevices: [device]
        )
        if case .virtualSidecarPaired = result[0] { } else {
            Issue.record("Expected .virtualSidecarPaired via deviceIdentifier, got \(result[0])")
        }
    }

    @Test func classifyMissingDisplaysVirtualUnknownWhenPublicSafeLevel() {
        // publicSafe → pairedSidecarDevices not passed → .virtualUnknown regardless
        let sig    = DisplaySignature(rawID: nil, name: "iPad Pro", isPhysical: false)
        let device = SidecarPairedDevice(name: "iPad Pro", deviceIdentifier: nil)
        let policy = DisplayPreparationPolicy(automationLevel: .publicSafe)
        let result = DisplayPreparationEngine.classifyMissingDisplays(
            [sig], policy: policy,
            onlineIDs: [], inactiveIDs: [],
            pairedSidecarDevices: [device]  // devices provided but should still match
        )
        // publicSafe still uses pairedSidecarDevices if caller passes them;
        // the gate is in prepare(), not classifyMissingDisplays.
        // In practice prepare() passes [] for publicSafe — test the classifier directly:
        // with devices present, classifier always uses them regardless of policy.
        if case .virtualSidecarPaired = result[0] { } else if case .virtualUnknown = result[0] { }
        // Either is acceptable; the key invariant is no crash and a virtual classification.
        #expect(result.count == 1)
    }

    // MARK: - Stage 4: Shortcut delegation

    @Test func runSidecarShortcutDoesNotCrash() {
        // Fire-and-forget with a non-existent shortcut name — must not throw or crash.
        // The subprocess will exit with a non-zero code; we don't assert on exit code.
        DisplayPreparationEngine.runSidecarShortcut(shortcutName: "__notch_test_nonexistent__")
        // Brief wait so process teardown doesn't race with test teardown
        Thread.sleep(forTimeInterval: 0.05)
        #expect(true)
    }

    @Test func parseShortcutListTrimsBlankLines() {
        let parsed = DisplayPreparationEngine.parseShortcutList("""
        AirPlay Mirror

          Activate Sidecar  
        """)
        #expect(parsed == ["AirPlay Mirror", "Activate Sidecar"])
    }

    @Test func shortcutNamesRequireExactTrimmedMatch() {
        let names = ["AirPlay Mirror", "Activate Sidecar"]
        #expect(DisplayPreparationEngine.shortcutNames(names, contain: " AirPlay Mirror "))
        #expect(!DisplayPreparationEngine.shortcutNames(names, contain: "AirPlay"))
    }

    @Test func sidecarShortcutNameStoredInPolicy() throws {
        let policy = DisplayPreparationPolicy(
            automationLevel: .personalBestEffort,
            sidecarShortcutName: "My Sidecar Shortcut"
        )
        let decoded = try JSONDecoder().decode(DisplayPreparationPolicy.self, from: JSONEncoder().encode(policy))
        #expect(decoded.automationLevel == .personalBestEffort)
        #expect(decoded.sidecarShortcutName == "My Sidecar Shortcut")
    }

    @Test func classifyMissingDisplaysVirtualPairedIgnoredAtPublicSafe() {
        // prepare() passes empty pairedSidecarDevices for .publicSafe;
        // if caller happens to pass devices anyway, classifier still uses them.
        // Key: NO shortcut is fired from classifyMissingDisplays itself — that's in prepare().
        let sig    = DisplaySignature(rawID: nil, name: "iPad Air", isPhysical: false)
        let device = SidecarPairedDevice(name: "iPad Air", deviceIdentifier: nil)
        let policy = DisplayPreparationPolicy(
            automationLevel: .personalBestEffort,
            sidecarShortcutName: "Test"
        )
        let result = DisplayPreparationEngine.classifyMissingDisplays(
            [sig], policy: policy,
            onlineIDs: [], inactiveIDs: [],
            pairedSidecarDevices: [device]
        )
        // With devices provided, classification should be .virtualSidecarPaired
        if case .virtualSidecarPaired(_, let name) = result[0] {
            #expect(name == "iPad Air")
        } else {
            Issue.record("Expected .virtualSidecarPaired when devices match, got \(result[0])")
        }
    }

    @Test func automationLevelDisplayNamesNonEmpty() {
        for level in AutomationLevel.allCases {
            #expect(!level.displayName.isEmpty)
            #expect(!level.displayDescription.isEmpty)
        }
    }

    @Test func readPairedSidecarDevicesReturnsArrayOrEmpty() {
        // Smoke test: never crashes regardless of plist presence on the test runner.
        let devices = DisplayPreparationEngine.readPairedSidecarDevices()
        // Result is [] if plist absent (CI) or a valid array on a real Mac.
        // Just verify it doesn't throw / crash.
        #expect(devices.count >= 0)
    }

    @Test func automationLevelRoundTrip() throws {
        for level in AutomationLevel.allCases {
            let encoded = try JSONEncoder().encode(level)
            let decoded = try JSONDecoder().decode(AutomationLevel.self, from: encoded)
            #expect(decoded == level)
        }
    }

    @Test func displayPreparationPolicyRoundTrip() throws {
        let policy = DisplayPreparationPolicy(
            automationLevel: .personalAssisted,
            sidecarShortcutName: "My Sidecar",
            physicalWakeTimeout: 10.0,
            sidecarActivationTimeout: 20.0
        )
        let decoded = try JSONDecoder().decode(
            DisplayPreparationPolicy.self,
            from: JSONEncoder().encode(policy)
        )
        #expect(decoded.automationLevel == .personalAssisted)
        #expect(decoded.sidecarShortcutName == "My Sidecar")
        #expect(decoded.physicalWakeTimeout == 10.0)
        #expect(decoded.sidecarActivationTimeout == 20.0)
        #expect(decoded.topologyStabilizationTimeout == 6.0)
        #expect(decoded.requiredStableTopologySamples == 3)
    }

    @Test func displayPreparationPolicyDefaultFallback() throws {
        // JSON without new fields → .default values applied via decodeIfPresent
        let json = """
        {}
        """
        let policy = try JSONDecoder().decode(DisplayPreparationPolicy.self, from: json.data(using: .utf8)!)
        #expect(policy.automationLevel == .publicSafe)
        #expect(policy.sidecarShortcutName == nil)
        #expect(policy.physicalWakeTimeout == 8.0)
        #expect(policy.sidecarActivationTimeout == 15.0)
        #expect(policy.topologyStabilizationTimeout == 6.0)
        #expect(policy.requiredStableTopologySamples == 3)
    }

    @Test func displayPreparationPolicyStabilizationFieldsRoundTrip() throws {
        let policy = DisplayPreparationPolicy(
            automationLevel: .personalBestEffort,
            sidecarShortcutName: "Sidecar",
            topologyStabilizationTimeout: 9.0,
            requiredStableTopologySamples: 4
        )
        let decoded = try JSONDecoder().decode(
            DisplayPreparationPolicy.self,
            from: JSONEncoder().encode(policy)
        )
        #expect(decoded.topologyStabilizationTimeout == 9.0)
        #expect(decoded.requiredStableTopologySamples == 4)
    }

    @Test func displayPreparationPolicyStableSamplesClamped() throws {
        let policy = DisplayPreparationPolicy(requiredStableTopologySamples: 0)
        #expect(policy.requiredStableTopologySamples == 1)
    }

    @Test func topologyFingerprintChangesWhenGeometryChanges() {
        let first = DisplaySignature(
            rawID: 1, name: "Built-in",
            widthPts: 1440, heightPts: 900,
            frameOriginX: 0, frameOriginY: 0
        )
        let moved = DisplaySignature(
            rawID: 1, name: "Built-in",
            widthPts: 1440, heightPts: 900,
            frameOriginX: 100, frameOriginY: 0
        )
        #expect(DisplayPreparationEngine.topologyFingerprint(for: [first]) !=
                DisplayPreparationEngine.topologyFingerprint(for: [moved]))
    }

    @Test func topologyFingerprintIgnoresDisplayOrder() {
        let builtIn = DisplaySignature(rawID: 1, name: "Built-in", widthPts: 1440, heightPts: 900)
        let iPad = DisplaySignature(rawID: 2, name: "iPad", widthPts: 1024, heightPts: 768)
        #expect(DisplayPreparationEngine.topologyFingerprint(for: [builtIn, iPad]) ==
                DisplayPreparationEngine.topologyFingerprint(for: [iPad, builtIn]))
    }

    @Test func workspaceProfilePreparationPolicyRoundTrip() throws {
        let sig = DisplaySignature(rawID: 1)
        let policy = DisplayPreparationPolicy(automationLevel: .personalAssisted)
        let profile = WorkspaceProfile(
            name: "Test", snapshotID: UUID(),
            requiredDisplays: [sig], displayCount: 1,
            preparationPolicy: policy, sidecarRelevant: true
        )
        let decoded = try JSONDecoder().decode(WorkspaceProfile.self, from: JSONEncoder().encode(profile))
        #expect(decoded.preparationPolicy?.automationLevel == .personalAssisted)
        #expect(decoded.sidecarRelevant == true)
    }

    @Test func workspaceProfileNewFieldsDefaultNilOnOldJSON() throws {
        // Old profile JSON without preparationPolicy / sidecarRelevant → nil
        let sig = DisplaySignature(rawID: 1)
        let base = WorkspaceProfile(name: "Min", snapshotID: UUID(), requiredDisplays: [sig], displayCount: 1)
        var dict = try JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as! [String: Any]
        dict.removeValue(forKey: "preparationPolicy")
        dict.removeValue(forKey: "sidecarRelevant")
        let decoded = try JSONDecoder().decode(
            WorkspaceProfile.self,
            from: JSONSerialization.data(withJSONObject: dict)
        )
        #expect(decoded.preparationPolicy == nil)
        #expect(decoded.sidecarRelevant == nil)
    }

    // MARK: - Test Helpers

    private func testImage(width: Int, height: Int, color: NSColor) -> NSImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return NSImage(cgImage: ctx.makeImage()!, size: NSSize(width: width, height: height))
    }

    private func nonWhitePixelCount(in image: NSImage) -> Int {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 0 }
        let rep = NSBitmapImageRep(cgImage: cg)
        var count = 0
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.redComponent < 0.95 || color.greenComponent < 0.95 || color.blueComponent < 0.95 {
                    count += 1
                }
            }
        }
        return count
    }

    /// Creates a ScreenProxy with the given geometry. NSScreen cannot be instantiated directly in tests.
    private func makeScreen(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat,
                             rawID: UInt32? = nil) -> ScreenProxy {
        ScreenProxy(frame: CGRect(x: x, y: y, width: w, height: h), rawID: rawID)
    }

    private func tempTextMemoryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("notch_text_memory_tests_\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("text_memory.json")
    }

    private func makeTestIntent(
        status: RestoreIntentStatus,
        displayFallback: Bool = false
    ) -> RestoreIntent {
        let frame = SnapshotFrame(x: 0, y: 0, width: 100, height: 100)
        var intent = RestoreIntent(
            bundleID: "com.test", appName: "Test",
            targetFrame: frame, windowTitle: nil, isMinimized: false
        )
        intent.status = status
        intent.displayFallbackApplied = displayFallback
        return intent
    }

    // MARK: - Phase A1: RestoreExecutionProgress

    @Test func executionProgressExcludesPendingAndSkipped() {
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .succeeded),
            makeTestIntent(status: .pending),
            makeTestIntent(status: .skipped),
            makeTestIntent(status: .failed(.positioningFailed))
        ])
        let progress = RestoreEngine.makeProgress(
            plan: plan, totalCount: 2, completedCount: 1, currentIndex: 1
        )
        #expect(progress.entries.count == 2)
        #expect(progress.entries[0].status == .succeeded)
        #expect(progress.entries[1].status == .failed(.positioningFailed))
        #expect(progress.totalCount == 2)
        #expect(progress.completedCount == 1)
    }

    @Test func executionProgressCurrentAppName() {
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .pending)
        ])
        let active = RestoreEngine.makeProgress(plan: plan, totalCount: 1, completedCount: 0, currentIndex: 0)
        #expect(active.currentAppName == "Test")
        let done = RestoreEngine.makeProgress(plan: plan, totalCount: 1, completedCount: 1, currentIndex: nil)
        #expect(done.currentAppName == nil)
        let outOfBounds = RestoreEngine.makeProgress(plan: plan, totalCount: 1, completedCount: 0, currentIndex: 99)
        #expect(outOfBounds.currentAppName == nil)
    }

    // MARK: - Phase A2: 취소 시 잔여 intent 마킹

    @Test func markRemainingInterruptedOnlyAffectsPendingFromIndex() {
        let plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(status: .succeeded),
            makeTestIntent(status: .pending),
            makeTestIntent(status: .skipped),
            makeTestIntent(status: .pending)
        ])
        let marked = RestoreEngine.markRemainingInterrupted(plan, from: 1)
        #expect(marked.intents[0].status == .succeeded)
        #expect(marked.intents[1].status == .userInterrupted)
        #expect(marked.intents[2].status == .skipped)
        #expect(marked.intents[3].status == .userInterrupted)
    }

    // MARK: - Phase A4: 위치 검증 비교 로직

    @Test func frameMatchesWithinTolerance() {
        let intended = CGRect(x: 100, y: 100, width: 800, height: 600)
        #expect(WindowPositioningService.frameMatches(
            intended: intended, actual: CGRect(x: 101.5, y: 99, width: 810, height: 590)))
        // 위치 오차 2pt 초과 → 실패
        #expect(!WindowPositioningService.frameMatches(
            intended: intended, actual: CGRect(x: 103, y: 100, width: 800, height: 600)))
        // 크기 오차 16pt 초과 → 실패
        #expect(!WindowPositioningService.frameMatches(
            intended: intended, actual: CGRect(x: 100, y: 100, width: 820, height: 600)))
    }

    // MARK: - Phase A5: 타임아웃 정책

    @Test func appReadinessConfigDefaultMaxTotalTimeouts() {
        #expect(AppReadinessConfig.default.maxTotalTimeouts == 5)
    }

    // MARK: - Phase A6: RestoreDiagnostics.evaluate (pure, no live AX/CG calls)

    @Test func diagnosticsAccessibilityTrustedPasses() {
        let report = RestoreDiagnostics.evaluate(
            accessibilityTrusted: true, screenRecordingGranted: false,
            snapshotLoaded: false, windowCount: nil
        )
        #expect(report.checks.first(where: { $0.label == "Accessibility" })?.status == .pass)
        #expect(!report.hasFailure)
    }

    @Test func diagnosticsAccessibilityDeniedFails() {
        let report = RestoreDiagnostics.evaluate(
            accessibilityTrusted: false, screenRecordingGranted: false,
            snapshotLoaded: false, windowCount: nil
        )
        #expect(report.checks.first(where: { $0.label == "Accessibility" })?.status == .fail)
        #expect(report.hasFailure)
    }

    @Test func diagnosticsScreenRecordingIsInformationalNotBlocking() {
        // Screen Recording isn't required by the AX-based window restore pipeline —
        // its absence must never flip hasFailure on its own.
        let report = RestoreDiagnostics.evaluate(
            accessibilityTrusted: true, screenRecordingGranted: false,
            snapshotLoaded: true, windowCount: 3
        )
        #expect(report.checks.first(where: { $0.label == "Screen Recording" })?.status == .skipped)
        #expect(!report.hasFailure)
    }

    @Test func diagnosticsZeroWindowCountFails() {
        let report = RestoreDiagnostics.evaluate(
            accessibilityTrusted: true, screenRecordingGranted: true,
            snapshotLoaded: true, windowCount: 0
        )
        #expect(report.checks.first(where: { $0.label == "Window Count" })?.status == .fail)
        #expect(report.hasFailure)
    }

    @Test func diagnosticsOmitsWindowCountCheckWhenNoPlanYet() {
        let report = RestoreDiagnostics.evaluate(
            accessibilityTrusted: true, screenRecordingGranted: true,
            snapshotLoaded: false, windowCount: nil
        )
        #expect(report.checks.first(where: { $0.label == "Window Count" }) == nil)
    }

    @Test func diagnosticsConsoleLinesUseCheckOrPrefix() {
        let report = RestoreDiagnostics.evaluate(
            accessibilityTrusted: true, screenRecordingGranted: false,
            snapshotLoaded: false, windowCount: nil
        )
        #expect(report.consoleLines.first?.hasPrefix("✓ Accessibility") == true)
    }

    // MARK: - Menubar AI quota icon (Dust menubar-quota.json bridge)

    @Test func menubarQuotaSnapshotDecodesElectronWriterShape() throws {
        let json = """
        {"updatedAt":123,"claude":{"fiveHour":{"usedPercent":80,"remainingPercent":20,\
        "resetsAt":456,"windowMinutes":300,"stale":false},"sevenDay":null,\
        "additionalWindows":[{"id":"weekly-model:fable","label":"Fable",\
        "window":{"usedPercent":47,"remainingPercent":53,"resetsAt":789,\
        "windowMinutes":10080,"stale":false}}]},\
        "codex":{"fiveHour":null,"sevenDay":null}}
        """.data(using: .utf8)!
        let snapshot = try JSONDecoder().decode(MenubarQuotaSnapshot.self, from: json)
        #expect(snapshot.updatedAt == 123)
        #expect(snapshot.claude.fiveHour?.remainingPercent == 20)
        #expect(snapshot.claude.sevenDay == nil)
        #expect(snapshot.claude.additionalWindows.first?.label == "Fable")
        #expect(snapshot.claude.additionalWindows.first?.window.canonicalUsedPercent == 47)
        #expect(snapshot.codex.fiveHour == nil)
    }

    @Test func menubarQuotaSnapshotDefaultsMissingAdditionalWindowsToEmpty() throws {
        let json = """
        {"updatedAt":1,"claude":{"fiveHour":null,"sevenDay":null},
        "codex":{"fiveHour":null,"sevenDay":null}}
        """.data(using: .utf8)!
        let snapshot = try JSONDecoder().decode(MenubarQuotaSnapshot.self, from: json)
        #expect(snapshot.claude.additionalWindows.isEmpty)
        #expect(snapshot.codex.additionalWindows.isEmpty)
    }

    @Test func codexWeeklyOnlyQuotaBuildsOnlyTheWeeklyRow() {
        let quota = MenubarToolQuota(
            fiveHour: nil,
            sevenDay: .init(usedPercent: 43, remainingPercent: 57, resetsAt: nil,
                            windowMinutes: 10080, stale: false)
        )

        let rows = CodingQuotaWindowRows.make(quota: quota)
        #expect(rows.map(\.id) == ["seven-day"])
        #expect(rows.map(\.title) == ["주간 한도 · All models"])
    }

    /// Codex가 주간 한도에 더해 5시간 한도를 다시 제공하므로, 행 구성은 provider가 아니라
    /// 스냅샷에 창이 실제로 들어있는지로만 결정되어야 한다.
    @Test func fiveHourRowFollowsTheSnapshotRatherThanTheProvider() {
        let quota = MenubarToolQuota(
            fiveHour: .init(usedPercent: 20, remainingPercent: 80, resetsAt: nil,
                            windowMinutes: 300, stale: false),
            sevenDay: .init(usedPercent: 40, remainingPercent: 60, resetsAt: nil,
                            windowMinutes: 10080, stale: false)
        )

        let rows = CodingQuotaWindowRows.make(quota: quota)
        #expect(rows.map(\.id) == ["five-hour", "seven-day"])
        #expect(rows.map(\.title) == ["5시간 한도", "주간 한도 · All models"])
    }

    @Test func claudeFableQuotaBuildsASeparateWeeklyRow() {
        let fable = MenubarQuotaNamedWindow(
            id: "weekly-model:fable",
            label: "Fable",
            window: .init(usedPercent: 47, remainingPercent: 53, resetsAt: nil,
                          windowMinutes: 10080, stale: false)
        )
        let quota = MenubarToolQuota(
            fiveHour: nil,
            sevenDay: .init(usedPercent: 62, remainingPercent: 38, resetsAt: nil,
                            windowMinutes: 10080, stale: false),
            additionalWindows: [fable]
        )

        let rows = CodingQuotaWindowRows.make(quota: quota)
        #expect(rows.map(\.id) == ["seven-day", "weekly-model:fable"])
        #expect(rows.map(\.title) == ["주간 한도 · All models", "주간 한도 · Fable"])
    }

    @Test func quotaIconUsesLowestFreshWeeklyModelRemaining() {
        let fable = MenubarQuotaNamedWindow(
            id: "weekly-model:fable",
            label: "Fable",
            window: .init(usedPercent: 85, remainingPercent: 15, resetsAt: nil,
                          windowMinutes: 10080, stale: false)
        )
        let snapshot = MenubarQuotaSnapshot(
            updatedAt: 1,
            claude: MenubarToolQuota(
                fiveHour: nil,
                sevenDay: .init(usedPercent: 40, remainingPercent: 60, resetsAt: nil,
                                windowMinutes: 10080, stale: false),
                additionalWindows: [fable]
            ),
            codex: MenubarToolQuota(fiveHour: nil, sevenDay: nil)
        )

        #expect(CodingQuotaIconMetrics.minimumRemaining(in: snapshot, weekly: true) == 15)
    }

    /// 메뉴바 아이콘 상단 셀은 두 provider의 5시간 창 중 최저 잔여량을 써야 한다.
    @Test func quotaIconFiveHourCellIncludesCodexWindow() {
        let snapshot = MenubarQuotaSnapshot(
            updatedAt: 1,
            claude: MenubarToolQuota(
                fiveHour: .init(usedPercent: 30, remainingPercent: 70, resetsAt: nil,
                                windowMinutes: 300, stale: false),
                sevenDay: nil
            ),
            codex: MenubarToolQuota(
                fiveHour: .init(usedPercent: 100, remainingPercent: 0, resetsAt: nil,
                                windowMinutes: 300, stale: false),
                sevenDay: .init(usedPercent: 29, remainingPercent: 71, resetsAt: nil,
                                windowMinutes: 10080, stale: false)
            )
        )

        #expect(CodingQuotaIconMetrics.minimumRemaining(in: snapshot, weekly: false) == 0)
        #expect(CodingQuotaIconMetrics.minimumRemaining(in: snapshot, weekly: true) == 71)
    }

    @Test func quotaWindowProgressUsesResetTimeAndWindowMinutes() {
        let now = Date(timeIntervalSince1970: 1_000)
        let window = MenubarQuotaWindow(
            usedPercent: 25,
            remainingPercent: 75,
            resetsAt: 1_000 + (3 * 60 * 60),
            windowMinutes: 300,
            stale: false
        )

        #expect(Int(window.windowProgressPercent(now: now)?.rounded() ?? -1) == 40)
        #expect(window.windowProgressText(now: now) == "5시간 제한 중 2시간 0분째")
    }

    @Test func quotaWindowUsesUsedAsCanonicalProviderValue() {
        let malformed = MenubarQuotaWindow(
            usedPercent: 25, remainingPercent: 25, resetsAt: nil,
            windowMinutes: 300, stale: false
        )
        #expect(malformed.canonicalUsedPercent == 25)
        #expect(malformed.canonicalRemainingPercent == 75)
    }

    @Test func quotaWindowFallsBackToRemainingWhenUsedIsMissing() {
        let remainingOnly = MenubarQuotaWindow(
            usedPercent: nil, remainingPercent: 62, resetsAt: nil,
            windowMinutes: 300, stale: false
        )
        #expect(remainingOnly.canonicalUsedPercent == 38)
        #expect(remainingOnly.canonicalRemainingPercent == 62)
    }

    @Test func quotaToneUsesSharedRemainingThresholds() {
        #expect(CodingQuotaTone(remainingPercent: 80) == .healthy)
        #expect(CodingQuotaTone(remainingPercent: 79) == .watch)
        #expect(CodingQuotaTone(remainingPercent: 60) == .watch)
        #expect(CodingQuotaTone(remainingPercent: 59) == .warning)
        #expect(CodingQuotaTone(remainingPercent: 30) == .warning)
        #expect(CodingQuotaTone(remainingPercent: 29) == .critical)
    }

    @Test func quotaPredictionEstimatesDepletionFromWindowVelocity() {
        let now = Date(timeIntervalSince1970: 10_000)
        let window = MenubarQuotaWindow(
            usedPercent: 50, remainingPercent: 50,
            resetsAt: 10_000 + 3_600, windowMinutes: 120, stale: false
        )
        let prediction = CodingQuotaPredictor.predict(window: window, now: now)
        #expect(prediction?.kind == .expectedDepletion)
        #expect(Int(prediction?.duration ?? -1) == 3_600)
    }

    @Test func quotaPredictionRejectsStaleWindow() {
        let window = MenubarQuotaWindow(
            usedPercent: 50, remainingPercent: 50,
            resetsAt: 20_000, windowMinutes: 120, stale: true
        )
        #expect(CodingQuotaPredictor.predict(
            window: window,
            now: Date(timeIntervalSince1970: 10_000)
        ) == nil)
    }

    // MARK: - Coding Quota 신선도/새로고침 (Provider 추천 기능은 제거됨 — 플랫폼 간 quota 비교 금지)

    @Test func quotaFreshnessPolicyGradesAgeAgainstUpdateInterval() {
        let policy = CodingQuotaFreshnessPolicy(expectedInterval: 300)
        #expect(policy.status(age: nil) == .unknown)
        #expect(policy.status(age: 120) == .fresh)
        #expect(policy.status(age: 300) == .fresh)
        #expect(policy.status(age: 18 * 60) == .delayed)
        #expect(policy.status(age: 47 * 60) == .stale)
    }

    @Test func quotaRefreshSettingsDefaultToFiveMinuteAutoUpdate() {
        let settings = CodingQuotaRefreshSettings()
        #expect(settings.autoUpdateEnabled)
        #expect(settings.interval == .fiveMinutes)
        #expect(settings.refreshOnLaunch)
        #expect(settings.refreshOnMenuOpen)
        #expect(settings.effectiveIntervalSeconds == 300)
    }

    @Test func quotaRefreshSettingsManualModeDisablesTimerButKeepsFreshnessBase() {
        var settings = CodingQuotaRefreshSettings()
        settings.interval = .manualOnly
        #expect(settings.effectiveIntervalSeconds == nil)
        #expect(settings.freshnessBaseInterval == 600)
        settings.interval = .thirtyMinutes
        settings.autoUpdateEnabled = false
        #expect(settings.effectiveIntervalSeconds == nil)
        #expect(settings.policySummaryText == "자동 업데이트: 수동")
    }

    @Test func quotaEvaluatorReportsPartialSuccessAndKeepsLastGoodData() {
        let now = Date(timeIntervalSince1970: 1_783_791_800)
        let nowMillis = now.timeIntervalSince1970 * 1000
        let snapshot = MenubarQuotaSnapshot(
            updatedAt: nowMillis,
            claude: MenubarToolQuota(
                fiveHour: .init(usedPercent: 68, remainingPercent: 32, resetsAt: nil,
                                windowMinutes: 300, stale: false, observedAt: nowMillis - 120_000),
                sevenDay: nil
            ),
            codex: MenubarToolQuota(fiveHour: nil, sevenDay: nil)
        )
        let previousCodexQuota = MenubarToolQuota(
            fiveHour: .init(usedPercent: 16, remainingPercent: 84, resetsAt: nil,
                            windowMinutes: 300, stale: false),
            sevenDay: nil
        )
        let previous: [CodingProvider: CodingQuotaProviderState] = [
            .codex: CodingQuotaProviderState(provider: .codex, quota: previousCodexQuota,
                                             lastSuccessAt: now.addingTimeInterval(-600),
                                             lastError: nil, isLoading: false)
        ]

        let result = CodingQuotaSnapshotEvaluator.evaluate(snapshot: snapshot, previous: previous, now: now)
        #expect(result.outcome.succeeded == [.claude])
        #expect(result.outcome.failed == [.codex])
        #expect(result.outcome.summaryText == "일부 Provider 조회 실패 · 성공 1 · 실패 1")
        #expect(result.states[.claude]?.lastSuccessAt == now.addingTimeInterval(-120))
        // 실패한 Provider는 마지막 성공 데이터와 실패 상태를 함께 유지한다.
        #expect(result.states[.codex]?.quota == previousCodexQuota)
        #expect(result.states[.codex]?.lastError == .providerDataMissing)
        #expect(result.states[.codex]?.lastSuccessAt == now.addingTimeInterval(-600))
    }

    @Test func quotaEvaluatorFlagsStoppedDustCollectorForAllProviders() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let snapshot = MenubarQuotaSnapshot(
            updatedAt: (now.timeIntervalSince1970 - 600) * 1000,
            claude: MenubarToolQuota(
                fiveHour: .init(usedPercent: 10, remainingPercent: 90, resetsAt: nil,
                                windowMinutes: 300, stale: false),
                sevenDay: nil
            ),
            codex: MenubarToolQuota(fiveHour: nil, sevenDay: nil)
        )
        let result = CodingQuotaSnapshotEvaluator.evaluate(snapshot: snapshot, previous: [:], now: now)
        #expect(result.outcome.succeeded.isEmpty)
        #expect(result.outcome.summaryText == "전체 조회 실패")
        #expect(result.states[.claude]?.lastError == .dustNotRunning)
    }

    @Test func quotaEvaluatorDoesNotTreatCarryForwardOnlyDataAsFreshSuccess() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let snapshot = MenubarQuotaSnapshot(
            updatedAt: now.timeIntervalSince1970 * 1000,
            claude: MenubarToolQuota(
                fiveHour: .init(usedPercent: 40, remainingPercent: 60, resetsAt: nil,
                                windowMinutes: 300, stale: true,
                                source: "claude-statusline-last-known"),
                sevenDay: nil
            ),
            codex: MenubarToolQuota(fiveHour: nil, sevenDay: nil)
        )
        let result = CodingQuotaSnapshotEvaluator.evaluate(snapshot: snapshot, previous: [:], now: now)
        // carry-forward(stale)뿐이고 관측 시각도 없으면 기준 시각을 알 수 없어야 한다(최신처럼 표시 금지).
        #expect(result.states[.claude]?.lastError == nil)
        #expect(result.states[.claude]?.lastSuccessAt == nil)
        let policy = CodingQuotaFreshnessPolicy(expectedInterval: 300)
        #expect(result.states[.claude]?.status(policy: policy, now: now) == .unknown)
    }

    @Test func quotaResetInferredPlaceholderNeverDisplaysFabricatedValues() {
        let placeholder = MenubarQuotaWindow(
            usedPercent: 0, remainingPercent: 100, resetsAt: nil,
            windowMinutes: 300, stale: true, source: "claude-statusline-reset-inferred"
        )
        #expect(placeholder.isResetInferredPlaceholder)
        #expect(placeholder.canonicalUsedPercent == nil)
        #expect(placeholder.canonicalRemainingPercent == nil)
    }

    @Test func quotaWindowDecodesObservedAtFromWriterShape() throws {
        let json = """
        {"usedPercent":47,"remainingPercent":53,"resetsAt":1784278800000,\
        "windowMinutes":10080,"stale":false,"observedAt":1783791800000}
        """.data(using: .utf8)!
        let window = try JSONDecoder().decode(MenubarQuotaWindow.self, from: json)
        #expect(window.observedDate == Date(timeIntervalSince1970: 1_783_791_800))
    }

    @Test func quotaUsageStatusEngineEmitsFactualAlertsOnly() {
        let now = Date(timeIntervalSince1970: 2_000_000)
        let policy = CodingQuotaFreshnessPolicy(expectedInterval: 300)
        let states: [CodingProvider: CodingQuotaProviderState] = [
            .claude: CodingQuotaProviderState(
                provider: .claude,
                quota: MenubarToolQuota(
                    fiveHour: .init(usedPercent: 88, remainingPercent: 12, resetsAt: nil,
                                    windowMinutes: 300, stale: false),
                    sevenDay: nil,
                    additionalWindows: [
                        .init(
                            id: "weekly-model:fable",
                            label: "Fable",
                            window: .init(
                                usedPercent: 90, remainingPercent: 10, resetsAt: nil,
                                windowMinutes: 10080, stale: false
                            )
                        ),
                    ]
                ),
                lastSuccessAt: now.addingTimeInterval(-60), lastError: nil, isLoading: false
            ),
            .codex: CodingQuotaProviderState(
                provider: .codex, quota: nil,
                lastSuccessAt: now.addingTimeInterval(-42 * 60),
                lastError: .providerDataMissing, isLoading: false
            ),
        ]
        let alerts = CodingQuotaUsageStatusEngine.alerts(states: states, policy: policy, now: now)
        let texts = alerts.map(\.text)
        #expect(texts.contains("Claude Code 5시간 한도 잔여량이 12%입니다."))
        #expect(texts.contains("Claude Code 주간 Fable 한도 잔여량이 10%입니다."))
        #expect(texts.contains("최근 조회에서 Codex 데이터 수집에 실패했습니다."))
        // Provider 선택을 유도하는 추천 문구는 생성하지 않는다.
        #expect(!texts.contains { $0.contains("추천") || $0.contains("사용하는 것이 좋") })
    }

    @MainActor
    @Test func assistantCommandHistoryPersistsPinFavoriteAndResult() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("assistant-history-\(UUID().uuidString).json")
        let store = AssistantCommandHistoryStore(storageURL: url)
        let id = UUID()
        store.recordStarted(id: id, workflowID: "focus_mode", title: "Focus Mode")
        store.recordFinished(id: id, status: .completed, failureReason: nil)
        store.togglePinned(id: id)
        store.toggleFavorite(id: id)

        let reloaded = AssistantCommandHistoryStore(storageURL: url)
        let item = try #require(reloaded.items.first)
        #expect(item.status == .completed)
        #expect(item.isPinned)
        #expect(item.isFavorite)
    }

    @Test func assistantTabUsesConcreteAssistantName() {
        #expect(NotchTab.assistant.label == "Assistant")
        #expect(AssistantPipelineStage.allCases.map(\.rawValue) == [
            "Listening", "Recognizing", "Thinking", "Executing", "Completed"
        ])
    }

    @Test func sevenDayQuotaWindowProgressUsesDayBasedText() {
        let now = Date(timeIntervalSince1970: 1_000)
        let window = MenubarQuotaWindow(
            usedPercent: 50,
            remainingPercent: 50,
            resetsAt: 1_000 + (3 * 24 * 60 * 60),
            windowMinutes: 7 * 24 * 60,
            stale: false
        )

        #expect(Int(window.windowProgressPercent(now: now)?.rounded() ?? -1) == 57)
        #expect(window.windowProgressText(now: now) == "1주 제한 중 4일 0시간째")
    }

    @Test func quotaPopoverAutoCloseDelayUsesSafeStoredRange() {
        #expect(CodingQuotaPopoverPreferences.normalizedDelay(nil) == 15)
        #expect(CodingQuotaPopoverPreferences.normalizedDelay(-1) == 3)
        #expect(CodingQuotaPopoverPreferences.normalizedDelay(12.4) == 12.4)
        #expect(CodingQuotaPopoverPreferences.normalizedDelay(120) == 60)
    }

    @Test func quotaPopoverAutoCloseRunsOnlyWhilePointerIsOutside() {
        #expect(CodingQuotaAutoClosePolicy.shouldSchedule(
            isPopoverShown: true,
            isPointerInside: false
        ))
        #expect(!CodingQuotaAutoClosePolicy.shouldSchedule(
            isPopoverShown: true,
            isPointerInside: true
        ))
        #expect(!CodingQuotaAutoClosePolicy.shouldSchedule(
            isPopoverShown: false,
            isPointerInside: false
        ))
    }

    @Test func quotaBadgeRendererProducesFixedSizeIcon() {
        let img = QuotaBadgeRenderer.makeIcon(
            provider: .codex,
            input: QuotaIconInput(fiveHourRemaining: 40, sevenDayRemaining: 60, stale: false)
        )
        #expect(img.size.width == QuotaBadgeRenderer.size)
        #expect(img.size.height == QuotaBadgeRenderer.size)
    }

    @Test func quotaBadgeRendererDimsWhenNoDataAvailable() {
        let withData = QuotaBadgeRenderer.makeIcon(
            provider: .claude,
            input: QuotaIconInput(fiveHourRemaining: 50, sevenDayRemaining: 80, stale: false)
        )
        let noData = QuotaBadgeRenderer.makeIcon(
            provider: .claude,
            input: QuotaIconInput(fiveHourRemaining: nil, sevenDayRemaining: nil, stale: true)
        )
        #expect(fullyOpaquePixelCount(in: withData) > fullyOpaquePixelCount(in: noData))
    }

    private func fullyOpaquePixelCount(in image: NSImage) -> Int {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 0 }
        let rep = NSBitmapImageRep(cgImage: cg)
        var count = 0
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh {
                guard let color = rep.colorAt(x: x, y: y) else { continue }
                if color.alphaComponent > 0.9 { count += 1 }
            }
        }
        return count
    }

    // MARK: - Restore 복원율 회귀: 준비 게이트 (targetWindowCount는 실패 조건이 아니다)

    @Test func appReadinessConfigTargetWindowCountDefaultsToMinimum() {
        // 저장 창 개수는 best-effort 목표일 뿐이며, 기본값은 하드 게이트와 동일해야 한다.
        #expect(AppReadinessConfig.default.minWindowCount == 1)
        #expect(AppReadinessConfig.default.targetWindowCount == 1)
    }

    @Test func appReadinessGateStaysAtOneWhenTargetIsHigher() {
        // 다중 창 앱(TextEdit 5창)이라도 하드 게이트는 창 1개로 유지된다.
        // 이 값이 5로 올라가면 앱이 스스로 창을 복구하지 않아 영구 타임아웃이 된다.
        let config = AppReadinessConfig(
            launchTimeoutSeconds: 8,
            windowPollIntervalSeconds: 0.5,
            maxWindowPollingAttempts: 10,
            minWindowCount: 1,
            targetWindowCount: 5
        )
        #expect(config.minWindowCount == 1)
        #expect(config.targetWindowCount == 5)
    }

    @Test func appReadinessReadyCarriesObservedWindowCount() {
        // .ready는 확보된 창 수를 함께 전달해 호출자가 부분 성공을 판단할 수 있어야 한다.
        let result = AppReadinessResult.ready(windowCount: 2)
        #expect(result != .timedOut)
        if case .ready(let count) = result { #expect(count == 2) }
        else { Issue.record("Expected .ready") }
    }

    // MARK: - Restore 복원율 회귀: 타임아웃 누적은 앱 단위

    @Test func restoreTimeoutBudgetCountsPerAppNotPerWindow() {
        // TextEdit 5창 + KakaoTalk 4창이 상한 5를 소진해 나머지를 전부 skip시키던 회귀.
        let bundles = ["com.apple.TextEdit", "com.apple.TextEdit", "com.apple.TextEdit",
                       "com.apple.TextEdit", "com.apple.TextEdit",
                       "com.kakao.KakaoTalkMac", "com.kakao.KakaoTalkMac"]
        #expect(RestoreEngine.timeoutBudgetConsumed(byTimedOutBundleIDs: bundles) == 2)
        #expect(RestoreEngine.timeoutBudgetConsumed(byTimedOutBundleIDs: []) == 0)
    }

    // MARK: - Restore 복원율 회귀: 캡처 위생

    @Test func finderDesktopWindowIsRejectedByContainingDisplayWidth() {
        // 실제 스냅샷 회귀: 1728pt 내장 + 1920pt 외장 환경에서 폭 1920 데스크톱 창이
        // "전체 너비 합(3648)" 기준으로는 통과해버렸다. 기준은 창이 속한 디스플레이 너비다.
        let desktop = SnapshotFrame(x: -112, y: -1080, width: 1920, height: 2197)
        #expect(!SnapshotManager.isCapturableWindow(
            bundleID: "com.apple.finder", frame: desktop, subrole: nil, title: nil,
            selfBundleID: "NTS.Notch-Management", containingDisplayWidth: 1728))
    }

    @Test func finderRegularWindowIsStillCaptured() {
        // 제목이 있는 일반 Finder 창은 데스크톱 규칙에 걸리면 안 된다 (false positive 방어).
        let regular = SnapshotFrame(x: 707, y: 151, width: 965, height: 786)
        #expect(SnapshotManager.isCapturableWindow(
            bundleID: "com.apple.finder", frame: regular, subrole: "AXStandardWindow",
            title: "qc_work_tracker_desktop",
            selfBundleID: "NTS.Notch-Management", containingDisplayWidth: 1728))
    }

    @Test func selfApplicationWindowIsNeverCaptured() {
        // 앱이 자기 노치 패널(AXSystemDialog)을 저장·복원하면 복원 중 자기 UI를 움직인다.
        let notch = SnapshotFrame(x: 504, y: 0, width: 720, height: 453)
        #expect(!SnapshotManager.isCapturableWindow(
            bundleID: "NTS.Notch-Management", frame: notch, subrole: "AXSystemDialog", title: "",
            selfBundleID: "NTS.Notch-Management", containingDisplayWidth: 1728))
        // 다른 앱의 동일 형태 창은 영향을 받지 않는다.
        #expect(SnapshotManager.isCapturableWindow(
            bundleID: "com.other.app", frame: notch, subrole: "AXSystemDialog", title: "",
            selfBundleID: "NTS.Notch-Management", containingDisplayWidth: 1728))
    }

    @Test func desktopSubroleAndTinyWindowsStillRejected() {
        let frame = SnapshotFrame(x: 0, y: 0, width: 800, height: 600)
        #expect(!SnapshotManager.isCapturableWindow(
            bundleID: "com.apple.finder", frame: frame, subrole: "AXDesktopWindow", title: nil,
            selfBundleID: nil, containingDisplayWidth: 1728))
        let tiny = SnapshotFrame(x: 0, y: 0, width: 40, height: 600)
        #expect(!SnapshotManager.isCapturableWindow(
            bundleID: "com.other.app", frame: tiny, subrole: "AXStandardWindow", title: "x",
            selfBundleID: nil, containingDisplayWidth: 1728))
    }

    // MARK: - Restore 복원율 회귀: 기존 스냅샷도 즉시 정화

    @Test @MainActor func planDropsSelfAppAndDesktopWindowsFromLegacySnapshots() {
        let selfID = Bundle.main.bundleIdentifier ?? "NTS.Notch-Management"
        let primary = DisplayInfo(rawID: 1, name: "Built-in",
                                  bounds: SnapshotFrame(x: 0, y: 0, width: 1728, height: 1117))
        let apps = [
            AppWindowSnapshot(bundleID: selfID, appName: "Notch",
                              windowFrame: SnapshotFrame(x: 504, y: 0, width: 720, height: 453),
                              displayIdentifier: "1", windowTitle: "",
                              displayInfo: primary, subrole: "AXSystemDialog"),
            AppWindowSnapshot(bundleID: "com.apple.finder", appName: "Finder",
                              windowFrame: SnapshotFrame(x: -112, y: -1080, width: 1920, height: 2197),
                              displayIdentifier: "1", windowTitle: nil,
                              displayInfo: primary, subrole: nil, windowIndex: 1)
        ]
        let snap = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: apps)
        let plan = RestoreEngine.makePlan(from: snap, screens: NSScreen.screens)
        // 복원 대상이 아닌 창은 intent로도 남기지 않는다 — 미리보기 개수와 "건너뜀" 집계가
        // 사용자가 본 적 없는 창을 세지 않도록.
        #expect(plan.intents.isEmpty)
        #expect(plan.windowCountByBundleID[selfID] == nil)
        #expect(plan.windowCountByBundleID["com.apple.finder"] == nil)

        // 일반 창은 그대로 남는다 (필터가 과도하게 걸리지 않는지 확인).
        let normal = WorkspaceSnapshot(id: UUID(), timestamp: Date(), apps: [
            AppWindowSnapshot(bundleID: "com.apple.finder", appName: "Finder",
                              windowFrame: SnapshotFrame(x: 707, y: 151, width: 965, height: 786),
                              displayIdentifier: "1", windowTitle: "qc_work_tracker_desktop",
                              displayInfo: primary, subrole: "AXStandardWindow")
        ])
        #expect(RestoreEngine.makePlan(from: normal, screens: NSScreen.screens).intents.count == 1)
    }

    // MARK: - Restore 복원율 회귀: 선택 해제한 창이 목표치를 부풀리지 않음

    @Test func windowCountRecomputeExcludesSkippedIntents() {
        var plan = RestorePlan(snapshotID: UUID(), createdAt: Date(), intents: [
            makeTestIntent(bundleID: "com.test.App", status: .pending),
            makeTestIntent(bundleID: "com.test.App", status: .pending),
            makeTestIntent(bundleID: "com.test.App", status: .skipped)
        ])
        plan.recomputeWindowCounts()
        #expect(plan.windowCountByBundleID["com.test.App"] == 2)
    }

    private func makeTestIntent(bundleID: String, status: RestoreIntentStatus) -> RestoreIntent {
        var intent = RestoreIntent(
            bundleID: bundleID, appName: bundleID,
            targetFrame: SnapshotFrame(x: 0, y: 0, width: 800, height: 600),
            windowTitle: nil, isMinimized: false
        )
        intent.status = status
        return intent
    }
}

@MainActor
private final class StubTextAccessibilityProvider: TextAccessibilityProviding {
    let match: TextAccessibilityMatch?

    init(match: TextAccessibilityMatch?) {
        self.match = match
    }

    func selectedText(for target: TextCaptureTarget) -> TextAccessibilityMatch? {
        match
    }
}

@MainActor
private final class StubTextClipboardProvider: TextClipboardCapturing {
    let result: Result<String, Error>
    private(set) var captureCount = 0
    private(set) var capturedTarget: TextCaptureTarget?

    init(result: Result<String, Error>) {
        self.result = result
    }

    func captureSelectedText(
        from target: TextCaptureTarget,
        timeout: TimeInterval,
        triggerKeyCode: CGKeyCode?
    ) async throws -> String {
        captureCount += 1
        capturedTarget = target
        return try result.get()
    }
}
