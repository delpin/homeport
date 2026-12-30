import XCTest
@testable import HomeportCore

final class LanguageTests: XCTestCase {
    private func inEach<T>(_ body: () throws -> T) rethrows -> [T] {
        try Language.allCases.map { language in try Language.$request.withValue(language, operation: body) }
    }

    func testMatch() {
        XCTAssertEqual(Language.match(["ru"]), .ru)
        XCTAssertEqual(Language.match(["zh-Hans"]), .zh)
        XCTAssertEqual(Language.match(["en"]), .en)
        XCTAssertEqual(Language.match([]), .en)
    }

    func testTitles() {
        XCTAssertEqual(inEach { ScriptTitle.draft("start:staging") }, ["Start, staging", "Запустить, стенд staging", "启动，staging 环境"])
        XCTAssertEqual(inEach { ScriptTitle.draft("whatever") }, ["Whatever", "Whatever", "Whatever"])
    }

    /// Название проверки приложение придумывает само, поэтому обязано узнать её на любом языке.
    func testChecksAreRecognised() {
        for script in ["test", "test:unit", "e2e", "lint", "typecheck", "cypress:run", "coverage"] {
            XCTAssertEqual(inEach { Command(title: ScriptTitle.draft(script), run: "make x").isCheck }, [true, true, true], script)
        }
        XCTAssertEqual(inEach { Command(title: ScriptTitle.draft("build"), run: "make x").isCheck }, [false, false, false])
    }

    /// Служба разбирает запрос в своей очереди, но отвечает на языке того, кто спросил.
    func testServiceAnswersInTheLanguageOfTheRequest() throws {
        _ = EngineTests.home
        let engine = try Engine()
        let answers = inEach { () -> String in
            do { _ = try engine.start("missing"); return "" } catch { return error.localizedDescription }
        }
        XCTAssertEqual(answers, ["No such command", "Такой команды нет", "没有这个命令"])
        XCTAssertEqual(inEach { Request("state").lang }, ["en", "ru", "zh-Hans"])
    }

    func testAgentsGetEnglish() throws {
        let text = String(decoding: try JSONSerialization.data(withJSONObject: MCPServer.tools), as: UTF8.self)
        let title = Language.$request.withValue(.system) { ScriptTitle.draft("start:staging") }
        XCTAssertNil(text.replacingOccurrences(of: title, with: "").range(of: "[\\p{Cyrillic}\\p{Han}]", options: .regularExpression))
    }
}
