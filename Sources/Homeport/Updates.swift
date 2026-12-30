import AppKit
import HomeportCore
import SwiftUI

/// Новая версия и то, что с ней сейчас происходит.
struct Update: Equatable {
    enum Stage { case available, installing, installed }
    var release: Release
    var stage = Stage.available
}

extension AppModel {
    /// Первая проверка сразу после запуска, дальше четыре раза в сутки. Без сети пробуем снова через четверть часа.
    func watchForUpdates() {
        guard Updater.current != nil else { return }
        Task {
            while true {
                let answered = await lookForUpdate()
                try? await Task.sleep(for: .seconds(answered ? 6 * 3600 : 900))
            }
        }
    }

    /// asked — проверку попросил человек, ему нужен ответ при любом исходе.
    @discardableResult
    func lookForUpdate(asked: Bool = false) async -> Bool {
        guard let updater = Updater.current else { return true }
        do {
            let release = try await updater.check()
            // Пока ждали ответ, человек мог уже начать установку.
            if update == nil || update?.stage == .available { update = release.map { Update(release: $0) } }
            if asked { tellAboutCheck() } else if let release { onUpdate?(release) }
            return true
        } catch {
            if asked { show(error) }
            return false
        }
    }

    private func tellAboutCheck() {
        guard let update else {
            question = Question(title: L("You have the latest version", "У вас последняя версия", "已是最新版本"), text: "Homeport \(appVersion)", answers: [])
            return
        }
        guard update.stage != .installing else { return }
        question = Question(title: update.title, text: L(
            "You have \(appVersion). Homeport will restart, running commands will keep working.",
            "У вас \(appVersion). Homeport перезапустится, запущенные команды продолжат работать.",
            "当前版本为 \(appVersion)。Homeport 会重新启动，正在运行的命令不受影响。"),
                            answers: [.init(title: update.button) { self.applyUpdate() },
                                      .init(title: L("What’s New", "Что нового", "新功能")) { NSWorkspace.shared.open(update.release.page) }])
    }

    /// Ставит новую версию, а уже поставленную открывает перезапуском.
    func applyUpdate() {
        Task {
            if update == nil { await lookForUpdate() } // нажали уведомление, а программа только что открылась
            guard let updater = Updater.current, let release = update?.release else { return }
            if update?.stage == .installed { onRestart?(true); return }
            guard update?.stage == .available else { return }
            update?.stage = .installing
            do {
                try await updater.install(release)
                update?.stage = .installed
                onRestart?(false)
            } catch {
                update?.stage = .available
                question = Question(title: L("Could not update Homeport", "Не удалось обновить Homeport", "无法更新 Homeport"), text: error.localizedDescription,
                                    answers: [.init(title: L("Open Download Page", "Открыть страницу загрузки", "打开下载页面")) { NSWorkspace.shared.open(release.page) }])
            }
        }
    }

    private var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
}

extension Update {
    var title: String {
        switch stage {
        case .available: L("Homeport \(release.version) is available", "Вышел Homeport \(release.version)", "Homeport \(release.version) 已发布")
        case .installing: L("Updating to \(release.version)…", "Обновляю до \(release.version)…", "正在更新到 \(release.version)…")
        case .installed: L("Version \(release.version) is ready", "Версия \(release.version) готова", "\(release.version) 版已就绪")
        }
    }
    var button: String {
        stage == .installed ? L("Restart", "Перезапустить", "重新启动") : L("Update", "Обновить", "更新")
    }
}

/// Полоска о новой версии: одна и та же в окне и в панели строки меню.
struct UpdateStrip: View {
    @EnvironmentObject var model: AppModel
    var compact = false

    var body: some View {
        if let update = model.update {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
                Text(update.title).font(compact ? .system(size: 13) : nil).lineLimit(1).minimumScaleFactor(0.85)
                if !compact, update.stage == .available {
                    Text(L("Running commands will keep working", "Запущенные команды продолжат работать", "正在运行的命令不受影响")).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if update.stage == .installing {
                    ProgressView().controlSize(.small)
                } else {
                    if !compact { Button(L("What’s New", "Что нового", "新功能")) { NSWorkspace.shared.open(update.release.page) } }
                    Button(update.button) { model.applyUpdate() }
                }
            }
            .padding(.horizontal, compact ? 14 : 20).padding(.vertical, 10)
            .background(Color.accentColor.opacity(0.12))
        }
    }
}
