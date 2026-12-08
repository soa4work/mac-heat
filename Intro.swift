// Вступление Heat Pulse (приём Arc): рабочий стол затемняется, поверх — нить и тепловые волны, которые стягиваются
// к центру; на 4,4 с удар — вспышка, кольца, иконка и название; затем из точки импульса вырастает окно Welcome.
// Время — секунды от показа окна; кадр зависит только от time, поэтому его можно отрендерить для любого t (--intro-frames).
// Тайминг совпадает со звуком sound/intro.wav: тихий удар 0 с, нарастание, провал 4,3 с, главный удар 4,4 с, затухание к 6,9 с.
// Сцена описана на «сюжетной» шкале 6 с (удар на 3,2); нарастание 0,3–3,1 растянуто в реальном времени в 1/0,7 раза —
// под звук из sound/make_intro.py (REVEAL=4.4 там и удар здесь должны совпадать).
import SwiftUI

enum Intro {
    static let shownKey = "introShown"
    static let climax = 3.2
    static let dim = 0.94                                               // затемнение рабочего стола (у Arc ~0.9)
    static let buildFrom = 0.3, buildTo = 3.1, stretch = 1 / 0.7

    /// Сюжетное время → реальные секунды (без анимации шкала одна).
    static func real(_ s: Double, _ reduced: Bool) -> Double {
        if reduced || s <= buildFrom { return s }
        return s <= buildTo ? buildFrom + (s - buildFrom) * stretch : s + (buildTo - buildFrom) * (stretch - 1)
    }
    static func story(_ r: Double, _ reduced: Bool) -> Double {
        let to = real(buildTo, reduced)
        if reduced || r <= buildFrom { return r }
        return r <= to ? buildFrom + (r - buildFrom) / stretch : r - (to - buildTo)
    }
    /// Момент (реальные секунды), когда настоящее окно Welcome встаёт на место копии в окне вступления.
    static func swapAt(_ reduced: Bool) -> Double { real(reduced ? 1.0 : 5.4, reduced) }
    static func end(_ reduced: Bool) -> Double { real(reduced ? 1.5 : 6.0, reduced) }

    /// Геометрия, общая для SwiftUI-сцены и настоящего окна панели. cy — точка импульса (от верхнего края экрана).
    static func layout(_ s: CGSize) -> (icon: CGFloat, font: CGFloat, gap: CGFloat, cy: CGFloat) {
        let unit = min(s.width, s.height)
        let icon = min(168, max(96, unit * 0.17)), font = min(52, max(30, unit * 0.052)), gap = min(26, max(18, unit * 0.026))
        return (icon, font, gap, s.height * 0.5 - (gap + font) / 2)
    }
}

private func ramp(_ t: Double, _ a: Double, _ b: Double) -> Double {
    let x = min(1, max(0, (t - a) / (b - a)))
    return x * x * (3 - 2 * x)
}

private let ember = Color(red: 0.784, green: 0.231, blue: 0)        // #C83B00
private let orange = Color(red: 1, green: 0.416, blue: 0)          // #FF6A00
private let hot = Color(red: 1, green: 0.608, blue: 0.208)         // #FF9B35
private let whiteHot = Color(red: 1, green: 0.945, blue: 0.847)    // #FFF1D8

struct IntroView: View {
    let time: Double            // реальные секунды от начала
    let reduced: Bool
    @ObservedObject var m: Model
    var offscreen = false      // ImageRenderer получает синхронный CGImage вместо невидимого ему MTKView

    var body: some View {
        let time = Intro.story(time, reduced)
        GeometryReader { g in
            let s = g.size, L = Intro.layout(s), c = Intro.climax
            let swap = Intro.story(Intro.swapAt(reduced), reduced), end = Intro.story(Intro.end(reduced), reduced)
            let dim = Intro.dim * ramp(time, 0, reduced ? 0.3 : 0.8) * (1 - 0.35 * ramp(time, swap, end))   // под Welcome стол остаётся притушенным
            let reveal = reduced ? 1 : ramp(time, c - 0.02, c + 0.3)
            let leave = ramp(time, swap - 0.9, swap - 0.45)         // иконка с надписью уходят в точку…
            let grow = ramp(time, swap - 0.55, swap)                  // …а из неё вырастает Welcome
            let calm = reduced ? 1 : 1 - 0.6 * ramp(time, c + 0.3, c + 1.4)
            let point = CGPoint(x: s.width / 2, y: L.cy)

            ZStack {
                Color.black.opacity(dim)
                if !reduced, time < swap {
                    ZStack {
                        PremiumFireField(time: time, center: point, size: s, icon: L.icon, offscreen: offscreen)
                        ThermalField(time: time, center: point, icon: L.icon)
                    }
                    .opacity(1 - ramp(time, swap - 0.7, swap))
                }
                ZStack {
                    RadialGradient(colors: [orange.opacity(0.45), ember.opacity(0.15), .clear], center: .center,
                                   startRadius: L.icon * 0.2, endRadius: L.icon * 1.4)
                        .frame(width: L.icon * 2.8, height: L.icon * 2.8)
                        .position(point)
                        .opacity(reveal * calm)

                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable().interpolation(.high).scaledToFit()
                        .frame(width: L.icon, height: L.icon)
                        .shadow(color: orange.opacity(0.65 * calm), radius: 30 * reveal)
                        .scaleEffect(0.8 + 0.2 * reveal)
                        .position(point)
                        .opacity(reveal)

                    // Надпись — по буквам, как у Arc: каждая проявляется из размытия и поднимается, с задержкой 35 мс.
                    HStack(spacing: 0) {
                        ForEach(Array("Heat Pulse".enumerated()), id: \.offset) { i, ch in
                            let p = reduced ? 1 : ramp(time, c + 0.12 + 0.035 * Double(i), c + 0.62 + 0.035 * Double(i))
                            Text(String(ch)).opacity(p).blur(radius: 8 * (1 - p)).offset(y: 12 * (1 - p))
                        }
                    }
                    .font(.system(size: L.font, weight: .semibold))
                    .tracking(-0.02 * L.font)
                    .foregroundStyle(.white.opacity(0.96))
                    .shadow(color: orange.opacity(0.35 * calm), radius: 16)
                    .position(x: point.x, y: point.y + L.icon / 2 + L.gap + L.font * 0.6)
                }
                .scaleEffect(reduced ? 1 : 1 - 0.2 * leave, anchor: UnitPoint(x: 0.5, y: L.cy / max(s.height, 1)))
                .opacity(1 - leave)

                // Копия Welcome; после подмены остаётся под настоящим окном до конца сцены, чтобы между ними не мелькнул пустой кадр.
                if grow > 0, time < end {
                    WelcomeView()
                        .scaleEffect(reduced ? 1 : 0.62 + 0.38 * grow + 0.025 * sin(grow * .pi))
                        .blur(radius: reduced ? 0 : 14 * (1 - grow))
                        .opacity(grow)
                        .position(point)
                        .allowsHitTesting(false)
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Heat Pulse")
    }
}

private struct ThermalField: View {
    let time: Double, center: CGPoint, icon: CGFloat

    var body: some View {
        Canvas { ctx, size in
            ctx.blendMode = .plusLighter
            let c = Intro.climax
            let unit = min(size.width, size.height)
            let span = size.width * 1.04
            let birth = ramp(time, 0, 0.65)
            let charge = ramp(time, c - 0.5, c - 0.05)                         // перед ударом волны стягиваются, ядро разгорается
            let peak = ramp(time, c - 0.05, c + 0.05) * (1 - ramp(time, c + 0.1, c + 0.7))
            let burst = ramp(time, c, c + 0.15) * (1 - ramp(time, c + 0.3, c + 1.2))
            let shape = ramp(time, 0.5, 1.8) * (0.5 + 0.5 * ramp(time, 0.8, 2.8)) * (1 - 0.85 * charge + 0.7 * burst)
            let alpha = ramp(time, 0.5, 1.4) * (1 - 0.6 * ramp(time, c + 0.5, c + 1.3)) * (1 - ramp(time, c + 1.3, c + 2.1))
            let left = CGPoint(x: center.x - span / 2, y: center.y), right = CGPoint(x: center.x + span / 2, y: center.y)

            // Нить: тонкая линия разгорается из центра, к волнам гаснет, в ударе вспыхивает.
            let filament = birth * (1 - 0.75 * ramp(time, 0.9, 1.6)) + 0.4 * charge + 0.6 * peak
            if filament > 0.01, time < c + 1 {
                let half = span / 2 * (0.12 + 0.88 * birth)
                var line = Path(); line.move(to: CGPoint(x: center.x - half, y: center.y)); line.addLine(to: CGPoint(x: center.x + half, y: center.y))
                let ink = GraphicsContext.Shading.linearGradient(Gradient(colors: [.clear, ember, whiteHot, ember, .clear]),
                    startPoint: CGPoint(x: center.x - half, y: center.y), endPoint: CGPoint(x: center.x + half, y: center.y))
                var l = ctx; l.opacity = min(1, filament) * (1 - ramp(time, c + 0.2, c + 1))
                l.stroke(line, with: ink, lineWidth: 1.2)
                l.drawLayer { b in b.addFilter(.blur(radius: 3)); b.stroke(line, with: ink, lineWidth: 3) }
            }

            // Волны: четыре ленты, каждая — пучок из 16 близких нитей (шёлк), пересекаются у центра и уходят за края экрана.
            if alpha > 0.01 {
                let travel = min(time, c) + log1p(max(0, time - c) * 2) / 2     // после удара замедляются, без остановки
                var cores: [(Path, GraphicsContext.Shading)] = []
                for band in 0..<4 {
                    let n = Double(band)
                    let tint = band >= 2 ? ember : orange
                    let ink = GraphicsContext.Shading.linearGradient(Gradient(stops: [
                        .init(color: .clear, location: 0), .init(color: tint, location: 0.1), .init(color: hot, location: 0.35),
                        .init(color: whiteHot, location: 0.5), .init(color: hot, location: 0.65), .init(color: tint, location: 0.9),
                        .init(color: .clear, location: 1)]), startPoint: left, endPoint: right)
                    let amp = unit * (0.14 + 0.022 * n) * shape * (1 + 0.3 * peak)
                    for strand in 0..<16 {
                        let k = Double(strand)
                        var p = Path()
                        for j in 0...140 {
                            let x = Double(j) / 70 - 1
                            let env = sin(min(1, abs(x) * 1.25) * .pi / 2) * (1 - 0.25 * abs(x)) + 0.06
                            let ph = x * (3.0 + 0.45 * n) - travel * (1.2 + 0.2 * n) + n * 1.7 + k * 0.07
                            let y = center.y + amp * (1 - 0.04 * k) * env * (sin(ph) + 0.22 * sin(1.9 * ph + n))
                            let pt = CGPoint(x: center.x + x * span / 2, y: y)
                            if j == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                        }
                        if strand == 0 { cores.append((p, ink)) }
                        var l = ctx; l.opacity = alpha * (strand == 0 ? 0.95 : 0.2) * (band >= 2 ? 0.6 : 1)
                        l.stroke(p, with: ink, lineWidth: strand == 0 ? 1.5 + peak : 0.7)
                    }
                }
                var halo = ctx; halo.opacity = alpha * (0.75 + 0.25 * peak)
                halo.drawLayer { h in
                    h.addFilter(.blur(radius: unit * 0.016))
                    for (p, ink) in cores { h.stroke(p, with: ink, lineWidth: 8) }
                }
            }

            // Кольца удара (3,2 с) и вторая, мягкая волна вокруг иконки.
            func ring(_ start: Double, life: Double, from r0: CGFloat, to r1: CGFloat, power: Double) {
                let age = (time - start) / life
                guard age > 0, age < 1 else { return }
                let r = r0 + (r1 - r0) * (1 - pow(1 - age, 2.2))
                let strength = ramp(age, 0, 0.06) * pow(1 - age, 2) * power
                let e = Path(ellipseIn: CGRect(x: center.x - r * 1.15, y: center.y - r * 0.85, width: r * 2.3, height: r * 1.7))
                ctx.drawLayer { b in b.addFilter(.blur(radius: 6)); b.stroke(e, with: .color(orange.opacity(0.5 * strength)), lineWidth: 7) }
                ctx.stroke(e, with: .color(hot.opacity(min(1, 1.3 * strength))), lineWidth: 1.2)
            }
            for i in 0..<5 { ring(c + Double(i) * 0.1, life: 1.5, from: unit * 0.04, to: unit * 0.58, power: 1.2) }
            for i in 0..<2 { ring(c + 0.35 + Double(i) * 0.18, life: 1.2, from: icon * 0.55, to: icon * 2, power: 0.5) }

            // Ядро: горячая точка; перед ударом разгорается, в ударе — короткий пик, затем уходит под иконку.
            let light = birth * (1 - ramp(time, c + 0.05, c + 0.5))
            if light > 0.01 {
                let r = unit * (0.03 + 0.02 * birth + 0.04 * charge + 0.16 * peak)
                var g = ctx
                g.translateBy(x: center.x, y: center.y)
                g.scaleBy(x: 1.8 - 0.6 * peak, y: 0.6 + 0.35 * peak)
                g.opacity = light
                let grad = Gradient(stops: [
                    .init(color: whiteHot, location: 0), .init(color: whiteHot.opacity(0.85), location: 0.04 + 0.03 * peak),
                    .init(color: hot.opacity(0.9), location: 0.12), .init(color: orange.opacity(0.55), location: 0.3),
                    .init(color: ember.opacity(0.12), location: 0.6), .init(color: .clear, location: 1)])
                g.fill(Path(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)),
                       with: .radialGradient(grad, center: .zero, startRadius: 0, endRadius: r))
            }
        }
        .drawingGroup()
    }
}

/// Часы сцены. finished — сцена встаёт на последнем кадре и перестаёт перерисовываться (TimelineView на паузе).
@MainActor final class IntroClock: ObservableObject {
    let start: Date
    @Published var finished = false

    init() {
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { PremiumFireRenderer.prepare() }
        start = Date() // после компиляции/прогрева Metal, до запуска звука в playIntro
    }
}

struct IntroScene: View {
    @ObservedObject var clock: IntroClock
    let reduced: Bool
    let m: Model
    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: clock.finished)) { c in
            IntroView(time: clock.finished ? Intro.end(reduced) : c.date.timeIntervalSince(clock.start), reduced: reduced, m: m)
        }
    }
}

/// Первое знакомство: тёмная карточка в тон вступлению. Enter — настроить уведомления, Esc — начать.
struct WelcomeView: View {
    var onSetup: () -> Void = {}
    var onStart: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().interpolation(.high).frame(width: 84, height: 84)
                .shadow(color: orange.opacity(0.45), radius: 18)
            Text("Добро пожаловать в Heat Pulse")
                .font(.system(size: 26, weight: .semibold)).tracking(-0.4)
                .foregroundStyle(.white.opacity(0.96)).padding(.top, 22)
            Text("Температура процессора теперь в строке меню.\nЕсли Mac перегреется — пришлём уведомление на телефон.")
                .font(.system(size: 14)).foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            VStack(spacing: 10) {
                Button("Настроить уведомления", action: onSetup).buttonStyle(WelcomeButton(primary: true)).keyboardShortcut(.defaultAction)
                Button("Начать", action: onStart).buttonStyle(WelcomeButton(primary: false)).keyboardShortcut(.cancelAction)
            }
            .padding(.top, 28)
        }
        .padding(EdgeInsets(top: 36, leading: 40, bottom: 32, trailing: 40))
        .frame(width: 460)
        .background {
            ZStack {
                Color(red: 0.075, green: 0.067, blue: 0.06)
                RadialGradient(colors: [orange.opacity(0.22), .clear], center: .top, startRadius: 0, endRadius: 320)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.09)))
        .shadow(color: .black.opacity(0.5), radius: 30, y: 14)
        .padding(40)                                        // место под тень внутри прозрачного окна
        .environment(\.colorScheme, .dark)
    }
}

private struct WelcomeButton: ButtonStyle {
    let primary: Bool
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 15, weight: primary ? .semibold : .regular))
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(primary ? AnyShapeStyle(LinearGradient(colors: [hot, orange], startPoint: .top, endPoint: .bottom))
                                : AnyShapeStyle(Color.white.opacity(0.1)), in: Capsule())
            .foregroundStyle(.white.opacity(primary ? 1 : 0.85))
            .contentShape(Capsule())
            .opacity(c.isPressed ? 0.7 : 1)
    }
}

/// Прозрачное окно на весь экран поверх всего (не системный Full Screen и не отдельный Space). Клик или клавиша — пропустить.
final class IntroWindow: NSWindow {
    var onSkip: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func keyDown(with _: NSEvent) { onSkip() }
    override func mouseDown(with _: NSEvent) { onSkip() }
}

/// Кадры для проверки без экрана: Heat --intro-frames <папка> (фон — серый «рабочий стол», чтобы видеть затемнение).
@MainActor func introFrames(to dir: String) {
    _ = NSApplication.shared
    Model.shared.frozen = false
    Model.shared.tick()
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    var frames = [0.3, 1.2, 2.4, 3.4, 4.2, 4.45, 4.7, 5.2, 5.8, 6.3, 6.55, 6.9].map { (String(format: "intro-%.2f", $0), $0, false) }
    frames += [("intro-reduced-0.50", 0.5, true), ("intro-reduced-0.90", 0.9, true)]
    for (name, t, reduced) in frames {
        let view = ZStack {
            LinearGradient(colors: [Color(white: 0.55), Color(white: 0.75)], startPoint: .top, endPoint: .bottom)
            IntroView(time: t, reduced: reduced, m: Model.shared, offscreen: true)
        }.frame(width: 1440, height: 900)
        let r = ImageRenderer(content: view)
        r.scale = 1
        guard let img = r.cgImage, let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { continue }
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }
}
