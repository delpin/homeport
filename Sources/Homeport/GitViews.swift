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
                }.help(L("Switch Branch", "Сменить ветку", "切换分支"))
            } else {
                Label(place.title, systemImage: "arrow.triangle.branch").font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
            }
            GitBadges(place: place, words: true)
            if busy { ProgressView().controlSize(.small) }
            Spacer(minLength: 4)
            Group {
                if place.changed > 0 || place.ahead == 0 {
                    Button(L("Commit…", "Закоммитить…", "提交…")) { model.sheet = .commit(project, place, path) }
                        .disabled(place.changed == 0 || place.branch == nil)
                        .help(place.changed == 0 ? L("No changes", "Изменений нет", "没有改动") : L("Commit everything and push", "Закоммитить всё и запушить", "提交全部改动并推送"))
                } else {
                    Button(L("Push", "Запушить", "推送")) { model.git(GitOp(.push), project, path) }.help(L(
                        "Commits not on the server yet: \(place.ahead)",
                        "Коммитов, которых нет на сервере: \(place.ahead)",
                        "尚未推送到服务器的提交：\(place.ahead)"))
                }
                Button(L("Pull", "Спулить", "拉取")) { model.git(GitOp(.pull), project, path) }
                    .disabled(place.upstream == nil).help(place.upstream.map { L(
                        "Get new commits from \($0)",
                        "Забрать новое из \($0)",
                        "从 \($0) 获取新提交") } ?? L("The branch has no upstream", "У ветки нет пары на сервере", "该分支没有对应的远程分支"))
                Button(L("Dependencies", "Зависимости", "依赖")) { model.askInstall(project, path) }.help(L("Install dependencies", "Установить зависимости", "安装依赖"))
                if path == nil {
                    Button { model.sheet = .worktree(project) } label: { Label("Worktree", systemImage: "plus") }.help(L(
                        "Create a worktree",
                        "Создать worktree",
                        "创建 worktree"))
                } else {
                    Button { model.askRemoveWorktree(project, place) } label: { Label(L("Remove", "Удалить", "删除"), systemImage: "trash") }
                        .disabled(place.isMain).help(place.isMain ? L(
                            "This is the main folder of the repository",
                            "Это основная папка репозитория",
                            "这是仓库的主文件夹") : L("Remove the worktree", "Удалить worktree", "删除 worktree"))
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
                Text(words ? L(
                    "changed: \(place.changed)",
                    "изменено: \(place.changed)",
                    "已改动：\(place.changed)") : "●\(place.changed)").foregroundStyle(.orange).help(L(
                        "Uncommitted files: \(place.changed)",
                        "Незакоммиченных файлов: \(place.changed)",
                        "未提交的文件：\(place.changed)"))
            }
            if place.ahead > 0 { Text("↑\(place.ahead)").foregroundStyle(.secondary).help(L(
                "Commits not pushed: \(place.ahead)",
                "Не запушено коммитов: \(place.ahead)",
                "未推送的提交：\(place.ahead)")) }
            if place.behind > 0 {
                Text("↓\(place.behind)").foregroundStyle(.secondary).help(L(
                    "New commits on the server: \(place.behind). As of the last exchange with it",
                    "На сервере новых коммитов: \(place.behind). Известно на момент последнего обмена",
                    "服务器上的新提交：\(place.behind)，以上次同步为准"))
            }
            if place.locked != nil { Image(systemName: "lock.fill").foregroundStyle(.secondary).help(L("Locked", "Закреплён", "已锁定") + (place.locked.map { $0.isEmpty ? "" : L(": ", ": ", "：") + $0 } ?? "")) }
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
                            Text(change.status.title).foregroundStyle(change.status == .conflict ? .red : .secondary).frame(width: 90, alignment: .leading)
                            Text(change.path).lineLimit(1).truncationMode(.middle).help(change.path)
                            if change.secret { Image(systemName: "key.fill").foregroundStyle(.orange).help(L(
                                "Looks like a file with secrets",
                                "Похоже на файл с секретами",
                                "看起来是包含机密信息的文件")) }
                        }
                    }
                    if changes.count > 500 { Text(L(
                        "and \(changes.count - 500) more",
                        "и ещё \(changes.count - 500)",
                        "还有 \(changes.count - 500) 个")).foregroundStyle(.secondary) }
                } else { ProgressView().controlSize(.small) }
            }
            .font(.system(size: 11, design: .monospaced)).padding(10).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 170)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    }
}

private extension GitChange.Status {
    var title: String {
        switch self {
        case .new: L("new", "новый", "新增")
        case .conflict: L("conflict", "конфликт", "冲突")
        case .deleted: L("deleted", "удалён", "已删除")
        case .renamed: L("renamed", "переименован", "已重命名")
        case .modified: L("modified", "изменён", "已修改")
        }
    }
}

/// Что может пойти не так с этим коммитом.
private func warning(_ changes: [GitChange]?) -> String? {
    guard let changes else { return nil }
    if changes.contains(where: { $0.status == .conflict }) { return L(
        "There are unresolved conflicts. Resolve them first",
        "Есть неразрешённые конфликты. Сначала разберите их",
        "存在未解决的冲突，请先解决") }
    let secrets = changes.filter(\.secret).map(\.path)
    guard !secrets.isEmpty else { return nil }
    let names = secrets.prefix(3).joined(separator: ", ")
    return L("These look like secrets: \(names). They will be committed",
             "Похоже на секреты: \(names). Они попадут в коммит",
             "这些文件看起来包含机密信息：\(names)。它们会被提交")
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
        SheetFrame(title: L("Commit Everything", "Закоммитить всё", "提交全部改动"), subtitle: L(
            "\(project.name), branch \(place.title)",
            "\(project.name), ветка \(place.title)",
            "\(project.name)，分支 \(place.title)"), width: 600,
                   confirm: push ? L("Commit and Push", "Закоммитить и запушить", "提交并推送") : L("Commit", "Закоммитить", "提交"),
                   canConfirm: !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && changes?.isEmpty == false
                       && changes?.contains { $0.status == .conflict } == false,
                   error: error ?? warning(changes), action: save) {
            VStack(alignment: .leading, spacing: 14) {
                ChangeList(changes: changes)
                Field(title: L("What changed", "Что изменилось", "改动内容")) {
                    TextField("", text: $message, prompt: Text(L(
                        "Commit message",
                        "Сообщение коммита",
                        "提交说明")), axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder)
                }
                Toggle(place.upstream.map { L("Push to \($0)", "Запушить в \($0)", "推送到 \($0)") } ?? L(
                    "Push: branch \(place.title) will appear on the server",
                    "Запушить: на сервере появится ветка \(place.title)",
                    "推送：将在服务器上创建分支 \(place.title)"), isOn: $push)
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
            TextField("", text: $filter, prompt: Text(L("Find a branch", "Найти ветку", "查找分支"))).textFieldStyle(.roundedBorder)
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
                                if branch.name == current && taken { Text(L("checked out now", "открыта сейчас", "当前分支")).foregroundStyle(.secondary) }
                                else if let folder = branch.openIn { Text(L("checked out in", "открыта в", "检出于") + " " + (folder as NSString).lastPathComponent).foregroundStyle(.secondary).lineLimit(1) }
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
        SheetFrame(title: L("Switch Branch", "Сменить ветку", "切换分支"), subtitle: L(
            "\(project.name), now on \(place.title)",
            "\(project.name), сейчас \(place.title)",
            "\(project.name)，当前为 \(place.title)"), width: 600,
                   confirm: commits ? L("Commit and Switch", "Закоммитить и перейти", "提交并切换") : L("Switch", "Перейти", "切换"),
                   canConfirm: selection != nil && changes != nil && (!commits || !message.trimmingCharacters(in: .whitespaces).isEmpty),
                   error: error ?? (commits ? warning(changes) : nil), action: save) {
            VStack(alignment: .leading, spacing: 14) {
                BranchList(branches: branches, current: place.branch, selection: $selection)
                if dirty {
                    Field(title: L("Uncommitted files: \(changes?.count ?? 0)", "Незакоммиченных файлов: \(changes?.count ?? 0)", "未提交的文件：\(changes?.count ?? 0)")) {
                        Picker("", selection: $commitFirst) {
                            Text(L("Commit everything to \(place.title)", "Закоммитить всё в \(place.title)", "全部提交到 \(place.title)")).tag(true)
                            Text(L("Carry the changes over to the other branch", "Забрать изменения с собой в новую ветку", "将改动带到新分支")).tag(false)
                        }.pickerStyle(.radioGroup).labelsHidden()
                        if commitFirst {
                            TextField("", text: $message, prompt: Text(L("Commit message", "Сообщение коммита", "提交说明"))).textFieldStyle(.roundedBorder)
                            Toggle(L("And push", "И запушить", "同时推送"), isOn: $push)
                        }
                    }
                }
                if !usage.isEmpty {
                    let names = usage.prefix(6).joined(separator: ", ")
                    Label(L("Running in this folder now: \(names). Their files will change too",
                            "В этой папке сейчас работают: \(names). Файлы сменятся и у них",
                            "此文件夹中正在运行：\(names)。它们使用的文件也会随之改变"),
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
        SheetFrame(title: L("New Worktree", "Новый worktree", "新建 worktree"), subtitle: project.name, width: 600, confirm: L("Create", "Создать", "创建"),
                   canConfirm: !name.isEmpty && (isNew ? !newBranch.isEmpty && !base.isEmpty : selection != nil), error: error, action: save) {
            VStack(alignment: .leading, spacing: 14) {
                Picker("", selection: $isNew) {
                    Text(L("New branch", "Новая ветка", "新分支")).tag(true)
                    Text(L("Existing branch", "Готовая ветка", "已有分支")).tag(false)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                if isNew {
                    Field(title: L("Branch name", "Имя ветки", "分支名称")) { TextField("", text: $newBranch, prompt: Text("feature/login")).textFieldStyle(.roundedBorder) }
                    Field(title: L("Branch from", "Отвести от", "基于")) {
                        Picker("", selection: $base) {
                            ForEach(branches ?? []) { Text($0.remote ?? $0.name).tag($0.remote ?? $0.name) }
                        }.labelsHidden()
                    }
                } else {
                    BranchList(branches: branches, current: project.git?.here.branch, selection: $selection)
                }
                Field(title: L("Folder name", "Имя папки", "文件夹名称"), hint: folder) {
                    TextField("", text: Binding(get: { name }, set: { name = $0; nameEdited = true })).textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(L("Copy .env files from the main folder", "Скопировать файлы .env из основной папки", "从主文件夹复制 .env 文件"), isOn: $copyEnv)
                        .help(L(
                            "Git does not store them, and without them the project may not start in the new folder",
                            "Git их не хранит, без них проект в новой папке может не запуститься",
                            "Git 不保存这些文件，缺少它们项目在新文件夹中可能无法启动"))
                    Toggle(L("Install dependencies", "Установить зависимости", "安装依赖"), isOn: $install)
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
