import Darwin
import Foundation

/// Ошибка запуска: порт держит кто-то другой.
public struct PortBusy: Error, Equatable {
    public var port: Int
    public var holder: Holder
    public init(port: Int, holder: Holder) { self.port = port; self.holder = holder }
}

/// Список проектов и живые процессы. Все вызовы идут через одну очередь.
public final class Engine {
    private let queue = DispatchQueue(label: "homeport.engine")
    private var projects: [Project] = []
    private var runs: [Run] = []
    private var events: [Event] = []
    /// Когда послали SIGTERM: через grace добиваем SIGKILL.
    private var stopSince: [String: Date] = [:]
    private var children: Set<Int32> = []
    private var portWaitSince: [String: Date] = [:]
    private var markers: [ProcRef: String] = [:]
    private var healthy: [String: ProcRef] = [:]
    private var checking: Set<String> = []
    private var checkedAt: [String: Date] = [:]
    private var external: [String: Run] = [:]
    private var holders: [String: Holder] = [:]
    private var leftovers: [ProcRef] = []
    private let git = GitWatcher()
    /// Смотрит ли кто-нибудь: без зрителей git не дёргаем.
    public var isWatched: () -> Bool = { false }
    private var timer: DispatchSourceTimer?
    private var savedRuns = Data()
    public var grace: TimeInterval = 6

    public init() throws {
        try Paths.prepare()
        if let data = FileManager.default.contents(atPath: Paths.projects.path) {
            do { projects = try JSONDecoder().decode([Project].self, from: data) } catch {
                // Испорченный список не затираем, а откладываем рядом.
                let backup = Paths.projects.deletingLastPathComponent()
                    .appendingPathComponent("projects-damaged-\(Int(Date().timeIntervalSince1970)).json")
                try FileManager.default.moveItem(at: Paths.projects, to: backup)
            }
        }
        if let data = FileManager.default.contents(atPath: Paths.runs.path),
           let saved = try? JSONDecoder().decode([Run].self, from: data) {
            let table = ProcessTable.all()
            runs = saved.filter { run in
                guard self.find(run.commandId) != nil || run.operation != nil else { return false }
                return !run.phase.isActive || run.members.contains { table[$0.pid]?.ref == $0 }
                    || table[run.leader.pid]?.ref == run.leader
            }
        }
    }

    public func startTicking() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 0.5)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
        Thread.detachNewThread { [weak self] in
            while true {
                usleep(1_000_000)
                guard let self else { return }
                autoreleasepool {
                    guard self.isWatched() else { return }
                    for folder in self.queue.sync(execute: { self.projects.map(\.folder) }) where self.git.isDue(folder) { self.git.refresh(folder) }
                }
            }
        }
    }

    /// Свежие данные git для тех, кто спрашивает один раз.
    public func refreshGit(olderThan age: TimeInterval) {
        let folders = queue.sync { projects.map(\.folder) }.filter { git.age($0) > age }
        DispatchQueue.concurrentPerform(iterations: folders.count) { git.refresh(folders[$0]) }
    }

    // MARK: Доступ к папкам

    private var access = Access.granted
    private var probing: Set<String> = []

    /// macOS закрывает рабочий стол, документы и загрузки, пока человек не разрешит. Вопрос подвешивает того, кто
    /// открывает файл, поэтому пробуем в отдельном потоке и показываем в окне, чего ждём.
    private func probeAccess() {
        let home = NSHomeDirectory()
        let roots = ["Desktop", "Documents", "Downloads"].map { home + "/" + $0 }
        var guarded: Set<String> = []
        for project in projects {
            let folders: [String] = [project.folder] + project.commands.compactMap(\.folder)
            for path in folders {
                if let root = roots.first(where: { path == $0 || path.hasPrefix($0 + "/") }) { guarded.insert(root) }
            }
        }
        for folder in guarded where !probing.contains(folder) {
            probing.insert(folder)
            var answered = false // меняется только в очереди
            queue.asyncAfter(deadline: .now() + 1) { if !answered { self.access = .asking } }
            Thread.detachNewThread {
                let fd = open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
                let denied = fd < 0 && (errno == EPERM || errno == EACCES)
                if fd >= 0 { close(fd) }
                self.queue.async {
                    answered = true
                    self.access = denied ? .denied : .granted
                    // Разрешение могут выдать или отобрать позже.
                    self.queue.asyncAfter(deadline: .now() + 10) { self.probing.remove(folder) }
                }
            }
        }
    }

    // MARK: Чтение

    public func snapshot() -> Snapshot {
        queue.sync {
            Snapshot(projects: projects.map { project in
                var state = ProjectState(id: project.id, name: project.name, folder: project.folder,
                                         folderExists: FileManager.default.fileExists(atPath: project.folder),
                                         commands: project.commands.map(state), install: project.install)
                state.git = git.state(project.folder)
                state.operations = runs.filter { $0.operation != nil && $0.commandId == Self.gitId(project.id) }
                return state
            }, lastEvent: events.last?.id ?? 0, leftovers: leftovers.count, access: access)
        }
    }

    private func state(_ command: Command) -> CommandState {
        var own = runs.filter { $0.commandId == command.id }
        if let external = external[command.id] {
            own.removeAll { !$0.extra && $0.place == external.place }
            own.insert(external, at: 0)
        }
        own.sort { ($0.extra ? 1 : 0, $0.startedAt) < ($1.extra ? 1 : 0, $1.startedAt) }
        return CommandState(command: command, runs: own, holder: holders[command.id])
    }

    public func events(after id: Int64) -> [Event] { queue.sync { events.filter { $0.id > id } } }
    public func run(_ id: String) -> Run? { queue.sync { runs.first { $0.id == id } } }
    public var isIdle: Bool { queue.sync { !runs.contains { $0.phase.isActive } } }

    // MARK: Список

    public func save(project: Project) throws -> Project {
        try queue.sync {
            var project = project
            project.name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
            project.folder = expandPath(project.folder)
            guard !project.name.isEmpty else { throw HomeportError(L("Give the project a name", "Дайте проекту название", "请为项目命名")) }
            try Self.checkFolder(project.folder)
            project.commands = try project.commands.map { try Self.clean($0, projectFolder: project.folder) }
            if let index = projects.firstIndex(where: { $0.id == project.id }) {
                for c in project.commands.indices { keepStar(&project.commands[c]) }
                let kept = Set(project.commands.map(\.id))
                for command in projects[index].commands where !kept.contains(command.id) { try forget(command) }
                projects[index] = project
            } else {
                projects.append(project)
            }
            try saveProjects()
            return project
        }
    }

    public func deleteProject(_ id: String) throws {
        try queue.sync {
            guard let index = projects.firstIndex(where: { $0.id == id }) else { throw HomeportError(L("No such project", "Такого проекта нет", "没有这个项目")) }
            for command in projects[index].commands { try checkStopped(command) }
            for command in projects[index].commands { try forget(command) }
            if runs.contains(where: { $0.commandId == Self.gitId(id) && $0.phase.isActive }) { throw HomeportError(L(
                "Wait for the git action to finish",
                "Дождитесь окончания действия с git",
                "请等待 git 操作完成")) }
            drop { $0.commandId == Self.gitId(id) }
            projects.remove(at: index)
            try saveProjects()
        }
    }

    public func save(command: Command, in projectId: String) throws -> Command {
        try queue.sync {
            guard let p = projects.firstIndex(where: { $0.id == projectId }) else { throw HomeportError(L("No such project", "Такого проекта нет", "没有这个项目")) }
            var command = try Self.clean(command, projectFolder: projects[p].folder)
            keepStar(&command)
            if let c = projects[p].commands.firstIndex(where: { $0.id == command.id }) {
                projects[p].commands[c] = command
            } else {
                projects[p].commands.append(command)
            }
            healthy[command.id] = nil
            try saveProjects()
            return command
        }
    }

    public func setFavorite(_ id: String, _ on: Bool) throws {
        try queue.sync {
            guard let (p, c) = find(id) else { throw HomeportError(L("No such command", "Такой команды нет", "没有这个命令")) }
            projects[p].commands[c].favorite = on
            try saveProjects()
        }
    }

    /// Сессии агентов живут долго и после обновления присылают команды без звёздочки. Терять её из-за этого нельзя.
    private func keepStar(_ command: inout Command) {
        guard command.favorite == nil, let (p, c) = find(command.id) else { return }
        command.favorite = projects[p].commands[c].favorite
    }

    /// Возвращает true, если вместе с последней командой ушёл и проект.
    @discardableResult
    public func deleteCommand(_ id: String) throws -> Bool {
        try queue.sync {
            guard let (p, c) = find(id) else { throw HomeportError(L("No such command", "Такой команды нет", "没有这个命令")) }
            try forget(projects[p].commands[c])
            projects[p].commands.remove(at: c)
            let empty = projects[p].commands.isEmpty
            if empty { projects.remove(at: p) }
            try saveProjects()
            return empty
        }
    }

    private static func checkFolder(_ path: String) throws {
        var isDir: ObjCBool = false
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            throw HomeportError(L("Folder “\(shortPath(path))” does not exist", "Папки «\(shortPath(path))» нет", "文件夹“\(shortPath(path))”不存在"))
        }
    }

    private static func clean(_ command: Command, projectFolder: String) throws -> Command {
        func text(_ value: String?) -> String? {
            let value = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        var command = command
        guard let title = text(command.title) else { throw HomeportError(L("Give the command a name", "Дайте команде название", "请为命令命名")) }
        guard let run = text(command.run) else { throw HomeportError(L("Enter what to run", "Напишите, что запускать", "请填写要运行的命令")) }
        command.title = title; command.run = run
        command.folder = text(command.folder).map(expandPath)
        if command.folder == projectFolder { command.folder = nil }
        if let folder = command.folder { try checkFolder(folder) }
        command.url = text(command.url); command.portRun = text(command.portRun)
        if let port = command.port { try checkPort(port) }
        if command.port == nil, run.contains("{port}") { throw HomeportError(L(
            "The command contains {port}: set a port",
            "В команде есть {port}: укажите порт",
            "命令中包含 {port}：请填写端口")) }
        if let portRun = command.portRun, !portRun.contains("{port}") {
            throw HomeportError(L("The command for another port must contain {port}", "В команде для другого порта должно быть {port}", "用于其他端口的命令必须包含 {port}"))
        }
        if let url = command.url, URL(string: url)?.scheme == nil { throw HomeportError(L(
            "The address must start with http://",
            "Адрес должен начинаться с http://",
            "地址必须以 http:// 开头")) }
        if let health = command.health, URL(string: health.url)?.host == nil { command.health = nil }
        return command
    }

    static func checkPort(_ port: Int) throws {
        guard (1...65535).contains(port) else { throw HomeportError(L(
            "The port must be a number from 1 to 65535",
            "Порт должен быть числом от 1 до 65535",
            "端口必须是 1 到 65535 之间的数字")) }
    }

    private func find(_ commandId: String) -> (Int, Int)? {
        for (p, project) in projects.enumerated() {
            if let c = project.commands.firstIndex(where: { $0.id == commandId }) { return (p, c) }
        }
        return nil
    }

    private func checkStopped(_ command: Command) throws {
        if runs.contains(where: { $0.commandId == command.id && $0.phase.isActive }) {
            throw HomeportError(L("“\(command.title)” is running. Stop it first", "«\(command.title)» работает. Сначала остановите её", "“\(command.title)”正在运行，请先停止"))
        }
    }

    private func forget(_ command: Command) throws {
        try checkStopped(command)
        drop { $0.commandId == command.id }
        external[command.id] = nil; holders[command.id] = nil; healthy[command.id] = nil
    }

    private func saveProjects() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(projects).write(to: Paths.projects, options: .atomic)
    }

    private func saveRuns() {
        guard let data = try? JSONEncoder().encode(runs), data != savedRuns else { return }
        savedRuns = data
        try? data.write(to: Paths.runs, options: .atomic)
    }

    // MARK: Запуск

    /// Папка команды: в проекте или в его worktree.
    private func folder(_ p: Int, _ command: Command, place: String?) throws -> String {
        let folder = command.folder ?? projects[p].folder
        guard let place else { return folder }
        guard let state = git.state(projects[p].folder), state.worktrees.contains(where: { $0.path == place }) else {
            throw HomeportError(L("The project has no such worktree", "Такого worktree у проекта нет", "项目中没有这个 worktree"))
        }
        return try Git.mapped(folder, from: state.here.path, to: place)
    }

    /// Как будет выглядеть запуск на другом порту. nil в port — подобрать случайный.
    public func preview(_ commandId: String, place: String? = nil, port: Int?) throws -> (port: Int, line: PortLine) {
        let (command, folder, chosen) = try queue.sync {
            guard let (p, c) = find(commandId) else { throw HomeportError(L("No such command", "Такой команды нет", "没有这个命令")) }
            let command = projects[p].commands[c]
            return (command, try self.folder(p, command, place: place), try port ?? randomPort())
        }
        // Вне очереди: чтение package.json может ждать, пока человек ответит на вопрос macOS о доступе.
        return (chosen, command.line(port: chosen, folder: folder))
    }

    private func randomPort() throws -> Int {
        let busy = Set(projects.flatMap { $0.commands.compactMap(\.port) } + runs.compactMap(\.wantedPort))
        guard let port = FreePort.random(avoiding: busy) else { throw HomeportError(L("Could not find a free port", "Не нашёл свободного порта", "找不到空闲端口")) }
        return port
    }

    public func start(_ commandId: String, place: String? = nil, extra: Bool = false, port asked: Int? = nil) throws -> Run {
        if let asked { try Self.checkPort(asked) }
        let instance = extra ? try preview(commandId, place: place, port: asked) : nil
        return try queue.sync {
            guard let (p, c) = find(commandId) else { throw HomeportError(L("No such command", "Такой команды нет", "没有这个命令")) }
            let command = projects[p].commands[c]
            let folder = try folder(p, command, place: place)
            func isMain(_ run: Run) -> Bool { run.commandId == command.id && !run.extra && run.place == place }
            if !extra, runs.contains(where: { isMain($0) && $0.phase.isActive }) {
                throw HomeportError(L("“\(command.title)” is already running", "«\(command.title)» уже работает", "“\(command.title)”已在运行"))
            }
            try Self.checkFolder(folder)

            let port = instance?.port ?? command.port
            if let port, let holder = holder(of: port, table: ProcessTable.all()) { throw PortBusy(port: port, holder: holder) }
            let line = instance?.line.line ?? command.mainLine
            var run = try launch(line, shown: line, folder: folder, env: [:], port: port, passPort: extra)
            run.commandId = command.id; run.extra = extra; run.place = place
            if !extra {
                drop { isMain($0) }
                external[command.id] = nil
            }
            runs.append(run)
            saveRuns()
            return run
        }
    }

    private func launch(_ line: String, shown: String, folder: String, env: [String: String], port: Int?, passPort: Bool) throws -> Run {
        let id = newID()
        let log = Paths.logs.appendingPathComponent(id + ".log").path
        try Data("\(shortPath(folder)) $ \(shown)\n\n".utf8).write(to: URL(fileURLWithPath: log))
        chmod(log, 0o600)
        let all = Paths.childEnvironment(marker: id, port: passPort ? port : nil).merging(env) { $1 }
        let pid = try Spawn.shell(line, folder: folder, env: all, log: log)
        children.insert(pid)
        let ref = ProcessTable.one(pid)?.ref ?? ProcRef(pid: pid, start: 0)
        return Run(id: id, commandId: "", extra: false, phase: .starting, wantedPort: port, line: shown, logPath: log,
                   leader: ref, members: [ref], startedAt: Date())
    }

    /// Забывает завершившиеся запуски вместе с логами.
    private func drop(_ match: (Run) -> Bool) {
        for run in runs where match(run) { try? FileManager.default.removeItem(atPath: run.logPath) }
        runs.removeAll(where: match)
    }

    // MARK: Git

    static func gitId(_ project: String) -> String { "git:" + project }

    private func repository(_ projectId: String) throws -> (Project, GitState) {
        guard let project = queue.sync(execute: { projects.first { $0.id == projectId } }) else { throw HomeportError(L(
            "No such project",
            "Такого проекта нет",
            "没有这个项目")) }
        guard let state = git.refresh(project.folder) else { throw HomeportError(L("The project is not in git", "Проект не в git", "项目不在 git 仓库中")) }
        return (project, state)
    }

    private func place(_ path: String?, _ state: GitState) throws -> GitPlace {
        guard let place = state.place(path) else { throw HomeportError(L("The project has no such worktree", "Такого worktree у проекта нет", "项目中没有这个 worktree")) }
        return place
    }

    public func changes(_ projectId: String, place path: String?) throws -> [GitChange] {
        try Git.changes(in: place(path, try repository(projectId).1).path)
    }

    public func branches(_ projectId: String) throws -> [GitBranch] { try Git.branches(in: repository(projectId).1.here.path) }

    /// Кто ещё работает в папке: сессии Claude, терминалы, чужие серверы.
    public func usage(_ projectId: String, place path: String?) throws -> [String] {
        let (_, state) = try repository(projectId)
        let here = Git.real(try place(path, state).path)
        let others = ([state.here] + state.worktrees).map { Git.real($0.path) }.filter { $0 != here && $0.hasPrefix(here + "/") }
        func inside(_ folder: String, _ root: String) -> Bool { folder == root || folder.hasPrefix(root + "/") }
        var names: [String: Int] = [:]
        for proc in ProcessTable.all().values where proc.uid == getuid() && !proc.isZombie && proc.ref.pid != getpid() {
            guard let folder = ProcessTable.folder(proc.ref.pid), inside(folder, here), !others.contains(where: { inside(folder, $0) }) else { continue }
            names[proc.name, default: 0] += 1
        }
        return names.sorted { $0.key < $1.key }.map { $0.value > 1 ? "\($0.key) ×\($0.value)" : $0.key }
    }

    public func perform(_ op: GitOp, project projectId: String, place path: String?) throws -> Run {
        let (project, state): (Project, GitState)
        if op.kind == .install, path == nil {
            // Зависимости можно ставить и без git.
            guard let found = queue.sync(execute: { projects.first { $0.id == projectId } }) else { throw HomeportError(L(
                "No such project",
                "Такого проекта нет",
                "没有这个项目")) }
            project = found
            let bare = GitPlace(path: found.folder, head: "", isMain: true)
            state = git.state(found.folder) ?? GitState(here: bare, worktrees: [], mainRoot: found.folder)
        } else { (project, state) = try repository(projectId) }
        let place = try place(path, state)
        if op.kind == .switch, path != nil { throw HomeportError(L(
            "Branches are switched only in the main folder: a worktree has its own",
            "Ветку меняем только в основной папке: у worktree она своя",
            "只能在主文件夹中切换分支：worktree 有自己的分支")) }
        let folder = try path.map { try Git.mapped(project.folder, from: state.here.path, to: $0) } ?? project.folder
        let plan = try Git.plan(op, state: state, place: place, projectFolder: folder, install: project.install)

        return try queue.sync {
            let id = Self.gitId(projectId)
            if let busy = runs.first(where: { $0.commandId == id && $0.phase.isActive && ($0.place == path || op.kind == .addWorktree || op.kind == .removeWorktree) }) {
                throw HomeportError(L("Wait: “\(busy.operation ?? "")” is still in progress",
                                      "Подождите: ещё идёт «\(busy.operation ?? "")»",
                                      "请稍候：“\(busy.operation ?? "")”仍在进行"))
            }
            if op.kind == .removeWorktree, runs.contains(where: { $0.place == path && $0.phase.isActive }) {
                throw HomeportError(L(
                    "Commands are running in this worktree. Stop them first",
                    "В этом worktree работают команды. Сначала остановите их",
                    "此 worktree 中有命令正在运行，请先停止"))
            }
            let env = plan.env.merging(["GIT_TERMINAL_PROMPT": "0", "GIT_EDITOR": "true"]) { mine, _ in mine }
            var run = try launch(plan.line, shown: plan.shown, folder: plan.folder, env: env, port: nil, passPort: false)
            run.commandId = id; run.place = path; run.operation = plan.title
            drop { $0.commandId == id && $0.place == path }
            runs.append(run)
            saveRuns()
            return run
        }
    }

    /// После действия с git обновляем картину и забываем запуски из удалённых папок.
    private func operationFinished(_ run: Run) {
        guard let project = projects.first(where: { Self.gitId($0.id) == run.commandId }) else { return }
        DispatchQueue.global().async {
            self.git.refresh(project.folder)
            self.queue.async {
                self.drop { old in !old.phase.isActive && old.id != run.id && old.place.map { !FileManager.default.fileExists(atPath: $0) } ?? false }
            }
        }
    }

    /// Гасит запуск вместе со всеми потомками. Окончания ждёт тик.
    public func stop(run id: String) throws {
        try queue.sync {
            guard let index = runs.firstIndex(where: { $0.id == id }) else { throw HomeportError(L("No such run", "Такого запуска нет", "没有这次运行")) }
            guard runs[index].phase.isActive else { return }
            beginStop(index, table: ProcessTable.all())
            saveRuns()
        }
    }

    private func beginStop(_ index: Int, table: [Int32: Proc]) {
        guard runs[index].phase != .stopping else { return }
        refreshMembers(index, table: table)
        runs[index].phase = .stopping
        stopSince[runs[index].id] = Date()
        signal(runs[index].members, SIGTERM)
    }

    /// Гасит то, что держит порт. Номер процесса сверяется со временем старта, чтобы не задеть чужой.
    public func kill(holder ref: ProcRef, force: Bool = false) throws {
        try queue.sync {
            guard let proc = ProcessTable.one(ref.pid), proc.ref == ref, !proc.isZombie else { return }
            guard proc.uid == getuid() else { throw HomeportError(L(
                "“\(proc.name)” was started by another user and cannot be stopped",
                "«\(proc.name)» запущен другим пользователем, погасить его нельзя",
                "“\(proc.name)”由其他用户启动，无法停止")) }
            signal([ref], force ? SIGKILL : SIGTERM)
        }
    }

    public func holder(of port: Int) -> Holder? { queue.sync { holder(of: port, table: ProcessTable.all()) } }

    public func stopAll() {
        queue.sync {
            let table = ProcessTable.all()
            for index in runs.indices where runs[index].phase.isActive { beginStop(index, table: table) }
            signal(leftovers, SIGTERM)
            saveRuns()
        }
    }

    /// Убирает из списка завершившийся экземпляр.
    public func dismiss(run id: String) {
        queue.sync {
            drop { $0.id == id && !$0.phase.isActive }
            saveRuns()
        }
    }

    private func signal(_ refs: [ProcRef], _ number: Int32) {
        for ref in refs where ref.pid > 1 && ProcessTable.isAlive(ref) { Darwin.kill(ref.pid, number) }
    }

    // MARK: Наблюдение

    private func marker(of proc: Proc) -> String? {
        if let known = markers[proc.ref] { return known.isEmpty ? nil : known }
        let found = ProcessTable.marker(proc.ref.pid)
        let age = Date().timeIntervalSince1970 - Double(proc.ref.start) / 1_000_000
        // Молодой процесс ещё может сделать exec и открыть окружение, отказ запоминаем позже.
        if found != nil || age > 15 { markers[proc.ref] = found ?? "" }
        return found
    }

    private func refreshMembers(_ index: Int, table: [Int32: Proc]) {
        let run = runs[index]
        var inside = Set(run.members.filter { ref in table[ref.pid].map { $0.ref == ref && !$0.isZombie } ?? false }.map(\.pid))
        let leaderAlive = table[run.leader.pid]?.ref == run.leader
        for proc in table.values where proc.uid == getuid() && !proc.isZombie {
            if (leaderAlive && proc.group == run.leader.pid) || marker(of: proc) == run.id { inside.insert(proc.ref.pid) }
        }
        var children: [Int32: [Int32]] = [:]
        for proc in table.values where !proc.isZombie { children[proc.parent, default: []].append(proc.ref.pid) }
        var stack = Array(inside)
        while let pid = stack.popLast() {
            for child in children[pid] ?? [] where inside.insert(child).inserted { stack.append(child) }
        }
        inside.remove(getpid())
        runs[index].members = inside.compactMap { table[$0]?.ref }.sorted { $0.pid < $1.pid }
    }

    private func holder(of port: Int, table: [Int32: Proc]) -> Holder? {
        // Порт бывает общим у родителя и потомков. Берём старшего, как и в watchPorts: без него потомки не вернутся.
        for proc in table.values.sorted(by: { $0.ref.pid < $1.ref.pid }) where proc.uid == getuid() && !proc.isZombie {
            if ProcessTable.listening(proc.ref.pid).contains(port) { return describe(proc) }
        }
        guard ProcessTable.answers(port: port) else { return nil }
        return Holder(proc: nil, name: L("another user’s process", "процесс другого пользователя", "其他用户的进程"), ours: false)
    }

    private func describe(_ proc: Proc) -> Holder {
        let run = runs.first { $0.phase.isActive && $0.members.contains(proc.ref) }
        let marked = marker(of: proc)
        let source = run ?? runs.first { $0.id == marked }
        var owner: String?
        if let source, let (p, c) = find(source.commandId) {
            owner = "\(projects[p].name): \(projects[p].commands[c].title)"
            if let place = source.place { owner! += ", worktree \((place as NSString).lastPathComponent)" }
        }
        return Holder(proc: proc.ref, name: proc.name, folder: ProcessTable.folder(proc.ref.pid),
                      commandLine: String(ProcessTable.arguments(proc.ref.pid).args.joined(separator: " ").prefix(400)),
                      ours: run != nil || marked != nil, owner: owner, runId: run?.id)
    }

    private func tick() {
        // Сначала снимок, потом коды выхода: кто в снимке уже завершился, у того код точно есть. В обратном порядке он терялся.
        let table = ProcessTable.all()
        reap()
        guard !table.isEmpty else { return } // система не ответила: это не повод считать всё погасшим
        markers = markers.filter { table[$0.key.pid]?.ref == $0.key }

        // Порты всех своих процессов одним проходом: они нужны и запускам, и строке «порт занят».
        var ports: [Int32: Set<Int>] = [:]
        for proc in table.values where proc.uid == getuid() && !proc.isZombie {
            let open = ProcessTable.listening(proc.ref.pid)
            if !open.isEmpty { ports[proc.ref.pid] = open }
        }

        for index in runs.indices where runs[index].phase.isActive {
            refreshMembers(index, table: table)
            advance(index, table: table, ports: ports)
        }
        drop { $0.extra && $0.phase == .stopped }

        let active = Set(runs.filter { $0.phase.isActive }.flatMap(\.members))
        leftovers = ports.keys.compactMap { table[$0] }.filter { !active.contains($0.ref) && marker(of: $0) != nil }.map(\.ref)
        watchPorts(table: table, ports: ports)
        trimLogs()
        probeAccess()
        saveRuns()
    }

    private func reap() {
        for pid in children {
            var status: Int32 = 0
            guard waitpid(pid, &status, WNOHANG) == pid else { continue }
            children.remove(pid)
            let signal = status & 0x7f
            let code = signal == 0 ? (status >> 8) & 0xff : 128 + signal
            if let index = runs.firstIndex(where: { $0.leader.pid == pid && $0.phase.isActive }) { runs[index].exitCode = code }
        }
    }

    private func advance(_ index: Int, table: [Int32: Proc], ports: [Int32: Set<Int>]) {
        let run = runs[index]
        let open = run.members.reduce(into: Set<Int>()) { $0.formUnion(ports[$1.pid] ?? []) }
        let leaderAlive = table[run.leader.pid].map { ($0.ref == run.leader || run.leader.start == 0) && !$0.isZombie } ?? false

        if run.phase == .stopping {
            if run.members.isEmpty && !leaderAlive { return finish(index, .stopped) }
            if let since = stopSince[run.id], Date().timeIntervalSince(since) > grace { signal(run.members, SIGKILL) }
            else { signalNewcomers(index) }
            return
        }

        if let port = pickPort(run, open: open, ports: ports, table: table, leaderAlive: leaderAlive) {
            runs[index].port = port
            runs[index].otherPorts = []
            if run.phase != .up {
                runs[index].phase = .up
                runs[index].wasUp = true
                emit(.up, runs[index])
            }
            // Сервер мог отвязаться от запустившей команды и жить дальше, пока держит порт.
            return
        }
        runs[index].otherPorts = open.sorted()

        if !leaderAlive {
            let code = runs[index].exitCode
            finish(index, code == 0 ? .done : code == nil ? .stopped : .failed)
        } else if run.phase == .up {
            // Порт закрылся, а процесс жив: сервер перезапускается сам.
            runs[index].phase = .starting
            runs[index].port = nil
        }
    }

    /// Пока команда гаснет, она успевает породить новые процессы: им тоже нужен сигнал.
    private func signalNewcomers(_ index: Int) {
        guard let since = stopSince[runs[index].id] else { return }
        let border = Int64(since.timeIntervalSince1970 * 1_000_000)
        signal(runs[index].members.filter { $0.start > border }, SIGTERM)
    }

    private func pickPort(_ run: Run, open: Set<Int>, ports: [Int32: Set<Int>], table: [Int32: Proc], leaderAlive: Bool) -> Int? {
        if let port = run.port, open.contains(port) { return port }
        if let wanted = run.wantedPort {
            if open.contains(wanted) { portWaitSince[run.id] = nil; return wanted }
            // Порт контейнера держит сам Docker, а не команда docker.
            if leaderAlive, run.line.contains("docker"),
               ports.contains(where: { $0.value.contains(wanted) && table[$0.key]?.name.hasPrefix("com.docke") == true }) {
                return wanted
            }
            guard !open.isEmpty else { portWaitSince[run.id] = nil; return nil }
            // Сервер мог уйти на соседний порт. Верим не сразу: вспомогательные порты открываются раньше главного.
            let since = portWaitSince[run.id] ?? Date()
            portWaitSince[run.id] = since
            guard Date().timeIntervalSince(since) > 45 else { return nil }
        }
        guard run.wantedPort != nil || leaderAlive else { return nil }
        // Игра или e2e поднимают сервер соседней команды. Это её порт, а не их.
        var open = open
        if run.wantedPort == nil, let (p, _) = find(run.commandId) {
            open.subtract(projects[p].commands.filter { $0.id != run.commandId }.compactMap(\.port))
        }
        if let named = announced(run, among: open) { return named }
        guard run.wantedPort == nil, !open.isEmpty else { return open.min() }
        // Порт никто не обещал и в выводе не назвал. Сборки и установки открывают порты на секунды, ждём, пока устоится.
        let since = portWaitSince[run.id] ?? Date()
        portWaitSince[run.id] = since
        return Date().timeIntervalSince(since) > 8 ? open.min() : nil
    }

    /// Порт, который сервер сам назвал в выводе.
    private func announced(_ run: Run, among open: Set<Int>) -> Int? {
        guard !open.isEmpty, let text = LogFile.read(run.logPath, from: -1)?.text else { return nil }
        let regex = try? NSRegularExpression(pattern: "(?:localhost|127\\.0\\.0\\.1|\\[::1\\]|0\\.0\\.0\\.0):([0-9]{2,5})")
        let range = NSRange(text.startIndex..., in: text)
        for match in regex?.matches(in: text, range: range) ?? [] {
            if let r = Range(match.range(at: 1), in: text), let port = Int(text[r]), open.contains(port) { return port }
        }
        return nil
    }

    private func finish(_ index: Int, _ phase: Phase) {
        let run = runs[index]
        runs[index].phase = phase
        runs[index].finishedAt = Date()
        runs[index].members = []
        runs[index].otherPorts = []
        runs[index].port = nil
        stopSince[run.id] = nil; portWaitSince[run.id] = nil
        if let title = run.operation {
            operationFinished(runs[index])
            // О быстром успехе молчим: он виден в окне сразу.
            let long = Date().timeIntervalSince(run.startedAt) > 10
            if phase == .failed || phase == .done && long { emitOperation(title, runs[index], failed: phase == .failed) }
            return
        }
        guard phase != .stopped else { return }
        let command = find(run.commandId).map { projects[$0.0].commands[$0.1] }
        if run.wasUp && (run.wantedPort != nil || phase == .failed) { emit(.died, runs[index]) }
        else if phase == .failed { emit(.failed, runs[index]) }
        else { emit(command?.isCheck == true ? .passed : .finished, runs[index]) }
    }

    private func emitOperation(_ title: String, _ run: Run, failed: Bool) {
        guard let project = projects.first(where: { Self.gitId($0.id) == run.commandId }) else { return }
        append(Event(id: 0, kind: failed ? .failed : .finished, runId: run.id, commandId: run.commandId, project: project.name,
                     command: title, exitCode: run.exitCode))
    }

    private func append(_ event: Event) {
        var event = event
        event.id = max((events.last?.id ?? 0) + 1, Int64(Date().timeIntervalSince1970 * 1000))
        events.append(event)
        if events.count > 200 { events.removeFirst(100) }
    }

    private func emit(_ kind: Event.Kind, _ run: Run) {
        guard let (p, c) = find(run.commandId) else { return }
        let command = projects[p].commands[c]
        let place = run.place.flatMap { git.state(projects[p].folder)?.place($0)?.title }.map { " (\($0))" } ?? ""
        append(Event(id: 0, kind: kind, runId: run.id, commandId: command.id, project: projects[p].name + place,
                     command: command.title, port: run.port, url: command.address(port: run.port), exitCode: run.exitCode))
    }

    // MARK: Чужие процессы на наших портах

    private func watchPorts(table: [Int32: Proc], ports: [Int32: Set<Int>]) {
        var byPort: [Int: Int32] = [:]
        for (pid, open) in ports { for port in open { byPort[port] = min(byPort[port] ?? pid, pid) } }
        var newHolders: [String: Holder] = [:]
        var newExternal: [String: Run] = [:]
        for project in projects {
            for command in project.commands {
                guard let port = command.port, let pid = byPort[port], let proc = table[pid] else { healthy[command.id] = nil; continue }
                let holder = describe(proc)
                newHolders[command.id] = holder
                let mine = runs.contains { $0.id == holder.runId && $0.commandId == command.id }
                guard !mine, let health = command.health else { continue }
                check(command.id, health, proc.ref)
                guard healthy[command.id] == proc.ref else { continue }
                let place = git.state(project.folder)?.worktrees.first { tree in
                    holder.folder.map { $0 == tree.path || $0.hasPrefix(tree.path + "/") } ?? false
                }?.path
                let began = Date(timeIntervalSince1970: Double(proc.ref.start) / 1_000_000)
                newExternal[command.id] = Run(id: "ext-\(command.id)", commandId: command.id, place: place, extra: false, phase: .up,
                                              wantedPort: port, port: port, line: command.mainLine, logPath: "", leader: proc.ref,
                                              members: [proc.ref], startedAt: began, wasUp: true, external: true,
                                              ours: holder.ours, owner: holder.owner)
            }
        }
        holders = newHolders
        external = newExternal
    }

    /// Узнаём сервер по ответу: одного порта мало, на нём может сидеть кто угодно.
    private func check(_ id: String, _ health: HealthCheck, _ ref: ProcRef) {
        guard healthy[id] != ref, !checking.contains(id), let url = URL(string: health.url),
              Date().timeIntervalSince(checkedAt[id] ?? .distantPast) > 2 else { return }
        checking.insert(id)
        checkedAt[id] = Date()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        request.setValue("close", forHTTPHeaderField: "Connection")
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            let text = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            self?.queue.async {
                self?.checking.remove(id)
                if text.contains(health.expect) && !health.expect.isEmpty { self?.healthy[id] = ref }
            }
        }.resume()
    }

    private var lastTrim = Date.distantPast
    private func trimLogs() {
        guard Date().timeIntervalSince(lastTrim) > 30 else { return }
        lastTrim = Date()
        for run in runs where run.phase.isActive { LogFile.trim(run.logPath, over: 20_000_000) }
    }
}

public enum LogFile {
    public struct Part: Codable, Equatable, Sendable {
        public var text: String
        public var next: Int
        /// Файл начат заново: прежний текст надо выбросить.
        public var reset: Bool
    }

    /// Читает с места `from`; -1 — только хвост.
    public static func read(_ path: String, from: Int, limit: Int = 256_000) -> Part? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        guard let size = (try? file.seekToEnd()).map(Int.init) else { return nil }
        var start = from, reset = false
        if from < 0 || from > size { start = max(0, size - limit); reset = true }
        try? file.seek(toOffset: UInt64(start))
        var data = (try? file.read(upToCount: limit)) ?? Data()
        // Не режем букву посередине: хвост дочитаем в следующий раз.
        for cut in 0..<4 where data.count > cut {
            if String(data: data.dropLast(cut), encoding: .utf8) != nil { data = Data(data.dropLast(cut)); break }
        }
        return Part(text: stripColors(String(decoding: data, as: UTF8.self)), next: start + data.count, reset: reset)
    }

    static func stripColors(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}(\\[[0-9;?]*[ -/]*[@-~]|\\][^\u{07}]*\u{07}|[()][A-Z0-9])", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// Процесс пишет в конец файла, поэтому обрезка до нуля ему не мешает.
    static func trim(_ path: String, over limit: Int) {
        var info = stat()
        guard stat(path, &info) == 0, info.st_size > limit else { return }
        truncate(path, 0)
        if let file = FileHandle(forWritingAtPath: path) {
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: Data((L("The log was restarted: the previous one was over \(limit / 1_000_000) MB",
                                               "Лог начат заново: прежний был больше \(limit / 1_000_000) МБ",
                                               "日志已重新开始：之前的日志超过 \(limit / 1_000_000) MB") + "\n").utf8))
        }
    }
}
