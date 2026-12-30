import Foundation

/// MCP-сервер на stdin/stdout. Список и процессы держит служба, поэтому окно может быть закрыто.
public final class MCPServer {
    private let client = Client()
    private let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    public static func main() -> Never {
        signal(SIGPIPE, SIG_IGN)
        Language.process = .en // язык протокола не зависит от языка окна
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
                The user's local projects: dev servers, games, tests. The user sees the same list and the same processes in the \
                Homeport window. Before starting a dev server, check list_commands: it may already be running. Start and stop servers \
                here rather than as background processes in a terminal, so the user can see and stop them. Stop only what you started \
                yourself or what the user asked you to stop.
                """,
            ] as [String: Any]
        case "ping": reply["result"] = [String: Any]()
        case "tools/list": reply["result"] = ["tools": Self.tools]
        case "tools/call":
            let name = params["name"] as? String ?? ""
            guard Self.tools.contains(where: { $0["name"] as? String == name }) else {
                reply["error"] = ["code": -32602, "message": "Unknown tool \(name)"]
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
        var text = "Port \(busy.port) is busy: \(h.name)"
        if let pid = h.proc?.pid { text += ", pid \(pid)" }
        if let folder = h.folder { text += ", folder \(folder)" }
        if let owner = h.owner { return text + ". It is the command \"\(owner)\"; you can stop it with stop_command if the user does not need it." }
        return text + ". The process was not started from Homeport, so it cannot be stopped from here. Start with new_instance: true on another port "
            + "or ask the user to free the port in the Homeport window."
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
        // Названия человек читает в окне, поэтому просим их на его языке.
        let example = Language.$request.withValue(.system) { ScriptTitle.draft("start:staging") }
        let fields: [String: Any] = [
            "title": str("Short title in \(Language.system.englishName), for example \"\(example)\""),
            "command": str("Shell line for zsh, for example `npm start`. {port} is replaced with the actual port"),
            "folder": str("Folder to run in, if it differs from the project folder"),
            "port": int("Port the server will open. Not needed for tests and builds"),
            "url": str("What to open on click, if not http://localhost:<port>"),
            "command_for_other_port": str("How to run another instance on a different port, with {port} inside. Needed if the port cannot be changed with --port"),
        ]
        var add = fields
        add["project"] = str("Project name or id. If there is no such project, it is created, and then project_folder is required")
        add["project_folder"] = str("Folder of the new project")
        var update = fields
        update["id"] = str("Command id from list_commands")
        update["port"] = ["type": ["integer", "null"], "description": "New port; null removes the port"] as [String: Any]
        return [
            tool("list_commands", "Current list of projects and commands: status, port, branch and worktrees, instances, who holds a busy port. The fields of a command describe its run in the project folder; runs in worktrees are listed in in_worktrees.",
                 ["project": str("Show only this project: name or id")], readOnly: true),
            tool("add_command", "Add a command to the list. Does not start it.", add, required: ["project", "title", "command"]),
            tool("update_command", "Change a command. Pass only what changes. An empty string clears the field. A run already in progress is not affected.",
                 update, required: ["id"]),
            tool("delete_command", "Remove a stopped command from the list. Project files are not touched. Removing the last command removes the project too.",
                 ["id": str("Command id")], required: ["id"], destructive: true),
            tool("start_command", "Start a command and wait for its port. If you work in a worktree, pass worktree, otherwise the code from the project folder runs. For tests and builds it returns right after the start; see the result in list_commands and read_log.",
                 ["id": str("Command id"),
                  "worktree": str("Folder, folder name or branch of a worktree from list_commands. Without it, the project folder is used"),
                  "new_instance": ["type": "boolean", "description": "Start another instance on a different port, leaving the main one alone"] as [String: Any],
                  "port": int("Port of the new instance. Without it, a random free port is used. Only together with new_instance"),
                  "wait_seconds": ["type": "integer", "minimum": 0, "maximum": 300, "description": "How long to wait for the port, 60 by default"] as [String: Any]],
                 required: ["id"]),
            tool("stop_command", "Stop a command with all its child processes and wait until the port is free.",
                 ["id": str("Command id: stops the run in the project folder. Or an id from instances or in_worktrees: stops only that run")],
                 required: ["id"], destructive: true),
            tool("read_log", "Last lines of a command's output.",
                 ["id": str("Command id, or a run id from instances or in_worktrees"),
                  "lines": ["type": "integer", "minimum": 1, "maximum": 2000, "description": "How many lines, 100 by default"] as [String: Any]],
                 required: ["id"], readOnly: true),
        ]
    }()

    private func state() throws -> Snapshot { try client.call(Request("state")).snapshot ?? Snapshot() }

    private func call(_ name: String, _ args: [String: Any]) throws -> Any {
        func text(_ key: String) -> String? { args[key] as? String }
        func need(_ key: String) throws -> String {
            guard let value = text(key), !value.isEmpty else { throw HomeportError("Parameter \(key) is required") }
            return value
        }
        switch name {
        case "list_commands":
            // Агент спрашивает один раз, поэтому git проверяем заново.
            var projects = try client.call(Request("state", wait: 5)).snapshot?.projects ?? []
            if let filter = text("project"), !filter.isEmpty {
                projects = projects.filter { $0.id == filter || same($0.name, filter) }
                if projects.isEmpty { throw HomeportError("There is no project \"\(filter)\"") }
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
                throw HomeportError("There is no project \"\(wanted)\". To create it, pass project_folder")
            }
            try client.call(Request("saveProject", project: Project(name: wanted, folder: folder, commands: [command])))
            return ["added": try find(command.id)]

        case "update_command":
            let id = try need("id")
            guard let project = try state().projects.first(where: { $0.commands.contains { $0.id == id } }),
                  var command = project.commands.first(where: { $0.id == id })?.command else { throw HomeportError("There is no command \(id)") }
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
            return removed ? "Removed. The project had no other commands, so it was removed from the list too." : "Removed."

        case "start_command":
            let id = try need("id")
            let extra = args["new_instance"] as? Bool ?? false
            if args["port"] != nil && !extra { throw HomeportError("port works only together with new_instance: true") }
            guard let project = try client.call(Request("state", wait: 60)).snapshot?.projects.first(where: { $0.commands.contains { $0.id == id } }),
                  let command = project.commands.first(where: { $0.id == id })?.command else {
                throw HomeportError("There is no command \(id)")
            }
            let place = try text("worktree").flatMap { try worktree($0, of: project) }
            let wait = args["wait_seconds"] as? Double ?? (command.port != nil || extra ? 60 : 2)
            guard let run = try client.call(Request("start", id: id, port: args["port"] as? Int, extra: extra, wait: wait, place: place)).run else {
                throw HomeportError("The service did not return a run")
            }
            var out = describe(run, command)
            if run.phase == .failed || run.phase == .done && command.port != nil {
                out["log"] = tail(run.id, lines: 40)
            } else if run.phase == .starting && run.wantedPort != nil {
                out["note"] = "The port is not open yet, the process is running. Check later with list_commands or read_log."
            }
            return out

        case "stop_command":
            let id = try need("id")
            guard let run = try pick(id, in: try state()) else { return "Already stopped." }
            guard run.phase.isActive else { return "Already stopped." }
            try client.call(Request("stop", id: run.id, wait: 20))
            // Погашенный экземпляр сразу уходит из списка, поэтому его отсутствие — это успех.
            let left = try state().projects.flatMap(\.commands).flatMap(\.runs).first { $0.id == run.id }
            if left?.phase.isActive == true {
                throw HomeportError("Still stopping: the process did not respond within 20 seconds. Check list_commands")
            }
            return "Stopped." + (run.port.map { " Port \($0) is free." } ?? "")

        case "read_log":
            let id = try need("id")
            guard let run = try pick(id, in: try state()) else { return "The command has not been started yet." }
            if run.external { return "The server was not started by this command, so its output is not available here." }
            return tail(run.id, lines: args["lines"] as? Int ?? 100)

        default: throw HomeportError("Unknown tool \(name)")
        }
    }

    /// nil — это сама папка проекта.
    private func worktree(_ name: String, of project: ProjectState) throws -> String? {
        guard !name.isEmpty else { return nil }
        guard let git = project.git else { throw HomeportError("The project is not in git, so it has no worktrees") }
        func fits(_ place: GitPlace) -> Bool {
            place.path == expandPath(name) || place.branch == name || (place.path as NSString).lastPathComponent == name
        }
        if fits(git.here) { return nil }
        if let found = git.worktrees.first(where: fits) { return found.path }
        throw HomeportError("There is no worktree \"\(name)\". Available: \(git.worktrees.map(\.title).joined(separator: ", "))")
    }

    private func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive]) == .orderedSame }

    /// id команды — её основной запуск, id экземпляра — он сам.
    private func pick(_ id: String, in snapshot: Snapshot) throws -> Run? {
        let commands = snapshot.projects.flatMap(\.commands)
        if let command = commands.first(where: { $0.id == id }) { return command.main(in: nil) }
        if let run = commands.flatMap(\.runs).first(where: { $0.id == id }) { return run }
        throw HomeportError("There is no command or instance \(id)")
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
        throw HomeportError("There is no command \(id)")
    }

    private func describe(_ project: ProjectState) -> [String: Any] {
        var out: [String: Any] = ["id": project.id, "name": project.name, "folder": project.folder,
                                  "commands": project.commands.map { describe($0) }]
        if !project.folderExists { out["warning"] = "The folder no longer exists" }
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
            out["status"] = "stopped"
        }
        if let holder = state.blocker(in: nil) {
            var text = holder.name
            if let pid = holder.proc?.pid { text += ", pid \(pid)" }
            if let owner = holder.owner { text += ", command \"\(owner)\"" } else if let folder = holder.folder { text += ", \(folder)" }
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
        if run.external { out["started_by"] = run.owner ?? (run.ours ? "another Homeport command" : "not Homeport") }
        return out
    }
}

extension Run {
    public func statusText(_ command: Command) -> String {
        switch phase {
        case .starting: wantedPort == nil ? L("running", "выполняется", "运行中") : L("starting", "запускается", "启动中")
        case .up: L("running", "работает", "运行中")
        case .stopping: L("stopping", "останавливается", "停止中")
        case .stopped: L("stopped", "остановлена", "已停止")
        case .done: wasUp && wantedPort != nil ? L("stopped on its own", "остановилась сама", "已自行停止")
            : command.isCheck ? L("passed", "прошло", "已通过") : L("finished", "завершено", "已完成")
        case .failed: L("failed", "упало", "失败") + (exitCode.map { L(", code \($0)", ", код \($0)", "，退出码 \($0)") } ?? "")
        }
    }
}
