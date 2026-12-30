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
    public var title: String { branch ?? "коммит \(head.prefix(7))" }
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
    public var path: String
    public var status: String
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
            let word = code == "??" ? "новый" : code.contains("U") || code == "AA" || code == "DD" ? "конфликт"
                : code.contains("D") ? "удалён" : code.contains("R") ? "переименован" : code.contains("A") ? "новый" : "изменён"
            out.append(GitChange(path: path, status: word, secret: word != "удалён" && looksSecret(path)))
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
            guard place.branch != nil else { throw HomeportError("Открыт отдельный коммит, а не ветка: пушить нечего") }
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
            guard place.upstream != nil else { throw HomeportError("У ветки «\(place.title)» нет пары на сервере, пулить неоткуда") }
            let line = "git pull --ff-only"
            return GitPlan(title: "Pull", shown: line, line: line, folder: place.path)

        case .commit, .switch:
            var lines: [String] = [], shown: [String] = [], env: [String: String] = [:], title: [String] = []
            if op.kind == .commit || op.message != nil {
                guard place.branch != nil else { throw HomeportError("Открыт отдельный коммит, а не ветка: сначала перейдите на ветку") }
                let message = try text(op.message, "Напишите, что изменилось")
                env["MESSAGE"] = message
                lines += [hideWorktrees, "git add -A", "git commit -m \"$MESSAGE\""]
                shown += ["git add -A", "git commit -m «\(message)»"]
                title.append("Коммит")
                if op.push == true { let push = try pushLine(); lines.append(push); shown.append(push); title.append("push") }
            }
            if op.kind == .switch {
                guard let branch = op.branch else { throw HomeportError("Выберите ветку") }
                if let folder = branch.openIn, folder != place.path {
                    throw HomeportError("Ветка «\(branch.name)» уже открыта в \(shortPath(folder))")
                }
                let (line, extra) = switchLine(branch)
                lines.append(line); env.merge(extra) { $1 }
                shown.append("git switch \(branch.name)")
                title.append(title.isEmpty ? "Переход на \(branch.name)" : "переход на \(branch.name)")
            }
            return GitPlan(title: title.joined(separator: ", "), shown: shown.joined(separator: " && "),
                           line: lines.joined(separator: " && "), folder: place.path, env: env)

        case .install:
            guard let line = install ?? installLine(in: projectFolder) else {
                throw HomeportError("Не понял, как ставить зависимости: нет package.json. Команду можно задать в настройках проекта")
            }
            return GitPlan(title: "Зависимости", shown: line, line: line, folder: projectFolder)

        case .addWorktree:
            let name = try text(op.name, "Дайте worktree имя")
            guard name.range(of: "^[\\p{L}\\p{N}][\\p{L}\\p{N}._-]*$", options: .regularExpression) != nil else {
                throw HomeportError("В имени папки можно буквы, цифры, точку, дефис и подчёркивание")
            }
            let target = state.mainRoot + "/.claude/worktrees/" + name
            guard !FileManager.default.fileExists(atPath: target) else { throw HomeportError("Папка «\(shortPath(target))» уже есть") }
            var env = ["TARGET": target]
            var lines = [hideWorktrees], shown: [String] = []
            if let new = op.newBranch {
                let new = try text(new, "Дайте ветке имя")
                guard run(["check-ref-format", "--branch", new], in: state.mainRoot).code == 0 else {
                    throw HomeportError("Git не примет такое имя ветки: «\(new)»")
                }
                env["BRANCH"] = new; env["BASE"] = try text(op.base, "Выберите, от чего отвести ветку")
                lines.append("git worktree add --no-track -b \"$BRANCH\" \"$TARGET\" \"$BASE\"")
                shown.append("git worktree add -b \(new) \(shortPath(target)) \(env["BASE"]!)")
            } else {
                guard let branch = op.branch else { throw HomeportError("Выберите ветку") }
                if let folder = branch.openIn { throw HomeportError("Ветка «\(branch.name)» уже открыта в \(shortPath(folder))") }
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
                [[ -f "$file" ]] || continue; mkdir -p "$TARGET/${file:h}" && cp -p "$file" "$TARGET/$file" && echo "Скопирован $file"; done; true; }
                """)
                shown.append("скопировать .env")
            }
            if op.install == true, let line = install ?? installLine(in: projectFolder) {
                env["INNER"] = try mapped(projectFolder, from: state.here.path, to: target)
                lines.append("cd \"$INNER\""); lines.append(line); shown.append(line)
            }
            return GitPlan(title: "Новый worktree \(name)", shown: shown.joined(separator: " && "), line: lines.joined(separator: " && "),
                           folder: state.mainRoot, env: env)

        case .removeWorktree:
            guard !place.isMain, place.path != state.here.path else { throw HomeportError("Основную папку удалить нельзя") }
            if let reason = place.locked {
                throw HomeportError("Worktree закреплён" + (reason.isEmpty ? "" : ": \(reason)") + ". Снимите закрепление: git worktree unlock")
            }
            if place.changed > 0 { throw HomeportError("В worktree незакоммиченные файлы: \(place.changed). Сначала закоммитьте их") }
            if place.branch == nil, !place.missing, !headIsKept(in: place.path) {
                throw HomeportError("Коммиты этого worktree не входят ни в одну ветку и пропадут. Сначала создайте для них ветку")
            }
            // Без --force: если git откажет, внутри есть что терять.
            let line = "git worktree remove \"$TARGET\""
            return GitPlan(title: "Удаление worktree \((place.path as NSString).lastPathComponent)",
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
