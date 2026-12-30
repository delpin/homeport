import AppKit
import HomeportCore
import SwiftUI
import UserNotifications

/// Окно принимает папки целиком, где бы их ни отпустили.
final class DropHostingView<Content: View>: NSHostingView<Content> {
    var onHover: ((Bool) -> Void)?
    var onDrop: (([String]) -> Void)?

    private func paths(_ info: NSDraggingInfo) -> [String] {
        // Поверх открытой формы не принимаем: она закрылась бы вместе с введённым.
        guard window?.attachedSheet == nil else { return [] }
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls?.map(\.path) ?? []
    }
    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        guard !paths(info).isEmpty else { return [] }
        onHover?(true)
        return .copy
    }
    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation { paths(info).isEmpty ? [] : .copy }
    override func draggingExited(_ info: NSDraggingInfo?) { onHover?(false) }
    override func draggingEnded(_ info: NSDraggingInfo) { onHover?(false) }
    override func prepareForDragOperation(_ info: NSDraggingInfo) -> Bool { !paths(info).isEmpty }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        onHover?(false)
        let dropped = paths(info)
        guard !dropped.isEmpty else { return false }
        onDrop?(dropped)
        return true
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = AppModel()
    var window: NSWindow!
    private(set) var tray: StatusItem!

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.mainMenu = makeMenu()
        makeWindow()
        tray = StatusItem(model: model) { [weak self] in self?.bringForward() }
        model.onQuestion = { [weak self] in self?.questions.append($0); self?.askNext() }
        model.onEvent = { [weak self] in self?.notify($0) }
        model.onUpdate = { [weak self] in self?.notify($0) }
        model.onRestart = { [weak self] in self?.restart(asked: $0) }
        model.startPolling()
        if UITestHook.path == nil { askForNotifications() }
        UITestHook.startIfAsked(self)
        model.watchForUpdates()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 720),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Homeport"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 900, height: 480)
        let view = DropHostingView(rootView: MainView().environmentObject(model))
        view.registerForDraggedTypes([.fileURL])
        view.onHover = { [model] in model.dropping = $0 }
        view.onDrop = { [model] in model.add(paths: $0) }
        window.contentView = view
        window.center()
        if ProcessInfo.processInfo.environment["HOMEPORT_HOME"] == nil { window.setFrameAutosaveName("main") }
        window.makeKeyAndOrderFront(nil)
    }

    // Закрытие окна серверы не трогает: программа остаётся в Dock, окно возвращается щелчком по значку.
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return true
    }
    func application(_ app: NSApplication, open urls: [URL]) {
        window.makeKeyAndOrderFront(nil)
        model.add(paths: urls.filter(\.isFileURL).map(\.path))
    }

    // MARK: Вопросы

    private var questions: [Question] = []
    private var asking = false

    /// По одному: ответ на первый вопрос нередко вызывает второй.
    private func askNext() {
        guard !asking, !questions.isEmpty else { return }
        asking = true
        let question = questions.removeFirst()
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.text
        for answer in question.answers {
            let button = alert.addButton(withTitle: answer.title)
            button.hasDestructiveAction = answer.destructive
            if answer.destructive { button.keyEquivalent = "" } // Return не должен ничего гасить и удалять
        }
        let close = alert.addButton(withTitle: question.answers.isEmpty ? L("OK", "Понятно", "好") : L("Cancel", "Отмена", "取消"))
        close.keyEquivalent = "\u{1b}"
        var parent: NSWindow = window
        while let sheet = parent.attachedSheet { parent = sheet }
        bringForward()
        alert.beginSheetModal(for: parent) { reply in
            let index = reply.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            self.asking = false
            if question.answers.indices.contains(index) { question.answers[index].action() }
            self.askNext()
        }
    }

    // MARK: Выход

    private var restarting = false

    /// Открытую форму перезапуск закрыл бы вместе с введённым. Тогда ждём: кнопка «Перезапустить» останется в окне и в панели.
    private func restart(asked: Bool) {
        guard window.attachedSheet == nil else { if asked { bringForward() }; return }
        restarting = true
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ note: Notification) {
        if restarting { try? Updater.current?.reopenAfterExit() }
    }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        // Служба и команды остаются, новая программа их подхватит.
        if restarting { return .terminateNow }
        // Чужие серверы, узнанные по ответу, не наша забота. При выключении мака вопрос только мешает.
        let ours = model.snapshot.activeRuns.filter(\.ours)
        let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: 0x7768793F) // why?
        guard !ours.isEmpty || model.snapshot.leftovers > 0, reason == nil else { return .terminateNow }

        window.makeKeyAndOrderFront(nil)
        let names = model.snapshot.projects.flatMap { project -> [String] in
            project.commands.flatMap { state in
                state.runs.filter { $0.phase.isActive && $0.ours }.map { run in
                    let tree = run.place.map { " (\(project.git?.place($0)?.title ?? ($0 as NSString).lastPathComponent))" } ?? ""
                    return "\(project.name)\(tree): \(state.command.title)" + (run.port.map { L(", port \($0)", ", порт \($0)", "，端口 \($0)") } ?? "")
                }
            } + project.operations.filter { $0.phase.isActive }.map { "\(project.name): \($0.operation ?? "")" }
        }
        let alert = NSAlert()
        alert.messageText = L("Stop what is running?", "Погасить запущенное?", "停止正在运行的命令？")
        alert.informativeText = (names.isEmpty ? L(
            "Background processes started from here are still running.",
            "Остались фоновые процессы, запущенные отсюда.",
            "从这里启动的后台进程仍在运行。") : names.joined(separator: "\n"))
            + L(
                "\n\nIf you leave them, the commands keep running and show up in the window again when you open it.",
                "\n\nЕсли оставить, команды продолжат работать и снова появятся в окне, когда вы его откроете.",
                "\n\n如果保留，命令会继续运行，下次打开窗口时会再次显示。")
        alert.addButton(withTitle: L("Stop and Quit", "Погасить и выйти", "停止并退出"))
        alert.addButton(withTitle: L("Leave Running", "Оставить работать", "保持运行"))
        alert.addButton(withTitle: L("Cancel", "Отмена", "取消"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            DispatchQueue.global().async {
                let result = Result { try Client().call(Request("stopAll", wait: 15)) }
                // Через цикл событий: главная очередь стоит, если выход попросили из неё.
                RunLoop.main.perform(inModes: [.common, .modalPanel]) {
                    MainActor.assumeIsolated {
                        NSApp.reply(toApplicationShouldTerminate: (try? result.get()) != nil)
                        if case .failure(let error) = result { self.model.show(error) }
                    }
                }
            }
            return .terminateLater
        case .alertSecondButtonReturn: return .terminateNow
        default: return .terminateCancel
        }
    }

    // MARK: Уведомления

    private func askForNotifications() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            UITestHook.record("разрешение на уведомления: \(granted) \(error.map { String(describing: $0) } ?? "")")
            self.checkNotifications()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.checkNotifications() }
        }
    }

    nonisolated private func checkNotifications() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let off = settings.authorizationStatus == .denied
            DispatchQueue.main.async { MainActor.assumeIsolated { self.model.notificationsOff = off } }
        }
    }

    static func text(for event: Event) -> (title: String, body: String) {
        let code = event.exitCode.map { L(", code \($0)", ", код \($0)", "，退出码 \($0)") } ?? ""
        let body = switch event.kind {
        case .up: L(
            "Running on port \(event.port ?? 0). Click to open",
            "Работает на порту \(event.port ?? 0). Нажмите, чтобы открыть",
            "正在端口 \(event.port ?? 0) 上运行，点按打开")
        case .passed: L("Passed", "Прошло", "已通过")
        case .finished: L("Finished", "Завершено", "已完成")
        case .failed: L("Failed\(code)", "Упало\(code)", "失败\(code)")
        case .died: L("The server stopped on its own\(code)", "Сервер остановился сам\(code)", "服务器已自行停止\(code)")
        }
        return ("\(event.project): \(event.command)", body)
    }

    private func notify(_ event: Event) {
        let text = Self.text(for: event)
        UITestHook.record("\(text.title) | \(text.body) | \(event.url ?? "")")
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        if event.kind != .up { content.sound = .default }
        content.userInfo = ["command": event.commandId, "run": event.runId, "url": event.kind == .up ? event.url ?? "" : ""]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "\(event.id)", content: content, trigger: nil)) { error in
            if let error { UITestHook.record("ошибка уведомления: \(error.localizedDescription)") }
        }
    }

    nonisolated private static let updateCategory = "update"

    /// О каждой версии один раз, дальше о ней напоминает полоска в окне.
    private func notify(_ release: Release) {
        guard model.isNews(release) else { return }
        let content = UNMutableNotificationContent()
        content.title = Update(release: release).title
        content.body = L("Click to update. Running commands will keep working", "Нажмите, чтобы обновить. Запущенные команды продолжат работать",
                         "点按即可更新，正在运行的命令不受影响")
        content.categoryIdentifier = Self.updateCategory
        UITestHook.record("\(content.title) | \(content.body)")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.updateCategory, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent note: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.notification.request.content.categoryIdentifier == Self.updateCategory {
            return await MainActor.run { model.applyUpdate() }
        }
        let info = response.notification.request.content.userInfo
        let url = info["url"] as? String ?? "", command = info["command"] as? String ?? "", run = info["run"] as? String ?? ""
        await MainActor.run { clicked(url: url, command: command, run: run) }
    }

    /// Поднявшийся сервер открываем в браузере, остальное показываем в окне вместе с логом.
    func clicked(url: String, command: String, run: String) {
        if let address = URL(string: url), !url.isEmpty { NSWorkspace.shared.open(address); return }
        for project in model.snapshot.projects {
            let runs = project.commands.flatMap(\.runs) + project.operations
            guard let found = runs.first(where: { $0.id == run }) else { continue }
            model.show(project, found.place)
            model.select(found.extra || found.operation != nil ? run : command)
        }
        bringForward()
    }

    // MARK: Меню

    private func makeMenu() -> NSMenu {
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let item = NSMenuItem(), menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            item.submenu = menu
            return item
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mask: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mask
            return item
        }
        let menu = NSMenu()
        menu.addItem(submenu("Homeport", [
            item(L("About Homeport", "О программе «Homeport»", "关于 Homeport"), #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            item(L("Check for Updates…", "Проверить обновления…", "检查更新…"), Updater.current == nil ? nil : #selector(checkForUpdates)), .separator(),
            item(L("Hide Homeport", "Скрыть", "隐藏 Homeport"), #selector(NSApplication.hide(_:)), "h"),
            item(L("Hide Others", "Скрыть остальные", "隐藏其他"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]), .separator(),
            item(L("Quit Homeport", "Выйти", "退出 Homeport"), #selector(NSApplication.terminate(_:)), "q"),
        ]))
        menu.addItem(submenu(L("File", "Файл", "文件"), [
            item(L("Add Project…", "Добавить проект…", "添加项目…"), #selector(addProject), "o"),
            item(L("New Command…", "Новая команда…", "新建命令…"), #selector(addCommand), "n"), .separator(),
            item(L("Close Window", "Закрыть окно", "关闭窗口"), #selector(NSWindow.performClose(_:)), "w"),
        ]))
        menu.addItem(submenu(L("Edit", "Правка", "编辑"), [
            item(L("Undo", "Отменить", "撤销"), Selector(("undo:")), "z"), item(L("Redo", "Повторить", "重做"), Selector(("redo:")), "z", [.command, .shift]), .separator(),
            item(L("Cut", "Вырезать", "剪切"), #selector(NSText.cut(_:)), "x"), item(L("Copy", "Скопировать", "拷贝"), #selector(NSText.copy(_:)), "c"),
            item(L("Paste", "Вставить", "粘贴"), #selector(NSText.paste(_:)), "v"), item(L("Select All", "Выбрать всё", "全选"), #selector(NSText.selectAll(_:)), "a"),
        ]))
        let windows = submenu(L("Window", "Окно", "窗口"), [
            item(L("Minimize", "Свернуть", "最小化"), #selector(NSWindow.performMiniaturize(_:)), "m"),
            item(L("Show Window", "Показать окно", "显示窗口"), #selector(showWindow), "0"),
        ])
        menu.addItem(windows)
        NSApp.windowsMenu = windows.submenu
        return menu
    }

    @objc private func checkForUpdates() { Task { await model.lookForUpdate(asked: true) } }
    @objc private func addProject() { showWindow(); model.chooseFolder() }
    @objc private func addCommand() { showWindow(); model.newCommand() }
    /// Из строки меню окно зовут, когда активна другая программа. Проверка окна фокус у человека не отбирает.
    private func bringForward() {
        tray.close()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if UITestHook.path == nil { NSApp.activate(ignoringOtherApps: true) }
    }
    @objc private func showWindow() { window.makeKeyAndOrderFront(nil) }
}
