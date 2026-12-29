import Foundation

public struct PortLine: Codable, Equatable, Sendable {
    public var line: String
    /// false — порт уходит только переменной PORT, и сервер может её не читать.
    public var certain: Bool
}

extension Command {
    /// Строка основного запуска.
    public var mainLine: String {
        port.map { run.replacingOccurrences(of: "{port}", with: String($0)) } ?? run
    }

    /// Строка для экземпляра на другом порту.
    public func line(port new: Int, folder: String) -> PortLine {
        let number = String(new)
        if let portRun, !portRun.isEmpty {
            return PortLine(line: portRun.replacingOccurrences(of: "{port}", with: number), certain: portRun.contains("{port}"))
        }
        if run.contains("{port}") {
            return PortLine(line: run.replacingOccurrences(of: "{port}", with: number), certain: true)
        }
        if let port {
            let changed = replacePort(port, with: new, in: run)
            if changed != run { return PortLine(line: changed, certain: true) }
        }
        if let call = ScriptCall(run), let script = PackageFile.scripts(in: folder)?[call.script] {
            let tool = script.split(whereSeparator: { " ;&|".contains($0) }).first { !$0.contains("=") && $0 != "cross-env" }
            let chained = script.contains("&&") || script.contains(";") || script.contains("|")
            let known = ["vite", "next", "astro", "nuxt", "nuxi", "ng", "webpack", "storybook", "vinxi", "react-router"]
            if let tool, known.contains(String(tool)), !chained {
                let separator = call.manager == "npm" && !run.contains(" -- ") ? " -- " : " "
                return PortLine(line: run + separator + "--port \(number)", certain: true)
            }
            if script.contains("PORT") { return PortLine(line: run, certain: true) }
        }
        return PortLine(line: run, certain: false)
    }
}

/// `npm run dev`, `npm start`, `pnpm dev:host --api dev`.
struct ScriptCall {
    var manager: String
    var script: String
    init?(_ line: String) {
        if line.contains("&&") || line.contains(";") || line.contains("|") { return nil }
        var words = line.split(separator: " ").map(String.init)
        while let first = words.first, first.contains("=") { words.removeFirst() }
        guard let manager = words.first, ["npm", "pnpm", "yarn", "bun"].contains(manager) else { return nil }
        words.removeFirst()
        if words.first == "run" { words.removeFirst() }
        guard let script = words.first, !script.hasPrefix("-") else { return nil }
        self.manager = manager; self.script = script
    }
}

public enum FreePort {
    /// Случайный свободный порт вне временного диапазона macOS, чтобы его не увели.
    public static func random(avoiding busy: Set<Int> = []) -> Int? {
        for _ in 0..<200 {
            let port = Int.random(in: 20000...39999)
            if !busy.contains(port) && !ProcessTable.answers(port: port) { return port }
        }
        return nil
    }
}
