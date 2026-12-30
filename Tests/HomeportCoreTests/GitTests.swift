import XCTest
@testable import HomeportCore

/// Временный репозиторий с временным «сервером»: настоящие репозитории проверки не трогают.
final class GitTests: XCTestCase {
    var root: String!
    var repo: String { root + "/repo" }
    var engine: Engine!
    var project: Project!

    override func setUpWithError() throws {
        _ = EngineTests.home; Language.process = .ru
        try? FileManager.default.removeItem(atPath: EngineTests.home)
        root = Git.real(NSTemporaryDirectory()) + "/homeport-git-\(newID())"
        try sh("""
        mkdir -p "\(root!)" && cd "\(root!)" && git init -q --bare -b main origin.git && git clone -q origin.git repo 2>/dev/null && cd repo
        git config user.name Проба && git config user.email proba@example.com
        mkdir app && echo '{"scripts":{"start":"python3 -m http.server"}}' > app/package.json && printf '.env\\nnode_modules\\n' > .gitignore
        git add -A && git commit -qm начало && git push -qu origin HEAD && git branch feature/a && echo SECRET=1 > app/.env
        """)
        engine = try Engine()
        engine.startTicking()
        project = try engine.save(project: Project(name: "П", folder: repo + "/app", commands: [
            Command(title: "Сервер", run: "python3 -m http.server {port} --bind 127.0.0.1", port: FreePort.random()!)], install: "echo поставлено > installed.txt"))
        engine.refreshGit(olderThan: 0)
    }
    override func tearDown() {
        engine.stopAll()
        _ = wait { self.engine.isIdle }
        try? FileManager.default.removeItem(atPath: root)
    }

    @discardableResult
    private func sh(_ line: String) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-ec", line]
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, line)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func wait(_ seconds: Double = 12, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() { if Date() > end { return false }; usleep(50_000) }
        return true
    }
    private func git() -> GitState { engine.refreshGit(olderThan: 0); return engine.snapshot().projects[0].git! }
    private func perform(_ op: GitOp, place: String? = nil) throws -> Phase? {
        let run = try engine.perform(op, project: project.id, place: place)
        XCTAssertTrue(wait { !(self.engine.run(run.id)?.phase.isActive ?? false) })
        let phase = engine.run(run.id)?.phase
        if phase != .done { print(LogFile.read(run.logPath, from: -1)?.text ?? "") }
        return phase
    }

    func testCommitAndPushEverything() throws {
        try sh("cd '\(repo)' && echo 1 > 'новый файл.txt' && echo 2 >> .gitignore")
        XCTAssertEqual(git().here.changed, 2)
        XCTAssertEqual(try engine.changes(project.id, place: nil).map(\.path).sorted(), [".gitignore", "новый файл.txt"])
        // Кавычки и подстановки в сообщении остаются текстом.
        let message = "Правка \"раз\" $(touch взлом) `два`"
        XCTAssertEqual(try perform(GitOp(.commit, message: message, push: true)), .done)
        XCTAssertEqual(try sh("cd '\(root!)/origin.git' && git log -1 --format=%s main"), message)
        let state = git()
        XCTAssertEqual(state.here.changed, 0); XCTAssertEqual(state.here.ahead, 0)
    }

    func testCommitWithoutPushThenPush() throws {
        try sh("cd '\(repo)' && echo 1 > a")
        XCTAssertThrowsError(try engine.perform(GitOp(.commit, message: "  "), project: project.id, place: nil))
        XCTAssertEqual(try perform(GitOp(.commit, message: "a")), .done)
        XCTAssertEqual(git().here.ahead, 1)
        XCTAssertEqual(try perform(GitOp(.push)), .done)
        XCTAssertEqual(git().here.ahead, 0)
    }

    func testSwitchCommitsFirstAndNewBranchGetsUpstream() throws {
        let branch = try XCTUnwrap(engine.branches(project.id).first { $0.name == "feature/a" })
        try sh("cd '\(repo)' && echo 1 > a")
        XCTAssertEqual(try perform(GitOp(.switch, branch: branch, message: "до перехода", push: true)), .done)
        XCTAssertEqual(git().here.branch, "feature/a")
        XCTAssertEqual(try sh("cd '\(root!)/origin.git' && git log -1 --format=%s main"), "до перехода")
        XCTAssertNil(git().here.upstream)
        try sh("cd '\(repo)' && echo 1 > b")
        XCTAssertEqual(try perform(GitOp(.commit, message: "b", push: true)), .done)
        XCTAssertEqual(git().here.upstream, "origin/feature/a")
    }

    func testPullTakesNewsAndRefusesDivergence() throws {
        try sh("cd '\(root!)' && git clone -q origin.git other && cd other && git config user.name x && git config user.email x@example.com && echo 1 > с-сервера && git add -A && git commit -qm x && git push -q")
        XCTAssertEqual(try perform(GitOp(.pull)), .done)
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo + "/с-сервера"))
        try sh("cd '\(root!)/other' && echo 2 > ещё && git add -A && git commit -qm y && git push -q; cd '\(repo)' && echo 3 > своё && git add -A && git commit -qm z")
        XCTAssertEqual(try perform(GitOp(.pull)), .failed)
        XCTAssertEqual(git().here.changed, 0, "неудачный pull не оставляет полуслияния")
    }

    func testWorktreeLifeCycle() throws {
        XCTAssertEqual(try perform(GitOp(.addWorktree, newBranch: "feature/b", base: "main", name: "feature-b", copyEnv: true, install: true)), .done)
        let tree = repo + "/.claude/worktrees/feature-b"
        let place = try XCTUnwrap(git().worktrees.first)
        XCTAssertEqual(place.path, tree); XCTAssertEqual(place.branch, "feature/b"); XCTAssertNil(place.upstream)
        XCTAssertEqual(try String(contentsOfFile: tree + "/app/.env", encoding: .utf8), "SECRET=1\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: tree + "/app/installed.txt"))
        XCTAssertEqual(git().here.changed, 0, "worktree не должен попасть в «закоммитить всё» основной папки")

        // Та же команда в двух папках: порт один, поэтому во второй нужен свой.
        let command = project.commands[0]
        let main = try engine.start(command.id)
        XCTAssertTrue(wait { self.engine.run(main.id)?.phase == .up })
        XCTAssertThrowsError(try engine.start(command.id, place: tree)) { XCTAssertEqual(($0 as? PortBusy)?.holder.owner, "П: Сервер") }
        let other = try engine.start(command.id, place: tree, extra: true)
        XCTAssertTrue(wait { self.engine.run(other.id)?.phase == .up })
        XCTAssertEqual(ProcessTable.folder(engine.run(other.id)!.leader.pid), tree + "/app")
        XCTAssertEqual(engine.snapshot().projects[0].activeCount(in: tree), 1)
        XCTAssertThrowsError(try engine.perform(GitOp(.removeWorktree), project: project.id, place: tree), "команда работает")
        try engine.stop(run: other.id)
        XCTAssertTrue(wait { self.engine.run(other.id) == nil })

        XCTAssertThrowsError(try engine.perform(GitOp(.removeWorktree), project: project.id, place: tree), "installed.txt не закоммичен")
        try sh("rm '\(tree)/app/installed.txt'")
        XCTAssertEqual(try perform(GitOp(.removeWorktree), place: tree), .done)
        XCTAssertTrue(git().worktrees.isEmpty)
        XCTAssertEqual(try sh("cd '\(repo)' && git branch --list feature/b --format='%(refname:short)'"), "feature/b", "ветка остаётся")
    }

    func testRemovalKeepsWhatWouldBeLost() throws {
        XCTAssertThrowsError(try engine.perform(GitOp(.removeWorktree), project: project.id, place: nil), "основная папка")
        try sh("cd '\(repo)' && git worktree add -q --detach '\(root!)/снаружи' && cd '\(root!)/снаружи' && echo 1 > x && git add -A && git commit -qm потеряшка")
        let place = try XCTUnwrap(git().worktrees.first)
        XCTAssertThrowsError(try engine.perform(GitOp(.removeWorktree), project: project.id, place: place.path)) {
            XCTAssertTrue($0.localizedDescription.contains("ни в одну ветку"))
        }
        try sh("cd '\(repo)' && git worktree lock '\(place.path)' --reason нужен")
        _ = git()
        XCTAssertThrowsError(try engine.perform(GitOp(.removeWorktree), project: project.id, place: place.path)) {
            XCTAssertTrue($0.localizedDescription.contains("нужен"))
        }
    }

    func testEndlessWatchingLeaksNoFiles() {
        // Как в службе: вечный поток, у которого пул освобождения сам не опустошается.
        func openFiles() -> Int { (0..<4096).filter { fcntl(Int32($0), F_GETFD) != -1 }.count }
        let before = openFiles(), done = DispatchSemaphore(value: 0), folder = repo
        var after = 0
        Thread.detachNewThread {
            for _ in 0..<40 { _ = Git.run(["rev-parse", "HEAD"], in: folder) }
            after = openFiles()
            done.signal()
        }
        done.wait()
        XCTAssertLessThan(after, before + 10)
    }

    func testSecretsAreMarked() {
        XCTAssertTrue(Git.looksSecret("apps/.env.local")); XCTAssertTrue(Git.looksSecret("cert/key.pem"))
        XCTAssertFalse(Git.looksSecret(".env.example")); XCTAssertFalse(Git.looksSecret("src/environment.ts"))
    }

    func testInstallLineFollowsLock() throws {
        XCTAssertEqual(Git.installLine(in: repo + "/app"), "npm install")
        try sh("touch '\(repo)/pnpm-lock.yaml'")
        XCTAssertEqual(Git.installLine(in: repo + "/app"), "pnpm install --frozen-lockfile")
        try sh("rm '\(repo)/pnpm-lock.yaml'; touch '\(repo)/app/package-lock.json'")
        XCTAssertEqual(Git.installLine(in: repo + "/app"), "npm ci")
    }
}
