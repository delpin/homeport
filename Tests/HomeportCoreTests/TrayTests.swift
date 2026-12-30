import XCTest
@testable import HomeportCore

/// Избранное и панель в строке меню.
final class TrayTests: XCTestCase {
    private func run(_ id: String, _ command: String, place: String? = nil, extra: Bool = false, phase: Phase = .up,
                     external: Bool = false, ours: Bool = true) -> Run {
        var run = Run(id: id, commandId: command, place: place, extra: extra, phase: phase, line: "", logPath: "",
                      leader: ProcRef(pid: 1, start: 1), startedAt: Date())
        run.external = external; run.ours = ours
        return run
    }
    private func project(_ id: String, _ commands: [CommandState]) -> ProjectState {
        ProjectState(id: id, name: id, folder: "/", folderExists: true, commands: commands)
    }
    private func command(_ id: String, favorite: Bool? = nil, _ runs: [Run] = []) -> CommandState {
        CommandState(command: Command(id: id, title: id, run: "x", favorite: favorite), runs: runs, holder: nil)
    }

    func testFavoritesShowStoppedCommandAndEveryRunningCopy() {
        let tray = Tray(Snapshot(projects: [
            project("A", [
                command("dev", favorite: true, [run("tree", "dev", place: "/w"), run("copy", "dev", extra: true), run("old", "dev", place: "/v", phase: .failed)]),
                command("tests"),
            ]),
            project("B", [command("api", favorite: false)]),
        ]))
        XCTAssertEqual(tray.favorites.map(\.project.id), ["A"])
        XCTAssertEqual(tray.favorites[0].rows.map(\.id), ["dev", "tree", "copy"], "основная строка есть и у погашенной команды")
        XCTAssertNil(tray.favorites[0].rows[0].run)
        XCTAssertEqual(tray.favorites[0].rows.map(\.isMain), [true, false, false])
        XCTAssertTrue(tray.others.isEmpty)
        XCTAssertEqual(tray.running, 2)
    }

    func testOthersShowOnlyRunningAndNoDuplicates() {
        let tray = Tray(Snapshot(projects: [project("A", [
            command("dev", favorite: true, [run("1", "dev")]),
            command("same", [run("ext-same", "same", external: true)]),            // тот же сервер, узнанный по ответу
            command("foreign", [run("ext-foreign", "foreign", external: true, ours: false)]),
            command("build", [run("2", "build", phase: .done)]),
            command("api", [run("3", "api", place: "/w")]),
        ])]))
        XCTAssertEqual(tray.others.flatMap(\.rows).map(\.id), ["ext-foreign", "3"])
        XCTAssertEqual(tray.running, 3)
    }

    /// Старая сессия агента про звёздочку не знает и присылает команду без неё.
    func testStarSurvivesSaveFromClientThatDoesNotKnowIt() throws {
        _ = EngineTests.home
        try? FileManager.default.removeItem(atPath: EngineTests.home)
        let engine = try Engine()
        var saved = try engine.save(project: Project(name: "П", folder: NSTemporaryDirectory(), commands: [Command(title: "a", run: "b")]))
        let id = saved.commands[0].id
        func star() -> Bool? { engine.snapshot().projects.first?.commands.first?.command.favorite }
        try engine.setFavorite(id, true)
        XCTAssertEqual(star(), true)
        saved.commands[0].title = "новое"
        XCTAssertEqual(try engine.save(command: saved.commands[0], in: saved.id).favorite, true)
        XCTAssertEqual(try engine.save(project: saved).commands[0].favorite, true)
        XCTAssertEqual(try Engine().snapshot().projects[0].commands[0].command.favorite, true, "переживает перезапуск службы")
        try engine.setFavorite(id, false)
        XCTAssertNotEqual(star(), true)
        XCTAssertThrowsError(try engine.setFavorite("нет", true))
    }

    func testPortNumber() {
        XCTAssertEqual(["3000", " 3000 ", ":3000", "localhost:3000", "http://localhost:3000/path"].map(portNumber), Array(repeating: 3000, count: 5))
        XCTAssertEqual(["", "0", "65536", "abc", "-5", "3000 4000", "99999999999999999999"].map(portNumber), Array(repeating: nil, count: 7))
    }
}
