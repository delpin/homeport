import HomeportCore
import SwiftUI

struct MainView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            Sidebar().frame(width: 264)
            Divider()
            VStack(spacing: 0) {
                if let project = model.project {
                    ProjectView(project: project, place: model.place)
                } else if model.loaded {
                    Empty()
                } else if model.connectionError == nil {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                UpdateStrip()
                if let error = model.connectionError {
                    Banner(icon: "bolt.horizontal.circle", text: error)
                }
                if model.snapshot.access == .asking {
                    Banner(icon: "folder.badge.questionmark",
                           text: L(
                               "macOS is asking for access to the folder with your projects. Click “Allow” in its dialog, otherwise the commands will not start",
                               "macOS спрашивает доступ к папке с проектами. Нажмите «Разрешить» в её окне, иначе команды не запустятся",
                               "macOS 正在请求访问项目所在的文件夹。请在系统对话框中点按“允许”，否则命令无法启动"))
                }
                if model.snapshot.access == .denied {
                    Banner(icon: "folder.badge.minus", text: L(
                        "macOS denies access to the folder with your projects: the commands will not start",
                        "macOS не пускает к папке с проектами: команды не запустятся",
                        "macOS 拒绝访问项目所在的文件夹：命令无法启动"), button: L("Open Settings", "Открыть настройки", "打开设置")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                if model.notificationsOff {
                    Banner(icon: "bell.slash", text: L(
                        "Notifications are off: the app will not tell you about starts and crashes",
                        "Уведомления выключены: о запуске и падении приложение не сообщит",
                        "通知已关闭：应用不会提示启动和崩溃"), button: L("Turn On", "Включить", "开启")) {
                        let id = Bundle.main.bundleIdentifier ?? ""
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .ignoresSafeArea()
        .overlay { if model.dropping { DropHint() } }
        .sheet(item: $model.sheet) { sheet in
            Group {
                switch sheet {
                case .importing(let draft, let project): ImportSheet(draft: draft, existing: project)
                case .command(let form): CommandSheet(form: form)
                case .instance(let project, let command, let place): InstanceSheet(project: project, command: command, place: place)
                case .project(let project): ProjectSheet(project: project)
                case .commit(let project, let place, let path): CommitSheet(project: project, place: place, path: path)
                case .branch(let project): BranchSheet(project: project)
                case .worktree(let project): WorktreeSheet(project: project)
                }
            }
            .environmentObject(model)
        }
    }
}

private struct Banner: View {
    var icon: String
    var text: String
    var button: String?
    var action: () -> Void = {}
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.orange)
            Text(text).lineLimit(2)
            Spacer()
            if let button { Button(button, action: action) }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(.orange.opacity(0.12))
    }
}

private struct DropHint: View {
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor).opacity(0.85)
            RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6])).padding(24)
            VStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 40, weight: .light)).foregroundStyle(Color.accentColor)
                Text(L("Release to add commands", "Отпустите, чтобы добавить команды", "松开以添加命令")).font(.title2)
                Text(L(
                    "A project folder, package.json or a lockfile",
                    "Папка проекта, package.json или lock-файл",
                    "项目文件夹、package.json 或 lock 文件")).foregroundStyle(.secondary)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

private struct Empty: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "shippingbox").font(.system(size: 44, weight: .light)).foregroundStyle(.secondary)
            Text(L("Drop a project folder here", "Перетащите сюда папку проекта", "将项目文件夹拖到这里")).font(.title2)
            Text(L(
                "The app will show the commands from package.json",
                "Приложение покажет команды из package.json",
                "应用会显示 package.json 中的命令")).foregroundStyle(.secondary)
            HStack {
                Button(L("Choose Folder…", "Выбрать папку…", "选择文件夹…")) { model.chooseFolder() }
                Button(L("Add Manually…", "Завести вручную…", "手动添加…")) { model.newCommand() }
            }.padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Проекты

private struct Sidebar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("Projects", "Проекты", "项目")).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.leading, 18).padding(.top, 50).padding(.bottom, 6)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.snapshot.projects) { ProjectNode(project: $0) }
                }
                .padding(.horizontal, 10)
            }
            Divider()
            Menu {
                Button(L("Folder or package.json…", "Папка или package.json…", "文件夹或 package.json…")) { model.chooseFolder() }
                Button(L("Command Manually…", "Команда вручную…", "手动添加命令…")) { model.newCommand() }
            } label: {
                Label(L("Add", "Добавить", "添加"), systemImage: "plus")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
        .frame(maxHeight: .infinity)
        .background(VisualEffect(material: .sidebar))
    }
}

/// Проект и его worktree деревом.
private struct ProjectNode: View {
    @EnvironmentObject var model: AppModel
    var project: ProjectState

    private var trees: [GitPlace] { project.git?.worktrees.filter { !$0.missing } ?? [] }
    private var isOpen: Bool { !model.collapsed.contains(project.id) }
    private var isCurrent: Bool { project.id == model.project?.id }

    var body: some View {
        VStack(spacing: 2) {
            TreeRow(title: project.name, detail: project.git?.here.title, place: project.git?.here, active: project.activeCount(in: nil),
                    icon: project.folderExists ? "shippingbox.fill" : "exclamationmark.triangle.fill", broken: !project.folderExists,
                    isSelected: isCurrent && model.place == nil) { model.show(project, nil) }
                .overlay(alignment: .leading) {
                    if !trees.isEmpty {
                        Button { if isOpen { model.collapsed.insert(project.id) } else { model.collapsed.remove(project.id) } } label: {
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                                .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 18, height: 40).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(isOpen ? L("Collapse", "Свернуть", "折叠") : L("Show worktrees", "Показать worktree", "显示 worktree"))
                    }
                }
                .contextMenu { ProjectMenu(project: project) }
            if isOpen {
                ForEach(trees) { tree in
                    let folder = (tree.path as NSString).lastPathComponent
                    TreeRow(title: tree.title, detail: folder == tree.title ? nil : folder, place: tree, active: project.activeCount(in: tree.path),
                            icon: "arrow.triangle.branch", isSelected: isCurrent && model.place == tree.path, isChild: true) { model.show(project, tree.path) }
                        .contextMenu {
                            Button(L(
                                "Show in Finder",
                                "Показать папку в Finder",
                                "在“访达”中显示")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: tree.path)]) }
                            Button(L(
                                "Remove Worktree…",
                                "Удалить worktree…",
                                "删除 worktree…"), role: .destructive) { model.askRemoveWorktree(project, tree) }.disabled(tree.isMain)
                        }
                }
            }
        }
    }
}

private struct TreeRow: View {
    var title: String
    var detail: String?
    var place: GitPlace?
    var active: Int
    var icon: String
    var broken = false
    var isSelected: Bool
    var isChild = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: isChild ? 11 : 13))
                    .foregroundStyle(broken ? .orange : active > 0 ? .green : .secondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: isChild ? 12 : 13)).lineLimit(1).truncationMode(.middle)
                    if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                }
                Spacer(minLength: 4)
                if let place { GitBadges(place: place) }
                if active > 0 {
                    Text("\(active)").font(.system(size: 11, weight: .semibold)).monospacedDigit()
                        .padding(.horizontal, 7).padding(.vertical, 2).background(Color.green.opacity(0.2), in: Capsule())
                        .foregroundStyle(.green).help(L("Commands running: \(active)", "Работает команд: \(active)", "正在运行的命令：\(active)"))
                }
            }
            .padding(.leading, isChild ? 36 : 18).padding(.trailing, 8).frame(height: detail == nil && isChild ? 28 : 40).contentShape(Rectangle())
            .background(isSelected ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .help(title)
        }
        .buttonStyle(.plain)
    }
}

private struct ProjectMenu: View {
    @EnvironmentObject var model: AppModel
    var project: ProjectState
    var body: some View {
        Button(L("Add Commands from package.json…", "Добавить команды из package.json…", "从 package.json 添加命令…")) { model.add(paths: [project.folder]) }
        Button(L("Show in Finder", "Показать папку в Finder", "在“访达”中显示")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.folder)]) }
        Button(L("Edit Project…", "Изменить проект…", "编辑项目…")) { model.sheet = .project(project) }
        Divider()
        Button(L("Delete Project…", "Удалить проект…", "删除项目…"), role: .destructive) { model.askDelete(project) }
    }
}

// MARK: Команды

enum Columns {
    static let status: CGFloat = 176, port: CGFloat = 84, time: CGFloat = 104, actions: CGFloat = 206
}

private struct ProjectView: View {
    @EnvironmentObject var model: AppModel
    var project: ProjectState
    var place: String?
    @State private var logHeight: CGFloat = 230

    private var folder: String { place ?? project.folder }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(project.name).font(.system(size: 22, weight: .semibold)).lineLimit(1)
                    Text(project.folderExists ? shortPath(folder) : L(
                        "The folder no longer exists: \(shortPath(folder))",
                        "Папки больше нет: \(shortPath(folder))",
                        "文件夹已不存在：\(shortPath(folder))"))
                        .font(.system(size: 12)).foregroundStyle(project.folderExists ? Color.secondary : .orange)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                Spacer()
                Button { model.newCommand() } label: { Label(L("Command", "Команда", "命令"), systemImage: "plus") }
                Menu { ProjectMenu(project: project) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).menuIndicator(.hidden).fixedSize()
            }
            .padding(.horizontal, 24).padding(.top, 30).padding(.bottom, 14)
            if let git = project.git, let here = git.place(place) { GitBar(project: project, place: here, path: place) }

            // Заголовок лежит внутри прокрутки, иначе полоса прокрутки сдвигает строки относительно него.
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                        Section {
                            ForEach(project.commands) { state in
                                CommandRow(project: project, place: place, state: state, run: state.main(in: place)).id(state.id)
                                ForEach(state.extras(in: place)) {
                                    CommandRow(project: project, place: place, state: state, run: $0).id($0.id)
                                }
                            }
                        } header: { TableHeader() }
                    }
                }
                // Панель лога закрывает нижние строки, а выбранная должна остаться на виду.
                .onChange(of: model.logOpen ? model.selected : nil) { _, row in
                    guard let row else { return }
                    DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.2)) { reader.scrollTo(row) } }
                }
            }
            if model.logOpen, let (title, runId) = shownLog {
                LogPanel(title: title, runId: runId, height: $logHeight)
            }
        }
    }

    /// Лог выбранной строки, если она из этого проекта.
    private var shownLog: (String, String?)? {
        if let run = project.operations.first(where: { $0.id == model.selected }) {
            let result = run.phase == .done ? L("done", "готово", "完成") : run.phase == .failed ? L(
                "failed",
                "не получилось",
                "失败") : run.phase == .stopped ? L("stopped", "остановлено", "已停止") : L("in progress…", "идёт…", "进行中…")
            return ("\(run.operation ?? ""): \(result)", run.id)
        }
        for state in project.commands {
            if state.id == model.selected { return (state.command.title, state.main(in: place).flatMap { $0.external ? nil : $0.id }) }
            if let run = state.extras(in: place).first(where: { $0.id == model.selected }) {
                return (L(
                    "\(state.command.title), port \(run.port ?? run.wantedPort ?? 0)",
                    "\(state.command.title), порт \(run.port ?? run.wantedPort ?? 0)",
                    "\(state.command.title)，端口 \(run.port ?? run.wantedPort ?? 0)"), run.id)
            }
        }
        return nil
    }
}

private struct TableHeader: View {
    var body: some View {
        HStack(spacing: 0) {
            Text(L("Name", "Название", "名称")).frame(maxWidth: .infinity, alignment: .leading)
            Text(L("Status", "Статус", "状态")).frame(width: Columns.status, alignment: .leading)
            Text(L("Port", "Порт", "端口")).frame(width: Columns.port, alignment: .leading)
            Text(L("Started", "Запуск", "启动时间")).frame(width: Columns.time, alignment: .leading)
            Text(L("Actions", "Действия", "操作")).frame(width: Columns.actions, alignment: .leading)
        }
        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        .padding(.leading, 24).padding(.trailing, 16).frame(height: 26)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct CommandRow: View {
    @EnvironmentObject var model: AppModel
    var project: ProjectState
    var place: String?
    var state: CommandState
    var run: Run?
    @State private var hovering = false

    private var command: Command { state.command }
    private var isExtra: Bool { run?.extra == true }
    private var rowId: String { isExtra ? run!.id : command.id }
    private var isActive: Bool { run?.phase.isActive == true }
    private var isBusy: Bool { model.pending.contains(rowId) || run.map { model.pending.contains($0.id) || $0.phase == .stopping } ?? false }

    var body: some View {
        HStack(spacing: 0) {
            name.frame(maxWidth: .infinity, alignment: .leading)
            StatusView(project: project.name, command: command, run: run, holder: isExtra ? nil : state.blocker(in: place)).frame(width: Columns.status, alignment: .leading)
            port.frame(width: Columns.port, alignment: .leading)
            HStack { StartedView(run: run) }.frame(width: Columns.time, alignment: .leading)
            actions.frame(width: Columns.actions, alignment: .leading)
        }
        .padding(.leading, 24).padding(.trailing, 16).frame(height: 54)
        .background(model.logOpen && model.selected == rowId ? Color.accentColor.opacity(0.12) : hovering ? Color.primary.opacity(0.04) : .clear)
        .overlay(alignment: .bottom) { Divider().padding(.leading, 24) }
        .contentShape(Rectangle())
        .onTapGesture { model.select(rowId) }
        .onHover { hovering = $0 }
        .contextMenu { menu }
    }

    private var name: some View {
        HStack(spacing: 8) {
            if isExtra { Image(systemName: "arrow.turn.down.right").foregroundStyle(.tertiary).padding(.leading, 6) }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(isExtra ? L("Another instance", "Ещё один экземпляр", "另一个实例") : command.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if !isExtra { star }
                }
                Text(run.flatMap { $0.external ? nil : $0.line } ?? command.mainLine).font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            .help(command.mainLine)
        }
        .padding(.trailing, 14)
    }

    private var isFavorite: Bool { command.favorite == true }
    private var starTitle: String {
        isFavorite ? L("Remove from Favourites", "Убрать из избранного", "取消收藏") : L("Add to Favourites", "В избранное", "加入收藏")
    }
    private var star: some View {
        Button { model.setFavorite(command, !isFavorite) } label: {
            Image(systemName: isFavorite ? "star.fill" : "star").font(.system(size: 11))
                .foregroundStyle(isFavorite ? Color.yellow : Color.secondary.opacity(hovering ? 0.9 : 0.35))
                .frame(width: 18, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(starTitle)
        .help(isFavorite ? starTitle : L("Show in the menu bar", "Показывать в строке меню", "显示在菜单栏中"))
    }

    @ViewBuilder private var port: some View {
        if let run, run.phase == .up, let number = run.port {
            Button { model.open(command, run) } label: {
                HStack(spacing: 3) {
                    Text(String(number)).underline()
                    Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                }
            }
            .buttonStyle(.plain).foregroundStyle(Color.accentColor).help(L("Open", "Открыть", "打开") + " " + (command.address(port: number) ?? ""))
        } else if let number = (isActive ? run?.wantedPort : nil) ?? (isExtra ? run?.wantedPort : command.port) {
            Text(String(number)).foregroundStyle(.secondary)
        } else {
            Text(L("none", "нет", "无")).foregroundStyle(.tertiary)
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if isActive {
                Button { if let run { model.stop(run, command) } } label: {
                    Label(L("Stop", "Остановить", "停止"), systemImage: "stop.fill").frame(width: 104)
                }.disabled(isBusy)
            } else if isExtra {
                Button { if let run { model.send(Request("dismiss", id: run.id)) } } label: {
                    Label(L("Dismiss", "Убрать", "移除"), systemImage: "xmark").frame(width: 104)
                }
            } else {
                Button { model.launch(state, in: place) } label: { Label(L("Start", "Запустить", "启动"), systemImage: "play.fill").frame(width: 104) }
                    .tint(.accentColor).disabled(isBusy || !project.folderExists)
            }
            if !isExtra {
                Button { model.sheet = .instance(project, command, place: place) } label: { Image(systemName: "plus.square.on.square") }
                    .help(L("Start another instance on a different port", "Запустить ещё один экземпляр на другом порту", "在其他端口启动另一个实例"))
                    .opacity(canCopy ? 1 : 0).disabled(!canCopy)
            }
            Menu { menu } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).menuIndicator(.hidden).fixedSize()
        }
        .labelStyle(.titleAndIcon)
    }

    /// Второй экземпляр нужен серверам: тестам и сборкам порт ни к чему.
    private var canCopy: Bool { command.port != nil || run?.port != nil }

    @ViewBuilder private var menu: some View {
        if let run, run.phase == .up, run.port != nil { Button(L("Open in Browser", "Открыть в браузере", "在浏览器中打开")) { model.open(command, run) } }
        Button(L("Show Log", "Показать лог", "显示日志")) { model.select(rowId) }
        if !isExtra {
            if canCopy { Button(L("Another Instance…", "Ещё один экземпляр…", "另一个实例…")) { model.sheet = .instance(project, command, place: place) } }
            Divider()
            Button(starTitle) { model.setFavorite(command, !isFavorite) }
            Button(L("Edit…", "Изменить…", "编辑…")) {
                model.sheet = .command(CommandForm(command: command, projectId: project.id, folder: command.folder ?? project.folder, isNew: false))
            }
            Button(L("Delete…", "Удалить…", "删除…"), role: .destructive) { model.askDelete(command, in: project) }
                .disabled(state.runs.contains { $0.phase.isActive && !$0.external })
        }
    }
}

private struct StatusView: View {
    var project: String
    var command: Command
    var run: Run?
    var holder: Holder?

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Group {
                if run?.phase == .starting || run?.phase == .stopping {
                    ProgressView().controlSize(.mini).frame(width: 9, height: 9)
                } else {
                    Circle().fill(color).frame(width: 9, height: 9)
                }
            }.padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13)).lineLimit(1)
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
        }
        .padding(.trailing, 10)
        .help(help)
    }

    private var showsHolder: Bool { holder != nil && run?.phase.isActive != true }
    private var title: String {
        if showsHolder { return L("Port is busy", "Порт занят", "端口被占用") }
        guard let run else { return L("Stopped", "Остановлена", "已停止") }
        let text = run.statusText(command)
        return text.prefix(1).uppercased() + text.dropFirst()
    }
    private var detail: String? {
        if showsHolder, let holder {
            if let owner = holder.owner { return owner.replacingOccurrences(of: project + ": ", with: "") }
            return holder.name + (holder.proc.map { L(", process \($0.pid)", ", процесс \($0.pid)", "，进程 \($0.pid)") } ?? "")
        }
        guard let run else { return nil }
        // Название проекта не повторяем: сервер подняла соседняя команда.
        if run.external {
            guard let owner = run.owner?.replacingOccurrences(of: project + ": ", with: "") else { return run.ours ? nil : L(
                "not started from here",
                "запущен не отсюда",
                "不是从这里启动的") }
            return L("from “\(owner)”", "из «\(owner)»", "来自“\(owner)”")
        }
        if run.phase == .starting, run.wantedPort != nil, !run.otherPorts.isEmpty {
            return L("open so far: ", "пока открыт ", "目前已打开 ") + run.otherPorts.map(String.init).joined(separator: ", ")
        }
        return nil
    }
    private var help: String {
        guard showsHolder, let holder else { return "" }
        let port = command.port ?? 0
        return L("Port \(port) is held by \(holder.summary)", "Порт \(port) держит \(holder.summary)", "端口 \(port) 被占用：\(holder.summary)")
    }
    private var color: Color {
        showsHolder ? .orange : run?.color ?? Run.idleColor
    }
}

extension Run {
    static let idleColor = Color.secondary.opacity(0.45)
    var color: Color {
        switch phase {
        case .up: .green
        case .done: wasUp && wantedPort != nil ? .orange : .green
        case .failed: .red
        default: Self.idleColor
        }
    }
}

private struct StartedView: View {
    var run: Run?
    var body: some View {
        if let run {
            TimelineView(.periodic(from: .now, by: 20)) { context in
                Text(Self.ago(run.startedAt, now: context.date)).foregroundStyle(.secondary).font(.system(size: 12))
                    .help(run.startedAt.formatted(.dateTime.day().month().hour().minute()))
            }
        }
    }
    static func ago(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return L("just now", "только что", "刚刚") }
        if minutes < 60 { return L("\(minutes) min ago", "\(minutes) мин назад", "\(minutes) 分钟前") }
        if minutes < 60 * 24 { return L("\(minutes / 60) h ago", "\(minutes / 60) ч назад", "\(minutes / 60) 小时前") }
        return L("\(minutes / 1440) d ago", "\(minutes / 1440) дн назад", "\(minutes / 1440) 天前")
    }
}

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
