import Darwin
import Foundation

enum Spawn {
    /// Запускает строку в zsh отдельной сессией. Вывод идёт прямо в файл, поэтому процесс переживёт и службу.
    static func shell(_ line: String, folder: String, env: [String: String], log: String) throws -> Int32 {
        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attr)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attr) }

        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        posix_spawn_file_actions_addchdir_np(&actions, folder)

        // Служба глушит часть сигналов, детям это наследовать нельзя.
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all); sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attr, &all)
        posix_spawnattr_setsigmask(&attr, &none)
        let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attr, Int16(flags))

        return try run(["/bin/zsh", "-c", line], env: env, actions: &actions, attr: &attr)
    }

    static func run(_ args: [String], env: [String: String], actions: inout posix_spawn_file_actions_t?,
                    attr: inout posix_spawnattr_t?) throws -> Int32 {
        var argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        argv.append(nil)
        var envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, args[0], &actions, &attr, argv, envp)
        guard code == 0 else { throw HomeportError(L(
            "Could not start: \(String(cString: strerror(code)))",
            "Не удалось запустить: \(String(cString: strerror(code)))",
            "无法启动：\(String(cString: strerror(code)))")) }
        return pid
    }
}
