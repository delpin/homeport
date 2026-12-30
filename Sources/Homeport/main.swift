import Foundation
import HomeportCore

// Одна программа в трёх ролях: окно, фоновая служба и MCP-сервер для агентов.
let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "daemon":
    Daemon.main(detach: arguments.contains("--detach"))
case "mcp":
    MCPServer.main()
case "import":
    // Залить готовый список: Homeport import файл.json
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: arguments.dropFirst().first ?? ""))
        let client = Client()
        for project in try JSONDecoder().decode([Project].self, from: data) {
            try client.call(Request("saveProject", project: project))
            print("Добавлен проект «\(project.name)»: команд \(project.commands.count)")
        }
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
default:
    MainActor.assumeIsolated { AppDelegate.main() }
}
