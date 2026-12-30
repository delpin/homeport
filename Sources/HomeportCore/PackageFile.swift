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
            throw HomeportError(L("Could not find “\(shortPath(path))”", "Не нашёл «\(shortPath(path))»", "找不到“\(shortPath(path))”"))
        }
        if isDir.boolValue { return path }
        let name = (path as NSString).lastPathComponent
        guard name == "package.json" || locks.contains(where: { $0.0 == name }) else {
            throw HomeportError(L(
                "“\(name)” won’t do. Drop a project folder or a package.json",
                "«\(name)» не подходит. Перетащите папку проекта или package.json",
                "“\(name)”不适用，请拖入项目文件夹或 package.json"))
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
            throw HomeportError(L(
                "There is no package.json in “\(shortPath(folder))”",
                "В папке «\(shortPath(folder))» нет package.json",
                "文件夹“\(shortPath(folder))”中没有 package.json"))
        }
        guard let json = read(folder) else { throw HomeportError(L(
            "package.json cannot be read: it contains an error",
            "package.json не читается: в нём ошибка",
            "无法读取 package.json：文件有错误")) }
        let scripts = json["scripts"] as? [String: String] ?? [:]
        guard !scripts.isEmpty else { throw HomeportError(L("package.json has no scripts", "В package.json нет scripts", "package.json 中没有 scripts")) }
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
            return (String(declared), L("packageManager in package.json", "packageManager в package.json", "package.json 中的 packageManager"))
        }
        return ("npm", L("no lockfile", "lock-файла нет", "没有 lock 文件"))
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

/// Черновик названия на языке человека. Он поправит, поэтому незнакомые слова остаются как есть.
public enum ScriptTitle {
    private typealias Texts = [String: (en: String, ru: String, zh: String)]
    private static let whole: Texts = [
        "start": ("Start", "Запустить", "启动"),
        "dev": ("Start for development", "Запустить для разработки", "启动开发环境"),
        "serve": ("Start", "Запустить", "启动"),
        "server": ("Start server", "Запустить сервер", "启动服务器"),
        "dev:host": ("Start host", "Запустить хост", "启动宿主应用"),
        "build": ("Build", "Собрать", "构建"),
        "preview": ("Preview build", "Посмотреть сборку", "预览构建结果"),
        "test": ("Tests", "Тесты", "测试"),
        "test:unit": ("Unit tests", "Юнит-тесты", "单元测试"),
        "test:integration": ("Integration tests", "Интеграционные тесты", "集成测试"),
        "test:e2e": ("E2E tests", "E2E-тесты", "E2E 测试"),
        "test:watch": ("Tests, watch files", "Тесты, следить за файлами", "测试，监视文件"),
        "e2e": ("E2E tests", "E2E-тесты", "E2E 测试"),
        "lint": ("Lint code", "Проверить код", "检查代码"),
        "lint:fix": ("Fix code", "Исправить код", "修复代码"),
        "lint-fix": ("Fix code", "Исправить код", "修复代码"),
        "format": ("Format code", "Отформатировать код", "格式化代码"),
        "typecheck": ("Check types", "Проверить типы", "检查类型"),
        "type-check": ("Check types", "Проверить типы", "检查类型"),
        "tsc": ("Check types", "Проверить типы", "检查类型"),
        "prepare": ("Prepare after install", "Подготовка после установки", "安装后准备"),
        "postinstall": ("After install", "После установки", "安装之后"),
        "preinstall": ("Before install", "Перед установкой", "安装之前"),
        "clean": ("Clean", "Очистить", "清理"),
        "deploy": ("Deploy", "Выложить", "部署"),
        "storybook": ("Storybook", "Storybook", "Storybook"),
        "cypress:open": ("Open Cypress", "Открыть Cypress", "打开 Cypress"),
        "cypress:run": ("Cypress tests", "Тесты Cypress", "Cypress 测试"),
        "coverage": ("Test coverage", "Покрытие тестами", "测试覆盖率"),
        "generate": ("Generate", "Сгенерировать", "生成"),
        "codegen": ("Generate code", "Сгенерировать код", "生成代码"),
        "init-env": ("Create .env", "Создать .env", "创建 .env"),
        "release": ("Release a version", "Выпустить версию", "发布版本"),
        "migrate": ("Database migrations", "Миграции базы", "数据库迁移"),
        "seed": ("Seed the database", "Наполнить базу", "填充数据库"),
    ]
    private static let parts: Texts = [
        "staging": ("staging", "стенд staging", "staging 环境"),
        "stage": ("stage", "стенд stage", "stage 环境"),
        "prod": ("production", "продакшен", "生产环境"),
        "production": ("production", "продакшен", "生产环境"),
        "dev": ("dev environment", "стенд dev", "dev 环境"),
        "ci": ("for CI", "для CI", "用于 CI"),
        "watch": ("watch files", "следить за файлами", "监视文件"),
        "ui": ("in a window", "в окне", "窗口模式"),
        "unit": ("unit", "юнит", "单元"),
        "integration": ("integration", "интеграция", "集成"),
        "e2e": ("E2E", "E2E", "E2E"),
        "fix": ("with fixes", "с исправлением", "自动修复"),
        "full": ("full", "полностью", "完整"),
        "visual": ("visual", "внешний вид", "外观"),
        "update": ("update snapshots", "обновить эталоны", "更新基准"),
        "docker": ("in Docker", "в Docker", "在 Docker 中"),
        "seed": ("prepare data", "подготовить данные", "准备数据"),
        "smoke": ("smoke check", "быстрая проверка", "快速检查"),
        "chrome": ("in Chrome", "в Chrome", "在 Chrome 中"),
        "windows": ("for Windows", "для Windows", "用于 Windows"),
        "report": ("report", "отчёт", "报告"),
        "bundle": ("bundle size", "размер сборки", "构建体积"),
        "debug": ("debug", "отладка", "调试"),
        "open": ("open", "открыть", "打开"),
        "run": ("run", "запуск", "运行"),
        "host": ("host", "хост", "宿主应用"),
        "local": ("locally", "локально", "本地"),
        "all": ("all", "всё", "全部"),
        "coverage": ("with coverage", "с покрытием", "含覆盖率"),
        "break": ("with breakage", "с поломками", "含故障"),
        "cloud": ("cloud", "облако", "云端"),
    ]
    private static func pick(_ key: String, _ texts: Texts) -> String? { texts[key].map { L($0.en, $0.ru, $0.zh) } }

    public static func draft(_ script: String) -> String {
        if let title = pick(script, whole) { return title }
        let comma = L(", ", ", ", "，")
        let words = script.split(whereSeparator: { ":-_".contains($0) }).map(String.init)
        // Самое длинное известное начало, остальное уточнением: start:staging → «Запустить, стенд staging».
        for count in stride(from: words.count - 1, to: 0, by: -1) {
            for separator in [":", "-"] {
                if let head = pick(words.prefix(count).joined(separator: separator), whole) {
                    return ([head] + words.dropFirst(count).map { pick($0, parts) ?? $0 }).joined(separator: comma)
                }
            }
        }
        let text = words.map { pick($0, parts) ?? $0 }.joined(separator: comma)
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}
