import Foundation

/// Что показывать в строке меню: избранное деревом и всё остальное, что сейчас работает.
public struct Tray {
    public struct Row: Identifiable {
        public var state: CommandState
        /// nil — команда не запускалась.
        public var run: Run?
        /// Строка самой команды. Остальные строки — её копии: в worktree или на другом порту.
        public var isMain: Bool
        public var id: String { isMain ? state.id : run?.id ?? state.id }
    }
    public struct Group: Identifiable {
        public var project: ProjectState
        public var rows: [Row]
        public var id: String { project.id }
        public var running: Int { rows.filter { $0.run?.phase.isActive == true }.count }
    }
    public var favorites: [Group] = []
    public var others: [Group] = []
    /// Сколько команд работает, для числа у значка.
    public var running = 0

    public init(_ snapshot: Snapshot) {
        for project in snapshot.projects {
            var starred: [Row] = [], rest: [Row] = []
            for state in project.commands {
                // Свой сервер, узнанный по ответу, уже стоит в строке команды, которая его подняла.
                let active = state.runs.filter { $0.phase.isActive && !($0.external && $0.ours) }
                running += active.count
                if state.command.favorite == true {
                    let main = state.main(in: nil)
                    starred.append(Row(state: state, run: main, isMain: true))
                    starred += active.filter { $0.id != main?.id }.map { Row(state: state, run: $0, isMain: false) }
                } else {
                    rest += active.map { Row(state: state, run: $0, isMain: false) }
                }
            }
            if !starred.isEmpty { favorites.append(Group(project: project, rows: starred)) }
            if !rest.isEmpty { others.append(Group(project: project, rows: rest)) }
        }
    }
}

/// Порт из того, что человек набрал или вставил: 3000, :3000, localhost:3000 или целый адрес.
public func portNumber(_ text: String) -> Int? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = Int(text) != nil ? text
        : text.range(of: ":[0-9]+(?=/|$)", options: .regularExpression).map { String(text[$0].dropFirst()) } ?? ""
    return Int(digits).flatMap { (1...65535).contains($0) ? $0 : nil }
}
