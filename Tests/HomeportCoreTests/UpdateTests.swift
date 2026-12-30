import CryptoKit
import XCTest
@testable import HomeportCore

/// Обновление ставится по-настоящему, только вместо Homeport маленькая подписанная программа, а вместо GitHub файлы на диске.
final class UpdateTests: XCTestCase {
    private var folder: URL!
    private var app: URL { folder.appendingPathComponent("Installed/Homeport.app") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("homeport-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try makeApp(at: app, version: "1.2.0")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func sh(_ line: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-ec", line]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, line)
    }

    private func makeApp(at url: URL, version: String, id: String = "io.github.delpin.homeport", system: String = "14.0") throws {
        let contents = url.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: contents.appendingPathComponent("MacOS/Homeport").path)
        let info = ["CFBundleIdentifier": id, "CFBundleExecutable": "Homeport", "CFBundlePackageType": "APPL",
                    "CFBundleShortVersionString": version, "LSMinimumSystemVersion": system]
        try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
        try sh("codesign --force --sign - --identifier \(id) '\(url.path)'")
    }

    /// Собирает архив и описание релиза рядом с ним, как их отдаёт GitHub.
    private func publish(_ version: String, inside: String? = nil, id: String = "io.github.delpin.homeport", system: String = "14.0",
                         spoil: String? = nil, digest: String? = nil) throws -> URL {
        let new = folder.appendingPathComponent("new/Homeport.app"), zip = folder.appendingPathComponent("Homeport.zip")
        try makeApp(at: new, version: inside ?? version, id: id, system: system)
        if let spoil { try sh("cd '\(new.path)' && \(spoil)") }
        try sh("ditto -c -k --keepParent '\(new.path)' '\(zip.path)'")
        let sum = try SHA256.hash(data: Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
        return try feed(version, assets: [["name": "Homeport.zip", "browser_download_url": zip.absoluteString, "digest": "sha256:" + (digest ?? sum)]])
    }

    private func feed(_ version: String, assets: [[String: String]]) throws -> URL {
        let feed = folder.appendingPathComponent("latest.json")
        let json: [String: Any] = ["tag_name": "v\(version)", "html_url": "https://github.com/delpin/homeport/releases/tag/v\(version)", "assets": assets]
        try JSONSerialization.data(withJSONObject: json).write(to: feed)
        return feed
    }

    private func installedVersion() throws -> String? {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        return (try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])?["CFBundleShortVersionString"] as? String
    }

    private func assertRefuses(_ feed: URL, _ why: String, line: UInt = #line) async throws {
        let found = try await Updater(app: app, version: "1.2.0", feed: feed).check()
        let release = try XCTUnwrap(found, line: line)
        do {
            try await Updater(app: app, version: "1.2.0", feed: feed).install(release)
            XCTFail("поставилось: \(why)", line: line)
        } catch {}
        XCTAssertEqual(try installedVersion(), "1.2.0", why, line: line)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: app.deletingLastPathComponent().path), ["Homeport.app"], line: line)
    }

    func testVersionsCompareAsNumbers() throws {
        XCTAssertTrue(Updater.isNewer("1.10.0", than: "1.9.3"))
        XCTAssertTrue(Updater.isNewer("2.0", than: "1.9.3"))
        XCTAssertFalse(Updater.isNewer("1.2", than: "1.2.0"))
        XCTAssertFalse(Updater.isNewer("1.2.0", than: "1.2.1"))
        XCTAssertFalse(Updater.isNewer("nightly", than: "1.0"), "непонятную версию не предлагаем")
    }

    func testOffersOnlyNewerRelease() async throws {
        let feed = try publish("1.3.0")
        let newer = try await Updater(app: app, version: "1.2.0", feed: feed).check()
        XCTAssertEqual(newer?.version, "1.3.0")
        XCTAssertEqual(newer?.page.absoluteString, "https://github.com/delpin/homeport/releases/tag/v1.3.0")
        let same = try await Updater(app: app, version: "1.3.0", feed: feed).check()
        XCTAssertNil(same)
    }

    func testReleaseWithoutArchiveIsNotOffered() async throws {
        let feed = try feed("1.3.0", assets: [["name": "homeport-1.3.0.all.bottle.tar.gz", "browser_download_url": "file:///x", "digest": "sha256:00"]])
        let found = try await Updater(app: app, version: "1.2.0", feed: feed).check()
        XCTAssertNil(found, "релиз ещё собирается")
    }

    func testInstallReplacesApp() async throws {
        let updater = Updater(app: app, version: "1.2.0", feed: try publish("1.3.0"))
        let found = try await updater.check()
        try await updater.install(try XCTUnwrap(found))
        XCTAssertEqual(try installedVersion(), "1.3.0")
        try sh("codesign --verify --strict '\(app.path)'")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: app.deletingLastPathComponent().path), ["Homeport.app"])
    }

    func testBadArchivesLeaveOldAppInPlace() async throws {
        try await assertRefuses(try publish("1.3.0", digest: String(repeating: "0", count: 64)), "сумма не сошлась")
        try reset(); try await assertRefuses(try publish("1.3.0", id: "com.example.other"), "другая программа")
        try reset(); try await assertRefuses(try publish("1.3.0", inside: "1.1.0"), "внутри другая версия")
        try reset(); try await assertRefuses(try publish("1.3.0", spoil: "echo x >> Contents/MacOS/Homeport"), "подпись нарушена")
        try reset(); try await assertRefuses(try publish("1.3.0", system: "99.0"), "нужна более новая macOS")
    }
    private func reset() throws { try FileManager.default.removeItem(at: folder.appendingPathComponent("new")) }

    func testReadOnlyFolderIsRefusedBeforeDownload() async throws {
        let parent = app.deletingLastPathComponent().path
        let feed = try publish("1.3.0")
        chmod(parent, 0o555); defer { chmod(parent, 0o755) }
        XCTAssertFalse(Updater(app: app, version: "1.2.0", feed: feed).canReplace)
        XCTAssertFalse(Updater(app: URL(fileURLWithPath: "/opt/homebrew/Cellar/homeport/1.2.0/Homeport.app"), version: "1.2.0", feed: feed).canReplace)
        try await assertRefuses(feed, "папка закрыта для записи")
    }

    /// У api.github.com лимит 60 запросов в час на адрес: его выбирают соседи по офису, VPN и агенты на том же Mac.
    func testChecksPastTheHourlyLimitOfTheAPI() {
        XCTAssertEqual(Updater.latest.absoluteString, "https://github.com/delpin/homeport/releases/latest/download/update.json")
    }

    func testBusyGitHubIsExplainedInWords() throws {
        for code in [403, 429] {
            let answer = try XCTUnwrap(HTTPURLResponse(url: Updater.latest, statusCode: code, httpVersion: nil, headerFields: nil))
            XCTAssertThrowsError(try Updater.expectOK(answer)) { error in
                XCTAssertFalse(error.localizedDescription.contains("\(code)"), error.localizedDescription)
            }
        }
        let missing = try XCTUnwrap(HTTPURLResponse(url: Updater.latest, statusCode: 404, httpVersion: nil, headerFields: nil))
        XCTAssertThrowsError(try Updater.expectOK(missing)) { XCTAssertTrue($0.localizedDescription.contains("404")) }
    }

    /// Описание выпуска пишет scripts/update-feed.sh, и читает его та же программа.
    func testFeedFromTheReleaseScriptIsUnderstood() async throws {
        let zip = folder.appendingPathComponent("Homeport.zip"), feed = folder.appendingPathComponent("update.json")
        try Data("архив".utf8).write(to: zip)
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../scripts/update-feed.sh").standardizedFileURL
        try sh("'\(script.path)' v1.3.0 '\(zip.path)' > '\(feed.path)'")
        let found = try await Updater(app: app, version: "1.2.0", feed: feed).check()
        let sum = try SHA256.hash(data: Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(found, Release(version: "1.3.0", page: URL(string: "https://github.com/delpin/homeport/releases/tag/v1.3.0")!,
                                      archive: URL(string: "https://github.com/delpin/homeport/releases/download/v1.3.0/Homeport.zip")!, sha256: sum))
    }

    func testForeignAddressIsRefused() async throws {
        let feed = try publish("1.3.0")
        let release = Release(version: "1.3.0", page: feed, archive: URL(string: "https://example.com/Homeport.zip")!, sha256: "00")
        do {
            try await Updater(app: app, version: "1.2.0").install(release)
            XCTFail("скачало с чужого адреса")
        } catch {}
    }
}
