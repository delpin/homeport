import Foundation

public struct ImportItem: Codable, Equatable, Identifiable, Sendable {
    public var script: String
    public var body: String
    public var title: String
    public var run: String
    public var port: Int?
    public var id: String { script }
}

public struct ImportDraft: Codable, Equatable, Sendable {
    public var name: String
    public var folder: String
    public var manager: String
    /// Почему выбран этот менеджер: имя lock-файла или другое основание.
    public var managerReason: String
    public var items: [ImportItem]
}

public struct HomeportError: Error, LocalizedError, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum PackageFile {
    static let locks = [("pnpm-lock.yaml", "pnpm"), ("package-lock.json", "npm"), ("npm-shrinkwrap.json", "npm"),
                        ("yarn.lock", "yarn"), ("bun.lock", "bun"), ("bun.lockb", "bun")]

    /// Папка с package.json для того, что перетащили: папки, package.json или lock-файла.
    public static func folder(for path: String) throws -> String {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            throw HomeportError("Не нашёл «\(shortPath(path))»")
        }
        if isDir.boolValue { return path }
        let name = (path as NSString).lastPathComponent
        guard name == "package.json" || locks.contains(where: { $0.0 == name }) else {
            throw HomeportError("«\(name)» не подходит. Перетащите папку проекта или package.json")
        }
        return (path as NSString).deletingLastPathComponent
    }

    static func read(_ folder: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: folder + "/package.json") else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    public static func scripts(in folder: String) -> [String: String]? {
        read(folder)?["scripts"] as? [String: String]
    }

    public static func draft(for path: String) throws -> ImportDraft {
        let folder = try folder(for: path)
        let file = folder + "/package.json"
        guard FileManager.default.fileExists(atPath: file) else {
            throw HomeportError("В папке «\(shortPath(folder))» нет package.json")
        }
        guard let json = read(folder) else { throw HomeportError("package.json не читается: в нём ошибка") }
        let scripts = json["scripts"] as? [String: String] ?? [:]
        guard !scripts.isEmpty else { throw HomeportError("В package.json нет scripts") }
        let (manager, reason) = manager(for: folder, json: json)
        let items = order(of: scripts, file: file).map { name -> ImportItem in
            let body = scripts[name] ?? ""
            return ImportItem(script: name, body: body, title: ScriptTitle.draft(name), run: call(manager, name),
                              port: port(in: body))
        }
        return ImportDraft(name: (folder as NSString).lastPathComponent, folder: folder, manager: manager,
                           managerReason: reason, items: items)
    }

    /// Lock-файл рядом, затем выше до корня репозитория: в монорепозитории он один на всех.
    static func manager(for folder: String, json: [String: Any]) -> (String, String) {
        var current = folder
        while current.count > 1 {
            for (file, manager) in locks where FileManager.default.fileExists(atPath: current + "/" + file) {
                return (manager, file)
            }
            if FileManager.default.fileExists(atPath: current + "/.git") { break }
            current = (current as NSString).deletingLastPathComponent
        }
        if let declared = (json["packageManager"] as? String)?.split(separator: "@").first {
            return (String(declared), "packageManager в package.json")
        }
        return ("npm", "lock-файла нет")
    }

    static func call(_ manager: String, _ script: String) -> String {
        let safe = script.range(of: "^[A-Za-z0-9:._-]+$", options: .regularExpression) != nil ? script : "'\(script)'"
        if manager == "npm", ["start", "test"].contains(script) { return "npm \(script)" }
        return "\(manager) run \(safe)"
    }

    static func port(in body: String) -> Int? {
        guard let hit = body.range(of: "(--port[ =]|-p |PORT=)[0-9]{2,5}", options: .regularExpression) else { return nil }
        return Int(body[hit].drop { !$0.isNumber })
    }

    /// Порядок как в файле: словарь его теряет.
    private static func order(of scripts: [String: String], file: String) -> [String] {
        let text = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
        let from = text.range(of: "\"scripts\"")?.upperBound ?? text.startIndex
        func place(_ name: String) -> String.Index {
            text.range(of: "\"\(name)\"\\s*:", options: .regularExpression, range: from..<text.endIndex)?.lowerBound
                ?? text.endIndex
        }
        let places = scripts.keys.map { ($0, place(NSRegularExpression.escapedPattern(for: $0))) }
        return places.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }.map(\.0)
    }
}

/// Черновик русского названия. Человек поправит, поэтому незнакомые слова остаются как есть.
public enum ScriptTitle {
    static let whole = [
        "start": "Запустить", "dev": "Запустить для разработки", "serve": "Запустить", "server": "Запустить сервер",
        "dev:host": "Запустить хост", "build": "Собрать", "preview": "Посмотреть сборку", "test": "Тесты",
        "test:unit": "Юнит-тесты", "test:integration": "Интеграционные тесты", "test:e2e": "E2E-тесты",
        "test:watch": "Тесты, следить за файлами", "e2e": "E2E-тесты", "lint": "Проверить код", "lint:fix": "Исправить код",
        "lint-fix": "Исправить код", "format": "Отформатировать код", "typecheck": "Проверить типы",
        "type-check": "Проверить типы", "tsc": "Проверить типы", "prepare": "Подготовка после установки",
        "postinstall": "После установки", "preinstall": "Перед установкой", "clean": "Очистить", "deploy": "Выложить",
        "storybook": "Storybook", "cypress:open": "Открыть Cypress", "cypress:run": "Тесты Cypress",
        "coverage": "Покрытие тестами", "generate": "Сгенерировать", "codegen": "Сгенерировать код",
        "init-env": "Создать .env", "release": "Выпустить версию", "migrate": "Миграции базы", "seed": "Наполнить базу",
    ]
    static let parts = [
        "staging": "стенд staging", "stage": "стенд stage", "prod": "продакшен", "production": "продакшен", "dev": "стенд dev",
        "ci": "для CI", "watch": "следить за файлами", "ui": "в окне", "unit": "юнит", "integration": "интеграция",
        "e2e": "E2E", "fix": "с исправлением", "full": "полностью", "visual": "внешний вид", "update": "обновить эталоны",
        "docker": "в Docker", "seed": "подготовить данные", "smoke": "быстрая проверка", "chrome": "в Chrome",
        "windows": "для Windows", "report": "отчёт", "bundle": "размер сборки", "debug": "отладка", "open": "открыть",
        "run": "запуск", "host": "хост", "local": "локально", "all": "всё", "coverage": "с покрытием", "break": "с поломками",
        "cloud": "облако",
    ]

    public static func draft(_ script: String) -> String {
        if let title = whole[script] { return title }
        let words = script.split(whereSeparator: { ":-_".contains($0) }).map(String.init)
        // Самое длинное известное начало, остальное уточнением: start:staging → «Запустить, стенд staging».
        for count in stride(from: words.count - 1, to: 0, by: -1) {
            for separator in [":", "-"] {
                if let head = whole[words.prefix(count).joined(separator: separator)] {
                    return ([head] + words.dropFirst(count).map { parts[$0] ?? $0 }).joined(separator: ", ")
                }
            }
        }
        let text = words.map { parts[$0] ?? $0 }.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}
