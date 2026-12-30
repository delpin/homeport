import Foundation

/// Хук PreToolUse для Claude Code: серверы из списка агент запускает и гасит только через Homeport.
/// Любая неясность решается в пользу агента: хук молчит, и команда выполняется как обычно.
public struct Hook {
    enum Verdict: Equatable { case deny(String), remind(String) }

    var projects: [Project]
    /// nil — служба не запущена, значит, и команд Homeport сейчас нет.
    var snapshot: () -> Snapshot?
    /// Имя и командная строка живого процесса.
    var process: (Int32) -> (name: String, line: String)?

    public static func main() -> Never {
        signal(SIGPIPE, SIG_IGN)
        Language.process = .en // читает агент, как и ответы MCP
        let input = FileHandle.standardInput.readDataToEndOfFile()
        let list = FileManager.default.contents(atPath: Paths.projects.path).flatMap { try? JSONDecoder().decode([Project].self, from: $0) }
        let hook = Hook(projects: list ?? [], snapshot: { try? Client(passive: true).call(Request("state")).snapshot }, process: { pid in
            ProcessTable.one(pid).map { ($0.name, ProcessTable.arguments(pid).args.joined(separator: " ")) }
        })
        if let reply = hook.reply(to: input) { FileHandle.standardOutput.write(reply + Data([10])) }
        exit(0)
    }

    func reply(to input: Data) -> Data? {
        guard let call = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any],
              let tool = call["tool_name"] as? String, let args = call["tool_input"] as? [String: Any],
              let verdict = judge(tool: tool, input: args, folder: args["cwd"] as? String ?? call["cwd"] as? String) else { return nil }
        var out: [String: Any] = ["hookEventName": "PreToolUse"]
        switch verdict {
        case .deny(let reason): out["permissionDecision"] = "deny"; out["permissionDecisionReason"] = reason
        case .remind(let note): out["additionalContext"] = note
        }
        return Self.json(["hookSpecificOutput": out]).map { Data($0.utf8) }
    }

    func judge(tool: String, input: [String: Any], folder: String?) -> Verdict? {
        if tool.hasSuffix("__preview_start") {
            guard let name = input["name"] as? String, let folder, let step = Self.previewStep(name, in: folder) else { return nil }
            return judge([step], preview: true)
        }
        guard let command = input["command"] as? String else { return nil }
        return judge(ShellText.steps(command, in: folder), preview: false)
    }

    private func judge(_ steps: [ShellStep], preview: Bool) -> Verdict? {
        if let reason = stopReason(steps) { return .deny(reason) }
        var note: String?
        for step in steps {
            guard let launch = Launch(step) else { continue }
            if let reason = startReason(launch, preview: preview) { return .deny(reason) }
            if note == nil, launch.looksLikeServer { note = reminder(launch) }
        }
        return note.map { .remind($0) }
    }

    private static func json(_ value: [String: Any]) -> String? {
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Встроенный браузер приложения Claude запускает сервер по имени из .claude/launch.json.
    private static func previewStep(_ name: String, in folder: String) -> ShellStep? {
        guard let data = FileManager.default.contents(atPath: folder + "/.claude/launch.json"),
              let file = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let config = (file["configurations"] as? [[String: Any]])?.first(where: { $0["name"] as? String == name }),
              let program = config["runtimeExecutable"] as? String else { return nil }
        let words = [program] + (config["runtimeArgs"] as? [String] ?? [])
        let quoted = words.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let place = (config["cwd"] as? String).flatMap { ShellText.path($0, in: folder) } ?? folder
        guard var step = ShellText.steps(quoted, in: place).last else { return nil }
        if let port = config["port"] as? Int, step.env["PORT"] == nil { step.env["PORT"] = String(port) }
        return step
    }

    // MARK: Запуск

    private struct Match { var project: Project; var command: Command; var place: String?; var score: Int }

    private func match(_ launch: Launch) -> Match? {
        guard let folder = launch.folder else { return nil }
        var best: Match?
        for project in projects {
            let (mapped, place) = Checkout.locate(folder, project: Git.real(project.folder))
            for command in project.commands where command.port != nil {
                let home = command.folder ?? project.folder
                for known in ShellText.steps(command.mainLine, in: home).compactMap(Launch.init) {
                    let samePlace = known.folder == mapped && known.filter == launch.filter && known.isSameProgram(as: launch)
                    let samePort = launch.port == command.port && launch.looksLikeServer && inside(mapped, Git.real(project.folder))
                    guard samePlace || samePort, !isThrowaway(launch, of: command, known) else { continue }
                    // Команды с одним скриптом различаем по переменным и флагам.
                    let env = known.env.filter { $0.key != "PORT" }
                    let score = (samePlace ? 100 : 0) + (known.args == launch.args ? 10 : 0)
                        + env.reduce(0) { $0 + (launch.env[$1.key] == $1.value ? 2 : -1) }
                    if score > best?.score ?? .min { best = Match(project: project, command: command, place: place, score: score) }
                }
            }
        }
        return best
    }

    /// Копия для проверки: порт свой, а переменные такие, каких start_command не передаст. PORT=0 просит случайный порт.
    private func isThrowaway(_ launch: Launch, of command: Command, _ known: Launch) -> Bool {
        guard let port = launch.port, port != command.port else { return false }
        let harmless: Set = ["PORT", "HOST", "PATH", "BROWSER", "CI", "FORCE_COLOR", "NO_COLOR"]
        return port == 0 || launch.env.contains { !harmless.contains($0.key) && known.env[$0.key] != $0.value }
    }

    private func startReason(_ launch: Launch, preview: Bool) -> String? {
        guard let found = match(launch), let main = found.command.port else { return nil }
        let command = found.command, name = "\(found.project.name): \(command.title)"
        let state = snapshot()?.projects.flatMap(\.commands).first { $0.id == command.id }
        let here = state?.runs.filter { $0.phase.isActive && $0.phase != .stopping && $0.place.map(Git.real) == found.place } ?? []
        let other = launch.port.flatMap { $0 == main ? nil : $0 }
        var args: [String: Any] = ["id": command.id]
        if let place = found.place { args["worktree"] = place }
        if let run = here.first(where: { other == nil ? !$0.extra : ($0.port ?? $0.wantedPort) == other }) {
            let address = command.address(port: run.port ?? run.wantedPort) ?? ""
            if run.extra { args["new_instance"] = true; args["port"] = other }
            let how = run.external ? "It was started outside Homeport."
                : "To restart it, call \(stopCall(run, command)) and then start_command \(Self.json(args) ?? "")."
            return "\"\(name)\" is already \(run.phase == .up ? "running" : "starting") at \(address). Use it instead of starting another copy. \(how)"
        }
        // Порт команды занят другим её запуском, например из соседнего worktree.
        let taken = state?.runs.contains { $0.phase.isActive && ($0.port ?? $0.wantedPort) == main } ?? false
        if let other { args["new_instance"] = true; args["port"] = other } else if taken { args["new_instance"] = true }
        var text = "This server is in the user's Homeport list as \"\(name)\". Start it with the homeport MCP tool, so that the user can see and stop it: "
            + "start_command \(Self.json(args) ?? "")."
        if preview { text += " Then open it with preview_start and url \(command.address(port: other ?? main) ?? "") (use the port that start_command returns)." }
        return text + " If it needs other flags or environment, add a separate command with add_command."
            + " If the homeport tools are not available in this session, tell the user instead of starting the server another way."
    }

    private func reminder(_ launch: Launch) -> String {
        let owner = launch.folder.flatMap { folder in
            projects.first { inside(Checkout.locate(folder, project: Git.real($0.folder)).folder, Git.real($0.folder)) }
        }
        return "This server is not in the user's Homeport list, so the user cannot see or stop it there. If the user needs it, add it with the homeport MCP tool "
            + "add_command\(owner.map { " (project \"\($0.name)\")" } ?? "") and run it with start_command instead. If it is only for a quick check, stop it yourself when you are done."
    }

    // MARK: Остановка

    private func stopReason(_ steps: [ShellStep]) -> String? {
        let targets = StopTargets(steps)
        guard !targets.isEmpty, let snapshot = snapshot() else { return nil }
        for project in snapshot.projects {
            for state in project.commands {
                for run in state.runs where run.phase.isActive && run.phase != .stopping && !run.external {
                    guard hits(targets, run) else { continue }
                    return "This would stop \"\(project.name): \(state.command.title)\", which runs from Homeport\(run.port.map { " on port \($0)" } ?? ""). "
                        + "If you started it or the user asked to stop it, use the homeport MCP tool: \(stopCall(run, state.command)). "
                        + "Otherwise leave it running. To stop some other process, name its pid or a narrower pattern."
                }
            }
        }
        return nil
    }

    /// Основной запуск гасят по id команды, экземпляр и запуск в worktree — по своему.
    private func stopCall(_ run: Run, _ command: Command) -> String {
        "stop_command " + (Self.json(["id": run.place == nil && !run.extra ? command.id : run.id]) ?? "")
    }

    private func hits(_ targets: StopTargets, _ run: Run) -> Bool {
        if targets.groups.contains(run.leader.pid) { return true }
        if let port = run.port ?? run.wantedPort, targets.ports.contains(port) { return true }
        if run.members.contains(where: { targets.pids.contains($0.pid) }) { return true }
        guard !targets.patterns.isEmpty else { return false }
        return run.members.contains { member in
            guard let (name, line) = process(member.pid) else { return false }
            return targets.patterns.contains { $0.fits(name: name, line: line) }
        }
    }
}

private func inside(_ path: String, _ root: String) -> Bool { path == root || path.hasPrefix(root + "/") }

// MARK: Worktree

/// Папка worktree и основная папка репозитория. Читаем сами, без git: хук работает перед каждой командой.
enum Checkout {
    /// Та же папка в основном репозитории проекта и worktree, если она лежит в нём.
    static func locate(_ folder: String, project: String) -> (folder: String, place: String?) {
        guard let (root, main) = linked(folder), !inside(project, root) else { return (folder, nil) }
        return (main + folder.dropFirst(root.count), root)
    }

    private static func linked(_ folder: String) -> (root: String, main: String)? {
        var root = folder
        while root.count > 1 {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: root + "/.git", isDirectory: &isFolder) {
                guard !isFolder.boolValue, let data = FileManager.default.contents(atPath: root + "/.git") else { return nil }
                let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                guard line.hasPrefix("gitdir: "), let target = ShellText.path(String(line.dropFirst(8)), in: root),
                      let end = target.range(of: "/.git/worktrees/", options: .backwards) else { return nil }
                return (root, Git.real(String(target[..<end.lowerBound])))
            }
            root = (root as NSString).deletingLastPathComponent
        }
        return nil
    }
}

// MARK: Что запускают

/// Запуск программы, который может оказаться сервером.
struct Launch {
    /// Скрипт из package.json; nil — программа вызвана напрямую.
    var script: String?
    /// Программа: vite, http.server, node. У скрипта — та, что внутри него.
    var program: String?
    /// Подкоманда или файл: `dev`, `server.mjs`.
    var action: String?
    var args: [String] = []
    var env: [String: String]
    var folder: String?
    var filter: String?
    var port: Int?
    var looksLikeServer = false

    func isSameProgram(as other: Launch) -> Bool {
        if let script, let theirs = other.script { return script == theirs }
        return program != nil && program == other.program && action == other.action
    }

    /// Программы-серверы и подкоманды, с которыми они ими становятся. "" — без подкоманды, пустой список — всегда.
    private static let servers: [String: Set<String>] = [
        "vite": ["", "dev", "serve", "preview"], "next": ["", "dev", "start"], "astro": ["dev", "preview"], "nuxt": ["dev", "preview"],
        "nuxi": ["dev", "preview"], "ng": ["serve"], "webpack": ["serve"], "webpack-dev-server": [], "storybook": ["dev"], "start-storybook": [],
        "react-scripts": ["start"], "react-router": ["dev"], "remix": ["dev"], "vinxi": ["dev", "start"], "gatsby": ["develop", "serve"],
        "expo": ["start"], "wrangler": ["dev"], "http-server": [], "live-server": [], "json-server": [], "serve": [], "http.server": [],
        "uvicorn": [], "gunicorn": [], "hypercorn": [], "daphne": [], "flask": ["run"], "streamlit": ["run"], "manage.py": ["runserver"],
        "rails": ["s", "server"], "hugo": ["server", "serve"], "jekyll": ["serve"], "mkdocs": ["serve"], "php": ["-S"],
    ]
    private static let runtimes: Set<String> = ["node", "bun", "deno", "tsx", "ts-node", "nodemon", "python", "ruby"]

    init?(_ step: ShellStep) { self.init(step, depth: 0) }

    private init?(_ step: ShellStep, depth: Int) {
        env = step.env
        folder = step.folder.map(Git.real)
        if step.words.contains("--help") || step.words.contains("--version") { return nil }
        switch step.name {
        case "npm", "pnpm", "yarn", "bun": guard readScript(step, depth: depth) else { return nil }
        case "npx", "bunx", "pnpx": guard readProgram(Array(step.words.dropFirst().drop { $0.hasPrefix("-") })) else { return nil }
        default: guard readProgram(step.words) else { return nil }
        }
        port = port ?? env["PORT"].flatMap(Int.init) ?? (program == "http.server" ? 8000 : nil)
    }

    private mutating func readScript(_ step: ShellStep, depth: Int) -> Bool {
        var rest: [String] = [], own = true
        var words = step.words.dropFirst()
        // npm понимает свои флаги и после имени скрипта, остальные — только до него.
        while let word = words.popFirst() {
            if word == "--" && own { own = false; if step.name == "npm" { continue } }
            let isOwn = own && (step.name == "npm" || rest.allSatisfy { $0 == "run" })
            let parts = word.split(separator: "=", maxSplits: 1).map(String.init)
            guard isOwn, let flag = parts.first, flag.hasPrefix("-") else { rest.append(word); continue }
            if ["--prefix", "-C", "--dir", "--cwd"].contains(flag) {
                folder = (parts.count > 1 ? parts[1] : words.popFirst()).flatMap { ShellText.path($0, in: folder) }.map(Git.real)
            } else if ["--filter", "-F", "-w", "--workspace"].contains(flag), !(step.name == "pnpm" && flag == "-w") {
                filter = parts.count > 1 ? parts[1] : words.popFirst()
            }
        }
        if ["exec", "dlx", "x"].contains(rest.first ?? "") { return readProgram(Array(rest.dropFirst())) }
        if ["run", "run-script"].contains(rest.first ?? "") { rest.removeFirst() }
        guard let name = rest.first else { return false }
        let args = Array(rest.dropFirst())
        if let found = folder.flatMap(Self.package) { folder = found }
        let body = folder.flatMap { PackageFile.scripts(in: $0)?[name] }
        if body == nil, step.name != "npm", readProgram(rest), looksLikeServer { return true } // yarn vite
        script = name; self.args = args
        program = nil; action = nil
        port = Self.port(in: args)
        let inner = depth > 2 ? [] : ShellText.steps(body ?? "", in: folder).compactMap { Launch($0, depth: depth + 1) }
        if let server = inner.first(where: \.looksLikeServer) {
            program = server.program; action = server.action; port = port ?? server.port
            looksLikeServer = true
        } else {
            let isServerName = name.range(of: "^(dev|start|serve|preview|develop)([:_-].*)?$", options: .regularExpression) != nil
            // Внутри известная программа без сервера, например vite build --watch.
            looksLikeServer = isServerName && !inner.contains { $0.program.map { Self.servers[$0] != nil } ?? false }
        }
        return true
    }

    /// Ближайшая вверх папка с package.json: так ищут и сами менеджеры.
    private static func package(from folder: String) -> String? {
        var folder = folder
        while folder.count > 1 {
            if FileManager.default.fileExists(atPath: folder + "/package.json") { return folder }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }

    private mutating func readProgram(_ words: [String]) -> Bool {
        guard let first = words.first else { return false }
        var name = (first as NSString).lastPathComponent
        var rest = Array(words.dropFirst())
        if name.range(of: "^python[0-9.]*$", options: .regularExpression) != nil {
            name = "python"
            if rest.first == "-m", rest.count > 1 { name = rest[1]; rest.removeFirst(2) }
        }
        if Self.runtimes.contains(name), let file = rest.firstIndex(where: { !$0.hasPrefix("-") }) {
            let base = (rest[file] as NSString).lastPathComponent
            if base == "manage.py" { name = base; rest.removeSubrange(...file) } else {
                program = name; args = rest
                action = (rest[file] as NSString).standardizingPath
                port = Self.port(in: rest)
                looksLikeServer = env["PORT"] != nil || base.range(of: "(^|[._-])server[._-]", options: .regularExpression) != nil
                return true
            }
        }
        guard let actions = Self.servers[name] else { return false }
        program = name; args = rest
        port = Self.port(in: rest)
        if name == "http.server" {
            port = rest.first.flatMap(Int.init) ?? port ?? rest.first { Int($0) != nil }.flatMap(Int.init)
            if let flag = rest.firstIndex(where: { $0 == "-d" || $0 == "--directory" }), flag + 1 < rest.count {
                folder = ShellText.path(rest[flag + 1], in: folder).map(Git.real)
            }
        }
        if actions.isEmpty { looksLikeServer = true; return true }
        let sub = name == "php" ? rest.first ?? "" : rest.first { !$0.hasPrefix("-") && Int($0) == nil } ?? ""
        looksLikeServer = actions.contains(sub) || actions.contains("") && rest.first?.hasPrefix("-") == true
        action = actions.contains("") && ["", "serve"].contains(sub) || rest.first?.hasPrefix("-") == true && name != "php" ? "dev" : sub
        return true
    }

    private static func port(in args: [String]) -> Int? {
        for (index, arg) in args.enumerated() {
            for flag in ["--port", "-p", "-P"] {
                if arg == flag, index + 1 < args.count, let port = Int(args[index + 1]) { return port }
                if arg.hasPrefix(flag + "="), let port = Int(arg.dropFirst(flag.count + 1)) { return port }
            }
            if arg == "-S", index + 1 < args.count, let port = args[index + 1].split(separator: ":").last.flatMap({ Int($0) }) { return port }
        }
        return nil
    }
}

// MARK: Что гасят

/// Процессы, которые погасит строка. Цель, которую по тексту не узнать, не считаем.
struct StopTargets {
    struct Pattern {
        var text: String
        var wholeLine = false
        var exact = false
        func fits(name: String, line: String) -> Bool {
            let subject = wholeLine ? line : name
            if exact { return subject == text }
            return subject.range(of: text, options: .regularExpression) != nil
        }
    }
    var pids: Set<Int32> = []
    var groups: Set<Int32> = []
    var ports: Set<Int> = []
    var patterns: [Pattern] = []
    var isEmpty: Bool { pids.isEmpty && groups.isEmpty && ports.isEmpty && patterns.isEmpty }

    init(_ steps: [ShellStep]) {
        var unknownTarget = false
        for step in steps {
            var words = step.words
            if step.name == "xargs", let kill = words.firstIndex(of: "kill") {
                words = Array(words[kill...])
                if !Self.isProbe(words) { unknownTarget = true }
                continue
            }
            if step.name == "npx", let tool = words.firstIndex(of: "kill-port") { words = Array(words[tool...]) }
            let rest = Array(words.dropFirst())
            switch (words.first.map { ($0 as NSString).lastPathComponent }) ?? "" {
            case "kill":
                if Self.isProbe(words) { continue }
                for target in Self.killTargets(rest) {
                    if let number = Int32(target) {
                        if number < 0 { groups.insert(-number) } else { pids.insert(number) }
                    } else if target.contains("$") { unknownTarget = true }
                }
            case "pkill", "killall":
                if rest.contains("-0") { continue }
                let isAll = words[0].hasSuffix("killall")
                var names: [String] = [], index = 0
                while index < rest.count {
                    if ["-P", "-U", "-u", "-G", "-g", "-t", "-s", "-F", "-signal", "--signal"].contains(rest[index]) { index += 2; continue }
                    if !rest[index].hasPrefix("-") { names.append(rest[index]) }
                    index += 1
                }
                func has(_ letter: String) -> Bool { rest.contains { $0.range(of: "^-[a-z]*\(letter)[a-z]*$", options: .regularExpression) != nil } }
                for name in names where !name.contains("$") {
                    patterns.append(Pattern(text: name, wholeLine: !isAll && has("f"), exact: isAll ? !has("m") : has("x")))
                }
            case "kill-port", "fuser":
                if words[0].hasSuffix("fuser"), !rest.contains(where: { $0.hasPrefix("-") && $0.contains("k") }) { continue }
                ports.formUnion(rest.compactMap { Int($0.split(separator: "/").first ?? "") })
            default: continue
            }
        }
        guard unknownTarget else { return }
        // kill $(lsof -ti:3000): номер процесса неизвестен, зато известен порт.
        for step in steps where step.name == "lsof" {
            for word in step.words {
                if let hit = word.range(of: ":[0-9]{2,5}$", options: .regularExpression) { ports.insert(Int(word[hit].dropFirst()) ?? 0) }
                if word.contains(":$") {
                    ports.formUnion(steps.filter { $0.name == "for" }.flatMap(\.words).compactMap { Int($0) })
                }
            }
        }
    }

    /// kill -0 только проверяет, жив ли процесс, kill -l печатает сигналы.
    private static func isProbe(_ words: [String]) -> Bool { words.dropFirst().first.map { ["-0", "-l", "-L"].contains($0) } ?? false }

    private static func killTargets(_ words: [String]) -> ArraySlice<String> {
        guard let first = words.first, first.hasPrefix("-") else { return words[...] }
        let rest = words.dropFirst(["-s", "-n"].contains(first) ? 2 : 1)
        return rest.first == "--" ? rest.dropFirst() : rest
    }
}
