// Обновление по кнопке: раз в сутки читаем version.txt рядом с .dmg в релизе; новее — в панели и настройках
// появляется «Обновить». Кнопка скачивает .dmg, кладёт приложение поверх установленного и выходит с кодом 1:
// launchd (KeepAlive SuccessfulExit=false) поднимает уже новую версию, а та при старте обновляет службу.
// ponytail: подлинность — только HTTPS GitHub, своей подписи нет; Sparkle с EdDSA, если раздача выйдет за круг друзей.
import AppKit

enum Update {
    /// Каталог раздачи: в нём Heat-Pulse.dmg и version.txt ("<CFBundleVersion> <версия>"). HEAT_UPDATE_URL — для проверки.
    static var base: URL {
        URL(string: ProcessInfo.processInfo.environment["HEAT_UPDATE_URL"] ?? "https://github.com/soa4work/mac-heat/releases/download/latest")!
    }
    static var build: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0 }

    struct Available: Equatable { let build: Int; let version: String }

    /// "5 1.4\n" → (5, "1.4"); мусор → nil.
    static func parse(_ text: String) -> Available? {
        let p = text.split(whereSeparator: \.isWhitespace)
        guard p.count == 2, let b = Int(p[0]), b > 0, p[1].count <= 20 else { return nil }
        return Available(build: b, version: String(p[1]))
    }

    /// Новая версия или nil (нет сети, нет новее). done — на главном потоке.
    static func check(done: @escaping @MainActor (Available?) -> Void) {
        var req = URLRequest(url: base.appendingPathComponent("version.txt"), timeoutInterval: 20)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            let ok = (resp as? HTTPURLResponse).map { $0.statusCode == 200 } ?? (resp?.url?.isFileURL == true)
            let a = ok ? data.flatMap { parse(String(decoding: $0, as: UTF8.self)) } : nil
            DispatchQueue.main.async { done(a.flatMap { $0.build > build ? $0 : nil }) }
        }.resume()
    }

    /// Кнопка видна только у установленной копии: её запускает launchd и её есть куда заменить.
    static var canInstall: Bool { LaunchAgent.isInstalledLocation(Bundle.main.bundlePath) }

    /// Скачать и поставить. done(nil) — поставлено (дальше relaunch()), иначе текст ошибки.
    static func download(done: @escaping @MainActor (String?) -> Void) {
        URLSession.shared.downloadTask(with: URLRequest(url: base.appendingPathComponent("Heat-Pulse.dmg"), timeoutInterval: 120)) { file, resp, err in
            var msg: String?
            if let err { msg = err.localizedDescription }
            else if let code = (resp as? HTTPURLResponse)?.statusCode, code != 200 { msg = "сервер ответил \(code)" }
            else if let file {
                do { try install(dmg: file, over: Bundle.main.bundleURL, newerThan: build) } catch { msg = error.localizedDescription }
            }
            DispatchQueue.main.async { done(msg) }
        }.resume()
    }

    struct Failure: LocalizedError { let errorDescription: String? }

    /// Достать Heat Pulse.app из образа и атомарно заменить им target. Проверка: тот же bundle id и сборка новее.
    nonisolated static func install(dmg: URL, over target: URL, newerThan current: Int) throws {
        let fm = FileManager.default
        let mount = fm.temporaryDirectory.appendingPathComponent("heat-update-\(UUID().uuidString)")
        guard run("/usr/bin/hdiutil", "attach", "-nobrowse", "-readonly", "-noverify", "-mountpoint", mount.path, dmg.path) == 0 else {
            throw Failure(errorDescription: "не удалось открыть образ")
        }
        defer { run("/usr/bin/hdiutil", "detach", "-force", mount.path); try? fm.removeItem(at: mount) }
        let src = mount.appendingPathComponent("Heat Pulse.app")
        let info = NSDictionary(contentsOf: src.appendingPathComponent("Contents/Info.plist"))
        let id = Bundle(url: target)?.bundleIdentifier
        guard let info, info["CFBundleIdentifier"] as? String == id,
              let b = Int(info["CFBundleVersion"] as? String ?? ""), b > current else {
            throw Failure(errorDescription: "в образе не та или не новее версия")
        }
        // копия рядом с целью (тот же том) → replaceItemAt меняет местами атомарно; запущенный процесс доживает на старых файлах
        let staged = target.deletingLastPathComponent().appendingPathComponent(".Heat Pulse.update.app")
        try? fm.removeItem(at: staged)
        guard run("/usr/bin/ditto", src.path, staged.path) == 0 else {
            throw Failure(errorDescription: "нет доступа к папке «\(target.deletingLastPathComponent().lastPathComponent)»")
        }
        do { _ = try fm.replaceItemAt(target, withItemAt: staged) } catch { try? fm.removeItem(at: staged); throw error }
    }

    /// Выход «с ошибкой»: launchd перезапустит приложение по тому же пути, уже новым.
    @MainActor static func relaunch() { exit(1) }

    @discardableResult nonisolated static func run(_ tool: String, _ args: String...) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
