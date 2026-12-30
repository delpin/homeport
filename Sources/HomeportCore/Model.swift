import Foundation

/// Команда проекта: то, что запускает кнопка «Запустить».
public struct Command: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    /// Строка для zsh. `{port}` заменяется портом запуска.
    public var run: String
    /// Папка запуска; nil — папка проекта.
    public var folder: String?
    public var port: Int?
    /// Что открывать по клику; nil — http://localhost:<порт>.
    public var url: String?
    /// Как запускать на другом порту, с `{port}` внутри; nil — приложение выводит само.
    public var portRun: String?
    /// По этому ответу узнаём сервер, который поднял кто-то другой.
    public var health: HealthCheck?
    /// Звёздочка: команда видна в строке меню. nil — тот, кто прислал команду, про звёздочку не знает.
    public var favorite: Bool?

    public init(id: String = newID(), title: String, run: String, folder: String? = nil, port: Int? = nil,
                url: String? = nil, portRun: String? = nil, health: HealthCheck? = nil, favorite: Bool? = nil) {
        self.id = id; self.title = title; self.run = run; self.folder = folder; self.port = port
        self.url = url; self.portRun = portRun; self.health = health; self.favorite = favorite
    }
}

public struct HealthCheck: Codable, Equatable, Sendable {
    public var url: String
    public var expect: String
    public init(url: String, expect: String) { self.url = url; self.expect = expect }
}

public struct Project: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var folder: String
    public var commands: [Command]
    /// Как ставить зависимости; nil — по lock-файлу.
    public var install: String?
    public init(id: String = newID(), name: String, folder: String, commands: [Command] = [], install: String? = nil) {
        self.id = id; self.name = name; self.folder = folder; self.commands = commands; self.install = install
    }
}

public enum Phase: String, Codable, Sendable {
    /// Процесс живёт, порта пока нет. Для команд без порта это обычная работа.
    case starting
    /// Порт слушается.
    case up
    case stopping
    /// Погашена из приложения или агентом.
    case stopped
    /// Завершилась сама с кодом 0.
    case done
    /// Завершилась сама с ошибкой.
    case failed

    public var isActive: Bool { self == .starting || self == .up || self == .stopping }
}

/// Процесс, опознанный так, чтобы не спутать его с новым под тем же номером.
public struct ProcRef: Codable, Hashable, Sendable {
    public var pid: Int32
    /// Время старта в микросекундах.
    public var start: Int64
    public init(pid: Int32, start: Int64) { self.pid = pid; self.start = start }
}

/// Кто держит порт.
public struct Holder: Codable, Equatable, Sendable {
    /// nil — процесс другого пользователя, система не говорит, какой именно.
    public var proc: ProcRef?
    public var name: String
    public var folder: String?
    public var commandLine: String?
    /// Запущен этим приложением, даже если успел отвязаться от запустившей команды.
    public var ours: Bool
    /// «Проект: команда», если известно.
    public var owner: String?
    /// Запуск, которому принадлежит процесс.
    public var runId: String?
}

/// Один запуск команды.
public struct Run: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var commandId: String
    /// Worktree, в котором запущено; nil — папка проекта.
    public var place: String?
    /// Название действия с git. У обычных запусков nil.
    public var operation: String?
    /// Дополнительный экземпляр, а не основной запуск.
    public var extra: Bool
    public var phase: Phase
    /// Порт, который просили.
    public var wantedPort: Int?
    /// Порт, который слушается на самом деле.
    public var port: Int?
    /// Порты, которые уже открыты, пока ждём нужный.
    public var otherPorts: [Int] = []
    public var line: String
    public var logPath: String
    public var leader: ProcRef
    public var members: [ProcRef] = []
    public var startedAt: Date
    public var finishedAt: Date?
    public var exitCode: Int32?
    public var wasUp = false
    /// Сервер поднят не этой командой, узнали его по ответу проверки.
    public var external = false
    /// Для external: запущен ли он всё-таки нами.
    public var ours = true
    /// Для external: какая команда его подняла, если известно.
    public var owner: String?
}

public struct Event: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case up, passed, finished, failed, died }
    public var id: Int64
    public var kind: Kind
    public var runId: String
    public var commandId: String
    public var project: String
    public var command: String
    public var port: Int?
    public var url: String?
    public var exitCode: Int32?
}

public struct CommandState: Codable, Equatable, Identifiable, Sendable {
    public var command: Command
    /// Основной запуск первым, за ним дополнительные экземпляры.
    public var runs: [Run]
    /// Кто сейчас держит порт команды, в том числе она сама.
    public var holder: Holder?
    public var id: String { command.id }
    public func main(in place: String?) -> Run? { runs.first { !$0.extra && $0.place == place } }
    public func extras(in place: String?) -> [Run] { runs.filter { $0.extra && $0.place == place } }
    /// Кто мешает запустить команду в этой папке.
    public func blocker(in place: String?) -> Holder? { main(in: place)?.phase.isActive == true ? nil : holder }
    public init(command: Command, runs: [Run], holder: Holder?) {
        self.command = command; self.runs = runs; self.holder = holder
    }
}

public struct ProjectState: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var folder: String
    public var folderExists: Bool
    public var commands: [CommandState]
    public var install: String?
    public var git: GitState?
    /// Последнее действие с git в каждой папке.
    public var operations: [Run] = []
    public func activeCount(in place: String?) -> Int {
        commands.reduce(0) { $0 + $1.runs.filter { $0.phase.isActive && $0.place == place }.count }
    }
    public var plain: Project { Project(id: id, name: name, folder: folder, commands: commands.map(\.command), install: install) }
}

/// Пускает ли macOS к папкам проектов.
public enum Access: String, Codable, Sendable { case granted, asking, denied }

public struct Snapshot: Codable, Equatable, Sendable {
    public var projects: [ProjectState]
    public var lastEvent: Int64
    /// Процессы, пережившие свои команды: их тоже надо предложить погасить при выходе.
    public var leftovers: Int
    public var access: Access
    public init(projects: [ProjectState] = [], lastEvent: Int64 = 0, leftovers: Int = 0, access: Access = .granted) {
        self.projects = projects; self.lastEvent = lastEvent; self.leftovers = leftovers; self.access = access
    }
    public var activeRuns: [Run] { projects.flatMap { $0.commands.flatMap { $0.runs.filter { $0.phase.isActive } } + $0.operations.filter { $0.phase.isActive } } }
}

public func newID() -> String {
    String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
}

extension Command {
    public func address(port actual: Int?) -> String? {
        guard let actual else { return url }
        guard let url else { return "http://localhost:\(actual)" }
        // У другого экземпляра тот же адрес, но свой порт.
        if let port, port != actual { return replacePort(port, with: actual, in: url) }
        return url
    }

    /// Проверка ли это: от неё ждут «прошло» или «упало». Название может быть на любом из трёх языков.
    public var isCheck: Bool {
        let text = (title + " " + run).lowercased()
        return ["test", "тест", "e2e", "cypress", "lint", "check", "провер", "测试", "检查"].contains { text.contains($0) }
    }
}

/// Меняет число, только если оно стоит отдельно: 3000 внутри 13000 не трогает.
public func replacePort(_ old: Int, with new: Int, in text: String) -> String {
    text.replacingOccurrences(of: "(?<![0-9.])\(old)(?![0-9])", with: String(new), options: .regularExpression)
}
