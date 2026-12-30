import HomeportCore
import SwiftUI

/// Строка под заголовком проекта: ветка, изменения и действия.
struct GitBar: View {
    @EnvironmentObject var model: AppModel
    var project: ProjectState
    var place: GitPlace
    /// nil — папка проекта.
    var path: String?

    private var operation: Run? { project.operations.first { $0.place == path } }
    private var busy: Bool { operation?.phase.isActive == true || model.pending.contains("git-\(project.id)") }

    var body: some View {
        HStack(spacing: 8) {
            if path == nil {
                Button { model.sheet = .branch(project) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.branch")
                        Text(place.title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220).fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                }.help("Сменить ветку")
            } else {
                Label(place.title, systemImage: "arrow.triangle.branch").font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
            }
            GitBadges(place: place, words: true)
            if busy { ProgressView().controlSize(.small) }
            Spacer(minLength: 4)
            Group {
                if place.changed > 0 || place.ahead == 0 {
                    Button("Закоммитить…") { model.sheet = .commit(project, place, path) }
                        .disabled(place.changed == 0 || place.branch == nil)
                        .help(place.changed == 0 ? "Изменений нет" : "Закоммитить всё и запушить")
                } else {
                    Button("Запушить") { model.git(GitOp(.push), project, path) }.help("Коммитов, которых нет на сервере: \(place.ahead)")
                }
                Button("Спулить") { model.git(GitOp(.pull), project, path) }
                    .disabled(place.upstream == nil).help(place.upstream.map { "Забрать новое из \($0)" } ?? "У ветки нет пары на сервере")
                Button("Зависимости") { model.askInstall(project, path) }.help("Установить зависимости")
                if path == nil {
                    Button { model.sheet = .worktree(project) } label: { Label("Worktree", systemImage: "plus") }.help("Создать worktree")
                } else {
                    Button { model.askRemoveWorktree(project, place) } label: { Label("Удалить", systemImage: "trash") }
                        .disabled(place.isMain).help(place.isMain ? "Это основная папка репозитория" : "Удалить worktree")
                }
            }.disabled(busy)
        }
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 24).padding(.bottom, 14)
    }
}

/// Сколько изменено и насколько ветка разошлась с сервером.
struct GitBadges: View {
    var place: GitPlace
    var words = false
    var body: some View {
        HStack(spacing: 6) {
            if place.changed > 0 {
                Text(words ? "изменено: \(place.changed)" : "●\(place.changed)").foregroundStyle(.orange).help("Незакоммиченных файлов: \(place.changed)")
            }
            if place.ahead > 0 { Text("↑\(place.ahead)").foregroundStyle(.secondary).help("Не запушено коммитов: \(place.ahead)") }
            if place.behind > 0 {
                Text("↓\(place.behind)").foregroundStyle(.secondary).help("На сервере новых коммитов: \(place.behind). Известно на момент последнего обмена")
            }
            if place.locked != nil { Image(systemName: "lock.fill").foregroundStyle(.secondary).help("Закреплён: \(place.locked ?? "")") }
        }
        .font(.system(size: 11)).monospacedDigit().fixedSize()
    }
}

// MARK: Коммит

private struct ChangeList: View {
    var changes: [GitChange]?
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                if let changes {
                    ForEach(changes.prefix(500)) { change in
                        HStack(spacing: 8) {
                            Text(change.status).foregroundStyle(change.status == "конфликт" ? .red : .secondary).frame(width: 90, alignment: .leading)
                            Text(change.path).lineLimit(1).truncationMode(.middle).help(change.path)
                            if change.secret { Image(systemName: "key.fill").foregroundStyle(.orange).help("Похоже на файл с секретами") }
                        }
                    }
                    if changes.count > 500 { Text("и ещё \(changes.count - 500)").foregroundStyle(.secondary) }
                } else { ProgressView().controlSize(.small) }
            }
            .font(.system(size: 11, design: .monospaced)).padding(10).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 170)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Что может пойти не так с этим коммитом.
private func warning(_ changes: [GitChange]?) -> String? {
    guard let changes else { return nil }
    if changes.contains(where: { $0.status == "конфликт" }) { return "Есть неразрешённые конфликты. Сначала разберите их" }
    let secrets = changes.filter(\.secret).map(\.path)
    return secrets.isEmpty ? nil : "Похоже на секреты: \(secrets.prefix(3).joined(separator: ", ")). Они попадут в коммит"
}

struct CommitSheet: View {
    @EnvironmentObject var model: AppModel
    var project: ProjectState
    var place: GitPlace
    var path: String?
    @State private var changes: [GitChange]?
    @State private var message = ""
    @State private var push = true
    @State private var error: String?

    var body: some View {
        SheetFrame(title: "Закоммитить всё", subtitle: "\(project.name), ветка \(place.title)", width: 600,
                   confirm: push ? "Закоммитить и запушить" : "Закоммитить",
                   canConfirm: !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && changes?.isEmpty == false
                       && changes?.contains { $0.status == "конфликт" } == false,
                   error: error ?? warning(changes), action: save) {
            VStack(alignment: .leading, spacing: 14) {
                ChangeList(changes: changes)
                Field(title: "Что изменилось") {
                    TextField("", text: $message, prompt: Text("Сообщение коммита"), axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder)
                }
                Toggle(place.upstream.map { "Запушить в \($0)" } ?? "Запушить: на сервере появится ветка \(place.title)", isOn: $push)
            }.padding(.horizontal, 24)
        }
        .onAppear {
            model.send(Request("changes", id: project.id, place: path), failed: { error = $0.localizedDescription }) { changes = $0.changes ?? [] }
        }
    }

    private func save() {
        model.git(GitOp(.commit, message: message, push: push), project, path) { error = $0.localizedDescription }
    }
}

// MARK: Ветка

/// Список веток с поиском.
private struct BranchList: View {
    var branches: [GitBranch]?
    var current: String?
    @Binding var selection: GitBranch?
    @State private var filter = ""

    private var shown: [GitBranch] {
        let all = branches ?? []
        return filter.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        VStack(spacing: 8) {
            TextField("", text: $filter, prompt: Text("Найти ветку")).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if branches == nil { ProgressView().controlSize(.small).padding() }
                    ForEach(shown) { branch in
                        let taken = branch.openIn != nil
                        Button { selection = branch } label: {
                            HStack(spacing: 8) {
                                Image(systemName: branch.remote == nil ? "arrow.triangle.branch" : "cloud").foregroundStyle(.secondary).frame(width: 16)
                                Text(branch.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if branch.name == current && taken { Text("открыта сейчас").foregroundStyle(.secondary) }
                                else if let folder = branch.openIn { Text("открыта в \((folder as NSString).lastPathComponent)").foregroundStyle(.secondary).lineLimit(1) }
                            }
                            .font(.system(size: 12)).padding(.horizontal, 10).frame(height: 26).contentShape(Rectangle())
                            .background(selection == branch ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 5))
                            .opacity(taken ? 0.5 : 1)
                        }
                        .buttonStyle(.plain).disabled(taken)
                    }
                }.padding(4)
            }
            .frame(height: 200)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

struct BranchSheet: View {
    @EnvironmentObject var model: AppModel
    var project: ProjectState
    @State private var branches: [GitBranch]?
    @State private var changes: [GitChange]?
    @State private var usage: [String] = []
    @State private var selection: GitBranch?
    @State private var commitFirst = true
    @State private var message = ""
    @State private var push = true
    @State private var error: String?

    private var place: GitPlace { project.git!.here }
    private var dirty: Bool { changes?.isEmpty == false }
    private var commits: Bool { dirty && commitFirst }

    var body: some View {
        SheetFrame(title: "Сменить ветку", subtitle: "\(project.name), сейчас \(place.title)", width: 600,
                   confirm: commits ? "Закоммитить и перейти" : "Перейти",
                   canConfirm: selection != nil && changes != nil && (!commits || !message.trimmingCharacters(in: .whitespaces).isEmpty),
                   error: error ?? (commits ? warning(changes) : nil), action: save) {
            VStack(alignment: .leading, spacing: 14) {
                BranchList(branches: branches, current: place.branch, selection: $selection)
                if dirty {
                    Field(title: "Незакоммиченных файлов: \(changes?.count ?? 0)") {
                        Picker("", selection: $commitFirst) {
                            Text("Закоммитить всё в \(place.title)").tag(true)
                            Text("Забрать изменения с собой в новую ветку").tag(false)
                        }.pickerStyle(.radioGroup).labelsHidden()
                        if commitFirst {
                            TextField("", text: $message, prompt: Text("Сообщение коммита")).textFieldStyle(.roundedBorder)
                            Toggle("И запушить", isOn: $push)
                        }
                    }
                }
                if !usage.isEmpty {
                    Label("В этой папке сейчас работают: \(usage.prefix(6).joined(separator: ", ")). Файлы сменятся и у них",
                          systemImage: "person.2").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.horizontal, 24)
        }
        .onAppear {
            let failed: (Error) -> Void = { error = $0.localizedDescription }
            model.send(Request("branches", id: project.id), failed: failed) { branches = $0.branches ?? [] }
            model.send(Request("changes", id: project.id), failed: failed) { changes = $0.changes ?? [] }
            model.send(Request("usage", id: project.id), failed: { _ in }) { usage = $0.usage ?? [] }
        }
    }

    private func save() {
        model.git(GitOp(.switch, branch: selection, message: commits ? message : nil, push: commits && push), project, nil) {
            error = $0.localizedDescription
        }
    }
}

// MARK: Новый worktree

struct WorktreeSheet: View {
    @EnvironmentObject var model: AppModel
    var project: ProjectState
    @State private var branches: [GitBranch]?
    @State private var isNew = true
    @State private var newBranch = ""
    @State private var base = ""
    @State private var selection: GitBranch?
    @State private var name = ""
    @State private var nameEdited = false
    @State private var copyEnv = true
    @State private var install = true
    @State private var error: String?

    private var folder: String { shortPath((project.git?.mainRoot ?? "") + "/.claude/worktrees/" + (name.isEmpty ? "…" : name)) }

    var body: some View {
        SheetFrame(title: "Новый worktree", subtitle: project.name, width: 600, confirm: "Создать",
                   canConfirm: !name.isEmpty && (isNew ? !newBranch.isEmpty && !base.isEmpty : selection != nil), error: error, action: save) {
            VStack(alignment: .leading, spacing: 14) {
                Picker("", selection: $isNew) {
                    Text("Новая ветка").tag(true)
                    Text("Готовая ветка").tag(false)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                if isNew {
                    Field(title: "Имя ветки") { TextField("", text: $newBranch, prompt: Text("feature/login")).textFieldStyle(.roundedBorder) }
                    Field(title: "Отвести от") {
                        Picker("", selection: $base) {
                            ForEach(branches ?? []) { Text($0.remote ?? $0.name).tag($0.remote ?? $0.name) }
                        }.labelsHidden()
                    }
                } else {
                    BranchList(branches: branches, current: project.git?.here.branch, selection: $selection)
                }
                Field(title: "Имя папки", hint: folder) {
                    TextField("", text: Binding(get: { name }, set: { name = $0; nameEdited = true })).textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Скопировать файлы .env из основной папки", isOn: $copyEnv)
                        .help("Git их не хранит, без них проект в новой папке может не запуститься")
                    Toggle("Установить зависимости", isOn: $install)
                }
            }.padding(.horizontal, 24)
        }
        .onAppear {
            base = project.git?.here.branch ?? ""
            model.send(Request("branches", id: project.id), failed: { error = $0.localizedDescription }) { branches = $0.branches ?? [] }
        }
        .onChange(of: newBranch) { suggest(newBranch) }
        .onChange(of: selection) { suggest(selection?.name ?? "") }
        .onChange(of: isNew) { suggest(isNew ? newBranch : selection?.name ?? "") }
    }

    private func suggest(_ branch: String) {
        guard !nameEdited else { return }
        name = branch.map { $0.isLetter || $0.isNumber || "._-".contains($0) ? String($0) : "-" }.joined()
    }

    private func save() {
        let op = GitOp(.addWorktree, branch: isNew ? nil : selection, newBranch: isNew ? newBranch : nil, base: isNew ? base : nil,
                       name: name, copyEnv: copyEnv, install: install)
        model.git(op, project, nil) { error = $0.localizedDescription }
    }
}
