import HomeportCore
import SwiftUI

struct LogPanel: View {
    @EnvironmentObject var model: AppModel
    var title: String
    var runId: String?
    @Binding var height: CGFloat
    @StateObject private var log = LogReader()
    @State private var dragStart: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Text(L("Log: \(title)", "Лог: \(title)", "日志：\(title)")).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Spacer()
                Button(L("Copy", "Скопировать", "拷贝")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log.storage.string, forType: .string)
                }.disabled(log.isEmpty)
                Button { model.logOpen = false } label: { Image(systemName: "xmark") }.help(L("Close the log", "Закрыть лог", "关闭日志"))
            }
            .buttonStyle(.borderless).controlSize(.small)
            .padding(.horizontal, 24).frame(height: 34).contentShape(Rectangle())
            .onHover { $0 ? NSCursor.resizeUpDown.push() : NSCursor.pop() }
            .gesture(DragGesture(coordinateSpace: .global).onChanged { value in
                let start = dragStart ?? height
                dragStart = start
                height = min(max(start - value.translation.height, 110), 560)
            }.onEnded { _ in dragStart = nil })
            ZStack {
                LogText(storage: log.storage, version: log.version)
                if log.isEmpty {
                    Text(runId == nil ? L(
                        "The output of the command will appear here",
                        "Здесь появится вывод команды",
                        "命令输出将显示在这里") : L("The command has not printed anything yet", "Команда пока ничего не вывела", "命令尚无输出")).foregroundStyle(.secondary)
                }
            }
        }
        .frame(height: height)
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { log.follow(runId) }
        .onChange(of: runId) { _, id in log.follow(id) }
        .onDisappear { log.follow(nil) }
    }
}

/// Дочитывает лог кусками, пока панель открыта.
@MainActor
final class LogReader: ObservableObject {
    let storage = NSTextStorage()
    @Published var version = 0
    @Published var isEmpty = true
    private var task: Task<Void, Never>?

    func follow(_ id: String?) {
        task?.cancel()
        storage.setAttributedString(NSAttributedString())
        isEmpty = true
        guard let id else { return }
        task = Task { [weak self] in
            let client = Client()
            var next = -1
            while !Task.isCancelled {
                let from = next
                let part = await Task.detached { try? client.call(Request("log", id: id, from: from)).log }.value
                if Task.isCancelled { return }
                if let part {
                    next = part.next
                    self?.append(part)
                }
                try? await Task.sleep(for: .milliseconds(part?.text.isEmpty == false ? 150 : 500))
            }
        }
    }

    private func append(_ part: LogFile.Part) {
        guard part.reset || !part.text.isEmpty else { return }
        let text = NSAttributedString(string: part.text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular), .foregroundColor: NSColor.textColor,
        ])
        if part.reset { storage.setAttributedString(text) } else { storage.append(text) }
        if storage.length > 1_000_000 { storage.deleteCharacters(in: NSRange(location: 0, length: storage.length - 800_000)) }
        isEmpty = storage.length == 0
        version += 1
    }
}

private struct LogText: NSViewRepresentable {
    var storage: NSTextStorage
    var version: Int

    func makeNSView(context: Context) -> NSScrollView {
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let view = NSTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 19, height: 6)
        view.isVerticallyResizable = true
        view.autoresizingMask = .width
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.unregisterDraggedTypes() // папки принимает окно целиком
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = view
        return scroll
    }

    /// Держимся конца, пока человек не отмотал вверх.
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard context.coordinator.version != version, let view = scroll.documentView as? NSTextView else { return }
        let atEnd = scroll.contentView.bounds.maxY >= context.coordinator.height - 40
        context.coordinator.version = version
        if atEnd || context.coordinator.height == 0 { view.scrollToEndOfDocument(nil) }
        context.coordinator.height = view.frame.height
    }

    final class Coordinator { var version = -1; var height: CGFloat = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }
}
