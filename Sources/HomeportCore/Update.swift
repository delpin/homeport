import CryptoKit
import Foundation

/// Выпуск на GitHub, до которого можно обновиться.
public struct Release: Equatable, Sendable {
    public var version: String
    /// Страница с описанием изменений.
    public var page: URL
    var archive: URL
    var sha256: String
}

/// Находит новый выпуск на GitHub и ставит его на место работающей программы.
public struct Updater: Sendable {
    static let site = "https://github.com/delpin/homeport/releases"
    /// Файл из последнего выпуска, его пишет scripts/update-feed.sh. У api.github.com лимит 60 запросов в час на один адрес.
    static let latest = URL(string: site + "/latest/download/update.json")!
    static let bundleId = "io.github.delpin.homeport"

    let app: URL
    let version: String
    let feed: URL

    init(app: URL, version: String, feed: URL = latest) {
        self.app = app; self.version = version; self.feed = feed
    }

    /// nil — обновлять нечего: программу запустили не из .app или это отдельная копия для опытов.
    /// Копии для проверок ищут выпуск только там, куда указывает HOMEPORT_UPDATE_FEED.
    public static let current: Updater? = {
        let env = ProcessInfo.processInfo.environment
        guard Bundle.main.bundleIdentifier == bundleId,
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return nil }
        if let feed = env["HOMEPORT_UPDATE_FEED"].flatMap(URL.init(string:)) {
            return Updater(app: Bundle.main.bundleURL, version: version, feed: feed)
        }
        return env["HOMEPORT_HOME"] == nil ? Updater(app: Bundle.main.bundleURL, version: version) : nil
    }()

    // MARK: Проверка

    static func isNewer(_ new: String, than old: String) -> Bool {
        func parts(_ text: String) -> [Int]? {
            let numbers = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return numbers.contains(nil) ? nil : numbers.compactMap { $0 }
        }
        guard let new = parts(new), let old = parts(old) else { return false }
        for index in 0..<max(new.count, old.count) {
            let a = index < new.count ? new[index] : 0, b = index < old.count ? old[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    private struct Answer: Decodable {
        struct Asset: Decodable { var name: String; var browser_download_url: URL; var digest: String? }
        var tag_name: String
        var html_url: URL
        var assets: [Asset]
    }

    /// nil — стоит последняя версия.
    public func check() async throws -> Release? {
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Homeport", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.expectOK(response)
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        let version = answer.tag_name.hasPrefix("v") ? String(answer.tag_name.dropFirst()) : answer.tag_name
        guard Self.isNewer(version, than: self.version),
              let asset = answer.assets.first(where: { $0.name == "Homeport.zip" }),
              let digest = asset.digest, digest.hasPrefix("sha256:") else { return nil }
        return Release(version: version, page: answer.html_url, archive: asset.browser_download_url, sha256: String(digest.dropFirst(7)))
    }

    static func expectOK(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode != 200 else { return }
        if [403, 429].contains(http.statusCode) {
            throw HomeportError(L("GitHub is limiting requests from your network. Try again in an hour",
                                  "GitHub временно ограничил запросы из вашей сети. Попробуйте через час",
                                  "GitHub 暂时限制了来自你所在网络的请求，请一小时后再试"))
        }
        throw HomeportError(L("GitHub answered with code \(http.statusCode)", "GitHub ответил кодом \(http.statusCode)", "GitHub 返回代码 \(http.statusCode)"))
    }

    // MARK: Установка

    /// Программу из загрузок macOS запускает с временного диска только для чтения, а папкой Cellar заведует Homebrew.
    public var canReplace: Bool {
        let path = app.path
        return !path.contains("/AppTranslocation/") && !path.contains("/Cellar/")
            && FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }

    /// Старая программа остаётся на месте, пока новая не скачана и не проверена целиком.
    public func install(_ release: Release) async throws {
        guard canReplace else { throw HomeportError(L(
            "Homeport cannot replace itself in \(shortPath(app.deletingLastPathComponent().path)). Move it to Applications or download the new version by hand",
            "Homeport не может заменить себя в папке \(shortPath(app.deletingLastPathComponent().path)). Перенесите его в «Программы» или скачайте новую версию вручную",
            "Homeport 无法在 \(shortPath(app.deletingLastPathComponent().path)) 中替换自身。请将它移到“应用程序”，或手动下载新版本")) }
        guard feed != Self.latest || release.archive.absoluteString.hasPrefix(Self.site + "/download/") else { throw Self.damaged }

        let (archive, response) = try await URLSession.shared.download(from: release.archive)
        defer { try? FileManager.default.removeItem(at: archive) }
        try Self.expectOK(response)
        guard try SHA256.hash(data: Data(contentsOf: archive)).map({ String(format: "%02x", $0) }).joined() == release.sha256.lowercased() else {
            throw Self.damaged
        }

        // Папка на том же диске, что и программа: тогда замена — это переименование, а не копирование.
        let files = FileManager.default
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: staging) }
        try await Self.run("/usr/bin/ditto", "-x", "-k", archive.path, staging.path)
        let new = staging.appendingPathComponent("Homeport.app")
        try await verify(new, release)
        _ = try files.replaceItemAt(app, withItemAt: new, options: .usingNewMetadataOnly)
    }

    private func verify(_ new: URL, _ release: Release) async throws {
        guard let data = try? Data(contentsOf: new.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == Self.bundleId,
              info["CFBundleShortVersionString"] as? String == release.version else { throw Self.damaged }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let needed = info["LSMinimumSystemVersion"] as? String ?? "0"
        if Self.isNewer(needed, than: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)") {
            throw HomeportError(L("Homeport \(release.version) needs macOS \(needed)", "Для Homeport \(release.version) нужна macOS \(needed)",
                                  "Homeport \(release.version) 需要 macOS \(needed)"))
        }
        try await Self.run("/usr/bin/codesign", "--verify", "--strict", "--deep", "-R=identifier \"\(Self.bundleId)\"", new.path)
    }

    private static var damaged: HomeportError { HomeportError(L(
        "The downloaded update did not pass the check. The current version stays in place",
        "Скачанное обновление не прошло проверку. Осталась прежняя версия",
        "下载的更新未通过校验，当前版本保持不变")) }

    private static func run(_ program: String, _ arguments: String...) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let code: Int32 = try await withCheckedThrowingContinuation { done in
            process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { process.terminationHandler = nil; done.resume(throwing: error) }
        }
        guard code == 0 else { throw damaged }
    }

    // MARK: Перезапуск

    /// Ждёт выхода этой программы и открывает новую. Копия для проверок остаётся при своём каталоге.
    public func reopenAfterExit() throws {
        let kept = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("HOMEPORT_") && $0.key != Marker.key }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$@\"",
                             String(getpid()), app.path] + kept.flatMap { ["--env", "\($0.key)=\($0.value)"] }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
