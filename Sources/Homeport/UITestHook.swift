import AppKit
import HomeportCore

/// Проверка окна без доступа к чужому экрану и мыши. Включается только переменной HOMEPORT_UI_TEST при запуске:
/// в неё кладут путь к сокету, а сюда приходят щелчки, ввод и просьбы снять своё окно.
enum UITestHook {
    private static var records: [String] = []
    private static let lock = NSLock()
    private static weak var openMenu: NSMenu?
    static let path = ProcessInfo.processInfo.environment["HOMEPORT_UI_TEST"]

    static func record(_ text: String) {
        guard path != nil else { return }
        lock.lock(); records.append(text); lock.unlock()
    }

    @MainActor static func startIfAsked(_ app: AppDelegate) {
        guard let path else { return }
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { openMenu = $0.object as? NSMenu }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: Array(path.utf8).prefix(103)) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 4) == 0 else { return }
        chmod(path, 0o600)
        Thread.detachNewThread {
            while true {
                let peer = accept(fd, nil, nil)
                guard peer >= 0 else { continue }
                let reader = LineReader(fd: peer)
                while let line = reader.next() {
                    let order = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:]
                    let box = DispatchSemaphore(value: 0)
                    var reply = ""
                    // Через цикл событий, а не через очередь: диалог NSAlert её останавливает.
                    let block = { reply = MainActor.assumeIsolated { obey(order, app) }; box.signal() }
                    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue, block)
                    CFRunLoopWakeUp(CFRunLoopGetMain())
                    box.wait()
                    let bytes = Array((reply + "\n").utf8)
                    _ = write(peer, bytes, bytes.count)
                }
                close(peer)
            }
        }
    }

    /// Верхнее окно: диалог, лист или само окно.
    @MainActor private static func front(_ app: AppDelegate) -> NSWindow {
        NSApp.modalWindow ?? NSApp.windows.first { $0.isVisible && $0.level == .popUpMenu } ?? app.window.attachedSheet?.attachedSheet
            ?? app.window.attachedSheet ?? app.window
    }

    @MainActor private static func obey(_ order: [String: Any], _ app: AppDelegate) -> String {
        let window = front(app)
        let height = window.frame.height
        func point() -> NSPoint {
            NSPoint(x: order["x"] as? Double ?? 0, y: height - (order["y"] as? Double ?? 0))
        }
        switch order["do"] as? String {
        case "snap":
            return snap(window, to: order["path"] as? String ?? "") ? "\(Int(window.frame.width))x\(Int(height))" : "не снял"
        case "click":
            acceptFirstClick(window, at: point())
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point(), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            return "ok"
        case "type":
            (window.firstResponder as? NSTextView)?.insertText(order["text"] as? String ?? "", replacementRange: NSRange(location: NSNotFound, length: 0))
            return window.firstResponder is NSTextView ? "ok" : "нет поля ввода"
        case "selectAll":
            (window.firstResponder as? NSTextView)?.selectAll(nil)
            return "ok"
        case "drop":
            guard let view = app.window.contentView else { return "нет окна" }
            let board = NSPasteboard(name: NSPasteboard.Name("homeport-ui-test"))
            board.clearContents()
            board.writeObjects([URL(fileURLWithPath: order["path"] as? String ?? "") as NSURL])
            let info = FakeDrag(window: app.window, board: board)
            guard view.registeredDraggedTypes.contains(.fileURL), view.draggingEntered(info) == .copy else { return "не принял" }
            if order["hover"] as? Bool == true { return "висит" }
            return view.prepareForDragOperation(info) && view.performDragOperation(info) ? "ok" : "не принял"
        case "menu":
            NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first { $0.title == order["title"] as? String }
                .map { item in DispatchQueue.main.async { NSApp.sendAction(item.action!, to: item.target, from: item) } }
            return "ok"
        case "pick":
            guard let menu = openMenu, let index = menu.items.firstIndex(where: { $0.title == order["title"] as? String }) else {
                return openMenu?.items.map(\.title).joined(separator: " | ") ?? "меню не открыто"
            }
            menu.cancelTracking()
            menu.performActionForItem(at: index)
            return "ok"
        case "tray": app.tray.toggle(); return "ok"
        case "trayKey":
            let before = NSApp.isActive
            app.tray.window?.makeKey()
            return "клавиши у панели: \(app.tray.window?.isKeyWindow ?? false), программа активна: \(before) → \(NSApp.isActive)"
        case "trayIcon":
            // Окном значка владеет система, поэтому снимаем не окно, а сам рисунок.
            guard let button = app.tray.button, let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds) else { return "нет значка" }
            button.cacheDisplay(in: button.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: order["path"] as? String ?? ""))
            return "\(button.title) \(button.window?.frame ?? .zero) панель \(app.tray.window?.frame ?? .zero)"
        case "close": app.window.performClose(nil); return "\(app.window.isVisible)"
        case "reopen": return "\(app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))"
        case "records":
            lock.lock(); defer { lock.unlock() }
            let text = records.joined(separator: " ;; ")
            return text
        default: return "не понял"
        }
    }

    /// Человек может работать в другой программе, отбирать у него фокус нельзя. Обычно первый щелчок по неактивному
    /// окну уходит на активацию, поэтому на время проверки просим нажатый элемент принять его сразу.
    @MainActor private static func acceptFirstClick(_ window: NSWindow, at point: NSPoint) {
        let accept: @convention(block) (AnyObject, NSEvent?) -> Bool = { _, _ in true }
        var view = window.contentView?.superview?.hitTest(point)
        while let current = view {
            class_replaceMethod(type(of: current), #selector(NSView.acceptsFirstMouse(for:)), imp_implementationWithBlock(accept), "B@:@")
            view = current.superview
        }
    }

    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// Своё окно можно снять без разрешения на запись экрана.
    @MainActor private static func snap(_ window: NSWindow, to path: String) -> Bool {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return false }
        let capture = unsafeBitCast(symbol, to: Capture.self)
        let options = CGWindowListOption.optionIncludingWindow.rawValue
        let quality = CGWindowImageOption([.boundsIgnoreFraming, .bestResolution]).rawValue
        guard let image = capture(.null, options, UInt32(window.windowNumber), quality)?.takeRetainedValue(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }
}

private final class FakeDrag: NSObject, NSDraggingInfo {
    let window: NSWindow, board: NSPasteboard
    init(window: NSWindow, board: NSPasteboard) { self.window = window; self.board = board }
    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggingLocation: NSPoint { NSPoint(x: 300, y: 300) }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { board }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to point: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
