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

    func show(_ error: Error) {
        question = Question(title: "Не получилось", text: error.localizedDescription, answers: [])
    }

    // MARK: Запуск и остановка

    func start(_ command: Command, in place: String?, kill: ProcRef? = nil) {
        let before = (selected, logOpen)
        select(command.id)
        send(Request("start", id: command.id, kill: kill, place: place), busy: command.id, failed: { error in
            // Запуска не было, показывать пустой лог незачем.
            if self.selected == command.id { (self.selected, self.logOpen) = before }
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
                title: "Погасить сервер на порту \(run.port ?? 0)?",
                text: "Это «\(command.title)», но запущен он не из приложения: процесс \(run.leader.pid). Тот, кто им пользуется, потеряет соединение.",
                answers: [.init(title: "Погасить", destructive: true) {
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
            answers.append(.init(title: "Погасить и запустить", destructive: true) { self.start(command, in: place, kill: ref) })
        }
        if let project = snapshot.projects.first(where: { $0.commands.contains { $0.id == command.id } }) {
            answers.append(.init(title: "Другой порт…") { self.sheet = .instance(project, command, place: place) })
        }
        question = Question(title: "Порт \(busy.port) занят", text: "Его держит \(holder.summary).", answers: answers)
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
        question = Question(title: "Поставить зависимости при работающих командах?",
                            text: "Здесь работает команд: \(working). Установка заменяет node_modules, и они могут упасть.",
                            answers: [.init(title: "Поставить") { self.git(GitOp(.install), project, place) }])
    }

    func askRemoveWorktree(_ project: ProjectState, _ place: GitPlace) {
        send(Request("usage", id: project.id, place: place.path), failed: { _ in self.askRemove(project, place, usage: []) }) {
            self.askRemove(project, place, usage: $0.usage ?? [])
        }
    }

    private func askRemove(_ project: ProjectState, _ place: GitPlace, usage: [String]) {
        var text = "Папка \(shortPath(place.path)) удалится вместе с node_modules и файлами .env, вернуть их нельзя."
        if let branch = place.branch { text += " Ветка \(branch) и её коммиты останутся." }
        if place.changed > 0 { text += "\n\nНезакоммиченных файлов: \(place.changed). С ними удаление не пройдёт." }
        if !usage.isEmpty { text += "\n\nВ папке сейчас работают: \(usage.prefix(6).joined(separator: ", "))." }
        question = Question(title: "Удалить worktree «\((place.path as NSString).lastPathComponent)»?", text: text,
                            answers: [.init(title: "Удалить", destructive: true) { self.git(GitOp(.removeWorktree), project, place.path) }])
    }

    // MARK: Список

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
                        self.question = Question(title: "Команд не нашёл", text: error.localizedDescription + ".", answers: isFolder ? [
                            .init(title: "Завести вручную…") { self.newCommand(folder: path) },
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
        panel.message = "Папка проекта или package.json"
        panel.prompt = "Выбрать"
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
        question = Question(title: "Удалить «\(command.title)»?",
                            text: "Команда пропадёт из списка, файлы проекта останутся."
                                + (last ? " Она последняя, поэтому вместе с ней уйдёт и проект «\(project.name)»." : ""),
                            answers: [.init(title: "Удалить", destructive: true) { self.send(Request("deleteCommand", id: command.id)) }])
    }

    func askDelete(_ project: ProjectState) {
        question = Question(title: "Удалить проект «\(project.name)»?",
                            text: "Из списка пропадут его команды: \(project.commands.count). Файлы проекта останутся.",
                            answers: [.init(title: "Удалить", destructive: true) { self.send(Request("deleteProject", id: project.id)) }])
    }
}

extension Holder {
    var summary: String {
        var text = name
        if let pid = proc?.pid { text += " (процесс \(pid))" }
        if let owner { return text + ", это «\(owner)»" }
        if let folder, folder != "/" { text += " из папки \(shortPath(folder))" }
        return text + (ours ? "" : ". Он запущен не из приложения")
    }
}
