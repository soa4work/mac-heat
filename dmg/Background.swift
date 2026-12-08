// Фон окна установщика .dmg: светлый (подписи значков Finder рисует тёмным текстом), стрелка к «Программам»
// и подсказка, что делать, если macOS не даёт открыть приложение без нотаризации.
// swift dmg/Background.swift <out.png> <scale>
import AppKit

let out = CommandLine.arguments[1]
let scale = CGFloat(Double(CommandLine.arguments[2]) ?? 1)
let W: CGFloat = 640, H: CGFloat = 400          // = размер окна в make.sh

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(H * scale), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: W, height: H)
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let orange = NSColor(red: 1, green: 0.42, blue: 0, alpha: 1)

// тёплый светлый фон с мягким свечением сверху
NSColor(red: 0.975, green: 0.962, blue: 0.948, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: W, height: H).fill()
NSGradient(colors: [orange.withAlphaComponent(0.10), orange.withAlphaComponent(0)])!
    .draw(fromCenter: NSPoint(x: W / 2, y: H + 40), radius: 0, toCenter: NSPoint(x: W / 2, y: H + 40), radius: 360, options: [])

// стрелка между значками (центры значков: x 170 и 470, y 180 от верха → 220 снизу)
let y: CGFloat = H - 180, x0: CGFloat = 250, x1: CGFloat = 390
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: x0, y: y)); arrow.line(to: NSPoint(x: x1, y: y))
arrow.move(to: NSPoint(x: x1 - 12, y: y + 10)); arrow.line(to: NSPoint(x: x1, y: y)); arrow.line(to: NSPoint(x: x1 - 12, y: y - 10))
arrow.lineWidth = 3; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
orange.setStroke(); arrow.stroke()

func text(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ alpha: CGFloat, _ top: CGFloat) {
    let p = NSMutableParagraphStyle(); p.alignment = .center
    let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                            .foregroundColor: NSColor(white: 0.1, alpha: alpha), .paragraphStyle: p]
    NSAttributedString(string: s, attributes: a).draw(in: NSRect(x: 30, y: H - top - size * 2.6, width: W - 60, height: size * 2.6))
}
text("Перетащите Heat Pulse в «Программы»", 17, .semibold, 0.88, 288)
text("Если macOS скажет, что не может проверить приложение: Системные настройки →\nКонфиденциальность и безопасность → «Всё равно открыть».", 11.5, .regular, 0.5, 330)

try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
