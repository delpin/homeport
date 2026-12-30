import Foundation

/// Язык текстов для человека. Его выбирает macOS: общий язык системы или отдельный язык программы
/// («Системные настройки → Язык и регион → Программы»). Агентам всегда отвечаем по-английски.
public enum Language: String, CaseIterable, Sendable {
    case en, ru, zh = "zh-Hans"

    public static let system = match(Bundle.main.preferredLocalizations)
    /// Язык этого процесса. MCP-сервер меняет его один раз, до начала работы.
    public static var process = system
    /// Служба отвечает на языке того, кто спросил.
    @TaskLocal static var request: Language?
    public static var current: Language { request ?? process }

    static func match(_ names: [String]) -> Language {
        let name = names.first ?? ""
        return name.hasPrefix("ru") ? .ru : name.hasPrefix("zh") ? .zh : .en
    }

    /// Как назвать язык агенту.
    var englishName: String {
        switch self {
        case .en: "English"
        case .ru: "Russian"
        case .zh: "Simplified Chinese"
        }
    }
}

/// Текст на трёх языках. Переводы стоят рядом, поэтому забыть один из них не даст компилятор.
public func L(_ en: String, _ ru: String, _ zh: String) -> String {
    switch Language.current {
    case .en: en
    case .ru: ru
    case .zh: zh
    }
}
