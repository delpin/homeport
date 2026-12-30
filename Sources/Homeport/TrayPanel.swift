import AppKit
import Combine
import HomeportCore
import SwiftUI

/// Якорь в строке меню и панель под ним.
@MainActor
final class StatusItem: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let openWindow: () -> Void
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var panel: TrayPanel?
    private var outside: Any?
    private var watching: AnyCancellable?

    init(model: AppModel, openWindow: @escaping () -> Void) {
        self.model = model
        self.openWindow = openWindow
        super.init()
        guard let button = item.button else { return }
        button.image = Self.anchor
        button.imagePosition = .imageLeading
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        button.target = self
        button.action = #selector(toggle)
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        watching = model.$snapshot.map { Tray($0).running }.removeDuplicates().sink { count in
            button.title = count > 0 ? "\(count)" : ""
            button.setAccessibilityLabel(L("Homeport, running: \(count)", "Homeport, работает: \(count)", "Homeport，运行中：\(count)"))
        }
    }

    var button: NSStatusBarButton? { item.button }
    var window: NSPanel? { panel }
    private var buttonWindow: NSWindow? { item.button?.window }

    @objc func toggle() {
        if panel == nil { open() } else { close() }
    }

    private func open() {
        let panel = TrayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.close() }

        let back = NSVisualEffectView()
        back.material = .menu
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = 12
        back.layer?.cornerCurve = .continuous
        back.layer?.masksToBounds = true
        let screen = buttonWindow?.screen ?? NSScreen.main
        let limit = max(200, (screen?.visibleFrame.height ?? 800) - 220)
        let view = NSHostingView(rootView: TrayView(listLimit: min(limit, 560), resized: { [weak self] in self?.place(height: $0) },
                                                    openWindow: { [weak self] in self?.close(); self?.openWindow() })
            .environmentObject(model))
        view.sizingOptions = []
        view.autoresizingMask = [.width, .height]
        back.addSubview(view)
        panel.contentView = back
        self.panel = panel
        place(height: 200)

        // Программа не становится активной: окно, в котором человек работал, остаётся впереди.
        panel.orderFrontRegardless()
        DispatchQueue.main.async { if self.panel != nil { self.item.button?.highlight(true) } }
        // Во время проверки человек щёлкает по своим делам, панель от этого закрываться не должна.
        guard UITestHook.path == nil else { return }
        panel.makeKey()
        panel.makeFirstResponder(nil)
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            // Щелчок по самому якорю закроет панель через toggle, иначе она тут же открылась бы снова.
            guard let self, self.buttonWindow?.frame.contains(NSEvent.mouseLocation) != true else { return }
            self.close()
        }
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        if let outside { NSEvent.removeMonitor(outside) }
        outside = nil
        item.button?.highlight(false)
        panel.delegate = nil
        panel.close()
    }

    func windowDidResignKey(_ note: Notification) { if UITestHook.path == nil { close() } }

    /// Верх панели стоит под якорем, растёт она вниз.
    private func place(height: CGFloat) {
        guard let panel, let anchor = buttonWindow else { return }
        let area = (anchor.screen ?? NSScreen.main)?.visibleFrame ?? anchor.frame
        let x = max(area.minX + 8, min(anchor.frame.minX, area.maxX - TrayView.width - 8))
        let frame = NSRect(x: x, y: anchor.frame.minY - 4 - height, width: TrayView.width, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: true); panel.invalidateShadow() }
    }

    /// Тот же якорь, что на значке программы, одним цветом: его подбирает система.
    static let anchor: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let lines = NSBezierPath()
            lines.lineWidth = 1.5; lines.lineCapStyle = .round; lines.lineJoinStyle = .round
            lines.appendOval(in: NSRect(x: 7, y: 12.4, width: 4, height: 4))
            lines.move(to: NSPoint(x: 9, y: 12.4)); lines.line(to: NSPoint(x: 9, y: 2.2))
            lines.move(to: NSPoint(x: 6.2, y: 10)); lines.line(to: NSPoint(x: 11.8, y: 10))
            lines.move(to: NSPoint(x: 9 + 6.2 * cos(190 * .pi / 180), y: 8.4 + 6.2 * sin(190 * .pi / 180)))
            lines.appendArc(withCenter: NSPoint(x: 9, y: 8.4), radius: 6.2, startAngle: 190, endAngle: 350)
            lines.stroke()
            for side in [CGFloat(-1), 1] {
                let fluke = NSBezierPath()
                fluke.lineJoinStyle = .round; fluke.lineWidth = 0.6
                fluke.move(to: NSPoint(x: 9 + side * 6.6, y: 9.6)); fluke.line(to: NSPoint(x: 9 + side * 8.3, y: 6.2))
                fluke.line(to: NSPoint(x: 9 + side * 4.4, y: 6.8)); fluke.close(); fluke.fill(); fluke.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }()
}

/// Принимает клавиши, не делая программу активной.
private final class TrayPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        let composing = (firstResponder as? NSTextView)?.hasMarkedText() == true
        if event.type == .keyDown, event.keyCode == 53, !composing { onEscape?() } else { super.sendEvent(event) }
    }
}

// MARK: Содержимое

private struct TrayView: View {
    static let width: CGFloat = 340
    @EnvironmentObject var model: AppModel
    var listLimit: CGFloat
    var resized: (CGFloat) -> Void
    var openWindow: () -> Void
    @State private var listHeight: CGFloat = 0

    var body: some View {
        let tray = Tray(model.snapshot)
        VStack(spacing: 0) {
            UpdateStrip(compact: true)
            if let error = model.connectionError {
                Text(error).font(.system(size: 12)).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                Divider()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SectionTitle(text: L("Favourites", "Избранное", "收藏"))
                    if tray.favorites.isEmpty { hint }
                    ForEach(tray.favorites) { TrayProject(group: $0, isFavorite: true, openWindow: openWindow) }
                    if !tray.others.isEmpty {
                        SectionTitle(text: L("Also running", "Ещё работает", "其他运行中")).padding(.top, 6)
                        ForEach(tray.others) { TrayProject(group: $0, isFavorite: false, openWindow: openWindow) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(listHeight, 40), listLimit))
            Divider()
            PortSection()
            Divider()
            TrayFooter(openWindow: openWindow)
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resized($0) }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var hint: some View {
        Text(L("Star commands in the window and they will appear here.",
               "Отметьте команды звёздочкой в окне, и они появятся здесь.",
               "在窗口中为命令加星标，它们就会显示在这里。"))
            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 6)
    }
}

private struct SectionTitle: View {
    var text: String
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 4)
    }
}

private struct TrayProject: View {
    @EnvironmentObject var model: AppModel
    var group: Tray.Group
    var isFavorite: Bool
    var openWindow: () -> Void

    private var isOpen: Bool { !isFavorite || !model.trayCollapsed.contains(group.id) }

    var body: some View {
        Button {
            guard isFavorite else { return }
            if isOpen { model.trayCollapsed.insert(group.id) } else { model.trayCollapsed.remove(group.id) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 12).opacity(isFavorite ? 1 : 0)
                Text(group.project.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
                if !isOpen && group.running > 0 {
                    Text("\(group.running)").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(.green)
                }
            }
            .padding(.leading, 10).padding(.trailing, 14).frame(height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if isOpen {
            ForEach(group.rows) { TrayRow(project: group.project, row: $0, isFavorite: isFavorite, openWindow: openWindow) }
        }
    }
}

private struct TrayRow: View {
    @EnvironmentObject var model: AppModel
    var project: ProjectState
    var row: Tray.Row
    var isFavorite: Bool
    var openWindow: () -> Void
    @State private var hovering = false

    private var command: Command { row.state.command }
    private var run: Run? { row.run }
    private var isActive: Bool { run?.phase.isActive == true }
    private var isCopy: Bool { isFavorite && !row.isMain }
    private var blocker: Holder? { row.isMain ? row.state.blocker(in: nil) : nil }
    private var isBusy: Bool {
        (row.isMain && model.pending.contains(command.id)) || run.map { model.pending.contains($0.id) || $0.phase == .stopping } ?? false
    }
    private var place: String? {
        run?.place.map { project.git?.place($0)?.title ?? ($0 as NSString).lastPathComponent }
    }
    private var copyTitle: String { place ?? L("Another instance", "Ещё один экземпляр", "另一个实例") }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: showLog) {
                HStack(spacing: 8) {
                    Group {
                        if run?.phase == .starting || run?.phase == .stopping {
                            ProgressView().controlSize(.mini).scaleEffect(0.8)
                        } else {
                            Circle().fill(blocker != nil ? .orange : run?.color ?? Run.idleColor).frame(width: 8, height: 8)
                        }
                    }.frame(width: 10, height: 10)
                    if isCopy { Image(systemName: run?.place == nil ? "plus.square.on.square" : "arrow.triangle.branch").font(.system(size: 10)).foregroundStyle(.secondary) }
                    Text(isCopy ? copyTitle : command.title).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                    if !isFavorite, let place { Text(place).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(L("Show the log in the window", "Показать лог в окне", "在窗口中显示日志"))
            status
            Button(action: act) {
                Image(systemName: isActive ? "stop.fill" : "play.fill").font(.system(size: 11))
                    .foregroundStyle(isBusy ? Color.secondary : isActive ? .primary : .accentColor)
                    .frame(width: 26, height: 22)
                    .background(Color.primary.opacity(hovering ? 0.1 : 0.05), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(isBusy || (!isActive && !project.folderExists))
            .help(actionTitle).accessibilityLabel("\(actionTitle): \(command.title)")
        }
        .padding(.leading, isCopy ? 44 : 26).padding(.trailing, 12).frame(height: 28)
        .background(hovering ? Color.primary.opacity(0.06) : .clear)
        .onHover { hovering = $0 }
    }

    private var actionTitle: String { isActive ? L("Stop", "Остановить", "停止") : L("Start", "Запустить", "启动") }

    @ViewBuilder private var status: some View {
        if let run, run.phase == .up, let port = run.port {
            Button { model.open(command, run) } label: {
                HStack(spacing: 2) {
                    Text(String(port)).monospacedDigit()
                    Image(systemName: "arrow.up.right").font(.system(size: 8, weight: .semibold))
                }
                .font(.system(size: 12)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Color.accentColor)
            .help(L("Open", "Открыть", "打开") + " " + (command.address(port: port) ?? ""))
        } else if let blocker {
            Text(L("port is busy", "порт занят", "端口被占用")).font(.system(size: 11)).foregroundStyle(.orange).help(blocker.summary)
        } else if let run, run.phase != .stopped {
            Button(action: showLog) { Text(run.statusText(command)).font(.system(size: 11)) }
                .buttonStyle(.plain).foregroundStyle(run.phase == .failed ? Color.red : .secondary)
        }
    }

    private func act() {
        if isActive, let run { model.stop(run, command) } else { model.launch(row.state, in: nil, showLog: false) }
    }

    private func showLog() {
        model.show(project, run?.place)
        model.select(run?.extra == true ? run!.id : command.id)
        openWindow()
    }
}

/// Кто держит порт и кнопка, чтобы его освободить.
private struct PortSection: View {
    @EnvironmentObject var model: AppModel
    private enum Answer { case none, checking, free(Int), held(Int, Holder, again: Bool), failed(String) }
    @State private var text = ""
    @State private var answer = Answer.none
    @State private var stopping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L("Free a port", "Освободить порт", "释放端口")).font(.system(size: 13))
                Spacer()
                TextField("", text: $text, prompt: Text(verbatim: "3000")).textFieldStyle(.roundedBorder).monospacedDigit()
                    .multilineTextAlignment(.trailing).frame(width: 84).disabled(stopping)
                    .onSubmit { Task { await look() } } // Return проверяет тот же порт ещё раз
                    .accessibilityLabel(L("Port", "Порт", "端口"))
            }
            switch answer {
            case .none: EmptyView()
            case .checking: ProgressView().controlSize(.small)
            case .free(let port):
                Label(L("Port \(String(port)) is free", "Порт \(String(port)) свободен", "端口 \(String(port)) 空闲"), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(.green)
            case .failed(let error): note(error).foregroundStyle(.orange)
            case .held(let port, let holder, let again):
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        if again { note(L("The port was taken again:", "Порт снова заняли:", "端口又被占用：")).foregroundStyle(.orange) }
                        note(holder.summary).help(holder.commandLine ?? "")
                        if holder.isContainers { note(L(
                            "This is Docker itself: all containers will stop.",
                            "Это сам Docker: остановятся все контейнеры.",
                            "这是 Docker 本身：所有容器都会停止。")).foregroundStyle(.orange) }
                    }
                    Spacer(minLength: 0)
                    if let proc = holder.proc {
                        Button(L("Stop", "Погасить", "停止"), role: .destructive) { free(port, proc) }.disabled(stopping)
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .task(id: text) { await look() }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).lineLimit(5).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    /// Ищем, когда человек перестал печатать.
    private func look() async {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return answer = .none }
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        guard let port = portNumber(text) else {
            return answer = .failed(L("A port is a number from 1 to 65535", "Порт — это число от 1 до 65535", "端口是 1 到 65535 之间的数字"))
        }
        answer = .checking
        do {
            let holder = try await model.ask(Request("port", port: port)).holder
            guard !Task.isCancelled else { return }
            answer = holder.map { .held(port, $0, again: false) } ?? .free(port)
        } catch { if !Task.isCancelled { answer = .failed(error.localizedDescription) } }
    }

    private func free(_ port: Int, _ proc: ProcRef) {
        stopping = true
        Task {
            do {
                let left = try await model.ask(Request("freePort", port: port, kill: proc)).holder
                answer = left.map { .held(port, $0, again: true) } ?? .free(port)
            } catch { answer = .failed(error.localizedDescription) }
            stopping = false
        }
    }
}

private struct TrayFooter: View {
    @EnvironmentObject var model: AppModel
    var openWindow: () -> Void
    @State private var asking = false

    private var canStop: Bool { model.snapshot.leftovers > 0 || model.snapshot.activeRuns.contains(where: \.ours) }

    var body: some View {
        HStack(spacing: 8) {
            if asking {
                Text(L("Stop everything started from here?", "Погасить всё запущенное отсюда?", "停止从这里启动的全部命令？"))
                    .font(.system(size: 12)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(L("Cancel", "Отмена", "取消")) { asking = false }
                Button(L("Stop", "Погасить", "停止"), role: .destructive) {
                    asking = false
                    model.send(Request("stopAll", wait: 15), busy: "stop-all")
                }
            } else {
                Button(L("Stop All", "Погасить всё", "全部停止")) { asking = true }
                    .disabled(!canStop || model.pending.contains("stop-all"))
                Spacer()
                Button(L("Open Window", "Открыть окно", "打开窗口"), action: openWindow)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

private extension Holder {
    /// Порты контейнеров держит одна общая программа, вместе с ней гаснут все.
    var isContainers: Bool { ["docker", "orbstack"].contains { name.lowercased().contains($0) } }
}
