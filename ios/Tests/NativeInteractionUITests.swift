import XCTest

final class NativeInteractionUITests: XCTestCase {
    func testModelGuidanceKeyboardAndBottomTools() throws {
        let app = XCUIApplication(bundleIdentifier:"com.nousquest.concatai.preview")
        app.launchArguments = ["--nous-cut-smoke"]
        app.launch()
        let guide = app.buttons["配置模型"]
        if guide.waitForExistence(timeout:10) {
            app.swipeDown()
            XCTAssertTrue(guide.exists,"The onboarding sheet requires an explicit button")
            app.buttons["稍后"].tap()
        }
        XCTAssertTrue(app.buttons["home.create"].waitForExistence(timeout:8))
        app.buttons["home.create"].tap()
        let endpoint = app.textFields["settings.endpoint"]
        XCTAssertTrue(endpoint.waitForExistence(timeout:40),"Entering chat editing without a model opens configuration")
        app.buttons["关闭"].tap()
        let composer = app.descendants(matching:.any).matching(identifier:"editor.composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout:10))
        XCTAssertTrue((composer.value as? String ?? "").isEmpty || composer.value as? String == composer.placeholderValue)
        composer.tap()
        composer.typeText("please trim")
        app.buttons["发送剪辑指令"].tap()
        XCTAssertTrue(endpoint.waitForExistence(timeout:8))
        app.buttons["关闭"].tap()
        XCTAssertEqual(composer.value as? String,"please trim","Missing-model guidance preserves the request")
        app.buttons["对话剪辑"].tap()
        app.buttons["返回"].tap()
        app.buttons["模型设置"].tap()
        XCTAssertTrue(endpoint.waitForExistence(timeout:8))
        endpoint.tap()
        endpoint.typeText("https://qa.invalid/v1")
        let key = app.secureTextFields["settings.key"]
        key.tap()
        key.typeText("qa-test-key")
        app.staticTexts["服务地址"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:5),"Tapping outside a settings field hides the keyboard")
        XCTAssertTrue(endpoint.exists,"Hiding the keyboard keeps the settings sheet open")
        XCTAssertTrue(app.staticTexts["已获取 15 个模型"].waitForExistence(timeout:10))
        app.buttons["settings.edit"].tap()
        app.buttons["qa-model-01"].tap()
        app.buttons["保存配置"].tap()
        XCTAssertTrue(endpoint.waitForNonExistence(timeout:8))
        let recentDraft = app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","继续编辑 ")).firstMatch
        XCTAssertTrue(recentDraft.waitForExistence(timeout:8))
        recentDraft.tap()
        let surface = app.otherElements["timeline.surface"]
        XCTAssertTrue(surface.waitForExistence(timeout:10))
        assertMaterialsStartAtLeft(app,surface:surface)
        capture(app,"Chat editing materials aligned to the left")
        app.buttons["自由剪辑"].tap()
        assertMaterialsStartAtLeft(app,surface:surface)
        capture(app,"Free editing materials aligned to the left")
        XCTAssertFalse(app.buttons["全部工具"].exists)
        app.buttons["editor.tools.category.剪辑"].tap()
        let duration = app.buttons["editor.tools.tool:时长"]
        XCTAssertTrue(duration.waitForExistence(timeout:5))
        duration.tap()
        XCTAssertTrue(app.scrollViews["editor.toolInspector"].waitForExistence(timeout:5))
        XCTAssertTrue(app.sliders["片段时长"].exists)
        XCTAssertTrue(app.buttons["editor.tool.apply"].isHittable,"The apply action fits on small screens")
        capture(app,"Duration parameters embedded above bottom tools")
        XCTAssertFalse(app.buttons["关闭"].exists,"Editing parameters stay inside the editing page")
        app.buttons["editor.tool.apply"].tap()
        XCTAssertTrue(app.scrollViews["editor.toolInspector"].waitForNonExistence(timeout:10))
        duration.tap()
        XCTAssertTrue(app.scrollViews["editor.toolInspector"].waitForExistence(timeout:5))
        app.buttons["editor.tools.back"].tap()
        XCTAssertTrue(app.scrollViews["editor.toolInspector"].waitForNonExistence(timeout:5))
        XCTAssertTrue(duration.exists)
        app.buttons["editor.tools.back"].tap()
        XCTAssertTrue(app.buttons["editor.tools.category.剪辑"].exists)
        let dock = app.scrollViews["editor.tools.scroll"]
        dock.swipeLeft()
        XCTAssertTrue(app.buttons["editor.tools.category.工程"].isHittable)
        capture(app,"Free editing with hierarchical bottom tools")
        app.buttons["对话剪辑"].tap()
        XCTAssertTrue(composer.waitForExistence(timeout:5))
        composer.tap()
        app.staticTexts.containing(NSPredicate(format:"label BEGINSWITH %@","当前范围")).firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:5),"Tapping away from the composer hides its keyboard")
        app.buttons["怎么和 AI 说"].tap()
        let search = app.textFields["help.search"]
        XCTAssertTrue(search.waitForExistence(timeout:8))
        XCTAssertTrue((search.value as? String ?? "").isEmpty || search.value as? String == search.placeholderValue)
        XCTAssertEqual(app.switches.count,0,"The availability filter is removed")
        search.tap()
        search.typeText("crop")
        app.buttons["help.category.全部"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:5),"Changing help categories hides the keyboard")
        XCTAssertTrue(search.exists)
        app.swipeDown()
        XCTAssertTrue(search.exists,"The help sheet requires its close button")
        capture(app,"Help search after keyboard dismissal")
        app.buttons["关闭"].tap()
        XCTAssertTrue(search.waitForNonExistence(timeout:5))
    }
    private func assertMaterialsStartAtLeft(_ app: XCUIApplication,surface: XCUIElement,file: StaticString = #filePath,line: UInt = #line) {
        let clips = app.descendants(matching:.any).matching(NSPredicate(format:"identifier BEGINSWITH %@","clip."))
        let first = clips.allElementsBoundByIndex.filter { $0.isHittable && $0.frame.intersects(surface.frame) }.min { $0.frame.minX < $1.frame.minX }
        XCTAssertNotNil(first,file:file,line:line)
        if let first { XCTAssertLessThan(first.frame.minX,surface.frame.minX+65,file:file,line:line) }
    }
    private func capture(_ app: XCUIApplication,_ name: String) {
        let attachment = XCTAttachment(screenshot:app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
