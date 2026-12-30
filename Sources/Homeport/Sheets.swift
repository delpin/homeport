import HomeportCore
import SwiftUI

/// Общий вид листов: заголовок, содержимое, кнопки.
struct SheetFrame<Content: View>: View {
    var title: String
    var subtitle: String?
    var width: CGFloat = 560
    var confirm: String
    var canConfirm = true
    var error: String?
    var action: () -> Void
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 17, weight: .semibold))
                if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle) }
            }
            .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 14)
            content
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .padding(.horizontal, 24).padding(.top, 12).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(L("Cancel", "Отмена", "取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(confirm, action: action).keyboardShortcut(.defaultAction).disabled(!canConfirm)
            }
            .controlSize(.large).padding(.horizontal, 24).padding(.vertical, 18)
        }
        .frame(width: width)
    }
}

struct Field<Content: View>: View {
    var title: String
    var hint: String?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12, weight: .medium))
            content
            if let hint { Text(hint).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

private func parsePort(_ text: String) -> Int? {
    guard let port = Int(text.trimmingCharacters(in: .whitespaces)), (1...65535).contains(port) else { return nil }
    return port
}

// MARK: Импорт из package.json

struct ImportSheet: View {
    @EnvironmentObject var model: AppModel
    var draft: ImportDraft
    var existing: ProjectState?

    struct Row: Identifiable { var item: ImportItem; var on: Bool; var title: String; var port: String; var known: Bool; var id: String { item.id } }
    @State private var rows: [Row] = []
    @State private var name = ""
    @State private var error: String?

    private var chosen: [Row] { rows.filter(\.on) }

    var body: some View {
        SheetFrame(title: existing == nil ? L("New Project", "Новый проект", "新建项目") : L(
            "Commands for “\(existing!.name)”",
            "Команды для «\(existing!.name)»",
            "“\(existing!.name)”的命令"),
                   subtitle: "\(shortPath(draft.folder)) · \(draft.manager), \(draft.managerReason)",
                   width: 760, confirm: chosen.isEmpty ? L("Add", "Добавить", "添加") : L("Add \(chosen.count)", "Добавить: \(chosen.count)", "添加 \(chosen.count) 个"),
                   canConfirm: !chosen.isEmpty && !name.trimmingCharacters(in: .whitespaces).isEmpty, error: error, action: save) {
            VStack(alignment: .leading, spacing: 12) {
                if existing == nil {
                    Field(title: L("Project name", "Название проекта", "项目名称")) { TextField("", text: $name).textFieldStyle(.roundedBorder) }
                }
                HStack {
                    Text(L(
                        "Select the commands you need and edit their names",
                        "Отметьте нужные команды и поправьте названия",
                        "勾选需要的命令并修改名称")).font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button(rows.allSatisfy(\.on) ? L("Deselect All", "Снять все", "取消全选") : L("Select All", "Отметить все", "全选")) {
                        let on = !rows.allSatisfy(\.on)
                        for index in rows.indices { rows[index].on = on }
                    }.buttonStyle(.link)
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 8)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach($rows) { $row in
                        HStack(spacing: 12) {
                            Toggle("", isOn: $row.on).labelsHidden().toggleStyle(.checkbox)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.item.script).font(.system(size: 12, weight: .medium, design: .monospaced)).lineLimit(1)
                                Text(row.known ? L("already in the list", "уже в списке", "已在列表中") : row.item.body).font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary).lineLimit(1).help(row.item.body)
                            }
                            .frame(width: 290, alignment: .leading)
                            TextField(L("Name", "Название", "名称"), text: $row.title).textFieldStyle(.roundedBorder).disabled(!row.on)
                            TextField(L("port", "порт", "端口"), text: $row.port).textFieldStyle(.roundedBorder).frame(width: 64).disabled(!row.on)
                                .help(L(
                                    "Optional: the app will see the port itself once the server is up",
                                    "Можно не указывать: приложение увидит порт само, когда сервер поднимется",
                                    "可以不填：服务器启动后应用会自动识别端口"))
                        }
                        .opacity(row.on ? 1 : 0.55)
                        .padding(.horizontal, 24).frame(height: 46)
                        Divider().padding(.leading, 24)
                    }
                }
            }
            .frame(height: min(CGFloat(rows.count) * 47, 380))
        }
        .onAppear {
            name = existing?.name ?? draft.name
            let known = Set(existing?.commands.map(\.command.run) ?? [])
            rows = draft.items.map { item in
                let isKnown = known.contains(item.run)
                return Row(item: item, on: !isKnown, title: item.title, port: item.port.map(String.init) ?? "", known: isKnown)
            }
        }
    }

    private func save() {
        if let bad = chosen.first(where: { !$0.port.isEmpty && parsePort($0.port) == nil }) {
            error = L(
                "The port of “\(bad.title)” must be a number from 1 to 65535",
                "Порт у «\(bad.title)» должен быть числом от 1 до 65535",
                "“\(bad.title)”的端口必须是 1 到 65535 之间的数字")
            return
        }
        if chosen.contains(where: { $0.title.trimmingCharacters(in: .whitespaces).isEmpty }) {
            error = L("Give every selected command a name", "Дайте название каждой отмеченной команде", "请为每个勾选的命令命名")
            return
        }
        let new = chosen.map { Command(title: $0.title, run: $0.item.run, port: parsePort($0.port)) }
        let project = Project(id: existing?.id ?? newID(), name: name, folder: draft.folder,
                              commands: (existing?.commands.map(\.command) ?? []) + new, install: existing?.install)
        model.send(Request("saveProject", project: project), failed: { error = $0.localizedDescription }) { _ in
            model.projectId = project.id
            model.sheet = nil
        }
    }
}

// MARK: Команда вручную и правка

struct CommandSheet: View {
    @EnvironmentObject var model: AppModel
    @State var form: CommandForm
    @State private var port = ""
    @State private var url = ""
    @State private var portRun = ""
    @State private var healthURL = ""
    @State private var healthText = ""
    @State private var more = false
    @State private var error: String?
    private static let newProject = "new"

    var body: some View {
        SheetFrame(title: form.isNew ? L("New Command", "Новая команда", "新建命令") : L(
            "Edit Command",
            "Изменить команду",
            "编辑命令"), confirm: form.isNew ? L("Add", "Добавить", "添加") : L("Save", "Сохранить", "保存"),
                   canConfirm: ready, error: error, action: save) {
            VStack(alignment: .leading, spacing: 14) {
                Field(title: L("Name", "Название", "名称")) {
                    TextField("", text: $form.command.title, prompt: Text(L("Start", "Запустить", "启动"))).textFieldStyle(.roundedBorder)
                }
                if form.isNew {
                    Field(title: L("Project", "Проект", "项目")) {
                        Picker("", selection: Binding(get: { form.projectId ?? Self.newProject }, set: pick)) {
                            ForEach(model.snapshot.projects) { Text($0.name).tag($0.id) }
                            Divider()
                            Text(L("New Project", "Новый проект", "新建项目")).tag(Self.newProject)
                        }.labelsHidden()
                        if form.projectId == nil {
                            TextField("", text: $form.projectName, prompt: Text(L("Project name", "Название проекта", "项目名称"))).textFieldStyle(.roundedBorder)
                        }
                    }
                }
                Field(title: L("Folder", "Папка", "文件夹")) {
                    HStack {
                        TextField("", text: $form.folder, prompt: Text("~/Desktop/projects/…")).textFieldStyle(.roundedBorder)
                        Button(L("Choose…", "Выбрать…", "选择…"), action: chooseFolder)
                    }
                }
                Field(title: L("Command", "Команда", "命令")) {
                    TextField("", text: $form.command.run, prompt: Text("npm start")).textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                }
                Field(title: L("Port", "Порт", "端口"), hint: L(
                    "Not needed for tests and builds. If left empty, the app will see which port was opened.",
                    "Для тестов и сборок не нужен. Если оставить пустым, приложение само увидит, какой порт открылся.",
                    "测试和构建不需要端口。留空时，应用会自动识别打开的端口。")) {
                    TextField("", text: $port, prompt: Text("3000")).textFieldStyle(.roundedBorder).frame(width: 90)
                }
                DisclosureGroup(L("Advanced", "Дополнительно", "高级"), isExpanded: $more) {
                    VStack(alignment: .leading, spacing: 14) {
                        Field(title: L("What to open on click", "Что открывать по клику", "点按时打开的地址")) {
                            TextField("", text: $url, prompt: Text(verbatim: "http://localhost:" + (port.isEmpty ? L(
                                "port",
                                "порт",
                                "端口") : port))).textFieldStyle(.roundedBorder)
                        }
                        Field(title: L("Command for another port", "Команда для другого порта", "用于其他端口的命令"),
                              hint: L(
                                  "Needed for a second instance if the port cannot be changed with --port. Write {port} in place of the port.",
                                  "Нужна для второго экземпляра, если порт не меняется через --port. Вместо порта напишите {port}.",
                                  "当端口无法通过 --port 更改时，启动第二个实例需要它。请用 {port} 代替端口号。")) {
                            TextField("", text: $portRun, prompt: Text("PORT={port} npm start")).textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                        }
                        Field(title: L(
                            "How to recognize this server",
                            "Как узнать этот сервер",
                            "如何识别此服务器"), hint: L(
                                "If the address returns this response, the app recognizes the server even when it was started elsewhere.",
                                "Если по адресу приходит такой ответ, приложение узнает сервер, даже когда его запустили в другом месте.",
                                "如果该地址返回这样的响应，即使服务器是在别处启动的，应用也能识别它。")) {
                            HStack {
                                TextField("", text: $healthURL, prompt: Text("http://127.0.0.1:8787/health")).textFieldStyle(.roundedBorder)
                                TextField("", text: $healthText, prompt: Text(L(
                                    "response contains",
                                    "ответ содержит",
                                    "响应包含"))).textFieldStyle(.roundedBorder).frame(width: 170)
                            }
                        }
                    }.padding(.top, 10)
                }
            }
            .padding(.horizontal, 24)
        }
        .onAppear {
            let command = form.command
            port = command.port.map(String.init) ?? ""
            url = command.url ?? ""; portRun = command.portRun ?? ""
            healthURL = command.health?.url ?? ""; healthText = command.health?.expect ?? ""
        }
    }

    private var ready: Bool {
        func filled(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespaces).isEmpty }
        return filled(form.command.title) && filled(form.command.run) && filled(form.folder) && (form.projectId != nil || filled(form.projectName))
    }

    private func pick(_ id: String) {
        let old = model.snapshot.projects.first { $0.id == form.projectId }
        form.projectId = id == Self.newProject ? nil : id
        // Папку меняем, только если её не правили руками.
        if form.folder.isEmpty || form.folder == old?.folder {
            form.folder = model.snapshot.projects.first { $0.id == id }?.folder ?? ""
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.prompt = L("Choose", "Выбрать", "选择")
        panel.directoryURL = URL(fileURLWithPath: expandPath(form.folder))
        if panel.runModal() == .OK, let picked = panel.url {
            form.folder = picked.path
            if form.projectId == nil && form.projectName.isEmpty { form.projectName = picked.lastPathComponent }
        }
    }

    private func save() {
        var command = form.command
        command.port = parsePort(port)
        if !port.trimmingCharacters(in: .whitespaces).isEmpty && command.port == nil { error = L(
            "The port must be a number from 1 to 65535",
            "Порт должен быть числом от 1 до 65535",
            "端口必须是 1 到 65535 之间的数字"); return }
        command.url = url; command.portRun = portRun
        command.health = healthURL.isEmpty || healthText.isEmpty ? nil : HealthCheck(url: healthURL, expect: healthText)
        let failed: (Error) -> Void = { error = $0.localizedDescription }
        if let id = form.projectId {
            command.folder = form.folder
            model.send(Request("saveCommand", id: id, command: command), failed: failed) { _ in
                model.projectId = id
                model.sheet = nil
            }
        } else {
            let project = Project(name: form.projectName, folder: form.folder, commands: [command])
            model.send(Request("saveProject", project: project), failed: failed) { _ in
                model.projectId = project.id
                model.sheet = nil
            }
        }
    }
}

// MARK: Ещё один экземпляр

struct InstanceSheet: View {
    @EnvironmentObject var model: AppModel
    var project: ProjectState
    var command: Command
    var place: String?
    @State private var random = true
    @State private var randomPort: Int?
    @State private var port = ""
    @State private var error: String?

    @State private var line: PortLine?
    @FocusState private var portFocused: Bool

    private var chosen: Int? { random ? randomPort : parsePort(port) }

    var body: some View {
        SheetFrame(title: L(
            "Another Instance",
            "Ещё один экземпляр",
            "另一个实例"), subtitle: "\(project.name)\(place.flatMap { project.git?.place($0)?.title }.map { " (\($0))" } ?? ""): \(command.title)", width: 500, confirm: L(
            "Start",
            "Запустить",
            "启动"),
                   canConfirm: chosen != nil && !model.pending.contains("new-\(command.id)"), error: error, action: start) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Picker("", selection: $random) {
                        Text(L("Random free port", "Случайный свободный порт", "随机空闲端口")).tag(true)
                        Text(L("Custom port", "Свой порт", "指定端口")).tag(false)
                    }.pickerStyle(.radioGroup).labelsHidden()
                    Spacer()
                }
                HStack(spacing: 8) {
                    if random {
                        Text(randomPort.map(String.init) ?? "…").font(.system(size: 20, weight: .medium)).monospacedDigit()
                        Button { pickRandom() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help(L(
                            "Pick another",
                            "Подобрать другой",
                            "换一个"))
                    } else {
                        TextField("", text: $port, prompt: Text("3001")).textFieldStyle(.roundedBorder).frame(width: 90)
                            .focused($portFocused).onAppear { portFocused = true }
                    }
                }.frame(height: 26)
                if let line {
                    Field(title: L("What will run", "Что запустится", "将要运行"), hint: line.certain ? nil
                          : L(
                              "The port is passed in the PORT variable. If the project does not read it, the server will start on its own port. In that case fill in “Command for another port” in the command settings.",
                              "Порт уйдёт переменной PORT. Если проект её не читает, он поднимется на своём порту. Тогда впишите «Команду для другого порта» в настройках команды.",
                              "端口通过 PORT 变量传递。如果项目不读取该变量，服务器会在自己的端口启动。这时请在命令设置中填写“用于其他端口的命令”。")) {
                        Text(line.line).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .padding(.horizontal, 24)
        }
        .onAppear(perform: pickRandom)
        .onChange(of: random) { error = nil }
        .onChange(of: port) { error = nil }
        .onChange(of: chosen) { _, new in
            guard let new else { line = nil; return }
            model.send(Request("preview", id: command.id, port: new, place: place), failed: { error = $0.localizedDescription }) {
                if $0.port == chosen { line = $0.line }
            }
        }
    }

    private func pickRandom() {
        error = nil
        model.send(Request("preview", id: command.id, place: place), failed: { error = $0.localizedDescription }) { randomPort = $0.port }
    }

    private func start() {
        guard let chosen else { return }
        error = nil
        model.startInstance(command, in: place, port: chosen) { failure in
            if let busy = failure as? PortBusy { error = L(
                "Port \(busy.port) is held by \(busy.holder.summary)",
                "Порт \(busy.port) держит \(busy.holder.summary)",
                "端口 \(busy.port) 被占用：\(busy.holder.summary)") }
            else { error = failure.localizedDescription }
        }
    }
}

// MARK: Проект

struct ProjectSheet: View {
    @EnvironmentObject var model: AppModel
    var project: ProjectState
    @State private var name = ""
    @State private var folder = ""
    @State private var install = ""
    @State private var error: String?

    var body: some View {
        SheetFrame(title: L("Edit Project", "Изменить проект", "编辑项目"), confirm: L("Save", "Сохранить", "保存"), error: error, action: save) {
            VStack(alignment: .leading, spacing: 14) {
                Field(title: L("Name", "Название", "名称")) { TextField("", text: $name).textFieldStyle(.roundedBorder) }
                Field(title: L("Folder", "Папка", "文件夹")) { TextField("", text: $folder).textFieldStyle(.roundedBorder) }
                Field(title: L("How to install dependencies", "Как ставить зависимости", "如何安装依赖"), hint: L(
                    "Empty: the app decides by the lockfile.",
                    "Пусто: приложение выберет по lock-файлу.",
                    "留空：应用根据 lock 文件决定。")) {
                    TextField("", text: $install, prompt: Text("npm ci")).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                }
            }.padding(.horizontal, 24)
        }
        .onAppear { name = project.name; folder = project.folder; install = project.install ?? "" }
    }

    private func save() {
        var changed = project.plain
        changed.name = name; changed.folder = folder
        changed.install = install.trimmingCharacters(in: .whitespaces).isEmpty ? nil : install
        model.send(Request("saveProject", project: changed), failed: { error = $0.localizedDescription }) { _ in model.sheet = nil }
    }
}
