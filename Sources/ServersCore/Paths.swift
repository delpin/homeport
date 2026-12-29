import Foundation

public enum Paths {
    /// SERVERS_HOME нужен проверкам: у них свой список и своя служба.
    public static let home: URL = {
        if let custom = ProcessInfo.processInfo.environment["SERVERS_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Servers", isDirectory: true)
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
            "LANG": "ru_RU.UTF-8", "TERM": "xterm-256color", "TMPDIR": NSTemporaryDirectory(),
            "PATH": ["\(home)/.local/share/mise/shims", "\(home)/.local/bin", "/opt/homebrew/bin", "/opt/homebrew/sbin",
                     "/usr/local/bin", "\(home)/.bun/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":"),
            Marker.key: Marker.value(run: marker),
        ]
        if let agent = mine["SSH_AUTH_SOCK"] { env["SSH_AUTH_SOCK"] = agent }
        if let port { env["PORT"] = String(port) }
        return env
    }
}

/// Метка в окружении: её наследуют все потомки, в том числе отвязавшиеся от родителя.
public enum Marker {
    public static let key = "SERVERS_APP_RUN"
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
