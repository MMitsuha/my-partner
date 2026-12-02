import XCTest
import Network

final class PhoneFlowTests: XCTestCase {
    func testCalendarToolSettingPersistsAcrossLaunches() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("使用模拟器中的独立设置。")
        #endif
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PARTNER_TEST_LIBRARY"] = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        let calendar = app.switches["calendarToolToggle"]
        let switchControl = calendar.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5))
        let writer = app.switches["calendarWriteToolToggle"]
        let writeControl = writer.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5))

        app.launch()
        app.buttons["话题和设置"].tap()
        app.buttons["设置"].tap()
        XCTAssertTrue(app.switches["conversationSyncToggle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["conversationSyncToggle"].value as? String, "0")
        XCTAssertTrue(calendar.waitForExistence(timeout: 5))
        XCTAssertEqual(calendar.value as? String, "0")
        XCTAssertEqual(writer.value as? String, "0")
        writeControl.tap()
        XCTAssertEqual(writer.value as? String, "1")
        XCTAssertEqual(calendar.value as? String, "0")
        app.buttons["完成"].tap()

        app.terminate()
        app.launch()
        app.buttons["话题和设置"].tap()
        app.buttons["设置"].tap()
        XCTAssertTrue(calendar.waitForExistence(timeout: 5))
        XCTAssertEqual(writer.value as? String, "1")
        XCTAssertEqual(calendar.value as? String, "0")
        switchControl.tap()
        XCTAssertEqual(calendar.value as? String, "1")
        writeControl.tap()
        XCTAssertEqual(writer.value as? String, "0")
        XCTAssertEqual(calendar.value as? String, "1")
    }

    func testEnglishExampleContinuesAfterSwitchingToChinese() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("使用模拟器中的独立会话库。")
        #endif
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PARTNER_TEST_LIBRARY"] = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.staticTexts["What would you like to talk about today?"].waitForExistence(timeout: 5))
        app.buttons["Try the photography example"].tap()
        app.buttons["Give me three photo challenges"].tap()

        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Give me three photo challenges"].waitForExistence(timeout: 5))
        app.buttons["周六上午九点提醒我带相机"].tap()
        XCTAssertTrue(app.buttons["添加到提醒事项"].waitForExistence(timeout: 5))

        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.buttons["Add to Reminders"].waitForExistence(timeout: 5))
    }

    func testHTTPModelAutofillAndManualSelection() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("本地 HTTP 夹具使用模拟器回环地址。")
        #endif
        continueAfterFailure = false
        let ready = expectation(description: "HTTP fixture listening")
        let options = NWParameters.tcp
        options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: options)
        defer { listener.cancel() }
        listener.stateUpdateHandler = { state in if case .ready = state { ready.fulfill() } }
        let queue = DispatchQueue(label: "partner.model-list-test")
        listener.newConnectionHandler = { client in
            client.start(queue: queue)
            client.receive(minimumIncompleteLength: 1, maximumLength: 16384) { _, _, _, _ in
                let body = #"{"data":[{"id":"local-first"},{"id":"local-second"}]}"#
                let http = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                client.send(content: Data((http + body).utf8), completion: .contentProcessed { _ in client.cancel() })
            }
        }
        listener.start(queue: queue)
        wait(for: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port).rawValue

        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["PARTNER_TEST_LIBRARY"] = UUID().uuidString
        app.launch()
        app.buttons["连接模型"].tap()
        app.buttons["添加提供商"].tap()
        let address = app.textFields["providerBaseURL"]
        address.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
        address.typeText("http://127.0.0.1:\(port)/v1")
        let model = app.textFields["模型 ID"]
        let menu = app.buttons["选择模型"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        XCTAssertEqual(model.value as? String, "local-first")
        menu.tap()
        app.buttons["local-second"].tap()
        XCTAssertEqual(model.value as? String, "local-second")
        menu.tap()
        app.buttons["刷新模型列表"].tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        XCTAssertEqual(model.value as? String, "local-second")
        app.buttons["保存"].tap()
        XCTAssertTrue(app.buttons["编辑 127.0.0.1"].waitForExistence(timeout: 5))
    }

    func testSwitchProviderInChatAndRestoreSelection() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("使用模拟器中的独立钥匙串测试记录。")
        #endif
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["PARTNER_TEST_LIBRARY"] = UUID().uuidString
        app.launch()
        app.buttons["连接模型"].tap()
        for (name, model) in [("Personal", "model-a"), ("Studio", "model-b")] {
            app.buttons["添加提供商"].tap()
            if name == "Studio" {
                app.buttons["providerAPI"].tap()
                app.buttons["Anthropic Messages"].tap()
                XCTAssertEqual(app.textFields["providerBaseURL"].value as? String, "https://api.anthropic.com/v1")
            }
            app.textFields["providerName"].tap()
            app.textFields["providerName"].typeText(name)
            app.textFields["模型 ID"].tap()
            app.textFields["模型 ID"].typeText(model)
            app.buttons["保存"].tap()
            XCTAssertTrue(app.buttons["编辑 \(name)"].waitForExistence(timeout: 5))
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "模型提供商"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["完成"].tap()
        let switcher = app.buttons["providerSwitcher"]
        XCTAssertTrue(switcher.label.contains("Personal"))
        switcher.tap()
        app.buttons["Studio · model-b"].tap()
        XCTAssertTrue(switcher.label.contains("Studio"))
        app.terminate()
        app.launch()
        XCTAssertTrue(switcher.waitForExistence(timeout: 5))
        XCTAssertTrue(switcher.label.contains("Studio"))
    }

    func testPhotographyExampleAndSystemReminder() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("系统提醒验证使用模拟器。")
        #endif
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["PARTNER_TEST_LIBRARY"] = UUID().uuidString
        app.launch()
        app.buttons["试聊摄影示例"].tap()
        app.buttons["给我三道拍摄小题"].tap()
        app.buttons["周六上午九点提醒我带相机"].tap()
        let addReminder = app.buttons["添加到提醒事项"]
        XCTAssertTrue(addReminder.waitForExistence(timeout: 5))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Partner 提醒确认"
        attachment.lifetime = .keepAlways
        self.add(attachment)
        addReminder.tap()
        XCTAssertTrue(app.staticTexts["已保存"].waitForExistence(timeout: 12), app.debugDescription)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["已保存"].waitForExistence(timeout: 5))
    }

}
