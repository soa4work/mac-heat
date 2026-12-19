// Heat Pulse: значок температуры в строке меню, панель датчиков и окно настроек службы mac-temp-alert.
// Уведомления шлёт служба (check.sh под launchd), приложение только показывает и пишет config.
import SwiftUI
import IOKit

// MARK: - Файлы службы

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let dir = home.appendingPathComponent("Library/Application Support/mac-temp-alert")
    static var config = dir.appendingPathComponent("config")
    static var state = dir.appendingPathComponent("state")
    static let log = home.appendingPathComponent("Library/Logs/temp-alert.log")
    static let serviceLabel = "local.sabyrzhan.temp-alert"
}

/// config: строки КЛЮЧ=значение. Проверки те же, что в check.sh (мусор → значение по умолчанию).
struct Config: Equatable {
    var enabled = true
    var threshold = 80
    var rearm = 75
    var repeatSec = 1800
    var interval = 60
    var hold = 120                     // сек подряд ≥ порога до уведомления; 0 = сразу
    var topic = ""                    // пусто → канал не задан, служба не шлёт уведомлений
    var sensor = "cpu"                 // cpu | gpu | soc | max — только для строки меню

    static let thresholdRange = 30...110   // те же пределы, что в check.sh
    static let rearmMin = 20
    static let sensors = ["cpu", "gpu", "soc", "max"]

    static func validTopic(_ s: String) -> Bool { s.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil }

    static func parse(_ text: String) -> Config {
        var c = Config(), rearm: Int?
        func num(_ v: String, _ digits: Int) -> Int? { v.count <= digits && v.allSatisfy(\.isASCII) && v.allSatisfy(\.isNumber) ? Int(v) : nil }
        for line in text.split(whereSeparator: \.isNewline) {   // "\r\n" в Swift — один символ-перевод строки
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            var v = String(parts[1]); if v.hasSuffix("\r") { v.removeLast() }
            switch parts[0] {
            case "ENABLED": if v == "0" || v == "1" { c.enabled = v == "1" }
            case "THRESHOLD": if let n = num(v, 3), thresholdRange.contains(n) { c.threshold = n }
            case "REARM": rearm = num(v, 3) ?? -1
            case "REPEAT": if let n = num(v, 5), n == 0 || (60...86400).contains(n) { c.repeatSec = n }
            case "INTERVAL": if let n = num(v, 4), (2...3600).contains(n) { c.interval = n }
            case "HOLD": if let n = num(v, 4), n <= 3600 { c.hold = n }
            case "TOPIC": if validTopic(v) { c.topic = v }
            case "MENUBAR_SENSOR": if sensors.contains(v) { c.sensor = v }
            default: break
            }
        }
        let r = rearm ?? 75
        c.rearm = r >= rearmMin && r < c.threshold ? r : (c.threshold > 80 ? 75 : c.threshold - 5)
        return c
    }

    static func load() -> Config { parse((try? String(contentsOf: Paths.config, encoding: .utf8)) ?? "") }

    var text: String {
        """
        ENABLED=\(enabled ? 1 : 0)
        THRESHOLD=\(threshold)
        REARM=\(rearm)
        REPEAT=\(repeatSec)
        INTERVAL=\(interval)
        HOLD=\(hold)
        TOPIC=\(topic)
        MENUBAR_SENSOR=\(sensor)

        """
    }

    /// Атомарно пишет config и перезапускает службу, чтобы новый интервал действовал сразу.
    func save() throws {
        try Data(text.utf8).write(to: Paths.config, options: .atomic)
        let code = launchctl("kickstart", "-k", "gui/\(getuid())/\(Paths.serviceLabel)")
        if code != 0 {
            throw NSError(domain: "heat", code: Int(code), userInfo: [NSLocalizedDescriptionKey:
                "Настройки записаны, но службу \(Paths.serviceLabel) не удалось перезапустить (launchctl: \(code)). Возможно, она не загружена: переустановите приложение через build.sh install."])
        }
    }
}

/// state службы: "<last_alert_epoch> <armed> <fail_since_epoch|0> <fail_sent> <last_alert_temp> <last_try>"
struct ServiceState: Equatable {
    var last = 0, armed = true, failSince = 0, lastTemp = 0
    static func load() -> ServiceState {
        let f = ((try? String(contentsOf: Paths.state, encoding: .utf8)) ?? "").split(separator: " ").map { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        func at(_ i: Int) -> Int { i < f.count ? f[i] : 0 }
        return ServiceState(last: at(0), armed: f.count < 2 || at(1) == 1, failSince: at(2) > 1_000_000_000 ? at(2) : 0, lastTemp: at(4))
    }
}

@discardableResult
func launchctl(_ args: String...) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return -1 }
    p.waitUntilExit()
    return p.terminationStatus
}

// MARK: - Датчики (как cputemp.swift: приватный IOHIDEventSystem). Один клиент на всё время работы.

@_silgen_name("IOHIDEventSystemClientCreate") private func hidCreate(_ a: CFAllocator?) -> OpaquePointer
@_silgen_name("IOHIDEventSystemClientSetMatching") private func hidSetMatching(_ c: OpaquePointer, _ m: CFDictionary)
@_silgen_name("IOHIDEventSystemClientCopyServices") private func hidServices(_ c: OpaquePointer) -> CFArray?
// Copy-функции возвращают +1: объявлены с CF-типами, Swift сам отпускает результат (без утечек на каждом чтении).
@_silgen_name("IOHIDServiceClientCopyProperty") private func hidProperty(_ s: OpaquePointer, _ k: CFString) -> CFTypeRef?
@_silgen_name("IOHIDServiceClientCopyEvent") private func hidEvent(_ s: OpaquePointer, _ t: Int64, _ a: Int32, _ b: Int64) -> CFTypeRef?
@_silgen_name("IOHIDEventGetFloatValue") private func hidFloat(_ e: CFTypeRef, _ f: Int32) -> Double

struct Readings: Equatable {
    var p: Int?, e: Int?, gpu: Int?, soc: Int?, ssd: Int?, bat: Int?
    var cpu: Int? { [p, e].compactMap { $0 }.max() }
    var hottest: Int? { [p, e, gpu, soc, ssd, bat].compactMap { $0 }.max() }
    func value(_ sensor: String) -> Int? {
        switch sensor { case "gpu": gpu; case "soc": soc; case "max": hottest; default: cpu }
    }
}

@_silgen_name("smcTemperatures") private func smcTemperatures(_ values: UnsafeMutablePointer<Int32>)
/// Чип и число ядер — из системы (sysctl), а не из кода: у другого Mac может быть M3 Pro или M4.
enum Hardware {
    static func sysctl(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }
    static func count(_ name: String) -> Int? {
        var v: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &v, &size, nil, 0) == 0 && v > 0 ? Int(v) : nil
    }
    /// «Чип M1 Pro»
    static let chip = sysctl("machdep.cpu.brand_string").map { "Чип " + $0.replacingOccurrences(of: "Apple ", with: "") } ?? "Чип"
    static let pCores = cores(count("hw.perflevel0.physicalcpu")), eCores = cores(count("hw.perflevel1.physicalcpu"))

    /// 4 ядра, 6 ядер, 1 ядро; nil → пусто.
    static func cores(_ n: Int?) -> String {
        guard let n else { return "" }
        let word = n % 10 == 1 && n % 100 != 11 ? "ядро" : (2...4).contains(n % 10) && !(12...14).contains(n % 100) ? "ядра" : "ядер"
        return "\(n) \(word)"
    }
}

final class Sensors {
    private let client = hidCreate(kCFAllocatorDefault)   // ponytail: живёт до выхода из приложения, не отпускаем
    private var services: [(name: String, ref: AnyObject)] = []
    private let battery: io_object_t

    init() {
        hidSetMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        refresh()
    }

    private func refresh() {
        services = ((hidServices(client) as? [AnyObject]) ?? []).compactMap { s in
            let name = hidProperty(OpaquePointer(Unmanaged.passUnretained(s).toOpaque()), "Product" as CFString) as? String
            return name.map { ($0, s) }
        }
    }

    func read() -> Readings {
        var r = read(services)
        if r.cpu == nil { refresh(); r = read(services) }   // список датчиков мог смениться (например, после сна)
        if r.cpu == nil || r.gpu == nil {
            var values = [Int32](repeating: 0, count: 3)
            smcTemperatures(&values)
            if r.p == nil && values[0] > 0 { r.p = Int(values[0]) }
            if r.e == nil && values[1] > 0 { r.e = Int(values[1]) }
            if r.gpu == nil && values[2] > 0 { r.gpu = Int(values[2]) }
        }
        if battery != 0, let t = IORegistryEntryCreateCFProperty(battery, "Temperature" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int, t > 0 { r.bat = t / 100 }
        return r
    }

    private func read(_ list: [(name: String, ref: AnyObject)]) -> Readings {
        var max: [String: Double] = [:]
        for (name, s) in list {
            let group = name.hasPrefix("pACC") ? "p" : name.hasPrefix("eACC") ? "e" : name.hasPrefix("GPU MTR") ? "gpu"
                : name.hasPrefix("PMGR SOC Die") || name.hasPrefix("SOC MTR") ? "soc" : name.hasPrefix("NAND CH0") ? "ssd" : nil
            guard let group, let ev = hidEvent(OpaquePointer(Unmanaged.passUnretained(s).toOpaque()), 15, 0, 0) else { continue }
            let t = hidFloat(ev, 15 << 16)
            if t > 0 && t < 150 { max[group] = Swift.max(max[group] ?? 0, t) }
        }
        func v(_ k: String) -> Int? { max[k].map { Int($0) } }   // как cputemp: отбрасываем дробную часть
        return Readings(p: v("p"), e: v("e"), gpu: v("gpu"), soc: v("soc"), ssd: v("ssd"))
    }
}

// MARK: - Модель

@MainActor
final class Model: ObservableObject {
    static let shared = Model()
    @Published var readings = Readings()
    @Published var history: [(at: Date, t: Int)] = []
    @Published var saved = Config.load()
    @Published var state = ServiceState.load()
    @Published var lastLogLine = ""
    @Published var now = Date()
    @Published var update: Update.Available?   // новая версия в релизе
    @Published var updating = false
    @Published var updateError: String?
    var onUpdate: () -> Void = {}
    private let sensorQueue = DispatchQueue(label: "heat.sensors", qos: .utility)
    private var sampling = false
    private let sensors = Sensors()
    private var timer: Timer?
    var frozen = false   // для снимков: без таймера и чтения файлов

    /// С тем же интервалом, что служба (INTERVAL из сохранённого config). При открытии панели и окна — сразу.
    var refreshEvery: TimeInterval { TimeInterval(saved.interval) }

    func start() {
        tick()
        guard Update.canInstall else { return }   // копия не из «Программ» (отладка) не обновляется
        checkUpdate()
        Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { _ in MainActor.assumeIsolated { Model.shared.checkUpdate() } }
    }

    func checkUpdate() { Update.check { [self] in if !updating { update = $0 } } }

    func installUpdate() {
        updating = true; updateError = nil
        Update.download { [self] err in
            guard let err else { Update.relaunch(); return }
            updating = false; updateError = "Не удалось обновить: \(err)"
        }
    }

    /// restartTimer — отсчёт заново (после «Сохранить»), иначе таймер пересоздаётся только при смене интервала.
    func tick(restartTimer: Bool = false) {
        guard !frozen else { return }
        now = Date()
        if !sampling {
            sampling = true
            sensorQueue.async { [self] in
                let sample = sensors.read()
                DispatchQueue.main.async { [self] in
                    sampling = false
                    readings = sample
                    let at = Date()
                    if let t = sample.cpu { history.append((at, t)) }
                    history.removeAll { at.timeIntervalSince($0.at) > 600 }
                    onUpdate()
                }
            }
        }
        let c = Config.load(); if c != saved { saved = c }
        let s = ServiceState.load(); if s != state { state = s }
        lastLogLine = state.failSince > 0 ? Self.lastLogLine() : ""
        onUpdate()
        if restartTimer || timer?.timeInterval != refreshEvery {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: refreshEvery, repeats: true) { _ in MainActor.assumeIsolated { Model.shared.tick() } }
        }
    }

    /// Последняя строка журнала службы без даты: "21:13 cputemp failed: ''".
    static func lastLogLine() -> String {
        guard let h = try? FileHandle(forReadingFrom: Paths.log) else { return "" }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: end > 4096 ? end - 4096 : 0)
        let text = String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
        guard let line = text.split(separator: "\n").last.map(String.init) else { return "" }
        // "2026-12-04 21:13:05 текст" → "21:13 текст"
        let p = line.split(separator: " ", maxSplits: 2)
        return p.count == 3 && p[1].count == 8 ? "\(p[1].prefix(5)) \(p[2])" : line
    }

    func hot(_ t: Int?) -> Bool { (t ?? 0) >= saved.threshold }
}

func whenText(_ epoch: Int) -> String {
    let d = Date(timeIntervalSince1970: TimeInterval(epoch))
    let f = DateFormatter(); f.locale = Locale(identifier: "ru_RU")
    let cal = Calendar.current
    f.dateFormat = cal.isDateInToday(d) ? "'сегодня в' HH:mm" : cal.isDateInYesterday(d) ? "'вчера в' HH:mm" : "d MMM 'в' HH:mm"
    return f.string(from: d)
}

func hhmm(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: d) }

// MARK: - Цвета (системные, как в Будильнике и эскизах)

extension Color {
    static func dyn(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
    static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a)
    }
    static let bg = dyn(hex(0xffffff), hex(0x1e1e1e))
    static let bar = dyn(hex(0xececec), hex(0x2a2a2a))
    static let text = dyn(hex(0x1d1d1f), hex(0xf5f5f7))
    static let sec = dyn(.init(white: 0, alpha: 0.5), .init(white: 1, alpha: 0.55))
    static let ter = dyn(.init(white: 0, alpha: 0.28), .init(white: 1, alpha: 0.28))
    static let chip = dyn(.init(white: 0, alpha: 0.07), .init(white: 1, alpha: 0.09))
    static let line = dyn(.init(white: 0, alpha: 0.10), .init(white: 1, alpha: 0.10))
    static let btn = dyn(hex(0x1d1d1f, 0.09), hex(0xf5f5f7, 0.09))
    static let accent = dyn(hex(0xFF9500), hex(0xFF9F0A))
    static let accentSoft = dyn(hex(0xFF9500, 0.12), hex(0xFF9F0A, 0.16))
    static let red = dyn(hex(0xFF3B30), hex(0xFF453A))
    static let redSoft = dyn(hex(0xFF3B30, 0.10), hex(0xFF453A, 0.16))
    static let green = dyn(hex(0x28CD41), hex(0x32D74B))
}

extension Font {
    static func rounded(_ size: CGFloat, _ w: Font.Weight) -> Font { .system(size: size, weight: w, design: .rounded).monospacedDigit() }
    static func ui(_ size: CGFloat, _ w: Font.Weight = .regular) -> Font { .system(size: size, weight: w) }
}

/// «54°C» с верхним индексом, как <sup> в эскизе.
/// sep — между числом и единицей: тонкая шпация для «°C», обычный пробел для времени («2 с» на одной базовой линии).
func degrees(_ value: String, size: CGFloat, sup: CGFloat, raise: CGFloat, unit: String = "°C", sep: String = "\u{200A}", color: Color, supColor: Color) -> Text {
    Text(value).font(.rounded(size, .light)).foregroundColor(color)
    + Text("\(sep)\(unit)").font(.rounded(sup, .light)).baselineOffset(raise).foregroundColor(supColor)
}

struct BigButton: ButtonStyle {
    var primary = false, height: CGFloat = 52, font: Font = .ui(20)
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(primary ? font.weight(.semibold) : font)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(primary ? Color.accent : Color.btn, in: Capsule())
            .foregroundStyle(primary ? Color.white : Color.text)
            .contentShape(Capsule())
            .opacity(c.isPressed ? 0.7 : 1)
    }
}

struct Chip: View {
    let title: String
    var on = false, round = false, k: CGFloat = 1
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(round ? .ui(20 * k) : .ui(15 * k, on ? .semibold : .regular))
                .padding(.horizontal, round ? 0 : 14 * k)
                .frame(width: round ? 40 * k : nil, height: 36 * k)
                .frame(minWidth: 40 * k)
                .background(on ? Color.accent : Color.chip, in: Capsule())
                .foregroundStyle(on ? Color.white : Color.text)
                .contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}

struct Pill: View {
    let title: String
    var height: CGFloat = 40, size: CGFloat = 15, pad: CGFloat = 18, bg = Color.chip
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.ui(size)).foregroundStyle(Color.text).lineLimit(1)
                .padding(.horizontal, pad).frame(height: height)
                .background(bg, in: Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}

/// «Доступна версия 1.4 [Обновить]» в панели (в окне настроек нет места по высоте); пусто, пока обновления нет.
struct UpdateRow: View {
    @ObservedObject var m: Model
    var k: CGFloat = 1
    var body: some View {
        if let u = m.update {
            VStack(alignment: .leading, spacing: 4 * k) {
                HStack(spacing: 10 * k) {
                    Image(systemName: "arrow.down.circle").font(.system(size: 15 * k)).foregroundStyle(Color.accent)
                    Text("Доступна версия \(u.version)").font(.ui(15 * k)).foregroundStyle(Color.text)
                    Spacer(minLength: 0)
                    Pill(title: m.updating ? "Обновляю…" : "Обновить", height: 32 * k, size: 14 * k, pad: 14 * k, bg: .btn) { m.installUpdate() }
                        .disabled(m.updating)
                }
                if let e = m.updateError { Text(e).font(.ui(12 * k)).foregroundStyle(Color.red).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
}

struct OrangeSwitch: View {
    @Binding var on: Bool
    var k: CGFloat = 1
    var body: some View {
        Capsule().fill(on ? Color.accent : Color.text.opacity(0.15))
            .frame(width: 44 * k, height: 26 * k)
            .overlay(alignment: on ? .trailing : .leading) { Circle().fill(.white).shadow(color: .black.opacity(0.3), radius: 0.75, y: 0.5).padding(2 * k) }
            .animation(.easeOut(duration: 0.15), value: on)
            .contentShape(Capsule())
            .onTapGesture { on.toggle() }
    }
}

// MARK: - Панель датчиков (по клику на значок)

struct Spark: View {
    let points: [(at: Date, t: Int)]
    let now: Date, threshold: Int, hot: Bool
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h: CGFloat = 44, lo = 40.0, hi = 100.0
            func y(_ v: Double) -> CGFloat { h - CGFloat((min(max(v, lo), hi) - lo) / (hi - lo)) * h }
            var thr = Path(); thr.move(to: CGPoint(x: 0, y: y(Double(threshold)))); thr.addLine(to: CGPoint(x: w, y: y(Double(threshold))))
            ctx.stroke(thr, with: .color(Color.accent.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            let pad: CGFloat = 3   // точки по краям не обрезаются
            let pts = points.map { CGPoint(x: pad + (w - 2 * pad) * CGFloat(1 - min(now.timeIntervalSince($0.at), 600) / 600), y: y(Double($0.t))) }
            if pts.count > 1 {
                var line = Path(); line.addLines(pts)
                var fill = line; fill.addLine(to: CGPoint(x: pts.last!.x, y: h)); fill.addLine(to: CGPoint(x: pts[0].x, y: h)); fill.closeSubpath()
                let col = hot ? Color.accent : Color.sec
                ctx.fill(fill, with: .color(col.opacity(0.12)))
                ctx.stroke(line, with: .color(col), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            }
            // редкие точки (интервал от минуты): видно каждое измерение, одна точка тоже не теряется
            if !pts.isEmpty && pts.count <= 12 {
                for p in pts { ctx.fill(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)), with: .color(hot ? Color.accent : Color.sec)) }
            }
            ctx.draw(Text("10 мин").font(.ui(10)).foregroundColor(.ter), at: CGPoint(x: 0, y: 55), anchor: .bottomLeading)
            ctx.draw(Text("сейчас").font(.ui(10)).foregroundColor(.ter), at: CGPoint(x: w, y: 55), anchor: .bottomTrailing)
        }
        .frame(width: 132, height: 56)
    }
}

struct PanelView: View {
    @ObservedObject var m: Model
    var openSettings: () -> Void = {}

    var body: some View {
        let r = m.readings, thr = m.saved.threshold, hot = m.hot(r.cpu)
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Процессор").font(.ui(13, .semibold)).foregroundStyle(Color.sec)
                    degrees(r.cpu.map(String.init) ?? "—", size: 56, sup: 24, raise: 24,
                            color: hot ? .accent : r.cpu == nil ? .ter : .text, supColor: hot ? .accent : .sec)
                        .padding(.top, 4)
                    Text(sub(r.cpu, thr)).font(.ui(13)).foregroundStyle(hot ? Color.accent : Color.sec).padding(.top, 4)
                }
                Spacer(minLength: 0)
                Spark(points: m.history, now: m.now, threshold: thr, hot: hot)
            }
            .padding(EdgeInsets(top: 16, leading: 18, bottom: 12, trailing: 18))
            group("Процессор", [("Производительные ядра", r.p, Hardware.pCores, thr), ("Энергоэффективные ядра", r.e, Hardware.eCores, thr)])
            group(Hardware.chip, [("Видеоядро", r.gpu, "", thr), ("Кристалл SoC", r.soc, "", thr)])
            group("Прочее", [("SSD", r.ssd, "", 70), ("Батарея", r.bat, "", 45)])
            VStack(spacing: 10) {
                UpdateRow(m: m)
                HStack {
                    Text("Последнее уведомление").foregroundStyle(Color.sec)
                    Spacer()
                    Text(m.state.last > 0 ? whenText(m.state.last) : "ещё не было").foregroundStyle(Color.text)
                }.font(.ui(13))
                HStack(spacing: 10) {
                    Button("Настройки…", action: openSettings).buttonStyle(BigButton(height: 40, font: .ui(15)))
                    Button("Выйти") { NSApp.terminate(nil) }.buttonStyle(BigButton(height: 40, font: .ui(15)))
                }
            }
            .padding(EdgeInsets(top: 12, leading: 18, bottom: 16, trailing: 18))
            .background(Color.bar)
        }
        .frame(width: 340)
        .background(Color.bg)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    func sub(_ t: Int?, _ thr: Int) -> String {
        guard let t else { return "нет данных" }
        return t >= thr ? "выше порога на \(t - thr)°" : "до порога \(thr - t)°"
    }

    func group(_ title: String, _ rows: [(String, Int?, String, Int)]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.ui(12)).foregroundStyle(Color.ter).padding(.top, 8).padding(.bottom, 2)
            ForEach(rows, id: \.0) { name, v, hint, limit in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(name).font(.ui(14)).foregroundStyle(Color.text)
                    if !hint.isEmpty { Text(hint).font(.ui(12)).foregroundStyle(Color.ter).padding(.leading, 6) }
                    Spacer()
                    Text(v.map { "\($0)°" } ?? "—°").font(.rounded(17, .medium))
                        .foregroundStyle((v ?? 0) >= limit ? Color.accent : v == nil ? Color.ter : Color.text)
                }
                .padding(.vertical, 5)
            }
        }
        .padding(EdgeInsets(top: 4, leading: 18, bottom: 6, trailing: 18))
        .overlay(alignment: .top) { Color.line.frame(height: 1) }
    }
}

// MARK: - Окно настроек

enum NumField { case threshold, hold, rearm, interval }

struct SettingsView: View {
    @ObservedObject var m: Model
    @Binding var draft: Config
    var close: () -> Void = {}
    var testNote: (ok: Bool, text: String)? = nil   // для снимков
    @State private var minutes = false
    @State private var focus: NumField? = .threshold
    @State private var typed = ""
    @State private var note: (ok: Bool, text: String)?
    @State private var sending = false
    @FocusState private var keys: Bool
    @FocusState private var topicFocused: Bool

    let k: CGFloat = 0.78   // масштаб окна ≈ 80 % от эскиза (просьба владельца): с плашкой сбоя влезает в 1440×900
    var dirty: Bool { draft != m.saved }
    var canSave: Bool { (dirty || !typed.isEmpty) && (draft.topic.isEmpty || Config.validTopic(draft.topic)) }   // набранное число без ↩︎ тоже изменение

    var body: some View {
        // Высота — естественная высота содержимого (при k = 0.78 до 858 pt с заголовком, влезает в 1440×900).
        // Без прокрутки и без измерения своей же высоты: прежняя связка ScrollView + GeometryReader → высота рамки
        // вместе с sizingOptions окна давала бесконечный цикл Update Constraints и падение AppKit.
        VStack(spacing: 0) {
            content
            footer
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 560 * k)
        .background(Color.bg)
        .focusable().focused($keys).focusEffectDisabled()
        .onKeyPress(phases: .down) { press in key(press) }
        .onAppear {
            minutes = draft.interval >= 60 && draft.interval % 60 == 0
            note = testNote; keys = true
        }
        .onChange(of: topicFocused) { _, f in if f { commit(); focus = nil } }
    }

    var content: some View {
        let r = m.readings, thr = m.saved.threshold, hot = m.hot(r.cpu), off = !m.saved.enabled
        return VStack(spacing: 0) {
            // одна строка: температура слева, подпись и служба справа (раньше столбцом — съедало высоту окна)
            HStack(alignment: .center, spacing: 18 * k) {
                degrees(r.cpu.map(String.init) ?? "—", size: 76 * k, sup: 32 * k, raise: 32 * k,
                        color: r.cpu == nil || off ? .ter : hot ? .accent : .text, supColor: r.cpu == nil || off ? .ter : .sec)
                    .kerning(-1).lineLimit(1).fixedSize()
                VStack(alignment: .leading, spacing: 4 * k) {
                    Text("Процессор сейчас").font(.ui(15 * k, .semibold)).foregroundStyle(Color.sec)
                    Text(heroSub(r.cpu, thr)).font(.ui(14 * k)).foregroundStyle(Color.sec).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10 * k) {
                        OrangeSwitch(on: $draft.enabled, k: k)
                        Text(draft.enabled ? "Служба включена" : "Служба выключена").font(.ui(15 * k, .medium)).foregroundStyle(Color.text)
                    }.padding(.top, 6 * k)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            .padding(EdgeInsets(top: 4 * k, leading: 24 * k, bottom: 18 * k, trailing: 24 * k))
            .overlay(alignment: .bottom) { Color.line.frame(height: 1) }

            if m.state.failSince > 0 { banner }

            section("Уведомлять, когда процессор выше", "обычно 75–85 °C") {
                stepper(.threshold, draft.threshold, "°C", step: setThreshold)
            }
            // короткий скачок не в счёт: служба ждёт, пока жар продержится столько подряд
            section("…и держится не меньше", "0 — сразу, до 60 мин") {
                stepper(.hold, draft.hold, "с", by: 10, step: setHold)
            }
            section("Считать остывшим ниже", "после этого снова уведомит сразу") {
                stepper(.rearm, draft.rearm, "°C", step: setRearm)
            }
            section("Проверять температуру каждые", "от 2 с до 60 мин") {
                stepper(.interval, minutes ? draft.interval / 60 : draft.interval, minutes ? "мин" : "с", step: setInterval)
                Spacer().frame(width: 16 * k)
                Chip(title: "секунды", on: !minutes, k: k) { commit(); minutes = false }
                Chip(title: "минуты", on: minutes, k: k) {
                    commit(); minutes = true; draft.interval = min(max((draft.interval + 30) / 60, 1), 60) * 60
                }
            }
            section("Напоминать, пока горячо", "каждые") {
                ForEach([(0, "не напоминать"), (900, "15 мин"), (1800, "30 мин"), (3600, "1 ч")], id: \.0) { v, t in
                    Chip(title: t, on: draft.repeatSec == v, k: k) { commit(); draft.repeatSec = v }
                }
            }
            section("Канал ntfy", "на эту тему подписан телефон") {
                HStack(spacing: 0) {
                    Text("ntfy.sh/").foregroundStyle(Color.ter)
                    TextField("", text: $draft.topic).textFieldStyle(.plain).focused($topicFocused).foregroundStyle(Color.text)
                }
                .font(.ui(15 * k)).padding(.horizontal, 14 * k).frame(height: 40 * k)
                .background(Color.chip, in: RoundedRectangle(cornerRadius: 12 * k, style: .continuous))
                Pill(title: sending ? "Отправляю…" : "▶︎ Отправить тест", height: 40 * k, size: 15 * k, pad: 18 * k) { sendTest() }
                    .disabled(sending || !Config.validTopic(draft.topic))
                Pill(title: "Скопировать", height: 40 * k, size: 15 * k, pad: 14 * k) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(draft.topic, forType: .string)
                }
                .disabled(!Config.validTopic(draft.topic))
            } extra: {
                if draft.topic.isEmpty {
                    Text("Канал не задан — уведомления не отправляются").font(.ui(13 * k)).foregroundStyle(Color.red).padding(.top, 8 * k)
                } else if !Config.validTopic(draft.topic) {
                    Text("Тема: латинские буквы, цифры, «-» и «_», до 64 знаков").font(.ui(13 * k)).foregroundStyle(Color.red).padding(.top, 8 * k)
                } else if let note {
                    Text(note.text).font(.ui(13 * k)).foregroundStyle(note.ok ? Color.green : Color.red).padding(.top, 8 * k)
                } else {
                    Text("Чтобы уведомления приходили на телефон: установите приложение ntfy (App Store или Google Play), нажмите «+» и впишите эту тему. Проверить — «Отправить тест».")
                        .font(.ui(13 * k)).foregroundStyle(Color.sec).lineSpacing(2 * k).fixedSize(horizontal: false, vertical: true).padding(.top, 8 * k)
                }
            }
            section("В строке меню", "какую температуру показывать", last: true, dim: false) {
                ForEach([("cpu", "процессор"), ("gpu", "видеоядро"), ("soc", "SoC"), ("max", "самый горячий")], id: \.0) { key, t in
                    Chip(title: t, on: draft.sensor == key, k: k) { commit(); draft.sensor = key }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { commit(); focus = nil; keys = true }
    }

    var banner: some View {
        let mins = max(0, (Int(m.now.timeIntervalSince1970) - m.state.failSince) / 60)
        return HStack(alignment: .top, spacing: 12 * k) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 15 * k, weight: .medium)).foregroundStyle(Color.red).padding(.top, 1 * k)
            VStack(alignment: .leading, spacing: 0) {
                Text("Датчик не читается уже \(mins) мин.").fontWeight(.semibold).foregroundStyle(Color.red)
                Text(m.lastLogLine).foregroundStyle(Color.sec).lineLimit(2)
            }.font(.ui(14 * k)).lineSpacing(3 * k).frame(maxWidth: .infinity, alignment: .leading)
            Pill(title: "Открыть журнал", height: 32 * k, size: 14 * k, pad: 14 * k, bg: .btn) { NSWorkspace.shared.open(Paths.log) }
        }
        .padding(EdgeInsets(top: 12 * k, leading: 14 * k, bottom: 12 * k, trailing: 14 * k))
        .background(Color.redSoft, in: RoundedRectangle(cornerRadius: 14 * k, style: .continuous))
        .padding(.horizontal, 24 * k).padding(.vertical, 14 * k)
        .overlay(alignment: .bottom) { Color.line.frame(height: 1) }
    }

    var footer: some View {
        VStack(alignment: .leading, spacing: 16 * k) {
            HStack(spacing: 10 * k) {
                Image(systemName: "bell").font(.system(size: 15 * k)).foregroundStyle(Color.text)
                (Text("Последнее уведомление: ").foregroundColor(.sec) + Text(lastText).foregroundColor(.text)).font(.ui(15 * k))
            }
            HStack(spacing: 16 * k) {
                Button("Отмена") { draft = m.saved; close() }.buttonStyle(BigButton(height: 52 * k, font: .ui(20 * k))).keyboardShortcut(.cancelAction)
                Button("Сохранить") { save() }.buttonStyle(BigButton(primary: true, height: 52 * k, font: .ui(20 * k))).opacity(canSave ? 1 : 0.45).disabled(!canSave)
            }
            Button("Удалить Heat Pulse…") { confirmUninstall() }
                .buttonStyle(.plain).font(.ui(13 * k)).foregroundStyle(Color.ter)
                .frame(maxWidth: .infinity).padding(.top, -4 * k)
        }
        .padding(EdgeInsets(top: 16 * k, leading: 24 * k, bottom: 24 * k, trailing: 24 * k))
        .background(Color.bar)
    }

    func confirmUninstall() {
        let a = NSAlert()
        a.messageText = "Удалить Heat Pulse?"
        a.informativeText = "Будут удалены приложение, служба уведомлений, автозапуск и настройки. Уведомления о нагреве перестанут приходить."
        a.addButton(withTitle: "Удалить").hasDestructiveAction = true
        a.addButton(withTitle: "Отмена")
        if a.runModal() == .alertFirstButtonReturn { Uninstall.run() }
    }

    var lastText: String {
        guard m.state.last > 0 else { return "ещё не было" }
        return whenText(m.state.last) + (m.state.lastTemp > 0 ? " — \(m.state.lastTemp) °C" : "")
    }

    func heroSub(_ t: Int?, _ thr: Int) -> String {
        guard let t else { return "нет данных" }
        let c = m.saved
        if !c.enabled { return "проверки идут, но уведомлений не будет" }
        if c.topic.isEmpty { return "канал ntfy не задан — уведомлений не будет" }
        if t < thr { return "до порога \(thr - t)°" }
        var s = "выше порога на \(t - thr)°"
        let next = m.state.last + c.repeatSec
        if c.repeatSec > 0, m.state.last > 0, !m.state.armed, TimeInterval(next) > m.now.timeIntervalSince1970 {
            s += "\nследующее напоминание в \(hhmm(Date(timeIntervalSince1970: TimeInterval(next))))"
        }
        return s
    }

    func section<C: View, E: View>(_ title: String, _ hint: String, last: Bool = false, dim: Bool = true,
                                   @ViewBuilder _ row: () -> C, @ViewBuilder extra: () -> E = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.ui(15 * k)).foregroundStyle(Color.sec)
                Spacer()
                Text(hint).font(.ui(12 * k)).foregroundStyle(Color.ter)
            }.padding(.bottom, 10 * k)
            HStack(spacing: 8 * k) { row() }
            extra()
        }
        .padding(EdgeInsets(top: 14 * k, leading: 24 * k, bottom: 16 * k, trailing: 24 * k))
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(dim && !draft.enabled ? 0.4 : 1)
        .overlay(alignment: .bottom) { if !last { Color.line.frame(height: 1) } }
    }

    /// − число +; клик по числу — ввод с клавиатуры (цифры, ⌫, ↩︎), за пределами значение упирается в предел.
    func stepper(_ f: NumField, _ value: Int, _ unit: String, by: Int = 1, step: @escaping (Int) -> Void) -> some View {
        let on = focus == f
        return Group {
            Chip(title: "−", round: true, k: k) { commit(); focus = f; step(value - by) }
            // °C — верхним индексом; единица времени — на базовой линии числа, через пробел, мельче и серым
            let time = f == .interval || f == .hold
            degrees(on && !typed.isEmpty ? typed : "\(value)", size: 40 * k, sup: (time ? 18 : 20) * k, raise: time ? 0 : 14 * k, unit: unit,
                    sep: time ? " " : "\u{200A}", color: on ? .accent : .text, supColor: time ? .sec : on ? .accent : .sec)
                .lineLimit(1)
                .frame(minWidth: 112 * k).padding(.vertical, 4 * k).padding(.horizontal, 10 * k)
                .background(on ? Color.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 14 * k, style: .continuous))
                .contentShape(Rectangle())
                .onTapGesture { commit(); focus = f; typed = ""; topicFocused = false; keys = true }
            Chip(title: "+", round: true, k: k) { commit(); focus = f; step(value + by) }
        }
    }

    func setThreshold(_ v: Int) {
        draft.threshold = min(max(v, Config.thresholdRange.lowerBound), Config.thresholdRange.upperBound)
        draft.rearm = min(draft.rearm, draft.threshold - 1)
    }
    func setHold(_ v: Int) { draft.hold = min(max(v, 0), 3600) }
    func setRearm(_ v: Int) { draft.rearm = min(max(v, Config.rearmMin), draft.threshold - 1) }
    func setInterval(_ v: Int) { draft.interval = minutes ? min(max(v, 1), 60) * 60 : min(max(v, 2), 3600) }

    func key(_ press: KeyPress) -> KeyPress.Result {
        guard let f = focus, !topicFocused else { return .ignored }
        if let c = press.characters.first, c.isASCII, c.isNumber {
            if typed.count < 4 { typed.append(c) }
            return .handled
        }
        switch press.key {
        case .delete: if !typed.isEmpty { typed.removeLast() }; return .handled
        case .return: commit(); return .handled
        case .upArrow: commit(); bump(f, +1); return .handled
        case .downArrow: commit(); bump(f, -1); return .handled
        case .escape where !typed.isEmpty: typed = ""; return .handled
        default: return .ignored
        }
    }

    func bump(_ f: NumField, _ d: Int) {
        switch f {
        case .threshold: setThreshold(draft.threshold + d)
        case .hold: setHold(draft.hold + d * 10)
        case .rearm: setRearm(draft.rearm + d)
        case .interval: setInterval((minutes ? draft.interval / 60 : draft.interval) + d)
        }
    }

    func commit() {
        guard let f = focus, let v = Int(typed) else { typed = ""; return }
        typed = ""
        switch f { case .threshold: setThreshold(v); case .hold: setHold(v); case .rearm: setRearm(v); case .interval: setInterval(v) }
    }

    func save() {
        commit()
        do {
            try draft.save()
            m.saved = draft
            m.tick(restartTimer: true)
        } catch {
            let a = NSAlert(); a.messageText = "Не удалось сохранить настройки"; a.informativeText = error.localizedDescription; a.runModal()
        }
    }

    func sendTest() {
        commit()
        sending = true; note = nil
        ntfyTest(topic: draft.topic) { err in
            sending = false
            note = err == nil ? (true, "✓ Отправлено в \(hhmm(Date())) — проверьте телефон") : (false, "Не отправлено: \(err!)")
        }
    }
}

/// «Отправить тест»: POST в ntfy.sh/<тема>. done(nil) — успех, иначе текст ошибки; вызывается на главном потоке.
func ntfyTest(topic: String, done: @escaping @MainActor (String?) -> Void) {
    var req = URLRequest(url: URL(string: "https://ntfy.sh/\(topic)")!, timeoutInterval: 15)
    req.httpMethod = "POST"
    req.setValue("=?UTF-8?B?\(Data("Heat Pulse: тест".utf8).base64EncodedString())?=", forHTTPHeaderField: "Title")   // RFC 2047, ntfy понимает
    req.setValue("white_check_mark", forHTTPHeaderField: "Tags")
    req.httpBody = Data("Тестовое уведомление. Если вы его видите, уведомления о нагреве дойдут.".utf8)
    URLSession.shared.dataTask(with: req) { _, resp, err in
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let msg = err?.localizedDescription ?? (code == 200 ? nil : "ntfy ответил \(code)")
        DispatchQueue.main.async { done(msg) }
    }.resume()
}

/// Черновик настроек живёт, пока открыто окно; применяется только по «Сохранить».
struct SettingsRoot: View {
    @ObservedObject var m: Model
    @State var draft: Config
    var close: () -> Void
    var body: some View { SettingsView(m: m, draft: $draft, close: close) }
}

// MARK: - Строка меню, панель, окно

final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }

extension View {
    /// Размер, который view займёт в окне (как fittingSize у NSHostingView панели).
    @MainActor var hostingFittingSize: NSSize { NSHostingView(rootView: self).fittingSize }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let m = Model.shared
    var item: NSStatusItem!
    var panel: KeyPanel?
    var settings: NSWindow?
    var panelClosedAt = Date.distantPast

    func applicationDidFinishLaunching(_: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        m.onUpdate = { [weak self] in self?.updateTitle() }
        m.start()
        // Вступление — один раз, при первом запуске под launchd (то есть после установки или первого открытия).
        // Heat --intro показывает его всегда (выход — «Выйти» в панели или Ctrl+C).
        if CommandLine.arguments.contains("--intro") {
            playIntro()
        } else if CommandLine.arguments.contains(LaunchAgent.flag), !UserDefaults.standard.bool(forKey: Intro.shownKey) {
            UserDefaults.standard.set(true, forKey: Intro.shownKey)   // до показа: падение во время вступления не зациклит его
            playIntro()
        }
        // Отладка: Heat --debug-open <сек> — открыть панель и окно настроек, повторно открыть окно, выйти через <сек>
        if let i = CommandLine.arguments.firstIndex(of: "--debug-open") {
            let secs = Double(CommandLine.arguments.dropFirst(i + 1).first ?? "") ?? 60
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { print("step: panel"); self.showPanel() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { print("step: settings"); self.openSettings(); print("step: settings opened") }
            DispatchQueue.main.asyncAfter(deadline: .now() + secs / 2) { self.settings?.close(); self.showPanel(); self.openSettings() }
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { Model.shared.tick() } }   // как при INTERVAL=1–2 с
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { print("settings frame:", self.settings?.frame ?? .zero, "screen:", NSScreen.main?.visibleFrame ?? .zero) }
            DispatchQueue.main.asyncAfter(deadline: .now() + secs) { print("debug-open ok: \(Int(secs)) с без падения"); exit(0) }
        }
    }

    var intro: IntroWindow?
    var introSound: NSSound?   // сильная ссылка, иначе NSSound освободится посреди воспроизведения

    func playIntro(done: @escaping () -> Void = {}) {
        guard let screen = item.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return done() }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let w = IntroWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = .screenSaver
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false   // рабочий стол виден сквозь затемнение
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.isReleasedWhenClosed = false
        let clock = IntroClock()
        w.contentView = NSHostingView(rootView: IntroScene(clock: clock, reduced: reduced, m: m))
        // После вступления под Welcome остаётся неподвижное затемнение: сцена на паузе, без перерисовки 60 к/с.
        let freeze = { clock.finished = true }
        // Подмена: настоящее окно Welcome встаёт ровно на место копии из сцены; вступление уходит под него и остаётся фоном.
        var swapped = false
        let swap = { [weak self, weak w] in
            guard !swapped, let self, let w else { return }
            swapped = true
            w.level = .normal
            w.ignoresMouseEvents = true
            let size = WelcomeView().hostingFittingSize
            let cy = Intro.layout(screen.frame.size).cy
            self.showWelcome(at: NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - cy - size.height / 2,
                                        width: size.width, height: size.height))
        }
        // Звук (sound/intro.wav) идёт по тем же секундам, что и сцена; при пропуске — быстро гаснет.
        let sound = reduced ? nil : NSSound(named: "intro")
        introSound = sound
        w.onSkip = { [weak self, weak w] in
            if let s = sound, s.isPlaying {
                Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { t in
                    s.volume -= 0.1
                    if s.volume <= 0 { s.stop(); t.invalidate(); MainActor.assumeIsolated { self?.introSound = nil } }
                }
            }
            swap()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { freeze() }   // копия уходит, когда настоящее окно уже на экране
        }
        intro = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        sound?.volume = 0.8
        sound?.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + Intro.swapAt(reduced)) { swap() }
        DispatchQueue.main.asyncAfter(deadline: .now() + Intro.end(reduced)) { freeze() }
        introDone = done
    }

    var welcome: NSWindow?
    var introDone: () -> Void = {}

    func showWelcome(at frame: NSRect) {
        let p = KeyPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false   // тень рисует сама карточка
        p.level = .floating
        p.animationBehavior = .none   // без системной анимации появления: окно встаёт поверх копии мгновенно
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: WelcomeView(
            onSetup: { [weak self] in self?.closeWelcome { self?.openSettings() } },
            onStart: { [weak self] in self?.closeWelcome { self?.showPanel() } }))   // показать, где теперь живёт приложение
        welcome = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }

    /// Welcome и затемнение гаснут вместе, затем — следующий шаг.
    func closeWelcome(then next: @escaping () -> Void) {
        let windows = [welcome, intro].compactMap { $0 }
        welcome = nil; intro = nil
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.35
            for w in windows { w.animator().alphaValue = 0 }
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                windows.forEach { $0.close() }
                self?.introSound = nil
                next(); self?.introDone()
            }
        }
    }

    func updateTitle() { item.button?.attributedTitle = Self.title(m) }

    /// «54°» шрифтом SF Rounded; оранжевый, когда выбранный датчик не ниже порога.
    static func title(_ m: Model) -> NSAttributedString {
        let v = m.readings.value(m.saved.sensor)
        let base = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 13) } ?? base
        return NSAttributedString(string: v.map { "\($0)°" } ?? "—°", attributes: [
            .font: font, .foregroundColor: m.hot(v) ? NSColor.systemOrange : NSColor.labelColor,
        ])
    }

    @objc func toggle() {
        if let p = panel, p.isVisible { p.close(); return }
        if Date().timeIntervalSince(panelClosedAt) < 0.3 { return }   // клик по значку и закрыл панель
        showPanel()
    }

    /// frame — куда поставить панель (после вступления — в центр экрана); по умолчанию под значком в строке меню.
    func showPanel(at frame: NSRect? = nil) {
        guard let button = item.button, let bw = button.window else { return }
        if panel == nil {
            let p = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.level = .popUpMenu
            p.isReleasedWhenClosed = false; p.delegate = self
            p.contentView = NSHostingView(rootView: PanelView(m: m) { [weak self] in self?.panel?.orderOut(nil); DispatchQueue.main.async { self?.openSettings() } })
            panel = p
        }
        guard let p = panel, let hv = p.contentView else { return }
        m.tick()
        let size = hv.fittingSize
        let item = bw.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = (bw.screen ?? NSScreen.main)!.visibleFrame
        let x = min(max(item.minX - 12, screen.minX + 6), screen.maxX - size.width - 6)
        p.setFrame(frame ?? NSRect(x: x, y: item.minY - 6 - size.height, width: size.width, height: size.height), display: true)
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        p.invalidateShadow()
    }

    func windowDidResignKey(_ n: Notification) {
        if (n.object as? NSWindow) === panel { panel?.orderOut(nil); panelClosedAt = Date() }
    }

    func openSettings() {
        m.tick()   // при интервале до часа не ждём следующего тика
        settings?.close()
        let size = NSSize(width: 560 * 0.78, height: min(850, (NSScreen.main?.visibleFrame.height ?? 875) - 48))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Heat Pulse"
        w.titlebarAppearsTransparent = true
        w.backgroundColor = NSColor(Color.bg)
        w.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: ScrollView { SettingsRoot(m: m, draft: m.saved) { [weak w] in w?.close() } }.background(Color.bg))
        host.sizingOptions = []
        w.contentViewController = host
        w.setContentSize(size)
        w.center()
        settings = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

/// Один экземпляр: flock на всё время жизни процесса (снимается ядром при выходе или падении).
enum GUILock {
    static var path: String { Paths.dir.appendingPathComponent("app.lock").path }
    nonisolated(unsafe) private static var fd: Int32 = -1
    static func acquire() -> Bool {
        try? FileManager.default.createDirectory(at: Paths.dir, withIntermediateDirectories: true)
        fd = open(path, O_CREAT | O_RDWR, 0o644)
        return fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0
    }
    static func held() -> Bool {
        let f = open(path, O_CREAT | O_RDWR, 0o644)
        guard f >= 0 else { return false }
        defer { close(f) }
        if flock(f, LOCK_EX | LOCK_NB) == 0 { flock(f, LOCK_UN); return false }
        return true
    }
}

@main
enum Main {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--selftest") { MainActor.assumeIsolated { selfTest() }; exit(0) }
        if args.first == "--send-test", args.count == 2, Config.validTopic(args[1]) {   // тот же код, что у кнопки
            ntfyTest(topic: args[1]) { print($0 ?? "отправлено"); exit($0 == nil ? 0 : 1) }
            RunLoop.main.run()
        }
        if args.first == "--install-agent" { LaunchAgent.install(reload: true); exit(0) }
        if let i = args.firstIndex(of: "--intro-frames"), i + 1 < args.count { MainActor.assumeIsolated { introFrames(to: args[i + 1]) }; exit(0) }
        if args.contains("--debug-open") || args.contains("--intro") {
            // AppKit ловит исключения из run loop сам (_crashOnException), поэтому печатаем каждое брошенное
            objc_setExceptionPreprocessor { obj in
                if let e = obj as? NSException {
                    FileHandle.standardError.write(Data("EXCEPTION \(e.name.rawValue): \(e.reason ?? "")\n\(e.callStackSymbols.prefix(40).joined(separator: "\n"))\n".utf8))
                }
                return obj
            }
            // без блокировки: отладочная копия рядом с установленной
        } else if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            MainActor.assumeIsolated { snapshot(to: args[i + 1]) }
        } else if !args.contains(LaunchAgent.flag) {
            // Открыли из Finder/Spotlight: процессом должен владеть launchd, а не тот, кто открыл.
            _ = NSApplication.shared
            guard LaunchAgent.start() else { exit(1) }
            exit(LaunchAgent.waitForLock() ? 0 : 1)
        } else if !GUILock.acquire() {
            // Уже запущено. Код ≠ 0: если блокировку на миг держал held() из запуска через Finder,
            // launchd (KeepAlive SuccessfulExit=false) через ThrottleInterval попробует снова.
            exit(1)
        }
        let app = NSApplication.shared
        if args.contains(LaunchAgent.flag) {
            do {
                try TemperatureAgent.install()
            } catch {
                MainActor.assumeIsolated {
                    let alert = NSAlert()
                    alert.messageText = "Не удалось настроить уведомления"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            }
        }
        let d = MainActor.assumeIsolated { AppDelegate() }
        app.delegate = d
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

// MARK: - Снимки без «Записи экрана» (Heat --snapshot <папка>), светлая тема

@MainActor func snapshot(to dir: String) {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.appearance = NSAppearance(named: .aqua)
    let m = Model.shared
    m.frozen = true
    let now = Date()
    m.now = now
    let real = Sensors().read()
    var cfg = Config.load(); cfg.topic = "mac-heat-0123456789abcdef"   // выдуманный канал: настоящий не попадает на скриншоты
    func hist(_ v: [Int]) -> [(at: Date, t: Int)] { v.enumerated().map { (now.addingTimeInterval(Double($0.offset - v.count + 1) * 40), $0.element) } }
    let lastAlert = Int(now.timeIntervalSince1970) - 12 * 60
    func setNormal() {
        m.readings = real; cfg.enabled = true; m.saved = cfg
        m.history = hist([49, 51, 50, 55, 62, 58, 53, 52, 56, 54, 51, 53, 57, 55, 52, (real.cpu ?? 54)])
        m.state = ServiceState.load(); m.state.failSince = 0   // настоящий state: «Последнее уведомление» как в приложении
    }
    func setHot() {
        m.readings = Readings(p: 97, e: 82, gpu: 80, soc: 86, ssd: 57, bat: 32); cfg.enabled = true; m.saved = cfg
        m.history = hist([62, 66, 71, 76, 79, 83, 85, 88, 90, 91, 93, 94, 95, 96, 96, 97])
        m.state = ServiceState(last: lastAlert, armed: false, failSince: 0, lastTemp: 97)
    }
    // значок: тот же NSAttributedString, что у NSStatusItem, на полосе строки меню
    let bar = { AnyView(HStack(spacing: 16) {
        Text("100 %").foregroundStyle(Color.sec)
        Text(AttributedString(AppDelegate.title(m))).padding(.horizontal, 7).padding(.vertical, 2)
        Text(hhmm(now))
    }.font(.ui(13, .medium)).padding(.horizontal, 12).frame(width: 240, height: 24, alignment: .trailing)
        .background(Color(nsColor: .init(white: 0.965, alpha: 1)))) }
    var shots: [(String, () -> Void, () -> AnyView)] = []
    shots.append(("p0-menubar-normal", setNormal, bar))
    shots.append(("p0-menubar-hot", setHot, bar))
    shots.append(("p0-menubar-nodata", { setNormal(); m.readings = Readings() }, bar))
    shots.append(("p1-panel", setNormal, { AnyView(PanelView(m: m)) }))
    shots.append(("p2-panel", setHot, { AnyView(PanelView(m: m)) }))
    func sparse(_ v: [Int], step: Double) { setNormal(); m.history = v.enumerated().map { (now.addingTimeInterval(Double($0.offset - v.count + 1) * step), $0.element) } }
    shots.append(("p3-panel-5min", { sparse([58, 66, 63], step: 300) }, { AnyView(PanelView(m: m)) }))
    shots.append(("p4-panel-1hour", { sparse([61], step: 3600) }, { AnyView(PanelView(m: m)) }))
    shots.append(("p5-panel-update", { setNormal(); m.update = Update.Available(build: 99, version: "1.4") }, { AnyView(PanelView(m: m)) }))
    shots.append(("p6-panel-update-error", { setNormal(); m.update = Update.Available(build: 99, version: "1.4"); m.updateError = "Не удалось обновить: сервер ответил 404" },
                  { AnyView(PanelView(m: m)) }))
    shots.append(("s1-settings", { setNormal(); m.update = nil; m.updateError = nil }, { AnyView(SettingsRoot(m: m, draft: m.saved) {}) }))
    shots.append(("s2-settings", setHot, {
        AnyView(SettingsView(m: m, draft: .constant(m.saved), testNote: (true, "✓ Отправлено в \(hhmm(now)) — проверьте телефон")))
    }))
    shots.append(("s3-settings", { setNormal(); cfg.enabled = false; m.saved = cfg }, { AnyView(SettingsRoot(m: m, draft: m.saved) {}) }))
    shots.append(("s4-settings", {
        setNormal(); m.readings = Readings(); m.history = []
        m.state.failSince = Int(now.timeIntervalSince1970) - 4 * 60 - 10
        m.lastLogLine = "\(hhmm(now.addingTimeInterval(-250))) cputemp failed: ''"
    }, { AnyView(SettingsRoot(m: m, draft: m.saved) {}) }))
    var i = 0
    func next() {
        guard i < shots.count else { exit(0) }
        let (name, setup, view) = shots[i]; i += 1
        setup()
        let hv = NSHostingView(rootView: view().environment(\.colorScheme, .light))
        let size = hv.fittingSize
        let w = KeyPanel(contentRect: NSRect(origin: NSPoint(x: -20000, y: 0), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .aqua)
        w.contentView = hv
        w.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            w.displayIfNeeded()
            let rep = hv.bitmapImageRepForCachingDisplay(in: hv.bounds)!
            hv.cacheDisplay(in: hv.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
            w.close()
            next()
        }
    }
    DispatchQueue.main.async { next() }
    app.run()
}

// MARK: - Самопроверка (Heat --selftest)

@MainActor func selfTest() {
    func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what)"); exit(1) } }
    // разбор config — те же правила, что в check.sh
    check(Config.parse("") == Config(), "пустой config → по умолчанию")
    let junk = Config.parse("THRESHOLD=abc\nREARM=99\nINTERVAL=1\nREPEAT=-5\nHOLD=3601\nTOPIC=bad topic;rm\nENABLED=yes\nMENUBAR_SENSOR=fan\nJUNK\n=\n")
    check(junk == Config(), "мусор → по умолчанию: \(junk)")
    let ok = Config.parse("ENABLED=0\r\nTHRESHOLD=85\nREARM=70\nREPEAT=0\nINTERVAL=2\nHOLD=0\nTOPIC=my-topic_1\nMENUBAR_SENSOR=max\n")
    check(ok == Config(enabled: false, threshold: 85, rearm: 70, repeatSec: 0, interval: 2, hold: 0, topic: "my-topic_1", sensor: "max"), "свои значения: \(ok)")
    check(Config.parse("THRESHOLD=70\nREARM=72").rearm == 65, "REARM ≥ порога → порог-5")
    check(Config.parse("REARM=80").rearm == 75, "REARM = порогу → 75")
    check(Config.parse("THRESHOLD=30\nREARM=20") == Config(threshold: 30, rearm: 20) && Config.parse("THRESHOLD=110").threshold == 110
          && Config.parse("THRESHOLD=29").threshold == 80 && Config.parse("THRESHOLD=111").threshold == 80, "пределы как в check.sh")
    check(Config.parse("INTERVAL=3600").interval == 3600 && Config.parse("INTERVAL=3601").interval == 60, "границы INTERVAL")
    check(Config.parse(ok.text) == ok, "запись и чтение config")
    check(Config.parse("THRESHOLD=٨٠").threshold == 80, "не-ASCII цифры отвергаются")
    // обновление: version.txt и замена приложения из образа
    check(Update.parse("5 1.4\n") == Update.Available(build: 5, version: "1.4") && Update.parse("x 1.4") == nil
          && Update.parse("") == nil && Update.parse("0 1.0") == nil && Update.parse("5 1.4 extra") == nil, "разбор version.txt")
    do {
        let fm = FileManager.default, tmp = fm.temporaryDirectory.appendingPathComponent("heat-upd-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        func fakeApp(_ dir: URL, _ build: Int, id: String = "local.sabyrzhan.heat") throws -> URL {
            let app = dir.appendingPathComponent("Heat Pulse.app")
            try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try (["CFBundleIdentifier": id, "CFBundleVersion": "\(build)", "CFBundlePackageType": "APPL"] as NSDictionary)
                .write(to: app.appendingPathComponent("Contents/Info.plist"))
            return app
        }
        func dmg(_ build: Int, id: String = "local.sabyrzhan.heat") throws -> URL {
            let src = tmp.appendingPathComponent("src\(build)\(id.count)"), out = tmp.appendingPathComponent("v\(build)\(id.count).dmg")
            _ = try fakeApp(src, build, id: id)
            check(Update.run("/usr/bin/hdiutil", "create", "-quiet", "-fs", "HFS+", "-srcfolder", src.path, "-format", "UDZO", out.path) == 0, "hdiutil create")
            return out
        }
        let target = try fakeApp(tmp.appendingPathComponent("Applications"), 1)
        let ver = { (NSDictionary(contentsOf: target.appendingPathComponent("Contents/Info.plist"))?["CFBundleVersion"] as? String) ?? "" }
        check((try? Update.install(dmg: dmg(1), over: target, newerThan: 1)) == nil && ver() == "1", "не новее — не ставится")
        check((try? Update.install(dmg: dmg(2, id: "other.app"), over: target, newerThan: 1)) == nil && ver() == "1", "чужой bundle id — не ставится")
        try Update.install(dmg: dmg(2), over: target, newerThan: 1)
        let left = try fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
        check(ver() == "2" && left == ["Heat Pulse.app"], "обновление из образа: версия \(ver()), в папке \(left)")
    } catch { check(false, "обновление: \(error)") }
    // датчики: читаются и не текут (один клиент, Copy-результаты отпускаются)
    let s = Sensors()
    let r = s.read()
    print("датчики:", r)
    // На машинах GitHub Actions (CI=true) датчиков нет: там проверяется только, что чтение не падает и не течёт.
    if ProcessInfo.processInfo.environment["CI"] == nil { check(r.cpu != nil, "процессор читается") }
    for _ in 0..<200 { _ = s.read() }
    let before = footprint()
    for _ in 0..<3000 { _ = s.read() }
    let grew = footprint() - before
    print("память после 3000 чтений: +\(grew / 1024) КБ")
    check(grew < 2 << 20, "утечка при чтении датчиков: +\(grew) байт")
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    check(LaunchAgent.isInstalledLocation("\(home)/Applications/Heat Pulse.app") && LaunchAgent.isInstalledLocation("/Applications/Heat Pulse.app"), "установленные пути")
    check(!LaunchAgent.isInstalledLocation("/private/var/folders/x/T/AppTranslocation/ABC/d/Heat Pulse.app")
          && !LaunchAgent.isInstalledLocation("\(home)/Downloads/Heat Pulse.app")
          && !LaunchAgent.isInstalledLocation("\(home)/Applications/sub/Heat Pulse.app"), "чужие копии не переписывают агент")
    let serviceDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: serviceDir) }
    do {
        let installed = try TemperatureAgent.prepare(in: serviceDir)
        check(installed, "служба скопирована")
        let configURL = serviceDir.appendingPathComponent("config")
        let config = try String(contentsOf: configURL, encoding: .utf8)
        let topic = Config.parse(config).topic
        check(topic.hasPrefix("mac-heat-") && Config.validTopic(topic), "создан канал ntfy")
        check(FileManager.default.isExecutableFile(atPath: serviceDir.appendingPathComponent("cputemp").path), "датчик исполняемый")
        try Data("TOPIC=custom-topic\n".utf8).write(to: configURL)
        let updated = try TemperatureAgent.prepare(in: serviceDir)
        let preserved = try String(contentsOf: configURL, encoding: .utf8)
        check(!updated && Config.parse(preserved).topic == "custom-topic", "повторный запуск сохраняет канал")
    } catch {
        check(false, "подготовка службы: \(error)")
    }
    print("selftest ok")
}

func footprint() -> Int {
    var info = task_vm_info_data_t()
    var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
    return Int(info.phys_footprint)
}
