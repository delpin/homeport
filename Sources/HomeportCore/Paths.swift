import Foundation

public enum Paths {
    /// HOMEPORT_HOME нужен проверкам: у них свой список и своя служба.
    public static let home: URL = {
        if let custom = ProcessInfo.processInfo.environment["HOMEPORT_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Homeport", isDirectory: true)
    }()
    public static var socket: String { home.appendingPathComponent("daemon.sock").path }
    public static var lock: String { home.appendingPathComponent("daemon.lock").path }
    public static var daemonLog: String { home.appendingPathComponent("daemon.log").path }
    public static var projects: URL { home.appendingPathComponent("projects.json") }
    public static var runs: URL { home.appendingPathComponent("runs.json") }
    public static var logs: URL { home.appendingPathComponent("logs", isDirectory: true) }

    public static func prepare() throws {
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        chmod(home.path, 0o700)
    }

    /// Программа из Finder не получает PATH из терминала, поэтому собираем его сами.
    public static func childEnvironment(marker: String, port: Int?) -> [String: String] {
        let mine = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        var env: [String: String] = [
            "HOME": home, "USER": NSUserName(), "LOGNAME": NSUserName(), "SHELL": "/bin/zsh",
            "LANG": language, "TERM": "xterm-256color", "TMPDIR": NSTemporaryDirectory(),
            "PATH": searchPath, Marker.key: Marker.value(run: marker),
        ]
        if let agent = mine["SSH_AUTH_SOCK"] { env["SSH_AUTH_SOCK"] = agent }
        if let port { env["PORT"] = String(port) }
        return env
    }

    /// Первым идёт mise: его ссылки сами выбирают версию под папку проекта. Дальше PATH из терминала, там nvm, fnm, volta и прочие.
    static let searchPath: String = {
        let home = NSHomeDirectory()
        var seen = Set<String>()
        return (["\(home)/.local/share/mise/shims"] + terminalPath()
            + ["\(home)/.local/bin", "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "\(home)/.bun/bin",
               "/usr/bin", "/bin", "/usr/sbin", "/sbin"])
            .filter { $0.hasPrefix("/") && seen.insert($0).inserted }.joined(separator: ":")
    }()

    private static let language: String = {
        let name = String(Locale.current.identifier.prefix { $0 != "@" }) + ".UTF-8"
        return FileManager.default.fileExists(atPath: "/usr/share/locale/\(name)") ? name : "en_US.UTF-8"
    }()

    /// Спрашивает у оболочки пользователя. Если она молчит дольше пяти секунд, обходимся обычными папками.
    private static func terminalPath() -> [String] {
        let shell = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) } ?? "/bin/zsh"
        let process = Process(), pipe = Pipe(), done = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-i", "-c", "/usr/bin/printenv PATH"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in done.signal() }
        guard (try? process.run()) != nil else { return [] }
        guard done.wait(timeout: .now() + 5) == .success else { process.terminate(); return [] }
        let text = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
        let line = text.split(separator: "\n").last { $0.contains("/usr/bin") } ?? ""
        return line.split(separator: ":").map(String.init)
    }
}

/// Метка в окружении: её наследуют все потомки, в том числе отвязавшиеся от родителя.
public enum Marker {
    public static let key = "HOMEPORT_RUN"
    /// Каталог службы в метке отличает свои процессы от запущенных другой копией, например проверками.
    static func value(run: String) -> String { "\(run)@\(Paths.home.path)" }
    static func run(from value: String) -> String? {
        let suffix = "@" + Paths.home.path
        return value.hasSuffix(suffix) ? String(value.dropLast(suffix.count)) : nil
    }
}

public func shortPath(_ path: String) -> String {
    let home = NSHomeDirectory()
    return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}

public func expandPath(_ path: String) -> String {
    (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
}
