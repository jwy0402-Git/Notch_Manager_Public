//
//  Notch_ManagementUITests.swift
//  Notch_ManagementUITests
//
//  Created by Notch Manager on 4/12/26.
//

import XCTest

final class Notch_ManagementUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testExample() throws {
        // UI tests must launch the application that they test.
        // UI 테스트는 앱 UI를 검증하므로 Dust 동반 프로세스(Electron)는 띄우지 않는다.
        // (잔존 Electron이 같은 스위트의 launch 성능 측정을 교란하는 것을 방지)
        let app = XCUIApplication()
        app.launchEnvironment["DUST_COMPANION_DISABLED"] = "1"
        app.launchEnvironment["NOTCH_UI_TESTING"] = "1"
        app.launch()

        // Use XCTAssert and related functions to verify your tests produce the correct results.
        // XCUIAutomation Documentation
        // https://developer.apple.com/documentation/xcuiautomation
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        // Dust 동반 프로세스(Electron) 기동은 순수 앱 실행 시간 측정과 무관하고,
        // LSUIElement 앱은 반복 launch 중 Xcode가 metric을 누락할 수 있어 1회만 측정한다.
        let options = XCTMeasureOptions()
        options.iterationCount = 1
        measure(metrics: [XCTApplicationLaunchMetric()], options: options) {
            let app = XCUIApplication()
            app.launchEnvironment["DUST_COMPANION_DISABLED"] = "1"
            app.launchEnvironment["NOTCH_UI_TESTING"] = "1"
            app.launch()
        }
    }
}
