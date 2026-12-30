import AppKit
import HomeportCore
import SwiftUI

enum Sheet: Identifiable {
    case importing(ImportDraft, into: ProjectState?)
    case command(CommandForm)
    case instance(ProjectState, Command, place: String?)
    case project(ProjectState)
    case commit(ProjectState, GitPlace, String?)
    case branch(ProjectState)
    case worktree(ProjectState)
    var id: String {
        switch self {
        case .importing(let draft, _): "import-\(draft.folder)"
        case .command(let form): "command-\(form.command.id)"
        case .instance(_, let command, _): "instance-\(command.id)"
        case .commit(let project, let place, _): "commit-\(project.id)-\(place.path)"
        case .branch(let project): "branch-\(project.id)"
        case .worktree(let project): "worktree-\(project.id)"
        case .project(let project): "project-\(project.id)"
        }
    }
}

/// Правка или создание команды.
struct CommandForm {
    var command: Command
    /// nil — новый проект.
    var projectId: String?
    var projectName = ""
    var folder = ""
    var isNew: Bool
}

/// Вопрос перед тем, что трудно отменить.
struct Question: Identifiable {
    struct Answer { var title: String; var destructive = false; var action: () -> Void }
    let id = UUID()
    var title: String
    var text: String
    var answers: [Answer]
}

/// У копии со своим каталогом и настройки свои.
private let prefs = ProcessInfo.processInfo.environment["HOMEPORT_HOME"] == nil ? UserDefaults.standard : UserDefaults(suiteName: "io.github.delpin.homeport.test")!

@MainActor
final class AppModel: ObservableObject {
    @Published var snapshot = Snapshot()
    @Published var loaded = false
    @Published var connectionError: String?
    @Published var projectId: String? { didSet { prefs.set(projectId, forKey: "project"); if projectId != oldValue { chosenPlace = nil } } }
    @Published private var chosenPlace: String?
    @Published var collapsed = Set(prefs.stringArray(forKey: "collapsed") ?? []) {
        didSet { prefs.set(Array(collapsed), forKey: "collapsed") }
    }
    /// Свёрнутые проекты в панели строки меню.
    @Published var trayCollapsed = Set(prefs.stringArray(forKey: "trayCollapsed") ?? []) {
        didSet { prefs.set(Array(trayCollapsed), forKey: "trayCollapsed") }
    }
    /// Запуск или команда, чей лог открыт.
    @Published var selected: String?
    @Published var logOpen = false
    @Published var sheet: Sheet?
    /// Диалоги показывает окно, по одному.
    var question: Question? { didSet { if let question { onQuestion?(question) } } }
    var onQuestion: ((Question) -> Void)?
    @Published var dropping = false
    @Published var pending: Set<String> = []
    @Published var notificationsOff = false
    @Published var update: Update?
    var onUpdate: ((Release) -> Void)?
    /// true — перезапуск попросил человек, false — программа обновилась и хочет перезапуститься сама.
    var onRestart: ((Bool) -> Void)?

    private let actions = DispatchQueue(label: "homeport.actions", attributes: .concurrent)
    var onEvent: ((Event) -> Void)?

    init() { projectId = prefs.string(forKey: "project") }

    var project: ProjectState? { snapshot.projects.first { $0.id == projectId } ?? snapshot.projects.first }

    /// Открытый worktree; nil — папка проекта. Удалённый сам сменяется папкой проекта.
    var place: String? { chosenPlace.flatMap { project?.git?.place($0) == nil ? nil : $0 } }

    func show(_ project: ProjectState, _ place: String?) {
        projectId = project.id
        chosenPlace = place
    }

    /// Эту версию ещё не показывали.
    func isNews(_ release: Release) -> Bool {
        defer { prefs.set(release.version, forKey: "announcedUpdate") }
        return prefs.string(forKey: "announcedUpdate") != release.version
    }

    // MARK: Связь со службой

    func startPolling() {
        Thread.detachNewThread { [weak self] in
            let client = Client()
            var last: Int64?
            while true {
                let result = autoreleasepool { Result { try client.call(Request("state", since: last ?? .max)) } }
                let first = last == nil
                if case .success(let answer) = result { last = answer.snapshot?.lastEvent ?? last }
                let seen = first
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(result, first: seen) } }
                usleep(600_000)
            }
        }
    }

    private func receive(_ result: Result<Response, Error>, first: Bool) {
        switch result {
        case .success(let answer):
            connectionError = nil
            if let new = answer.snapshot, new != snapshot { snapshot = new }
            loaded = true
            if !first { answer.events?.forEach { onEvent?($0) } }
        case .failure(let error):
            connectionError = error.localizedDescription
        }
    }

    /// Выполняет запрос в фоне. У каждого своё соединение: ожидание остановки не держит остальных.
    func send(_ request: Request, busy: String? = nil, failed: ((Error) -> Void)? = nil, done: ((Response) -> Void)? = nil) {
        if let busy { pending.insert(busy) }
        actions.async {
            let client = Client()
            let result = Result { try client.call(request) }
            let fresh = try? client.call(Request("state")).snapshot
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let fresh { self.snapshot = fresh }
                    if let busy { self.pending.remove(busy) }
                    switch result {
                    case .success(let answer): done?(answer)
                    case .failure(let error): if let failed { failed(error) } else { self.show(error) }
                    }
                }
            }
        }
    }

    /// То же для тех, кто ждёт ответ на месте.
    func ask(_ request: Request) async throws -> Response {
        try await withCheckedThrowingContinuation { answer in
            actions.async { answer.resume(with: Result { try Client().call(request) }) }
        }
    }

    func show(_ error: Error) {
        question = Question(title: L("Something went wrong", "Не получилось", "操作失败"), text: error.localizedDescription, answers: [])
    }

    // MARK: Запуск и остановка

    func launch(_ state: CommandState, in place: String?, showLog: Bool = true) {
        // Держатель уже известен: спрашиваем сразу, служба всё равно откажет.
        if let holder = state.blocker(in: place), let port = state.command.port {
            askAboutPort(state.command, place, PortBusy(port: port, holder: holder))
        } else { start(state.command, in: place, showLog: showLog) }
    }

    func start(_ command: Command, in place: String?, kill: ProcRef? = nil, showLog: Bool = true) {
        let before = (selected, logOpen)
        if showLog { select(command.id) }
        send(Request("start", id: command.id, kill: kill, place: place), busy: command.id, failed: { error in
            // Запуска не было, показывать пустой лог незачем.
            if showLog, self.selected == command.id { (self.selected, self.logOpen) = before }
            if let busy = error as? PortBusy { self.askAboutPort(command, place, busy) } else { self.show(error) }
        })
    }

    func startInstance(_ command: Command, in place: String?, port: Int, failed: @escaping (Error) -> Void) {
        send(Request("start", id: command.id, port: port, extra: true, place: place), busy: "new-\(command.id)", failed: failed) { answer in
            self.sheet = nil
            if let run = answer.run { self.select(run.id) }
        }
    }

    func stop(_ run: Run, _ command: Command) {
        if run.external && !run.ours {
            question = Question(
                title: L("Stop the server on port \(run.port ?? 0)?", "Погасить сервер на порту \(run.port ?? 0)?", "停止端口 \(run.port ?? 0) 上的服务器？"),
                text: L(
                    "This is “\(command.title)”, but it was not started from Homeport: process \(run.leader.pid). Whoever is using it will lose the connection.",
                    "Это «\(command.title)», но запущен он не из приложения: процесс \(run.leader.pid). Тот, кто им пользуется, потеряет соединение.",
                    "这是“\(command.title)”，但不是从 Homeport 启动的：进程 \(run.leader.pid)。正在使用它的程序将断开连接。"),
                answers: [.init(title: L("Stop", "Погасить", "停止"), destructive: true) {
                    self.send(Request("stop", id: run.id, kill: run.leader), busy: run.id)
                }])
            return
        }
        send(Request("stop", id: run.id), busy: run.id)
    }

    /// Порт занят. Чужой процесс гасим только после подтверждения.
    func askAboutPort(_ command: Command, _ place: String?, _ busy: PortBusy) {
        let holder = busy.holder
        var answers: [Question.Answer] = []
        if let ref = holder.proc {
            answers.append(.init(title: L("Stop It and Start", "Погасить и запустить", "停止并启动"), destructive: true) { self.start(command, in: place, kill: ref) })
        }
        if let project = snapshot.projects.first(where: { $0.commands.contains { $0.id == command.id } }) {
            show(project, place) // спросить могли из строки меню, а вопрос появится в окне
            answers.append(.init(title: L("Another Port…", "Другой порт…", "其他端口…")) { self.sheet = .instance(project, command, place: place) })
        }
        question = Question(title: L(
            "Port \(busy.port) is busy",
            "Порт \(busy.port) занят",
            "端口 \(busy.port) 已被占用"), text: L("It is held by \(holder.summary).", "Его держит \(holder.summary).", "占用者：\(holder.summary)。"), answers: answers)
    }

    func open(_ command: Command, _ run: Run) {
        if let text = command.address(port: run.port), let url = URL(string: text) { NSWorkspace.shared.open(url) }
    }

    func select(_ id: String) {
        selected = id
        logOpen = true
    }

    // MARK: Git

    /// Действие идёт с открытым логом: вывод git и хуков виден сразу.
    func git(_ op: GitOp, _ project: ProjectState, _ place: String?, failed: ((Error) -> Void)? = nil) {
        send(Request("git", id: project.id, place: place, git: op), busy: "git-\(project.id)", failed: failed) { answer in
            self.sheet = nil
            if let run = answer.run { self.select(run.id) }
        }
    }

    func askInstall(_ project: ProjectState, _ place: String?) {
        let working = project.activeCount(in: place)
        guard working > 0 else { return git(GitOp(.install), project, place) }
        question = Question(title: L("Install dependencies while commands are running?", "Поставить зависимости при работающих командах?", "有命令正在运行，仍要安装依赖吗？"),
                            text: L(
                                "Commands running here: \(working). Installing replaces node_modules, and they may crash.",
                                "Здесь работает команд: \(working). Установка заменяет node_modules, и они могут упасть.",
                                "此处正在运行的命令：\(working) 个。安装会替换 node_modules，可能导致它们崩溃。"),
                            answers: [.init(title: L("Install", "Поставить", "安装")) { self.git(GitOp(.install), project, place) }])
    }

    func askRemoveWorktree(_ project: ProjectState, _ place: GitPlace) {
        send(Request("usage", id: project.id, place: place.path), failed: { _ in self.askRemove(project, place, usage: []) }) {
            self.askRemove(project, place, usage: $0.usage ?? [])
        }
    }

    private func askRemove(_ project: ProjectState, _ place: GitPlace, usage: [String]) {
        let name = (place.path as NSString).lastPathComponent
        var text = L(
            "Folder \(shortPath(place.path)) will be deleted together with node_modules and .env files. They cannot be recovered.",
            "Папка \(shortPath(place.path)) удалится вместе с node_modules и файлами .env, вернуть их нельзя.",
            "文件夹 \(shortPath(place.path)) 将连同 node_modules 和 .env 文件一起删除，无法恢复。")
        if let branch = place.branch { text += L(" Branch \(branch) and its commits will stay.", " Ветка \(branch) и её коммиты останутся.", "分支 \(branch) 及其提交会保留。") }
        if place.changed > 0 { text += L(
            "\n\nUncommitted files: \(place.changed). The worktree cannot be removed while they are there.",
            "\n\nНезакоммиченных файлов: \(place.changed). С ними удаление не пройдёт.",
            "\n\n未提交的文件：\(place.changed) 个。有这些文件时无法删除。") }
        if !usage.isEmpty {
            let names = usage.prefix(6).joined(separator: ", ")
            text += L("\n\nRunning in this folder now: \(names).", "\n\nВ папке сейчас работают: \(names).", "\n\n此文件夹中正在运行：\(names)。")
        }
        question = Question(title: L("Remove the worktree “\(name)”?", "Удалить worktree «\(name)»?", "删除 worktree“\(name)”？"), text: text,
                            answers: [.init(title: L("Delete", "Удалить", "删除"), destructive: true) { self.git(GitOp(.removeWorktree), project, place.path) }])
    }

    // MARK: Список

    func setFavorite(_ command: Command, _ on: Bool) { send(Request("favorite", id: command.id, on: on)) }

    func add(paths: [String]) {
        guard let path = paths.first else { return }
        actions.async {
            let result = Result { try Client().call(Request("draft", path: path)).draft }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case .success(let draft?):
                        self.sheet = .importing(draft, into: self.snapshot.projects.first { $0.folder == draft.folder })
                    case .success(nil): break
                    case .failure(let error):
                        var isDir: ObjCBool = false
                        let isFolder = FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
                        self.question = Question(title: L(
                            "No commands found",
                            "Команд не нашёл",
                            "没有找到命令"), text: error.localizedDescription + L(".", ".", "。"), answers: isFolder ? [
                            .init(title: L("Add Manually…", "Завести вручную…", "手动添加…")) { self.newCommand(folder: path) },
                        ] : [])
                    }
                }
            }
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.message = L("Project folder or package.json", "Папка проекта или package.json", "项目文件夹或 package.json")
        panel.prompt = L("Choose", "Выбрать", "选择")
        panel.begin { answer in
            if answer == .OK, let url = panel.url { self.add(paths: [url.path]) }
        }
    }

    /// Без папки команда идёт в открытый проект, с папкой — в проект этой папки или в новый.
    func newCommand(folder: String? = nil) {
        let target = folder.map { path in snapshot.projects.first { $0.folder == path } } ?? project
        sheet = .command(CommandForm(command: Command(title: "", run: ""), projectId: target?.id,
                                     projectName: folder.map { ($0 as NSString).lastPathComponent } ?? "",
                                     folder: folder ?? target?.folder ?? "", isNew: true))
    }

    func askDelete(_ command: Command, in project: ProjectState) {
        let last = project.commands.count == 1
        question = Question(title: L("Delete “\(command.title)”?", "Удалить «\(command.title)»?", "删除“\(command.title)”？"),
                            text: L(
                                "The command will disappear from the list, the project files will stay.",
                                "Команда пропадёт из списка, файлы проекта останутся.",
                                "命令会从列表中移除，项目文件会保留。")
                                + (last ? L(
                                    " It is the last one, so the project “\(project.name)” will go with it.",
                                    " Она последняя, поэтому вместе с ней уйдёт и проект «\(project.name)».",
                                    "这是最后一个命令，因此项目“\(project.name)”也会一并移除。") : ""),
                            answers: [.init(title: L("Delete", "Удалить", "删除"), destructive: true) { self.send(Request("deleteCommand", id: command.id)) }])
    }

    func askDelete(_ project: ProjectState) {
        question = Question(title: L("Delete the project “\(project.name)”?", "Удалить проект «\(project.name)»?", "删除项目“\(project.name)”？"),
                            text: L(
                                "Its commands will disappear from the list: \(project.commands.count). The project files will stay.",
                                "Из списка пропадут его команды: \(project.commands.count). Файлы проекта останутся.",
                                "它的命令会从列表中移除：\(project.commands.count) 个。项目文件会保留。"),
                            answers: [.init(title: L("Delete", "Удалить", "删除"), destructive: true) { self.send(Request("deleteProject", id: project.id)) }])
    }
}

extension Holder {
    var summary: String {
        var text = name
        if let pid = proc?.pid { text += L(" (process \(pid))", " (процесс \(pid))", "（进程 \(pid)）") }
        if let owner { return text + L(", this is “\(owner)”", ", это «\(owner)»", "，即“\(owner)”") }
        if let folder, folder != "/" { text += L(" from \(shortPath(folder))", " из папки \(shortPath(folder))", "，位于 \(shortPath(folder))") }
        return text + (ours ? "" : L(". It was not started from Homeport", ". Он запущен не из приложения", "。它不是从 Homeport 启动的"))
    }
}
