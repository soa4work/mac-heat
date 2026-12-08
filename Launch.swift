// Запуск через launchd пользователя (как у Будильника): процессом владеет launchd, а не тот, кто его открыл
// (Finder, Spotlight, сессия агента). RunAtLoad — запуск при входе в систему. После SIGKILL/падения launchd
// поднимает его снова, после «Выйти» (выход с кодом 0) — нет.
import AppKit

enum LaunchAgent {
    static let label = "local.sabyrzhan.heat"
    static let flag = "--launchd"
    static var domain: String { "gui/\(getuid())" }
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static func plist(executable: String) -> [String: Any] {
        [
            "Label": label,
            "ProgramArguments": [executable, flag],
            "RunAtLoad": true,                            // запуск при входе
            "KeepAlive": ["SuccessfulExit": false],       // перезапуск после сигнала/падения, но не после «Выйти»
            "ThrottleInterval": 3,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua",
        ]
    }

    static func write(executable: String = Bundle.main.executablePath!) {
        try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        (plist(executable: executable) as NSDictionary).write(to: plistURL, atomically: true)
    }

    static var isLoaded: Bool { launchctl("print", "\(domain)/\(label)") == 0 }

    /// Пишет plist и регистрирует в launchd. reload — перечитать после установки.
    static func install(reload: Bool) {
        write()
        if reload, isLoaded { launchctl("bootout", "\(domain)/\(label)") }
        if !isLoaded { launchctl("bootstrap", domain, plistURL.path) }
    }

    /// Запустить силами launchd (если уже работает — ничего не делает). false — приложение не установлено, показали подсказку.
    static func start() -> Bool {
        // .app перенесли в ~/Applications или /Applications — агент указывает на старый путь: переписываем.
        // Копия из Downloads, App Translocation или временной папки агент не трогает, а запускает установленную.
        let args = (NSDictionary(contentsOf: plistURL) as? [String: Any])?["ProgramArguments"] as? [String]
        if isInstalledLocation(Bundle.main.bundlePath) {
            if args?.first != Bundle.main.executablePath { install(reload: true) }
            else if !isLoaded { install(reload: false) }
        } else if args == nil {
            // Открыли из образа .dmg или из «Загрузок»: без установки служба не заведётся — объясняем, а не молчим.
            MainActor.assumeIsolated {
                NSApp.setActivationPolicy(.accessory)
                NSApp.activate(ignoringOtherApps: true)
                let a = NSAlert()
                a.messageText = "Перетащите Heat Pulse в «Программы»"
                a.informativeText = "Heat Pulse работает из папки «Программы»: оттуда он запускается при входе в систему и следит за температурой. Перетащите его туда и откройте снова."
                a.addButton(withTitle: "Открыть «Программы»")
                a.addButton(withTitle: "Закрыть")
                if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications")) }
            }
            return false
        }
        launchctl("kickstart", "\(domain)/\(label)")
        return true
    }

    static func isInstalledLocation(_ bundlePath: String) -> Bool {
        let p = (bundlePath as NSString).standardizingPath
        let dirs = [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path, "/Applications"]
        return dirs.contains((p as NSString).deletingLastPathComponent) && !p.contains("/AppTranslocation/")
    }

    /// Ждём, пока экземпляр под launchd возьмёт блокировку.
    static func waitForLock(timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !GUILock.held() && Date() < deadline { usleep(100_000) }
        return GUILock.held()
    }
}

enum TemperatureAgent {
    static func prepare(in directory: URL) throws -> Bool {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let configURL = directory.appendingPathComponent("config")
        if !files.fileExists(atPath: configURL.path) {
            var config = Config()
            config.topic = "mac-heat-" + UUID().uuidString.lowercased()
            try Data(config.text.utf8).write(to: configURL, options: .atomic)
        }

        let script = Bundle.main.resourceURL!.appendingPathComponent("check.sh")
        let sensor = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/cputemp")
        var changed = false
        for source in [script, sensor] {
            let destination = directory.appendingPathComponent(source.lastPathComponent)
            let data = try Data(contentsOf: source)
            if (try? Data(contentsOf: destination)) != data {
                try data.write(to: destination, options: .atomic)
                changed = true
            }
        }
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.appendingPathComponent("cputemp").path)
        return changed
    }

    static func install() throws {
        let changed = try prepare(in: Paths.dir)
        let label = Paths.serviceLabel
        let domain = LaunchAgent.domain
        let service = "\(domain)/\(label)"
        let plistURL = LaunchAgent.plistURL.deletingLastPathComponent().appendingPathComponent("\(label).plist")
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/bin/bash", Paths.dir.appendingPathComponent("check.sh").path],
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardErrorPath": Paths.log.path,
        ]
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL, options: .atomic)
        let code: Int32
        if launchctl("print", service) != 0 {
            code = launchctl("bootstrap", domain, plistURL.path)
        } else if changed {
            code = launchctl("kickstart", "-k", service)
        } else {
            return
        }
        guard code == 0 else {
            throw NSError(domain: "heat", code: Int(code), userInfo: [NSLocalizedDescriptionKey:
                "Не удалось запустить службу уведомлений (launchctl: \(code))."])
        }
    }
}

/// «Удалить Heat Pulse»: служба, автозапуск, настройки, журнал и само приложение (в Корзину). Затем выход.
enum Uninstall {
    @MainActor static func run() {
        let fm = FileManager.default
        let agents = LaunchAgent.plistURL.deletingLastPathComponent()
        launchctl("bootout", "\(LaunchAgent.domain)/\(Paths.serviceLabel)")
        for url in [agents.appendingPathComponent("\(Paths.serviceLabel).plist"), LaunchAgent.plistURL, Paths.dir, Paths.log] {
            try? fm.removeItem(at: url)
        }
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? LaunchAgent.label)
        if LaunchAgent.isInstalledLocation(Bundle.main.bundlePath) { try? fm.trashItem(at: Bundle.main.bundleURL, resultingItemURL: nil) }
        // Свой агент — последним: bootout завершает этот процесс. Plist уже удалён, при входе в систему ничего не запустится.
        launchctl("bootout", "\(LaunchAgent.domain)/\(LaunchAgent.label)")
        exit(0)
    }
}
