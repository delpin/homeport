import Foundation

/// Рабочая папка репозитория: основная или worktree.
public struct GitPlace: Codable, Equatable, Identifiable, Sendable {
    public var path: String
    /// nil — открыт отдельный коммит, а не ветка.
    public var branch: String?
    public var head: String
    /// Основная папка репозитория: её нельзя удалить.
    public var isMain: Bool
    public var changed = 0
    public var upstream: String?
    public var ahead = 0
    public var behind = 0
    public var locked: String?
    public var missing = false
    public var id: String { path }
    public var title: String { branch ?? L("commit \(head.prefix(7))", "коммит \(head.prefix(7))", "提交 \(head.prefix(7))") }
}

public struct GitState: Codable, Equatable, Sendable {
    /// Папка, в которой лежит сам проект.
    public var here: GitPlace
    public var worktrees: [GitPlace]
    /// Куда git складывает общее: основная папка репозитория.
    public var mainRoot: String
    public func place(_ path: String?) -> GitPlace? { path == nil ? here : worktrees.first { $0.path == path } }
}

public struct GitBranch: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    /// origin/имя, если местной ветки ещё нет.
    public var remote: String?
    /// В какой папке открыта.
    public var openIn: String?
    public var id: String { remote ?? name }
}

public struct GitChange: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case new, conflict, deleted, renamed, modified }
    public var path: String
    public var status: Status
    /// Похоже на секрет: такое легко закоммитить не глядя.
    public var secret: Bool
    public var id: String { path }
}

/// Действие из окна. Лишние поля пусты.
public struct GitOp: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case `switch`, commit, push, pull, install, addWorktree, removeWorktree }
    public var kind: Kind
    public var branch: GitBranch?
    public var message: String?
    public var push: Bool?
    /// Для нового worktree: имя новой ветки и от чего её отвести.
    public var newBranch: String?
    public var base: String?
    public var name: String?
    public var copyEnv: Bool?
    public var install: Bool?
    public init(_ kind: Kind, branch: GitBranch? = nil, message: String? = nil, push: Bool? = nil, newBranch: String? = nil,
                base: String? = nil, name: String? = nil, copyEnv: Bool? = nil, install: Bool? = nil) {
        self.kind = kind; self.branch = branch; self.message = message; self.push = push; self.newBranch = newBranch
        self.base = base; self.name = name; self.copyEnv = copyEnv; self.install = install
    }
}

/// Что выполнит действие: название, строка для лога, сама строка zsh и её переменные.
struct GitPlan {
    var title: String
    var shown: String
    var line: String
    var folder: String
    var env: [String: String] = [:]
}

enum Git {
    static func run(_ args: [String], in folder: String, timeout: TimeInterval = 20) -> (code: Int32, out: String, err: String) {
        let process = Process(), out = Pipe(), err = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder] + args
        var env = Paths.childEnvironment(marker: "git", port: nil)
        env[Marker.key] = nil
        env["LC_ALL"] = "C"
        env["GIT_OPTIONAL_LOCKS"] = "0" // не мешаем git, который работает рядом
        env["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err
        // Каналы закрываем сами: поток-наблюдатель вечный, и без этого они копятся до предела открытых файлов.
        defer { for end in [out.fileHandleForReading, err.fileHandleForReading, out.fileHandleForWriting, err.fileHandleForWriting] { try? end.close() } }
        do { try process.run() } catch { return (-1, "", error.localizedDescription) }
        let killer = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        var errData = Data()
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) { errData = err.fileHandleForReading.readDataToEndOfFile() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        killer.cancel()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self), String(decoding: errData, as: UTF8.self))
    }

    static func real(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// nil — папка не в репозитории.
    static func state(of folder: String) -> GitState? {
        let top = run(["rev-parse", "--show-toplevel"], in: folder)
        guard top.code == 0 else { return nil }
        let root = top.out.trimmingCharacters(in: .newlines)
        var places = parseWorktrees(run(["worktree", "list", "--porcelain", "-z"], in: folder).out)
        for index in places.indices {
            if !FileManager.default.fileExists(atPath: places[index].path) { places[index].missing = true; continue }
            fill(&places[index])
        }
        guard let main = places.first, let here = places.first(where: { real($0.path) == real(root) }) else { return nil }
        return GitState(here: here, worktrees: places.filter { $0.path != here.path }, mainRoot: main.path)
    }

    static func parseWorktrees(_ text: String) -> [GitPlace] {
        var places: [GitPlace] = []
        for block in text.components(separatedBy: "\0\0") {
            var path: String?, head = "", branch: String?, locked: String?, bare = false
            for line in block.split(separator: "\0") {
                let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
                switch parts.first {
                case "worktree": path = parts.last
                case "HEAD": head = parts.last ?? ""
                case "branch": branch = parts.last.map { $0.replacingOccurrences(of: "refs/heads/", with: "") }
                case "locked": locked = parts.count > 1 ? parts[1] : ""
                case "bare": bare = true
                default: break
                }
            }
            if let path, !bare { places.append(GitPlace(path: path, branch: branch, head: head, isMain: places.isEmpty, locked: locked)) }
        }
        return places
    }

    private static func fill(_ place: inout GitPlace) {
        let status = run(["status", "--porcelain=v2", "--branch", "-z"], in: place.path)
        guard status.code == 0 else { return }
        var skipNext = false
        for item in status.out.split(separator: "\0") {
            if skipNext { skipNext = false; continue }
            if item.hasPrefix("# branch.upstream ") { place.upstream = String(item.dropFirst(18)) }
            else if item.hasPrefix("# branch.ab ") {
                let numbers = item.dropFirst(12).split(separator: " ").compactMap { Int($0) }
                if numbers.count == 2 { place.ahead = numbers[0]; place.behind = -numbers[1] }
            } else if !item.hasPrefix("#") {
                place.changed += 1
                skipNext = item.hasPrefix("2 ") // у переименования следом идёт прежнее имя
            }
        }
    }

    static func changes(in folder: String) throws -> [GitChange] {
        let status = run(["status", "--porcelain=v1", "-z", "--untracked-files=all"], in: folder)
        guard status.code == 0 else { throw HomeportError(status.err) }
        var out: [GitChange] = []
        var skipNext = false
        for item in status.out.split(separator: "\0") {
            if skipNext { skipNext = false; continue }
            let code = String(item.prefix(2)), path = String(item.dropFirst(3))
            skipNext = code.contains("R") || code.contains("C")
            let kind: GitChange.Status = code == "??" ? .new : code.contains("U") || code == "AA" || code == "DD" ? .conflict
                : code.contains("D") ? .deleted : code.contains("R") ? .renamed : code.contains("A") ? .new : .modified
            out.append(GitChange(path: path, status: kind, secret: kind != .deleted && looksSecret(path)))
        }
        return out
    }

    static func looksSecret(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        if name.hasSuffix(".example") || name.hasSuffix(".sample") || name.hasSuffix(".template") { return false }
        return name == ".env" || name.hasPrefix(".env.") || [".pem", ".p12", ".key", ".keystore", ".jks"].contains { name.hasSuffix($0) }
            || ["id_rsa", "id_ed25519", "credentials.json", ".npmrc", ".netrc"].contains(name)
    }

    static func branches(in folder: String) throws -> [GitBranch] {
        let format = "%(refname)%09%(worktreepath)%09%(symref)"
        let refs = run(["for-each-ref", "--sort=-committerdate", "--format=\(format)", "refs/heads", "refs/remotes"], in: folder)
        guard refs.code == 0 else { throw HomeportError(refs.err) }
        var local: [GitBranch] = [], remote: [GitBranch] = []
        for line in refs.out.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, parts[2].isEmpty else { continue }
            if parts[0].hasPrefix("refs/heads/") {
                local.append(GitBranch(name: String(parts[0].dropFirst(11)), openIn: parts[1].isEmpty ? nil : parts[1]))
            } else {
                let full = String(parts[0].dropFirst(13)) // origin/feature/x
                guard let slash = full.firstIndex(of: "/") else { continue }
                remote.append(GitBranch(name: String(full[full.index(after: slash)...]), remote: full))
            }
        }
        let known = Set(local.map(\.name))
        return local + remote.filter { !known.contains($0.name) }
    }

    /// Коммиты без ветки пропадут вместе с worktree.
    static func headIsKept(in folder: String) -> Bool {
        !run(["for-each-ref", "--contains", "HEAD", "--count=1", "--format=%(refname)"], in: folder).out.isEmpty
    }

    static func installLine(in folder: String) -> String? {
        guard let json = PackageFile.read(folder) else { return nil }
        let (manager, reason) = PackageFile.manager(for: folder, json: json)
        switch manager {
        case "npm": return reason.hasSuffix(".json") && !reason.contains("package.json") ? "npm ci" : "npm install"
        case "pnpm", "yarn", "bun": return "\(manager) install --frozen-lockfile"
        default: return nil
        }
    }

    /// Папку с worktree прячем от git местным правилом: иначе «закоммитить всё» утащит её в коммит.
    private static let hideWorktrees = """
    git check-ignore -q .claude/worktrees/x || { mkdir -p "$(git rev-parse --git-common-dir)/info" && \
    echo '/.claude/worktrees/' >> "$(git rev-parse --git-common-dir)/info/exclude"; }
    """

    /// Собирает действие. Имена и сообщения уходят переменными, поэтому кавычки в них безопасны.
    static func plan(_ op: GitOp, state: GitState, place: GitPlace, projectFolder: String, install: String?) throws -> GitPlan {
        func pushLine() throws -> String {
            guard place.branch != nil else { throw HomeportError(L(
                "A detached commit is checked out, not a branch: there is nothing to push",
                "Открыт отдельный коммит, а не ветка: пушить нечего",
                "当前检出的是单独的提交而不是分支：没有可推送的内容")) }
            return place.upstream == nil ? "git push -u origin HEAD" : "git push"
        }
        func text(_ value: String?, _ message: String) throws -> String {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { throw HomeportError(message) }
            return value
        }
        func switchLine(_ branch: GitBranch) -> (String, [String: String]) {
            branch.remote == nil ? ("git switch \"$BRANCH\"", ["BRANCH": branch.name])
                : ("git switch --track \"$REMOTE\"", ["REMOTE": branch.remote!])
        }

        switch op.kind {
        case .push:
            let line = try pushLine()
            return GitPlan(title: "Push", shown: line, line: line, folder: place.path)

        case .pull:
            guard place.upstream != nil else { throw HomeportError(L(
                "Branch “\(place.title)” has no upstream, there is nowhere to pull from",
                "У ветки «\(place.title)» нет пары на сервере, пулить неоткуда",
                "分支“\(place.title)”没有对应的远程分支，无法拉取")) }
            let line = "git pull --ff-only"
            return GitPlan(title: "Pull", shown: line, line: line, folder: place.path)

        case .commit, .switch:
            var lines: [String] = [], shown: [String] = [], env: [String: String] = [:], title: [String] = []
            if op.kind == .commit || op.message != nil {
                guard place.branch != nil else { throw HomeportError(L(
                    "A detached commit is checked out, not a branch: switch to a branch first",
                    "Открыт отдельный коммит, а не ветка: сначала перейдите на ветку",
                    "当前检出的是单独的提交而不是分支：请先切换到某个分支")) }
                let message = try text(op.message, L("Describe what changed", "Напишите, что изменилось", "请说明改动内容"))
                env["MESSAGE"] = message
                lines += [hideWorktrees, "git add -A", "git commit -m \"$MESSAGE\""]
                shown += ["git add -A", "git commit -m \"\(message)\""]
                title.append(L("Commit", "Коммит", "提交"))
                if op.push == true { let push = try pushLine(); lines.append(push); shown.append(push); title.append("push") }
            }
            if op.kind == .switch {
                guard let branch = op.branch else { throw HomeportError(L("Choose a branch", "Выберите ветку", "请选择分支")) }
                if let folder = branch.openIn, folder != place.path {
                    throw HomeportError(L(
                        "Branch “\(branch.name)” is already checked out in \(shortPath(folder))",
                        "Ветка «\(branch.name)» уже открыта в \(shortPath(folder))",
                        "分支“\(branch.name)”已在 \(shortPath(folder)) 中检出"))
                }
                let (line, extra) = switchLine(branch)
                lines.append(line); env.merge(extra) { $1 }
                shown.append("git switch \(branch.name)")
                title.append(L("\(title.isEmpty ? "Switch" : "switch") to \(branch.name)",
                               "\(title.isEmpty ? "Переход" : "переход") на \(branch.name)",
                               "切换到 \(branch.name)"))
            }
            return GitPlan(title: title.joined(separator: L(", ", ", ", "，")), shown: shown.joined(separator: " && "),
                           line: lines.joined(separator: " && "), folder: place.path, env: env)

        case .install:
            guard let line = install ?? installLine(in: projectFolder) else {
                throw HomeportError(L(
                    "Don’t know how to install dependencies: there is no package.json. You can set the command in the project settings",
                    "Не понял, как ставить зависимости: нет package.json. Команду можно задать в настройках проекта",
                    "不知道如何安装依赖：没有 package.json。可以在项目设置中指定命令"))
            }
            return GitPlan(title: L("Dependencies", "Зависимости", "依赖"), shown: line, line: line, folder: projectFolder)

        case .addWorktree:
            let name = try text(op.name, L("Give the worktree a name", "Дайте worktree имя", "请为 worktree 命名"))
            guard name.range(of: "^[\\p{L}\\p{N}][\\p{L}\\p{N}._-]*$", options: .regularExpression) != nil else {
                throw HomeportError(L(
                    "A folder name may contain letters, digits, dots, hyphens and underscores",
                    "В имени папки можно буквы, цифры, точку, дефис и подчёркивание",
                    "文件夹名称只能包含字母、数字、点、连字符和下划线"))
            }
            let target = state.mainRoot + "/.claude/worktrees/" + name
            guard !FileManager.default.fileExists(atPath: target) else { throw HomeportError(L(
                "Folder “\(shortPath(target))” already exists",
                "Папка «\(shortPath(target))» уже есть",
                "文件夹“\(shortPath(target))”已存在")) }
            var env = ["TARGET": target]
            var lines = [hideWorktrees], shown: [String] = []
            if let new = op.newBranch {
                let new = try text(new, L("Give the branch a name", "Дайте ветке имя", "请为分支命名"))
                guard run(["check-ref-format", "--branch", new], in: state.mainRoot).code == 0 else {
                    throw HomeportError(L("Git will not accept this branch name: “\(new)”", "Git не примет такое имя ветки: «\(new)»", "Git 不接受这个分支名：“\(new)”"))
                }
                env["BRANCH"] = new; env["BASE"] = try text(op.base, L("Choose what to branch from", "Выберите, от чего отвести ветку", "请选择从哪个分支创建"))
                lines.append("git worktree add --no-track -b \"$BRANCH\" \"$TARGET\" \"$BASE\"")
                shown.append("git worktree add -b \(new) \(shortPath(target)) \(env["BASE"]!)")
            } else {
                guard let branch = op.branch else { throw HomeportError(L("Choose a branch", "Выберите ветку", "请选择分支")) }
                if let folder = branch.openIn { throw HomeportError(L(
                    "Branch “\(branch.name)” is already checked out in \(shortPath(folder))",
                    "Ветка «\(branch.name)» уже открыта в \(shortPath(folder))",
                    "分支“\(branch.name)”已在 \(shortPath(folder)) 中检出")) }
                env["BRANCH"] = branch.name
                if let remote = branch.remote {
                    env["REMOTE"] = remote
                    lines.append("git worktree add --track -b \"$BRANCH\" \"$TARGET\" \"$REMOTE\"")
                } else { lines.append("git worktree add \"$TARGET\" \"$BRANCH\"") }
                shown.append("git worktree add \(shortPath(target)) \(branch.name)")
            }
            if op.copyEnv == true {
                // Файлы .env git не хранит, а без них проект в новой папке не запустится.
                lines.append("""
                { git ls-files -z --others --ignored --exclude-standard -- '.env' '.env.*' ':(glob)**/.env' ':(glob)**/.env.*' | \
                while IFS= read -r -d '' file; do case "$file" in *node_modules/*|.claude/worktrees/*) continue;; esac; \
                [[ -f "$file" ]] || continue; mkdir -p "$TARGET/${file:h}" && cp -p "$file" "$TARGET/$file" && echo "\(L("Copied", "Скопирован", "已复制")) $file"; done; true; }
                """)
                shown.append(L("copy .env", "скопировать .env", "复制 .env"))
            }
            if op.install == true, let line = install ?? installLine(in: projectFolder) {
                env["INNER"] = try mapped(projectFolder, from: state.here.path, to: target)
                lines.append("cd \"$INNER\""); lines.append(line); shown.append(line)
            }
            return GitPlan(title: L(
                "New worktree \(name)",
                "Новый worktree \(name)",
                "新建 worktree \(name)"), shown: shown.joined(separator: " && "), line: lines.joined(separator: " && "),
                           folder: state.mainRoot, env: env)

        case .removeWorktree:
            guard !place.isMain, place.path != state.here.path else { throw HomeportError(L(
                "The main folder cannot be removed",
                "Основную папку удалить нельзя",
                "主文件夹不能删除")) }
            if let reason = place.locked {
                throw HomeportError(L("The worktree is locked", "Worktree закреплён", "worktree 已锁定") + (reason.isEmpty ? "" : L(": ", ": ", "：") + reason)
                    + L(". Unlock it: git worktree unlock", ". Снимите закрепление: git worktree unlock", "。解除锁定：git worktree unlock"))
            }
            if place.changed > 0 { throw HomeportError(L(
                "Uncommitted files in the worktree: \(place.changed). Commit them first",
                "В worktree незакоммиченные файлы: \(place.changed). Сначала закоммитьте их",
                "worktree 中有未提交的文件：\(place.changed) 个，请先提交")) }
            if place.branch == nil, !place.missing, !headIsKept(in: place.path) {
                throw HomeportError(L(
                    "The commits in this worktree belong to no branch and would be lost. Create a branch for them first",
                    "Коммиты этого worktree не входят ни в одну ветку и пропадут. Сначала создайте для них ветку",
                    "此 worktree 中的提交不属于任何分支，删除后会丢失。请先为它们创建分支"))
            }
            // Без --force: если git откажет, внутри есть что терять.
            let line = "git worktree remove \"$TARGET\""
            return GitPlan(title: L("Remove worktree", "Удаление worktree", "删除 worktree") + " " + (place.path as NSString).lastPathComponent,
                           shown: "git worktree remove \(shortPath(place.path))", line: line, folder: state.mainRoot, env: ["TARGET": place.path])
        }
    }

    /// Та же папка внутри другого worktree.
    static func mapped(_ folder: String, from root: String, to place: String) throws -> String {
        let folder = real(folder), root = real(root)
        if folder == root { return place }
        guard folder.hasPrefix(root + "/") else { return folder } // лежит вне репозитория, у worktree её нет
        return place + folder.dropFirst(root.count)
    }
}

/// Следит за репозиториями, пока кто-то смотрит.
final class GitWatcher {
    private let lock = NSLock()
    private var states: [String: GitState] = [:]
    private var checkedAt: [String: Date] = [:]
    private var took: [String: TimeInterval] = [:]

    func state(_ folder: String) -> GitState? { lock.lock(); defer { lock.unlock() }; return states[folder] }

    @discardableResult
    func refresh(_ folder: String) -> GitState? {
        let began = Date()
        let new = Git.state(of: folder)
        lock.lock(); defer { lock.unlock() }
        states[folder] = new
        checkedAt[folder] = Date()
        took[folder] = Date().timeIntervalSince(began)
        return new
    }

    /// Большой репозиторий проверяем реже: на git уходит не больше двадцатой доли времени.
    func isDue(_ folder: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let at = checkedAt[folder] else { return true }
        return Date().timeIntervalSince(at) > max(4, (took[folder] ?? 0) * 20)
    }

    func age(_ folder: String) -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return checkedAt[folder].map { Date().timeIntervalSince($0) } ?? .infinity
    }
}
