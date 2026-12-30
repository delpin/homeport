import Foundation

/// MCP-сервер на stdin/stdout. Список и процессы держит служба, поэтому окно может быть закрыто.
public final class MCPServer {
    private let client = Client()
    private let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    public static func main() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let server = MCPServer()
        let reader = LineReader(fd: 0)
        while let line = reader.next() {
            guard let reply = server.answer(line) else { continue }
            FileHandle.standardOutput.write(reply + Data([10]))
        }
        exit(0)
    }

    func answer(_ line: Data) -> Data? {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            return line.allSatisfy({ $0 == 32 || $0 == 13 }) ? nil : encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        guard let id = message["id"], let method = message["method"] as? String else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        var reply: [String: Any] = ["jsonrpc": "2.0", "id": id]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            reply["result"] = [
                "protocolVersion": versions.contains(asked) ? asked : versions[0],
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "homeport", "title": "Homeport", "version": String(buildNumber)],
                "instructions": """
                Локальные проекты пользователя: dev-серверы, игры, тесты. Тот же список и те же процессы видны в окне «Homeport». \
                Перед запуском dev-сервера посмотри list_commands: он может уже работать. Запускай и гаси серверы здесь, а не \
                фоновым процессом в терминале, тогда пользователь видит их и может погасить. Гаси только то, что запустил сам \
                или о чём попросил пользователь.
                """,
            ] as [String: Any]
        case "ping": reply["result"] = [String: Any]()
        case "tools/list": reply["result"] = ["tools": Self.tools]
        case "tools/call":
            let name = params["name"] as? String ?? ""
            guard Self.tools.contains(where: { $0["name"] as? String == name }) else {
                reply["error"] = ["code": -32602, "message": "Нет инструмента \(name)"]
                break
            }
            do {
                let value = try call(name, params["arguments"] as? [String: Any] ?? [:])
                let text = value as? String ?? String(decoding: encode(value, pretty: true), as: UTF8.self)
                reply["result"] = ["content": [["type": "text", "text": text]], "isError": false] as [String: Any]
            } catch {
                reply["result"] = ["content": [["type": "text", "text": explain(error)]], "isError": true] as [String: Any]
            }
        default: reply["error"] = ["code": -32601, "message": "Method not found"]
        }
        return encode(reply)
    }

    private func encode(_ value: Any, pretty: Bool = false) -> Data {
        let options: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.withoutEscapingSlashes]
        return (try? JSONSerialization.data(withJSONObject: value, options: options)) ?? Data("{}".utf8)
    }

    private func explain(_ error: Error) -> String {
        guard let busy = error as? PortBusy else { return error.localizedDescription }
        let h = busy.holder
        var text = "Порт \(busy.port) занят: \(h.name)"
        if let pid = h.proc?.pid { text += ", pid \(pid)" }
        if let folder = h.folder { text += ", папка \(folder)" }
        if let owner = h.owner { return text + ". Это команда «\(owner)», её можно остановить через stop_command, если она не нужна пользователю." }
        return text + ". Процесс запущен не из приложения, поэтому сам он не гасится. Запусти с new_instance: true на другом порту "
            + "или попроси пользователя освободить порт в окне «Homeport»."
    }

    // MARK: Инструменты

    private static func tool(_ name: String, _ text: String, _ properties: [String: Any], required: [String] = [],
                             readOnly: Bool = false, destructive: Bool = false) -> [String: Any] {
        ["name": name, "description": text,
         "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false] as [String: Any],
         "annotations": ["readOnlyHint": readOnly, "destructiveHint": destructive, "openWorldHint": false]]
    }
    private static func str(_ text: String) -> [String: Any] { ["type": "string", "description": text] }
    private static func int(_ text: String) -> [String: Any] { ["type": "integer", "minimum": 1, "maximum": 65535, "description": text] }

    static let tools: [[String: Any]] = {
        let fields: [String: Any] = [
            "title": str("Короткое русское название, например «Запустить, стенд staging»"),
            "command": str("Строка для zsh, например `npm start`. {port} заменяется портом запуска"),
            "folder": str("Папка запуска, если отличается от папки проекта"),
            "port": int("Порт, который откроет сервер. Для тестов и сборок не нужен"),
            "url": str("Что открывать по клику, если не http://localhost:<порт>"),
            "command_for_other_port": str("Как запускать ещё один экземпляр на другом порту, с {port} внутри. Нужна, если порт не меняется через --port"),
        ]
        var add = fields
        add["project"] = str("Название или id проекта. Если такого нет, проект создаётся, тогда нужна project_folder")
        add["project_folder"] = str("Папка нового проекта")
        var update = fields
        update["id"] = str("id команды из list_commands")
        update["port"] = ["type": ["integer", "null"], "description": "Новый порт; null убирает порт"] as [String: Any]
        return [
            tool("list_commands", "Актуальный список проектов и команд: статус, порт, ветка и worktree, экземпляры, кто занимает порт. Поля команды описывают запуск в папке проекта, запуски в worktree лежат в in_worktrees.",
                 ["project": str("Показать только этот проект: название или id")], readOnly: true),
            tool("add_command", "Добавить команду в список. Сразу не запускает.", add, required: ["project", "title", "command"]),
            tool("update_command", "Изменить команду. Передавай только то, что меняется. Пустая строка очищает поле. Уже работающий запуск не меняется.",
                 update, required: ["id"]),
            tool("delete_command", "Удалить остановленную команду из списка. Файлы проекта не трогает. Вместе с последней командой уходит и проект.",
                 ["id": str("id команды")], required: ["id"], destructive: true),
            tool("start_command", "Запустить команду и дождаться порта. Работаешь в worktree — передай worktree, иначе запустится код из папки проекта. Для тестов и сборок возвращается сразу после старта, итог смотри в list_commands и read_log.",
                 ["id": str("id команды"),
                  "worktree": str("Папка, имя папки или ветка worktree из list_commands. Без него — папка проекта"),
                  "new_instance": ["type": "boolean", "description": "Запустить ещё один экземпляр на другом порту, не трогая основной"] as [String: Any],
                  "port": int("Порт нового экземпляра. Без него берётся случайный свободный. Только вместе с new_instance"),
                  "wait_seconds": ["type": "integer", "minimum": 0, "maximum": 300, "description": "Сколько ждать порт, по умолчанию 60"] as [String: Any]],
                 required: ["id"]),
            tool("stop_command", "Погасить команду вместе с дочерними процессами и дождаться, пока освободится порт.",
                 ["id": str("id команды: гасит запуск в папке проекта. Или id из полей instances и in_worktrees: гасит только его")],
                 required: ["id"], destructive: true),
            tool("read_log", "Последние строки вывода команды.",
                 ["id": str("id команды или запуска из instances и in_worktrees"),
                  "lines": ["type": "integer", "minimum": 1, "maximum": 2000, "description": "Сколько строк, по умолчанию 100"] as [String: Any]],
                 required: ["id"], readOnly: true),
        ]
    }()

    private func state() throws -> Snapshot { try client.call(Request("state")).snapshot ?? Snapshot() }

    private func call(_ name: String, _ args: [String: Any]) throws -> Any {
        func text(_ key: String) -> String? { args[key] as? String }
        func need(_ key: String) throws -> String {
            guard let value = text(key), !value.isEmpty else { throw HomeportError("Нужен параметр \(key)") }
            return value
        }
        switch name {
        case "list_commands":
            // Агент спрашивает один раз, поэтому git проверяем заново.
            var projects = try client.call(Request("state", wait: 5)).snapshot?.projects ?? []
            if let filter = text("project"), !filter.isEmpty {
                projects = projects.filter { $0.id == filter || same($0.name, filter) }
                if projects.isEmpty { throw HomeportError("Проекта «\(filter)» нет") }
            }
            return ["projects": projects.map(describe)]

        case "add_command":
            let wanted = try need("project")
            let known = try state().projects.first { $0.id == wanted || same($0.name, wanted) }
            let command = Command(title: try need("title"), run: try need("command"), folder: text("folder"), port: args["port"] as? Int,
                                  url: text("url"), portRun: text("command_for_other_port"))
            if let known {
                let saved = try client.call(Request("saveCommand", id: known.id, command: command)).command ?? command
                return ["added": try find(saved.id)]
            }
            guard let folder = text("project_folder") ?? text("folder") else {
                throw HomeportError("Проекта «\(wanted)» нет. Чтобы создать его, передай project_folder")
            }
            try client.call(Request("saveProject", project: Project(name: wanted, folder: folder, commands: [command])))
            return ["added": try find(command.id)]

        case "update_command":
            let id = try need("id")
            guard let project = try state().projects.first(where: { $0.commands.contains { $0.id == id } }),
                  var command = project.commands.first(where: { $0.id == id })?.command else { throw HomeportError("Команды \(id) нет") }
            if let value = text("title") { command.title = value }
            if let value = text("command") { command.run = value }
            if let value = text("folder") { command.folder = value }
            if let value = text("url") { command.url = value }
            if let value = text("command_for_other_port") { command.portRun = value }
            if args["port"] is NSNull { command.port = nil } else if let value = args["port"] as? Int { command.port = value }
            try client.call(Request("saveCommand", id: project.id, command: command))
            return ["updated": try find(id)]

        case "delete_command":
            let id = try need("id")
            let removed = try client.call(Request("deleteCommand", id: id)).projectRemoved ?? false
            return removed ? "Удалено. Команд в проекте не осталось, проект тоже убран из списка." : "Удалено."

        case "start_command":
            let id = try need("id")
            let extra = args["new_instance"] as? Bool ?? false
            if args["port"] != nil && !extra { throw HomeportError("port работает только вместе с new_instance: true") }
            guard let project = try client.call(Request("state", wait: 60)).snapshot?.projects.first(where: { $0.commands.contains { $0.id == id } }),
                  let command = project.commands.first(where: { $0.id == id })?.command else {
                throw HomeportError("Команды \(id) нет")
            }
            let place = try text("worktree").flatMap { try worktree($0, of: project) }
            let wait = args["wait_seconds"] as? Double ?? (command.port != nil || extra ? 60 : 2)
            guard let run = try client.call(Request("start", id: id, port: args["port"] as? Int, extra: extra, wait: wait, place: place)).run else {
                throw HomeportError("Служба не вернула запуск")
            }
            var out = describe(run, command)
            if run.phase == .failed || run.phase == .done && command.port != nil {
                out["log"] = tail(run.id, lines: 40)
            } else if run.phase == .starting && run.wantedPort != nil {
                out["note"] = "Порт пока не открыт, процесс работает. Проверь позже через list_commands или read_log."
            }
            return out

        case "stop_command":
            let id = try need("id")
            guard let run = try pick(id, in: try state()) else { return "Уже остановлено." }
            guard run.phase.isActive else { return "Уже остановлено." }
            try client.call(Request("stop", id: run.id, wait: 20))
            // Погашенный экземпляр сразу уходит из списка, поэтому его отсутствие — это успех.
            let left = try state().projects.flatMap(\.commands).flatMap(\.runs).first { $0.id == run.id }
            if left?.phase.isActive == true {
                throw HomeportError("Ещё гаснет: процесс не ответил за 20 секунд. Проверь list_commands")
            }
            return "Остановлено." + (run.port.map { " Порт \($0) свободен." } ?? "")

        case "read_log":
            let id = try need("id")
            guard let run = try pick(id, in: try state()) else { return "Команда ещё не запускалась." }
            if run.external { return "Сервер поднят не этой командой, его вывода здесь нет." }
            return tail(run.id, lines: args["lines"] as? Int ?? 100)

        default: throw HomeportError("Нет инструмента \(name)")
        }
    }

    /// nil — это сама папка проекта.
    private func worktree(_ name: String, of project: ProjectState) throws -> String? {
        guard !name.isEmpty else { return nil }
        guard let git = project.git else { throw HomeportError("Проект не в git, worktree у него нет") }
        func fits(_ place: GitPlace) -> Bool {
            place.path == expandPath(name) || place.branch == name || (place.path as NSString).lastPathComponent == name
        }
        if fits(git.here) { return nil }
        if let found = git.worktrees.first(where: fits) { return found.path }
        throw HomeportError("Worktree «\(name)» нет. Есть: \(git.worktrees.map(\.title).joined(separator: ", "))")
    }

    private func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive]) == .orderedSame }

    /// id команды — её основной запуск, id экземпляра — он сам.
    private func pick(_ id: String, in snapshot: Snapshot) throws -> Run? {
        let commands = snapshot.projects.flatMap(\.commands)
        if let command = commands.first(where: { $0.id == id }) { return command.main(in: nil) }
        if let run = commands.flatMap(\.runs).first(where: { $0.id == id }) { return run }
        throw HomeportError("Команды или экземпляра \(id) нет")
    }

    private func tail(_ runId: String, lines: Int) -> String {
        guard let text = try? client.call(Request("log", id: runId, from: -1)).log?.text else { return "" }
        return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
    }

    private func find(_ id: String) throws -> [String: Any] {
        for project in try state().projects {
            if let command = project.commands.first(where: { $0.id == id }) {
                var out = describe(command)
                out["project"] = project.name
                return out
            }
        }
        throw HomeportError("Команды \(id) нет")
    }

    private func describe(_ project: ProjectState) -> [String: Any] {
        var out: [String: Any] = ["id": project.id, "name": project.name, "folder": project.folder,
                                  "commands": project.commands.map { describe($0) }]
        if !project.folderExists { out["warning"] = "Папки больше нет" }
        if let git = project.git {
            out["branch"] = git.here.title
            if git.here.changed > 0 { out["uncommitted_files"] = git.here.changed }
            if !git.worktrees.isEmpty {
                out["worktrees"] = git.worktrees.map { ["folder": $0.path, "branch": $0.title, "uncommitted_files": $0.changed] as [String: Any] }
            }
        }
        return out
    }

    private func describe(_ state: CommandState) -> [String: Any] {
        let command = state.command
        var out: [String: Any] = ["id": command.id, "title": command.title, "command": command.run]
        out["folder"] = command.folder
        out["command_for_other_port"] = command.portRun
        out["port"] = command.port
        if let main = state.main(in: nil) {
            out.merge(describe(main, command)) { $1 }
            out["id"] = command.id
        } else {
            out["status"] = "остановлена"
        }
        if let holder = state.blocker(in: nil) {
            var text = holder.name
            if let pid = holder.proc?.pid { text += ", pid \(pid)" }
            if let owner = holder.owner { text += ", команда «\(owner)»" } else if let folder = holder.folder { text += ", \(folder)" }
            out["port_busy_by"] = text
        }
        let extras = state.extras(in: nil).map { describe($0, command) }
        if !extras.isEmpty { out["instances"] = extras }
        let others = state.runs.filter { $0.place != nil }.map { describe($0, command) }
        if !others.isEmpty { out["in_worktrees"] = others }
        return out
    }

    private func describe(_ run: Run, _ command: Command) -> [String: Any] {
        var out: [String: Any] = ["id": run.id, "status": run.statusText(command)]
        if let port = run.port ?? (run.phase.isActive ? run.wantedPort : nil) { out["port"] = port }
        if run.phase == .up { out["url"] = command.address(port: run.port) }
        if let place = run.place { out["worktree"] = place }
        if let code = run.exitCode, !run.phase.isActive { out["exit_code"] = Int(code) }
        if run.external { out["started_by"] = run.owner ?? (run.ours ? "другая команда приложения" : "не приложение") }
        return out
    }
}

extension Run {
    public func statusText(_ command: Command) -> String {
        switch phase {
        case .starting: wantedPort == nil ? "выполняется" : "запускается"
        case .up: "работает"
        case .stopping: "останавливается"
        case .stopped: "остановлена"
        case .done: wasUp && wantedPort != nil ? "остановилась сама" : command.isCheck ? "прошло" : "завершено"
        case .failed: "упало" + (exitCode.map { ", код \($0)" } ?? "")
        }
    }
}
