import Foundation
import HomeportCore

// Одна программа в нескольких ролях: окно, фоновая служба, MCP-сервер для агентов и хук Claude Code.
let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "daemon":
    Daemon.main(detach: arguments.contains("--detach"))
case "mcp":
    MCPServer.main()
case "hook":
    Hook.main()
case "import":
    // Залить готовый список: Homeport import файл.json
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: arguments.dropFirst().first ?? ""))
        let client = Client()
        for project in try JSONDecoder().decode([Project].self, from: data) {
            try client.call(Request("saveProject", project: project))
            print(L(
                "Added project “\(project.name)”, commands: \(project.commands.count)",
                "Добавлен проект «\(project.name)»: команд \(project.commands.count)",
                "已添加项目“\(project.name)”，命令数：\(project.commands.count)"))
        }
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
default:
    MainActor.assumeIsolated { AppDelegate.main() }
}
