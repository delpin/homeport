import XCTest
@testable import HomeportCore

/// Настоящие процессы, но свой каталог: список пользователя проверки не видят.
final class EngineTests: XCTestCase {
    static let home: String = {
        let path = NSTemporaryDirectory() + "homeport-test-\(getpid())"
        setenv("HOMEPORT_HOME", path, 1)
        return path
    }()
    var engine: Engine!
    var folder: String { NSTemporaryDirectory() }

    override func setUpWithError() throws {
        _ = Self.home
        XCTAssertEqual(Paths.home.path, URL(fileURLWithPath: Self.home).path, "проверки не должны трогать настоящий список")
        try? FileManager.default.removeItem(atPath: Self.home)
        engine = try Engine()
        engine.grace = 2
        engine.startTicking()
    }
    override func tearDown() {
        engine.stopAll()
        _ = wait { self.engine.isIdle }
        engine = nil
    }

    private func wait(_ seconds: Double = 12, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() { if Date() > end { return false }; usleep(50_000) }
        return true
    }
    private func add(_ run: String, port: Int? = nil, title: String = "Проба", health: HealthCheck? = nil) throws -> Command {
        let command = Command(title: title, run: run, port: port, health: health)
        let old = engine.snapshot().projects.first
        if let old { return try engine.save(command: command, in: old.id) }
        return try engine.save(project: Project(name: "П", folder: folder, commands: [command])).commands[0]
    }
    private func phase(_ run: Run) -> Phase? { engine.run(run.id)?.phase }
    private func freePort() -> Int { FreePort.random()! }
    private let python = "/usr/bin/env python3 -m http.server --bind 127.0.0.1"

    func testServerComesUpAndStopFreesPort() throws {
        let port = freePort()
        let command = try add("\(python) \(port)", port: port)
        let run = try engine.start(command.id)
        XCTAssertTrue(wait { self.phase(run) == .up })
        XCTAssertEqual(engine.run(run.id)?.port, port)
        let up = engine.events(after: 0).last
        XCTAssertEqual(up?.kind, .up); XCTAssertEqual(up?.port, port); XCTAssertEqual(up?.url, "http://localhost:\(port)")
        XCTAssertThrowsError(try engine.start(command.id))
        try engine.stop(run: run.id)
        XCTAssertTrue(wait { self.phase(run) == .stopped })
        XCTAssertFalse(ProcessTable.answers(port: port))
        XCTAssertEqual(engine.events(after: 0).count, 1, "об остановке по просьбе не уведомляем")
    }

    func testExitCodeSurvivesAnyMoment() throws {
        // Команды завершаются вразнобой, чтобы часть попала в середину опроса: код выхода не должен теряться.
        let commands = (0..<150).map { Command(title: "Проба \($0)", run: "sleep \(1 + Double($0) * 0.0133); exit \($0 % 2)") }
        let saved = try engine.save(project: Project(name: "П", folder: folder, commands: commands)).commands
        let runs = try saved.map { try engine.start($0.id) }
        XCTAssertTrue(wait(30) { runs.allSatisfy { !(self.phase($0)?.isActive ?? true) } })
        let wrong = runs.enumerated().filter { phase($1) != ($0 % 2 == 0 ? .done : .failed) }
        XCTAssertEqual(wrong.count, 0, "потерян код выхода")
    }

    func testStopReachesDetachedServer() throws {
        // Как игровой сервер, уходящий в фон: запустивший процесс вышел, сервер живёт в своей сессии.
        let port = freePort()
        let script = "import subprocess,sys;subprocess.Popen([sys.executable,'-m','http.server','\(port)','--bind','127.0.0.1'],start_new_session=True)"
        let command = try add("python3 -c \"\(script)\"; sleep 1", port: port)
        let run = try engine.start(command.id)
        XCTAssertTrue(wait { self.phase(run) == .up })
        XCTAssertTrue(wait { !ProcessTable.isAlive(run.leader) })
        usleep(1_200_000)
        XCTAssertEqual(phase(run), .up, "сервер держит порт, значит команда работает")
        try engine.stop(run: run.id)
        XCTAssertTrue(wait { self.phase(run) == .stopped })
        XCTAssertFalse(ProcessTable.answers(port: port))
    }

    func testShortLivedPortIsNotAServer() throws {
        // Импорт Godot открывает служебный порт на пару секунд и закрывает его.
        let port = freePort()
        let run = try engine.start(try add("python3 -c \"import socket,time;s=socket.socket();s.bind(('127.0.0.1',\(port)));s.listen();time.sleep(2)\"").id)
        XCTAssertTrue(wait { self.phase(run) == .done })
        XCTAssertEqual(engine.events(after: 0).map(\.kind), [.finished])
    }

    func testStubbornProcessIsKilled() throws {
        let command = try add("trap '' TERM; while true; do sleep 1; done")
        let run = try engine.start(command.id)
        XCTAssertTrue(wait { self.engine.run(run.id)!.members.count >= 2 })
        try engine.stop(run: run.id)
        XCTAssertTrue(wait { self.phase(run) == .stopped })
        XCTAssertFalse(ProcessTable.isAlive(run.leader))
    }

    func testChecksReportResult() throws {
        let good = try engine.start(try add("true", title: "Юнит-тесты").id)
        let bad = try engine.start(try add("exit 3", title: "E2E").id)
        XCTAssertTrue(wait { self.phase(good) == .done && self.phase(bad) == .failed })
        XCTAssertEqual(engine.run(bad.id)?.exitCode, 3)
        XCTAssertEqual(Set(engine.events(after: 0).map(\.kind)), [.passed, .failed])
    }

    func testBusyPortNamesHolderAndExtraInstanceRunsBeside() throws {
        let port = freePort()
        let first = try add("\(python) \(port)", port: port, title: "Первый")
        let run = try engine.start(first.id)
        XCTAssertTrue(wait { self.phase(run) == .up })
        let second = try add("\(python) \(port)", port: port, title: "Второй")
        XCTAssertThrowsError(try engine.start(second.id)) {
            let busy = $0 as? PortBusy
            XCTAssertEqual(busy?.port, port)
            XCTAssertEqual(busy?.holder.owner, "П: Первый")
            XCTAssertTrue(busy?.holder.name.lowercased().contains("python") ?? false)
        }
        let random = try engine.start(first.id, extra: true)
        let own = freePort()
        let chosen = try engine.start(first.id, extra: true, port: own)
        XCTAssertTrue(wait { self.phase(random) == .up && self.phase(chosen) == .up })
        XCTAssertEqual(engine.run(chosen.id)?.port, own)
        XCTAssertEqual(Set([port, own, engine.run(random.id)!.port!]).count, 3)
        try engine.stop(run: random.id)
        XCTAssertTrue(wait { self.engine.run(random.id) == nil })
        XCTAssertEqual(phase(run), .up); XCTAssertEqual(phase(chosen), .up)
    }

    func testForeignServerIsShownAndRecognisedByHealth() throws {
        let port = freePort()
        let foreign = Process()
        foreign.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        foreign.arguments = ["python3", "-m", "http.server", String(port), "--bind", "127.0.0.1"]
        foreign.standardError = FileHandle.nullDevice
        try foreign.run()
        defer { foreign.terminate() }
        let plain = try add("true", port: port, title: "Без проверки")
        let known = try add("true", port: port, title: "С проверкой",
                            health: HealthCheck(url: "http://127.0.0.1:\(port)/", expect: "Directory listing"))
        func state(_ c: Command) -> CommandState { engine.snapshot().projects[0].commands.first { $0.id == c.id }! }
        XCTAssertTrue(wait { state(plain).holder != nil && state(known).main(in: nil)?.external == true })
        XCTAssertEqual(state(plain).holder?.ours, false)
        XCTAssertEqual(state(known).main(in: nil)?.ours, false)
        engine.stopAll()
        usleep(700_000)
        XCTAssertTrue(foreign.isRunning, "чужое stopAll не гасит")
    }

    private func foreignServer(_ port: Int, _ script: String? = nil) throws -> Process {
        let foreign = Process()
        foreign.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        foreign.arguments = ["python3"] + (script.map { ["-c", $0] } ?? ["-m", "http.server", String(port), "--bind", "127.0.0.1"])
        foreign.standardError = FileHandle.nullDevice
        try foreign.run()
        addTeardownBlock { if foreign.isRunning { kill(foreign.processIdentifier, SIGKILL) } }
        XCTAssertTrue(wait { ProcessTable.answers(port: port) })
        return foreign
    }

    func testForeignPortIsFreedOnlyForTheHolderPersonSaw() throws {
        let port = freePort()
        let daemon = Daemon(engine: engine)
        XCTAssertNil(try daemon.handle(Request("port", port: port)).holder, "порт свободен")
        let foreign = try foreignServer(port)
        let holder = try XCTUnwrap(try daemon.handle(Request("port", port: port)).holder)
        XCTAssertEqual(holder.proc?.pid, foreign.processIdentifier)
        XCTAssertFalse(holder.ours)
        XCTAssertThrowsError(try daemon.handle(Request("freePort", port: port)), "без согласия человека не гасим")
        XCTAssertThrowsError(try daemon.handle(Request("freePort", port: port, kill: ProcRef(pid: getpid(), start: 1))), "держатель уже другой")
        XCTAssertTrue(foreign.isRunning)
        XCTAssertNil(try daemon.handle(Request("freePort", port: port, kill: holder.proc)).holder)
        XCTAssertFalse(ProcessTable.answers(port: port))
        XCTAssertThrowsError(try daemon.handle(Request("port", port: 0)))
    }

    func testFreeingPortStopsWholeCommand() throws {
        let port = freePort()
        let run = try engine.start(try add("sleep 300 & \(python) \(port)", port: port).id)
        XCTAssertTrue(wait { self.phase(run) == .up })
        let daemon = Daemon(engine: engine)
        let holder = try XCTUnwrap(try daemon.handle(Request("port", port: port)).holder)
        XCTAssertEqual(holder.runId, run.id)
        XCTAssertNil(try daemon.handle(Request("freePort", port: port, kill: holder.proc)).holder)
        XCTAssertEqual(phase(run), .stopped)
    }

    func testPortTakenAgainIsReported() throws {
        // Сторож поднимает сервер заново: человек должен узнать, что порт снова занят.
        let port = freePort()
        let server = "import http.server;http.server.HTTPServer(('127.0.0.1',\(port)),http.server.SimpleHTTPRequestHandler).serve_forever()"
        let guardian = try foreignServer(port, "import subprocess,sys\nwhile True: subprocess.run([sys.executable,'-c',\"\(server)\"])")
        let daemon = Daemon(engine: engine)
        let first = try XCTUnwrap(try daemon.handle(Request("port", port: port)).holder?.proc)
        let left = try daemon.handle(Request("freePort", port: port, kill: first)).holder
        XCTAssertNotNil(left); XCTAssertNotEqual(left?.proc, first)
        kill(guardian.processIdentifier, SIGKILL)
        if let ref = left?.proc { kill(ref.pid, SIGKILL) }
    }

    func testStopAllSparesAnotherServiceCopy() throws {
        // Процесс с меткой чужого каталога: так выглядит сервер настоящего приложения во время проверок.
        let port = freePort()
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        other.arguments = ["python3", "-m", "http.server", String(port), "--bind", "127.0.0.1"]
        other.environment = ProcessInfo.processInfo.environment.merging([Marker.key: "abc@/другой/каталог"]) { $1 }
        other.standardError = FileHandle.nullDevice
        try other.run()
        defer { other.terminate() }
        XCTAssertTrue(wait { ProcessTable.answers(port: port) })
        usleep(1_200_000)
        XCTAssertEqual(engine.snapshot().leftovers, 0)
        engine.stopAll()
        usleep(500_000)
        XCTAssertTrue(other.isRunning)
    }

    func testNewServiceAdoptsRunningCommand() throws {
        let port = freePort()
        let run = try engine.start(try add("\(python) \(port)", port: port).id)
        XCTAssertTrue(wait { self.phase(run) == .up })
        engine = try Engine() // прежняя служба пропала
        engine.startTicking()
        XCTAssertTrue(wait { self.phase(run) == .up })
        try engine.stop(run: run.id)
        XCTAssertTrue(wait { self.phase(run) == .stopped })
        XCTAssertFalse(ProcessTable.answers(port: port))
    }

    func testValidationAndDelete() throws {
        XCTAssertThrowsError(try add("  "))
        XCTAssertThrowsError(try engine.save(project: Project(name: "x", folder: "/нет/такой")))
        let command = try add("sleep 30")
        let run = try engine.start(command.id)
        XCTAssertThrowsError(try engine.deleteCommand(command.id))
        try engine.stop(run: run.id)
        XCTAssertTrue(wait { self.phase(run) == .stopped })
        XCTAssertTrue(try engine.deleteCommand(command.id), "с последней командой уходит проект")
        XCTAssertTrue(engine.snapshot().projects.isEmpty)
    }

    func testLogIsReadInPieces() throws {
        let run = try engine.start(try add("printf '\\033[32mпривет\\033[0m\\n'").id)
        XCTAssertTrue(wait { self.phase(run) == .done })
        let part = LogFile.read(run.logPath, from: -1)!
        XCTAssertTrue(part.text.hasSuffix("привет\n")); XCTAssertTrue(part.reset)
        XCTAssertEqual(LogFile.read(run.logPath, from: part.next)?.text, "")
    }
}
