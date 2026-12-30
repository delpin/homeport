import Darwin
import Foundation

/// Запрос к службе: одна строка JSON. Лишние поля пусты.
public struct Request: Codable, Sendable {
    public var method: String
    public var id: String?
    public var project: Project?
    public var command: Command?
    public var path: String?
    public var port: Int?
    public var extra: Bool?
    /// Процесс, который человек разрешил погасить.
    public var kill: ProcRef?
    public var from: Int?
    public var since: Int64?
    /// Сколько секунд ждать окончания запуска или остановки.
    public var wait: Double?
    /// Worktree; nil — папка проекта.
    public var place: String?
    public var git: GitOp?
    public var on: Bool?
    /// На каком языке отвечать.
    public var lang: String? = Language.current.rawValue
    public init(_ method: String, id: String? = nil, project: Project? = nil, command: Command? = nil, path: String? = nil,
                port: Int? = nil, extra: Bool? = nil, kill: ProcRef? = nil, from: Int? = nil, since: Int64? = nil, wait: Double? = nil,
                place: String? = nil, git: GitOp? = nil, on: Bool? = nil) {
        self.method = method; self.id = id; self.project = project; self.command = command; self.path = path; self.port = port
        self.extra = extra; self.kill = kill; self.from = from; self.since = since; self.wait = wait; self.place = place; self.git = git; self.on = on
    }
}

public struct Response: Codable, Sendable {
    public var error: String?
    /// Порт занят: кем именно.
    public var busyPort: Int?
    public var holder: Holder?
    public var build: Int?
    public var snapshot: Snapshot?
    public var events: [Event]?
    public var project: Project?
    public var command: Command?
    public var run: Run?
    public var draft: ImportDraft?
    public var log: LogFile.Part?
    public var port: Int?
    public var line: PortLine?
    public var projectRemoved: Bool?
    public var changes: [GitChange]?
    public var branches: [GitBranch]?
    public var usage: [String]?
    public init() {}
}

/// Номер сборки: по нему новая программа понимает, что служба осталась от старой.
public let buildNumber: Int = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0

enum Socket {
    static func address(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { throw HomeportError(L(
            "The socket path is too long",
            "Слишком длинный путь к сокету",
            "套接字路径过长")) }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }

    static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
        var addr = try address(path)
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    static func writeLine(_ fd: Int32, _ data: Data) -> Bool {
        var bytes = [UInt8](data); bytes.append(10)
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + sent, bytes.count - sent) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}

/// Читает строки из дескриптора.
public final class LineReader {
    private let fd: Int32
    private var buffer: [UInt8] = []
    public init(fd: Int32) { self.fd = fd }
    public func next() -> Data? {
        var chunk = [UInt8](repeating: 0, count: 65536)
        var scanned = 0
        while true {
            if let end = buffer[scanned...].firstIndex(of: 10) {
                let line = Data(buffer[..<end])
                buffer.removeSubrange(...end)
                return line
            }
            scanned = buffer.count
            let n = read(fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
}

/// Связь со службой. Если её нет, поднимает.
public final class Client {
    private var fd: Int32 = -1
    private var reader: LineReader?
    private let lock = NSLock()
    /// Только спрашивает: службу не поднимает, старую не сменяет и долго не ждёт. Нужно хуку, он работает перед каждой командой агента.
    private let passive: Bool
    public init(passive: Bool = false) { self.passive = passive }
    deinit { if fd >= 0 { close(fd) } }

    /// Отказ службы приходит как HomeportError, занятый порт — как PortBusy.
    @discardableResult
    public func call(_ request: Request) throws -> Response {
        lock.lock(); defer { lock.unlock() }
        let answer = try exchange(request)
        if let port = answer.busyPort, let holder = answer.holder { throw PortBusy(port: port, holder: holder) }
        if let error = answer.error { throw HomeportError(error) }
        return answer
    }

    private func exchange(_ request: Request) throws -> Response {
        let data = try JSONEncoder().encode(request)
        for attempt in 0..<2 {
            if fd < 0 { try connectOrLaunch() }
            // Повтор безопасен только если запрос не ушёл.
            if Socket.writeLine(fd, data) {
                if let line = reader?.next() { return try JSONDecoder().decode(Response.self, from: line) }
                disconnect()
                let readOnly = ["state", "log", "preview", "draft", "hello", "changes", "branches", "usage", "port"].contains(request.method)
                if !readOnly { throw HomeportError(L(
                    "The service dropped the connection. Check the state and try again",
                    "Служба оборвала связь. Проверьте состояние и повторите",
                    "服务断开了连接，请检查状态后重试")) }
            } else {
                disconnect()
            }
            if attempt == 1 { break }
        }
        throw HomeportError(L("The service is not responding", "Служба не отвечает", "服务没有响应"))
    }

    private func disconnect() {
        if fd >= 0 { close(fd) }
        fd = -1; reader = nil
    }

    private func connectOrLaunch() throws {
        if passive {
            guard tryConnect() else { throw HomeportError(L("The service is not running", "Служба не запущена", "服务未运行")) }
            var limit = timeval(tv_sec: 1, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            return
        }
        for round in 0..<3 {
            if tryConnect() {
                guard Socket.writeLine(fd, try JSONEncoder().encode(Request("hello"))), let line = reader?.next(),
                      let hello = try? JSONDecoder().decode(Response.self, from: line) else { disconnect(); continue }
                // Старая служба уступает место; запущенные команды новая подхватит.
                if (hello.build ?? 0) >= buildNumber || round == 2 { return }
                _ = Socket.writeLine(fd, try JSONEncoder().encode(Request("retire")))
                _ = reader?.next()
                disconnect()
                usleep(200_000)
            }
            try Self.launchDaemon()
            for _ in 0..<50 where !tryConnect() { usleep(100_000) }
            if fd >= 0 { return }
        }
        throw HomeportError(L(
            "Could not start the service. Log: \(shortPath(Paths.daemonLog))",
            "Не удалось запустить службу. Журнал: \(shortPath(Paths.daemonLog))",
            "无法启动服务，日志：\(shortPath(Paths.daemonLog))"))
    }

    private func tryConnect() -> Bool {
        if fd >= 0 { return true }
        let new = socket(AF_UNIX, SOCK_STREAM, 0)
        guard new >= 0 else { return false }
        _ = fcntl(new, F_SETFD, FD_CLOEXEC)
        var one: Int32 = 1
        setsockopt(new, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        guard (try? Socket.withAddress(Paths.socket) { connect(new, $0, $1) }) == 0 else { close(new); return false }
        fd = new
        reader = LineReader(fd: new)
        return true
    }

    /// Служба отвязывается через промежуточный процесс, чтобы закрытие окна или сессии Claude её не задело.
    static func launchDaemon() throws {
        try Paths.prepare()
        guard let program = Bundle.main.executablePath else { throw HomeportError(L(
            "Could not find the app’s own executable",
            "Не нашёл свою программу",
            "找不到应用自身的可执行文件")) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = ["daemon", "--detach"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
    }
}
