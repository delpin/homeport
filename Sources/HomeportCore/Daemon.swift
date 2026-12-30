import Darwin
import Foundation

/// Фоновая служба: держит список и процессы. Окно и агенты только спрашивают её.
public final class Daemon {
    private let engine: Engine
    private var lastRequest = Date()
    private let lock = NSLock()

    init(engine: Engine) { self.engine = engine }

    public static func main(detach: Bool) -> Never {
        if detach { relaunchDetached() }
        do {
            try Paths.prepare()
            let lock = open(Paths.lock, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { exit(0) } // служба уже есть
            Darwin.signal(SIGPIPE, SIG_IGN); Darwin.signal(SIGHUP, SIG_IGN); Darwin.signal(SIGINT, SIG_IGN)
            let daemon = Daemon(engine: try Engine())
            let listener = try daemon.listen()
            daemon.engine.isWatched = { [unowned daemon] in daemon.quiet < 10 }
            daemon.engine.startTicking()
            Thread.detachNewThread { daemon.accept(listener) }
            daemon.exitWhenIdle()
        } catch {
            FileHandle.standardError.write(Data("\(Date()) \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func relaunchDetached() -> Never {
        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attr)
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, Paths.daemonLog, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        posix_spawn_file_actions_addchdir_np(&actions, "/")
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        do {
            let program = Bundle.main.executablePath ?? CommandLine.arguments[0]
            _ = try Spawn.run([program, "daemon"], env: ProcessInfo.processInfo.environment, actions: &actions, attr: &attr)
            exit(0)
        } catch { exit(1) }
    }

    private func listen() throws -> Int32 {
        unlink(Paths.socket)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        guard fd >= 0, try Socket.withAddress(Paths.socket, { bind(fd, $0, $1) }) == 0, Darwin.listen(fd, 32) == 0 else {
            throw HomeportError(L(
                "Could not open the socket: \(String(cString: strerror(errno)))",
                "Не открылся сокет: \(String(cString: strerror(errno)))",
                "无法打开套接字：\(String(cString: strerror(errno)))"))
        }
        chmod(Paths.socket, 0o600)
        return fd
    }

    private func accept(_ listener: Int32) {
        while true {
            let fd = Darwin.accept(listener, nil, nil)
            guard fd >= 0 else { usleep(50_000); continue }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            Thread.detachNewThread { self.serve(fd) }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        let reader = LineReader(fd: fd)
        while let line = reader.next() {
            // Соединение окна живёт сутками, поэтому память возвращаем после каждого запроса.
            guard autoreleasepool(invoking: { answer(line, fd) }) else { return }
        }
    }

    private func answer(_ line: Data, _ fd: Int32) -> Bool {
        touch()
        var response = Response()
        var retire = false
        do {
            let request = try JSONDecoder().decode(Request.self, from: line)
            retire = request.method == "retire"
            response = try Language.$request.withValue(request.lang.flatMap(Language.init)) { try handle(request) }
        } catch let busy as PortBusy {
            response.busyPort = busy.port; response.holder = busy.holder
            response.error = L("Port \(busy.port) is busy", "Порт \(busy.port) занят", "端口 \(busy.port) 已被占用")
        } catch { response.error = error.localizedDescription }
        touch()
        guard let data = try? JSONEncoder().encode(response), Socket.writeLine(fd, data) else { return false }
        if retire { exit(0) }
        return true
    }

    private var quiet: TimeInterval { lock.lock(); defer { lock.unlock() }; return Date().timeIntervalSince(lastRequest) }
    private func touch() { lock.lock(); lastRequest = Date(); lock.unlock() }

    /// Без работы служба не висит: следующий запрос поднимет её снова.
    private func exitWhenIdle() -> Never {
        while true {
            sleep(5)
            if quiet > 120 && engine.isIdle { exit(0) }
        }
    }

    func handle(_ r: Request) throws -> Response {
        var out = Response()
        func id() throws -> String {
            guard let id = r.id else { throw HomeportError(L("Nothing to work with was given", "Не указано, с чем работать", "未指定操作对象")) }
            return id
        }
        func port() throws -> Int {
            let port = r.port ?? 0
            try Engine.checkPort(port)
            return port
        }
        switch r.method {
        case "hello", "retire":
            out.build = buildNumber
        case "state":
            if let wait = r.wait { engine.refreshGit(olderThan: wait) }
            out.snapshot = engine.snapshot()
            if let since = r.since { out.events = engine.events(after: since) }
        case "saveProject":
            guard let project = r.project else { throw HomeportError(L("No project given", "Нет проекта", "缺少项目")) }
            out.project = try engine.save(project: project)
        case "deleteProject":
            try engine.deleteProject(try id())
        case "saveCommand":
            guard let command = r.command else { throw HomeportError(L("No command given", "Нет команды", "缺少命令")) }
            out.command = try engine.save(command: command, in: try id())
        case "deleteCommand":
            out.projectRemoved = try engine.deleteCommand(try id())
        case "favorite":
            try engine.setFavorite(try id(), r.on ?? true)
        case "port":
            out.holder = engine.holder(of: try port())
        case "freePort":
            let number = try port()
            // Гасим только того, кого человек видел перед щелчком.
            guard let ref = r.kill, let holder = engine.holder(of: number)?.proc, holder == ref else { throw HomeportError(L(
                "Port \(number) is held by another process now. Check again",
                "Порт \(number) держит уже другой процесс. Проверьте ещё раз",
                "端口 \(number) 现在由另一个进程占用，请重新检查")) }
            try freePort(ref)
            // Сторож вроде nodemon или launchd мог поднять сервер заново. Тогда отвечаем, кто держит порт теперь.
            usleep(700_000)
            out.holder = engine.holder(of: number)
        case "draft":
            out.draft = try PackageFile.draft(for: expandPath(r.path ?? ""))
        case "preview":
            let result = try engine.preview(try id(), place: r.place, port: r.port)
            out.port = result.port; out.line = result.line
        case "start":
            out.run = try start(r, commandId: try id())
        case "stop":
            try stop(r, runId: try id())
        case "stopAll":
            engine.stopAll()
            waitUntil(r.wait ?? 0) { self.engine.isIdle }
        case "dismiss":
            engine.dismiss(run: try id())
        case "git":
            guard let op = r.git else { throw HomeportError(L("No action given", "Не указано действие", "未指定操作")) }
            let run = try engine.perform(op, project: try id(), place: r.place)
            waitUntil(r.wait ?? 0) { !(self.engine.run(run.id)?.phase.isActive ?? false) }
            out.run = engine.run(run.id) ?? run
        case "changes": out.changes = try engine.changes(try id(), place: r.place)
        case "branches": out.branches = try engine.branches(try id())
        case "usage": out.usage = try engine.usage(try id(), place: r.place)
        case "log":
            guard let run = engine.run(try id()) else { throw HomeportError(L("There is no log", "Лога нет", "没有日志")) }
            out.log = LogFile.read(run.logPath, from: r.from ?? -1)
        default:
            throw HomeportError(L("Unknown request \(r.method)", "Неизвестный запрос \(r.method)", "未知请求 \(r.method)"))
        }
        return out
    }

    private func start(_ r: Request, commandId: String) throws -> Run {
        if let ref = r.kill { try freePort(ref) }
        let run = try engine.start(commandId, place: r.place, extra: r.extra ?? false, port: r.port)
        waitUntil(r.wait ?? 0) { self.engine.run(run.id)?.phase != .starting }
        return engine.run(run.id) ?? run
    }

    private func stop(_ r: Request, runId: String) throws {
        if runId.hasPrefix("ext-") {
            let run = engine.snapshot().activeRuns.first { $0.id == runId }
            guard let run else { return }
            guard run.ours || r.kill == run.leader else {
                throw HomeportError(L(
                    "The server was not started from Homeport. Stopping it needs a confirmation in the window",
                    "Сервер запущен не из приложения. Чтобы погасить его, нужно подтверждение в окне",
                    "该服务器不是从 Homeport 启动的，停止它需要在窗口中确认"))
            }
            return try freePort(run.leader)
        }
        try engine.stop(run: runId)
        waitUntil(r.wait ?? 0) { !(self.engine.run(runId)?.phase.isActive ?? false) }
    }

    /// Гасит держателя порта: свою команду целиком, чужой процесс только один.
    private func freePort(_ ref: ProcRef) throws {
        if let run = engine.snapshot().activeRuns.first(where: { !$0.external && $0.members.contains(ref) }) {
            try engine.stop(run: run.id)
            waitUntil(12) { !(self.engine.run(run.id)?.phase.isActive ?? false) }
        } else {
            try engine.kill(holder: ref)
            if !waitUntil(6, { !ProcessTable.isAlive(ref) }) {
                try engine.kill(holder: ref, force: true)
                waitUntil(3) { !ProcessTable.isAlive(ref) }
            }
        }
    }

    @discardableResult
    private func waitUntil(_ seconds: Double, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() >= end { return false }
            usleep(100_000)
        }
        return true
    }
}
