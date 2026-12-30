import XCTest
@testable import HomeportCore

/// Решения хука Claude Code. Служба не нужна: список и запуски подставляем сами.
final class HookTests: XCTestCase {
    private var root = ""
    private var site: Command!
    private var api: Command!
    private var tests: Command!
    private var projects: [Project] = []

    override func setUpWithError() throws {
        Language.process = .en
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("homeport-hook-\(newID())")
        let files = [
            "shop/.git/HEAD": "",
            "shop/site/package.json": #"{"scripts":{"dev":"vite","build":"vite build","preview":"vite preview"}}"#,
            "shop/site/src/a.ts": "",
            "shop/service/server.mjs": "",
            "shop/.claude/launch.json": #"{"configurations":[{"name":"site","runtimeExecutable":"npm","runtimeArgs":["--prefix","site","run","dev"],"port":5180},{"name":"docs","runtimeExecutable":"npx","runtimeArgs":["http-server","docs"],"port":9000},{"name":"attach","url":"http://localhost:5180"}]}"#,
            "tree/.git": "gitdir: \(url.path)/shop/.git/worktrees/tree\n",
            "tree/site/package.json": #"{"scripts":{"dev":"vite"}}"#,
            "other/package.json": #"{"scripts":{"dev":"vite","start":"node scripts/build.js"}}"#,
        ]
        for (name, text) in files {
            let file = url.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        root = Git.real(url.path)
        site = Command(id: "site", title: "Site", run: "npm run dev", folder: root + "/shop/site", port: 5180)
        api = Command(id: "api", title: "API", run: "HOST=127.0.0.1 PORT=8787 node server.mjs", folder: root + "/shop/service", port: 8787)
        tests = Command(id: "tests", title: "Tests", run: "npm test", folder: root + "/shop/service")
        projects = [Project(name: "Shop", folder: root + "/shop", commands: [site, api, tests])]
    }

    private func run(_ command: Command, id: String = "run1", place: String? = nil, extra: Bool = false, port: Int? = nil,
                     pids: [Int32] = [4242], external: Bool = false, phase: Phase = .up) -> Run {
        var run = Run(id: id, commandId: command.id, place: place, extra: extra, phase: phase, wantedPort: port ?? command.port,
                      port: port ?? command.port, line: command.run, logPath: "", leader: ProcRef(pid: pids[0], start: 1),
                      members: pids.map { ProcRef(pid: $0, start: 1) }, startedAt: Date())
        run.external = external
        return run
    }
    private func hook(_ runs: [Run] = [], names: [Int32: String] = [4242: "node"], lines: [Int32: String] = [4242: "node vite"]) -> Hook {
        let states = projects.map { project in
            ProjectState(id: project.id, name: project.name, folder: project.folder, folderExists: true,
                         commands: project.commands.map { c in CommandState(command: c, runs: runs.filter { $0.commandId == c.id }, holder: nil) })
        }
        return Hook(projects: projects, snapshot: { Snapshot(projects: states) }, process: { pid in names[pid].map { ($0, lines[pid] ?? "") } })
    }
    private func judge(_ text: String, in folder: String = "shop", _ runs: [Run] = []) -> Hook.Verdict? {
        hook(runs).judge(tool: "Bash", input: ["command": text], folder: root + "/" + folder)
    }
    private func assertDenied(_ text: String, in folder: String = "shop", _ runs: [Run] = [], contains parts: String...,
                              file: StaticString = #filePath, line: UInt = #line) {
        guard case .deny(let reason)? = judge(text, in: folder, runs) else { return XCTFail("пропущено: \(text)", file: file, line: line) }
        for part in parts { XCTAssertTrue(reason.contains(part), "нет «\(part)» в: \(reason)", file: file, line: line) }
    }
    private func assertReminded(_ text: String, in folder: String = "shop", file: StaticString = #filePath, line: UInt = #line) {
        guard case .remind(let note)? = judge(text, in: folder) else { return XCTFail("нет напоминания: \(text)", file: file, line: line) }
        XCTAssertTrue(note.contains("add_command"), file: file, line: line)
    }
    private func assertSilent(_ text: String, in folder: String = "shop", _ runs: [Run] = [], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(judge(text, in: folder, runs), text, file: file, line: line)
    }

    // MARK: Запуск

    func testKnownServerGoesThroughHomeport() {
        for text in ["npm run dev", "npm run dev &", "nohup npm run dev > /tmp/x.log 2>&1 &", "BROWSER=none npm run dev", "pnpm dev",
                     "npx vite", "npx vite --port 5180", "node_modules/.bin/vite --host", "bash -lc 'npm run dev'",
                     "npm install && npm run dev", "timeout 60 npm run dev", "(npm run dev &) ; sleep 3; curl localhost:5180"] {
            assertDenied(text, in: "shop/site", contains: "start_command", #""id":"site""#, "Shop: Site")
        }
        for text in ["cd site && npm run dev", "npm --prefix site run dev", "npm run dev --prefix site", "pnpm -C site dev",
                     "cd \"\(root)/shop/site\"\nnpm run dev"] {
            assertDenied(text, contains: #""id":"site""#)
        }
        assertDenied("npm run dev", in: "shop/site/src", contains: #""id":"site""#)
        assertDenied("node server.mjs", in: "shop/service", contains: #""id":"api""#)
        assertDenied("PORT=8787 node ./server.mjs &", in: "shop/service", contains: #""id":"api""#)
    }

    func testOtherPortIsNewInstance() {
        assertDenied("npm run dev -- --port 5199", in: "shop/site", contains: #""new_instance":true"#, #""port":5199"#)
        assertDenied("PORT=8800 node server.mjs", in: "shop/service", contains: #""port":8800"#)
    }

    /// Разовый сервер для проверки: свой порт и своя база. start_command переменных не передаёт, поэтому не мешаем.
    func testThrowawayCopyIsOnlyReminded() {
        assertReminded("PORT=0 node server.mjs", in: "shop/service")
        assertReminded("DATA=/tmp/x.sqlite PORT=8801 node server.mjs &", in: "shop/service")
        assertDenied("DATA=/tmp/x.sqlite PORT=8787 node server.mjs &", in: "shop/service", contains: #""id":"api""#)
        assertDenied("BROWSER=none npm run dev -- --port 5199", in: "shop/site", contains: #""port":5199"#)
    }

    func testWorktreeIsPassed() {
        assertDenied("npm run dev", in: "tree/site", contains: #""id":"site""#, #""worktree":"\#(root)/tree""#)
    }

    func testWorktreeInsideProject() throws {
        let tree = root + "/shop/.claude/worktrees/x"
        try FileManager.default.createDirectory(atPath: tree + "/site", withIntermediateDirectories: true)
        try "gitdir: \(root)/shop/.git/worktrees/x".write(toFile: tree + "/.git", atomically: true, encoding: .utf8)
        try #"{"scripts":{"dev":"vite"}}"#.write(toFile: tree + "/site/package.json", atomically: true, encoding: .utf8)
        assertDenied("npm run dev", in: "shop/.claude/worktrees/x/site", contains: #""worktree":"\#(tree)""#)
        // Основной запуск держит порт, поэтому второму нужен свой.
        assertDenied("npm run dev", in: "shop/.claude/worktrees/x/site", [run(site)], contains: #""new_instance":true"#)
    }

    func testAlreadyRunning() {
        assertDenied("npm run dev", in: "shop/site", [run(site)], contains: "already running", "http://localhost:5180")
        assertDenied("npm run dev", in: "tree/site", [run(site, place: root + "/tree", port: 5181)], contains: "already running", "http://localhost:5181")
        assertDenied("npm run dev", in: "tree/site", [run(site, id: "wt", place: root + "/tree")],
                     contains: #"stop_command {"id":"wt"}"#, #"start_command {"id":"site","worktree":"\#(root)/tree"}"#)
        assertDenied("npm run dev", in: "shop/site", [run(site, phase: .stopped)], contains: "start_command")
    }

    func testClosestCommandWins() {
        projects[0].commands.append(Command(id: "prod", title: "Prod", run: "API=prod npm run dev", folder: root + "/shop/site", port: 5180))
        assertDenied("API=prod npm run dev", in: "shop/site", contains: #""id":"prod""#)
        assertDenied("npm run dev", in: "shop/site", contains: #""id":"site""#)
    }

    func testUnknownServerIsReminded() {
        for text in ["npm run dev", "npx vite", "python3 -m http.server 8123 &", "npx --yes serve dist", "uvicorn app:app --reload",
                     "python manage.py runserver", "php -S localhost:8000", "npx next dev -p 3005"] {
            assertReminded(text, in: "other")
        }
        assertReminded("npm run preview", in: "shop/site")
        assertReminded("cd $SOMEWHERE && npm run dev")
    }

    func testEverythingElseIsSilent() {
        for text in ["ls", "", "npm test", "npm run build", "npx vite build", "npx vite --version", "git commit -m \"npm run dev\"",
                     "echo 'npm run dev'", "grep -rn 'npm run dev' .", "npm install vite", "cat > run.sh <<'E'\nnpm run dev\nE\nls",
                     "# npm run dev", "ssh host 'npm run dev'", "npx vitest run", "npm run dev:types --help"] {
            assertSilent(text, in: "shop/site")
        }
        assertSilent("npm test", in: "shop/service")
    }

    // MARK: Остановка

    func testStoppingHomeportRunIsDenied() {
        let runs = [run(site, pids: [4241, 4242])]
        for text in ["kill 4242", "kill -9 4242", "kill -s TERM 4242", "kill -- -4241", "kill $(lsof -ti:5180)", "kill -9 $(lsof -t -i :5180)",
                     "lsof -ti tcp:5180 | xargs kill -9", "lsof -ti:5180 -sTCP:LISTEN | xargs -r kill", "PID=$(lsof -ti:5180); kill $PID",
                     "for p in 3000 5180; do lsof -ti:$p | xargs kill; done", "kill `lsof -ti:5180`", "npx kill-port 5180", "fuser -k 5180/tcp",
                     "pkill -f vite", "pkill node", "killall node", "pkill -9 -f 'node v.te'", "sleep 1; kill 4242 2>/dev/null || true"] {
            assertDenied(text, runs, contains: "stop_command", #""id":"site""#)
        }
    }

    func testInstanceIsStoppedByItsOwnId() {
        assertDenied("kill 4242", [run(site, id: "copy", extra: true)], contains: #""id":"copy""#)
        assertDenied("kill 4242", [run(site, id: "wt", place: root + "/tree")], contains: #""id":"wt""#)
    }

    func testStoppingOthersIsSilent() {
        let runs = [run(site)]
        for text in ["kill 99", "kill -0 4242", "kill -l", "kill %1", "kill $PID", "kill $(lsof -ti:3000)", "lsof -i:5180", "pkill -f godot",
                     "killall vite", "lsof -i:5180; kill 99", "ssh host 'kill 4242'"] {
            assertSilent(text, runs)
        }
        assertSilent("kill 4242", [run(site, external: true)])
        assertSilent("kill 4242", [run(site, phase: .stopped)])
    }

    // MARK: Встроенный браузер и ответ

    func testPreviewStart() {
        func preview(_ input: [String: Any]) -> Hook.Verdict? {
            hook().judge(tool: "mcp__Claude_Browser__preview_start", input: input, folder: root + "/shop")
        }
        guard case .deny(let reason)? = preview(["name": "site"]) else { return XCTFail("пропущено") }
        XCTAssertTrue(reason.contains(#""id":"site""#)); XCTAssertTrue(reason.contains("http://localhost:5180"))
        guard case .remind? = preview(["name": "docs"]) else { return XCTFail("нет напоминания") }
        XCTAssertNil(preview(["name": "attach"]))
        XCTAssertNil(preview(["name": "missing"]))
        XCTAssertNil(preview(["url": "http://localhost:5180"]))
    }

    func testReplyFormat() throws {
        func reply(_ text: String) throws -> [String: Any]? {
            let input: [String: Any] = ["hook_event_name": "PreToolUse", "tool_name": "Bash", "cwd": root + "/shop/site", "tool_input": ["command": text]]
            guard let data = hook().reply(to: try JSONSerialization.data(withJSONObject: input)) else { return nil }
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])["hookSpecificOutput"] as? [String: Any]
        }
        let deny = try XCTUnwrap(reply("npm run dev"))
        XCTAssertEqual(deny["hookEventName"] as? String, "PreToolUse")
        XCTAssertEqual(deny["permissionDecision"] as? String, "deny")
        XCTAssertNotNil(deny["permissionDecisionReason"] as? String)
        let note = try XCTUnwrap(reply("npm run preview"))
        XCTAssertNil(note["permissionDecision"], "напоминание не должно выдавать разрешение за пользователя")
        XCTAssertNotNil(note["additionalContext"] as? String)
        XCTAssertNil(try reply("ls"))
        XCTAssertNil(hook().reply(to: Data("мусор".utf8)))
        XCTAssertNil(hook().reply(to: Data()))
    }

    func testBrokenShellDoesNotCrash() {
        for text in ["'", "\"", "$(", "`", "((", "a <<", "a <<E", "\\", "kill", "kill -s", "npm", "npm --prefix", "cd", "env", "timeout", "xargs", "pkill", ")", "&&"] {
            _ = judge(text)
        }
    }
}
