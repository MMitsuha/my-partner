import XCTest

final class AttachmentMenuTests: XCTestCase {
    func testComposerOpensAttachmentSources() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("使用模拟器中的独立会话库。")
        #endif
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PARTNER_TEST_LIBRARY"] = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let menu = app.buttons["添加附件"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        XCTAssertTrue(app.buttons["选择文件"].exists)
        let gallery = app.buttons["照片图库"]
        XCTAssertTrue(gallery.exists)
        gallery.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        menu.tap()
        app.buttons["选择文件"].tap()
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["发送"].isEnabled)
    }
}
