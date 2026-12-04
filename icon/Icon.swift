// Иконка «Нагрев Mac» в стиле иконки Будильника (та же форма, оранжевый акцент).
// По умолчанию вариант а: белый термометр на оранжевом.
//   эскизы:        swiftc -parse-as-library icon/Icon.swift -o /tmp/heaticon && /tmp/heaticon <папка>
//   AppIcon.icns:  /tmp/heaticon --icns icon/AppIcon.icns [a|b|c]
import SwiftUI

let orange = Color(red: 0.96, green: 0.58, blue: 0.20)        // как у Будильника
let orangeDeep = Color(red: 0.93, green: 0.45, blue: 0.13)
let grad = LinearGradient(colors: [orange, orangeDeep], startPoint: .top, endPoint: .bottom)

/// a — белый термометр на оранжевом; b — белый чип с волнами жара на оранжевом; c — оранжевый термометр на белом.
struct AppIcon: View {
    let variant: String
    var onOrange: Bool { variant != "c" }
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(onOrange ? grad : LinearGradient(colors: [.white, Color(white: 0.93)], startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 185, style: .continuous).stroke(Color.black.opacity(onOrange ? 0 : 0.08), lineWidth: 2))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.28), radius: 18, y: 12)
            Group {
                if variant == "b" {
                    VStack(spacing: -10) {
                        Image(systemName: "heat.waves").font(.system(size: 150, weight: .semibold))
                        Image(systemName: "cpu.fill").font(.system(size: 330, weight: .regular))
                    }.offset(y: -10)
                } else {
                    Image(systemName: "thermometer.high").font(.system(size: 420, weight: .medium))
                }
            }
            .foregroundStyle(onOrange ? AnyShapeStyle(Color.white) : AnyShapeStyle(grad))
            .shadow(color: .black.opacity(onOrange ? 0.15 : 0.08), radius: 6, y: 4)
        }
        .frame(width: 1024, height: 1024)
    }
}

@MainActor func png<V: View>(_ v: V, scale: CGFloat = 1) -> Data {
    let r = ImageRenderer(content: v); r.scale = scale
    return NSBitmapImageRep(cgImage: r.cgImage!).representation(using: .png, properties: [:])!
}

@main
struct Render {
    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--icns", args.count >= 2 { makeICNS(args[1], args.count > 2 ? args[2] : "a"); return }
        let dir = URL(fileURLWithPath: args.first ?? ".")
        for v in ["a", "b", "c"] { try! png(AppIcon(variant: v)).write(to: dir.appendingPathComponent("icon-\(v).png")) }
        print("ok")
    }

    @MainActor static func makeICNS(_ out: String, _ variant: String) {
        let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("HeatIcon-\(getpid()).iconset")
        try? FileManager.default.removeItem(at: set)
        try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: set) }
        for base in [16, 32, 128, 256, 512] {
            for k in [1, 2] {
                let name = "icon_\(base)x\(base)\(k == 2 ? "@2x" : "").png"
                try! png(AppIcon(variant: variant), scale: CGFloat(base * k) / 1024).write(to: set.appendingPathComponent(name))
            }
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        p.arguments = ["-c", "icns", set.path, "-o", out]
        try! p.run(); p.waitUntilExit()
        precondition(p.terminationStatus == 0, "iconutil failed")
        print("icns ok: \(out)")
    }
}
