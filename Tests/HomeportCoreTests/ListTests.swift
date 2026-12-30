import XCTest
@testable import HomeportCore

final class ListTests: XCTestCase {
    override func setUp() { Language.process = .ru }

    private func folder(_ files: [String: String]) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("homeport-\(newID())")
        for (name, text) in files {
            let file = url.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.path
    }

    func testDraftKeepsFileOrderAndManager() throws {
        let path = try folder(["package.json": #"{"scripts":{"start":"vite","build":"vite build","test:unit":"vitest run"}}"#, "pnpm-lock.yaml": ""])
        for dropped in [path, path + "/package.json", path + "/pnpm-lock.yaml"] {
            let draft = try PackageFile.draft(for: dropped)
            XCTAssertEqual(draft.items.map(\.script), ["start", "build", "test:unit"])
            XCTAssertEqual(draft.manager, "pnpm")
            XCTAssertEqual(draft.items[0].run, "pnpm run start")
            XCTAssertEqual(draft.items.map(\.title), ["Запустить", "Собрать", "Юнит-тесты"])
        }
    }

    func testManagerComesFromMonorepoRoot() throws {
        let path = try folder(["pnpm-lock.yaml": "", ".git/HEAD": "", "apps/host/package.json": #"{"scripts":{"dev":"vite --port 8080"}}"#])
        let draft = try PackageFile.draft(for: path + "/apps/host")
        XCTAssertEqual(draft.manager, "pnpm")
        XCTAssertEqual(draft.items[0].port, 8080)
    }

    func testDraftExplainsRefusal() throws {
        let path = try folder(["readme.md": "", "empty/package.json": "{}", "broken/package.json": "{"])
        XCTAssertThrowsError(try PackageFile.draft(for: path)) { XCTAssertTrue($0.localizedDescription.contains("нет package.json")) }
        XCTAssertThrowsError(try PackageFile.draft(for: path + "/readme.md"))
        XCTAssertThrowsError(try PackageFile.draft(for: path + "/empty")) { XCTAssertTrue($0.localizedDescription.contains("нет scripts")) }
        XCTAssertThrowsError(try PackageFile.draft(for: path + "/broken")) { XCTAssertTrue($0.localizedDescription.contains("ошибка")) }
    }

    func testTitles() {
        XCTAssertEqual(ScriptTitle.draft("start:staging"), "Запустить, стенд staging")
        XCTAssertEqual(ScriptTitle.draft("e2e:ui"), "E2E-тесты, в окне")
        XCTAssertEqual(ScriptTitle.draft("whatever"), "Whatever")
    }

    func testOtherPort() throws {
        let path = try folder(["package.json": #"{"scripts":{"start":"vite","serve":"node server.js","both":"vite && echo"}}"#])
        func line(_ command: Command) -> PortLine { command.line(port: 4000, folder: path) }
        XCTAssertEqual(line(Command(title: "a", run: "npm start", port: 3000)), PortLine(line: "npm start -- --port 4000", certain: true))
        XCTAssertEqual(line(Command(title: "a", run: "pnpm run start", port: 3000)), PortLine(line: "pnpm run start --port 4000", certain: true))
        XCTAssertEqual(line(Command(title: "a", run: "python3 -m http.server 8791 --bind 127.0.0.1", port: 8791)).line,
                       "python3 -m http.server 4000 --bind 127.0.0.1")
        XCTAssertEqual(line(Command(title: "a", run: "x {port}", port: 1)).line, "x 4000")
        XCTAssertEqual(line(Command(title: "a", run: "x", port: 1, portRun: "PORT={port} y")).line, "PORT=4000 y")
        XCTAssertFalse(line(Command(title: "a", run: "npm run serve", port: 3000)).certain)
        XCTAssertFalse(line(Command(title: "a", run: "npm run both", port: 3000)).certain)
    }

    func testReplacePortTouchesWholeNumbersOnly() {
        XCTAssertEqual(replacePort(3000, with: 4000, in: "a 3000 13000 30001 :3000/"), "a 4000 13000 30001 :4000/")
    }

    func testAddressFollowsInstancePort() {
        let command = Command(title: "a", run: "b", port: 8080, url: "http://localhost:8080/portal/")
        XCTAssertEqual(command.address(port: 24000), "http://localhost:24000/portal/")
        XCTAssertEqual(Command(title: "a", run: "b").address(port: 5), "http://localhost:5")
    }
}
