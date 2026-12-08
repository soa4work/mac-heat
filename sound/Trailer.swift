// ЗАПАСНОЙ звук вступления: синтез без сэмплов (на случай, если лицензия записей в sound/intro.wav не подойдёт).
// Тайминг — старый, 4,5 с (удар на 1,75 с); под нынешние 7,2 с с ударом на 4,4 с его надо сдвинуть.
// swiftc -O sound/Trailer.swift -o /tmp/trailer && /tmp/trailer sound/intro-synth.wav
import Foundation

let sr = 44100.0
let length = 5.2                        // 4.5 с анимации + хвост реверберации
let n = Int(sr * length)
var L = [Double](repeating: 0, count: n), R = L        // сухой сигнал
var sendL = L, sendR = L                                // посыл в реверберацию

// Детерминированный шум: одинаковый файл при каждом рендере.
var seed: UInt64 = 0x5EED
func noise() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(Int64(bitPattern: seed) >> 11) / Double(1 << 52) }

func smooth(_ t: Double, _ a: Double, _ b: Double) -> Double { let x = min(1, max(0, (t - a) / (b - a))); return x * x * (3 - 2 * x) }

/// Состояние-переменная фильтра (Chamberlin SVF): lp / bp / hp за один шаг.
struct SVF {
    var low = 0.0, band = 0.0
    mutating func step(_ x: Double, cutoff: Double, q: Double) -> (lp: Double, bp: Double, hp: Double) {
        let f = 2 * sin(.pi * min(cutoff, sr / 6) / sr)
        low += f * band
        let high = x - low - q * band
        band += f * high
        return (low, band, high)
    }
}

func add(_ i: Int, _ l: Double, _ r: Double, send: Double) {
    L[i] += l; R[i] += r; sendL[i] += l * send; sendR[i] += r * send
}

// 1. Гул (0–4.5 с): D1 + A1 + D2, медленная пульсация, провал после удара.
do {
    var ph = [0.0, 0.0, 0.0, 0.0]
    let f = [36.71, 55.0, 73.42, 36.9]
    for i in 0..<n {
        let t = Double(i) / sr
        let env = 0.08 * smooth(t, 0, 1.6) * (1 - 0.5 * smooth(t, 1.75, 1.9)) * (1 - smooth(t, 3.8, 4.7))
        guard env > 0 else { continue }
        var s = 0.0
        for k in 0..<4 { ph[k] += f[k] / sr; s += sin(2 * .pi * ph[k]) * [1, 0.5, 0.35, 0.8][k] }
        s *= env * (0.85 + 0.15 * sin(2 * .pi * 0.7 * t))
        add(i, s * 0.98, s, send: 0.15)
    }
}

// 2. Райзер (0.6–1.66 с): шум через резонансный фильтр 150 Гц → 7 кГц и тон с поднимающейся высотой. Перед ударом — пауза.
do {
    var fl = SVF(), fr = SVF(), ph = 0.0
    for i in Int(0.6 * sr)..<Int(1.67 * sr) {
        let t = Double(i) / sr
        let x = (t - 0.6) / 1.06
        let cutoff = 150 * pow(7000 / 150, x * x)
        let env = 0.2 * pow(x, 2.6) * (1 - smooth(t, 1.64, 1.67))
        let a = fl.step(noise(), cutoff: cutoff, q: 0.25).bp, b = fr.step(noise(), cutoff: cutoff * 1.04, q: 0.25).bp
        ph += (180 * pow(4.5, x)) / sr
        let tone = sin(2 * .pi * ph) * 0.25 * pow(x, 3) * (1 - smooth(t, 1.64, 1.67))
        add(i, a * env + tone * 0.4, b * env + tone * 0.4, send: 0.12)
    }
}

// 3. Удар на вспышке (1.75 с): суб-бас с падающей высотой, «браам» из пилы ре-минор, щелчок шума.
let hit = 1.75
do {
    var ph = 0.0
    for i in Int(hit * sr)..<n {
        let t = Double(i) / sr - hit
        ph += (32 + 110 * exp(-t * 9)) / sr
        let s = sin(2 * .pi * ph) * exp(-t * 1.6) * smooth(t, 0, 0.004) * 0.9
        add(i, s, s, send: 0.1)
    }
    let notes = [36.71, 55.0, 73.42, 87.31, 110.0]      // D1 A1 D2 F2 A2
    var phases = [Double](repeating: 0, count: notes.count * 2)
    var fl = SVF(), fr = SVF()
    for i in Int(hit * sr)..<n {
        let t = Double(i) / sr - hit
        var l = 0.0, r = 0.0
        for (k, f) in notes.enumerated() {
            for d in 0..<2 {
                let j = k * 2 + d
                phases[j] += f * (d == 0 ? 0.997 : 1.003) / sr
                let saw = 2 * (phases[j] - floor(phases[j])) - 1
                if d == 0 { l += saw } else { r += saw }
            }
        }
        let cutoff = 260 + 1900 * exp(-t * 4) + 200 * exp(-t * 0.8)
        let env = smooth(t, 0, 0.012) * exp(-t * 1.15) * 0.42
        let yl = tanh(1.8 * fl.step(l * 0.3, cutoff: cutoff, q: 0.6).lp) * env
        let yr = tanh(1.8 * fr.step(r * 0.3, cutoff: cutoff, q: 0.6).lp) * env
        add(i, yl, yr, send: 0.45)
    }
    var hp = SVF()
    for i in Int(hit * sr)..<Int((hit + 0.25) * sr) {
        let t = Double(i) / sr - hit
        let s = hp.step(noise(), cutoff: 2500, q: 0.7).hp * exp(-t * 45) * 0.35
        add(i, s, s * 0.9, send: 0.8)
    }
}

// 4. Обратный свуш (2.05–2.6 с): шум нарастает и обрывается в момент появления иконки.
do {
    var fl = SVF(), fr = SVF()
    for i in Int(2.05 * sr)..<Int(2.63 * sr) {
        let t = Double(i) / sr
        let x = (t - 2.05) / 0.55
        let env = 0.22 * pow(min(1, x), 3) * (1 - smooth(t, 2.6, 2.63))
        let c = 600 * pow(8, min(1, x))
        add(i, fl.step(noise(), cutoff: c, q: 0.5).bp * env, fr.step(noise(), cutoff: c * 1.1, q: 0.5).bp * env, send: 0.25)
    }
}

// 5. Иконка (2.6 с): мягкий низкий толчок и искра.
do {
    var ph = 0.0
    for i in Int(2.6 * sr)..<Int(3.6 * sr) {
        let t = Double(i) / sr - 2.6
        ph += (58 + 30 * exp(-t * 14)) / sr
        let thump = sin(2 * .pi * ph) * exp(-t * 4) * smooth(t, 0, 0.006) * 0.45
        let spark = (sin(2 * .pi * 1760 * t) + 0.5 * sin(2 * .pi * 2637 * t)) * exp(-t * 6) * 0.03
        add(i, thump + spark, thump + spark * 0.8, send: 0.35)
    }
}

// 6. Подпись (3.3 с): тёплый аккорд D-dur add9 и колокольчики, затухает к переходу в панель.
do {
    let pad = [146.83, 220.0, 293.66, 369.99, 440.0, 659.25]
    let bells = [(587.33, 3.30), (880.0, 3.38), (1174.66, 3.46)]
    for i in Int(3.3 * sr)..<n {
        let t = Double(i) / sr
        let x = t - 3.3
        let env = smooth(x, 0, 0.25) * (1 - smooth(t, 4.0, 5.0)) * 0.05
        var l = 0.0, r = 0.0
        for (k, f) in pad.enumerated() {
            let v = sin(2 * .pi * f * x * 0.998) + 0.3 * sin(4 * .pi * f * x)
            l += v * (k % 2 == 0 ? 1 : 0.7); r += v * (k % 2 == 0 ? 0.7 : 1)
        }
        var b = 0.0
        for (f, at) in bells where t >= at {
            let y = t - at
            b += (sin(2 * .pi * f * y) + 0.25 * sin(2 * .pi * f * 2.76 * y)) * exp(-y * 3.5) * smooth(y, 0, 0.003) * 0.035
        }
        add(i, l * env + b, r * env + b * 0.85, send: 0.5)
    }
}

// Реверберация (Freeverb: 8 гребенчатых + 4 всепропускающих фильтра на канал).
func reverb(_ input: [Double], spread: Int) -> [Double] {
    let combs = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617].map { $0 + spread }
    let alls = [556, 441, 341, 225].map { $0 + spread }
    var out = [Double](repeating: 0, count: input.count)
    for d in combs {
        var buf = [Double](repeating: 0, count: d), idx = 0, store = 0.0
        for i in 0..<input.count {
            let y = buf[idx]
            store = y * 0.7 + store * 0.3                       // затухание высоких
            buf[idx] = input[i] * 0.015 + store * 0.86
            idx = (idx + 1) % d
            out[i] += y
        }
    }
    for d in alls {
        var buf = [Double](repeating: 0, count: d), idx = 0
        for i in 0..<out.count {
            let b = buf[idx]
            buf[idx] = out[i] + b * 0.5
            out[i] = b - out[i]
            idx = (idx + 1) % d
        }
    }
    return out
}
let wetL = reverb(sendL, spread: 0), wetR = reverb(sendR, spread: 23)

// Сведение: мягкий лимитер, нормировка до −1 dBFS, 16 бит.
var mix = [Double](repeating: 0, count: n * 2)
for i in 0..<n {
    let fade = 1 - smooth(Double(i) / sr, 4.6, length)
    mix[2 * i] = tanh((L[i] + wetL[i] * 0.9) * 1.1) * fade
    mix[2 * i + 1] = tanh((R[i] + wetR[i] * 0.9) * 1.1) * fade
}
let peak = mix.map(abs).max() ?? 1
let gain = 0.89 / peak
var pcm = Data()
func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { pcm.append(contentsOf: $0) } }
pcm.append(contentsOf: Array("RIFF".utf8)); le(UInt32(36 + mix.count * 2)); pcm.append(contentsOf: Array("WAVEfmt ".utf8))
le(UInt32(16)); le(UInt16(1)); le(UInt16(2)); le(UInt32(sr)); le(UInt32(sr * 4)); le(UInt16(4)); le(UInt16(16))
pcm.append(contentsOf: Array("data".utf8)); le(UInt32(mix.count * 2))
for v in mix { le(Int16(max(-1, min(1, v * gain)) * 32767)) }
try! pcm.write(to: URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "sound/intro-synth.wav"))
print("ok: \(String(format: "%.1f", length)) с, пик до нормировки \(String(format: "%.2f", peak))")
