// Раскалённые мембраны вдоль существующих тепловых лент.
// Metal компилируется из строки FireShader.source при запуске; xcrun metal и Xcode не нужны.
// Этот слой прозрачен. Затемнение рабочего стола, тонкие линии, иконка и текст остаются в Intro.swift.
import AppKit
import MetalKit
import SwiftUI

/// 32 байта; точно соответствует FireParams в MSL. size/center/icon — пункты, y направлен вниз.
struct FireParams {
    var size: SIMD2<Float>
    var center: SIMD2<Float>
    var time: Float                 // сюжетное время Intro.story, а не отдельные часы
    var icon: Float
    var scale: Float               // фактические пиксели drawable на пункт
    var gain: Float
}

@MainActor
final class PremiumFireRenderer {
    /// nil означает мягкий откат: исходный ThermalField продолжает рисоваться без огненного слоя.
    static let shared: PremiumFireRenderer? = PremiumFireRenderer()

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let inFlight = DispatchSemaphore(value: 2)
    private var warmed = false

    private init?() {
        guard MemoryLayout<FireParams>.stride == 32,
              let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: FireShader.source, options: nil)
            guard let vertex = library.makeFunction(name: "fireVertex"),
                  let fragment = library.makeFunction(name: "fireFragment") else {
                NSLog("Heat Pulse: функции огненного шейдера не найдены; остаётся исходная сцена.")
                return nil
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = "Heat Pulse incandescent membranes"
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            // Шейдер пишет готовый premultiplied RGBA в прозрачную поверхность.
            // Смешивание с рабочим столом выполняет Core Animation, не этот render pass.
            descriptor.colorAttachments[0].isBlendingEnabled = false
            let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            self.device = device
            self.queue = queue
            self.pipeline = pipeline
        } catch {
            NSLog("Heat Pulse: огненный шейдер недоступен (%@); остаётся исходная сцена.", String(describing: error))
            return nil
        }
    }

    /// Вызывается ДО создания стартовой отметки IntroClock и запуска NSSound.
    /// Это убирает компиляцию pipeline и первый GPU submit с временной шкалы вступления.
    static func prepare() {
        guard let renderer = shared, !renderer.warmed else { return }
        renderer.warmed = true
        let params = FireParams(size: SIMD2(1440, 900), center: SIMD2(720, 415),
                                time: 1.7, icon: 153, scale: 1, gain: 1)
        _ = renderer.image(params, width: 8, height: 5)
    }

    private func encode(_ params: FireParams, into texture: MTLTexture,
                        commandBuffer: MTLCommandBuffer) -> Bool {
        guard params.size.x > 0, params.size.y > 0 else { return false }
        var params = params
        params.scale = Float(texture.width) / params.size.x
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&params, length: MemoryLayout<FireParams>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    func draw(_ params: FireParams, in view: MTKView) {
        // Не накапливать очередь устаревших кадров, если GPU временно занят.
        guard inFlight.wait(timeout: .now()) == .success else { return }
        guard let drawable = view.currentDrawable,
              let commandBuffer = queue.makeCommandBuffer(),
              encode(params, into: drawable.texture, commandBuffer: commandBuffer) else {
            inFlight.signal()
            return
        }
        let semaphore = inFlight
        commandBuffer.addCompletedHandler { _ in semaphore.signal() }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    /// Синхронный снимок того же шейдера для --intro-frames.
    /// ImageRenderer не захватывает содержимое MTKView; здесь ему передаётся обычный CGImage.
    func image(_ params: FireParams, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, width <= 16384, height <= 16384 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                 width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .shared // целевая платформа — Apple Silicon
        guard let texture = device.makeTexture(descriptor: descriptor),
              let commandBuffer = queue.makeCommandBuffer(),
              encode(params, into: texture, commandBuffer: commandBuffer) else { return nil }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else { return nil }

        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        bytes.withUnsafeMutableBytes { memory in
            guard let base = memory.baseAddress else { return }
            texture.getBytes(base, bytesPerRow: bytesPerRow,
                             from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: bytesPerRow, space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                                | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Время поступает только из TimelineView. У MTKView нет самостоятельного цикла отрисовки.
@MainActor
private final class PremiumFireMetalView: MTKView {
    private let fireRenderer: PremiumFireRenderer
    private var params: FireParams?

    init(renderer: PremiumFireRenderer) {
        fireRenderer = renderer
        super.init(frame: .zero, device: renderer.device)
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        isPaused = true
        enableSetNeedsDisplay = true
        autoResizeDrawable = false
        framebufferOnly = true
        wantsLayer = true
        layer?.isOpaque = false
        if let metalLayer = layer as? CAMetalLayer {
            metalLayer.isOpaque = false
            metalLayer.backgroundColor = NSColor.clear.cgColor
            metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(_ params: FireParams) {
        self.params = params
        updateDrawableSize()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        updateDrawableSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDrawableSize()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
        needsDisplay = true
    }

    private func updateDrawableSize() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        let size = CGSize(width: max(1, (bounds.width * scale).rounded()),
                          height: max(1, (bounds.height * scale).rounded()))
        if drawableSize != size {
            drawableSize = size
            needsDisplay = true
        }
        layer?.contentsScale = scale
    }

    override func draw(_ dirtyRect: NSRect) {
        guard window != nil, let params else { return }
        fireRenderer.draw(params, in: self)
    }

    func stop() {
        isPaused = true
        delegate = nil
        params = nil
        releaseDrawables()
    }
}

@MainActor
private struct PremiumFireLayer: NSViewRepresentable {
    let renderer: PremiumFireRenderer
    let params: FireParams

    func makeNSView(context: Context) -> PremiumFireMetalView {
        PremiumFireMetalView(renderer: renderer)
    }

    func updateNSView(_ view: PremiumFireMetalView, context: Context) { view.update(params) }

    static func dismantleNSView(_ view: PremiumFireMetalView, coordinator: ()) { view.stop() }
}

@MainActor
struct PremiumFireField: View {
    let time: Double
    let center: CGPoint
    let size: CGSize
    let icon: CGFloat
    let offscreen: Bool
    var gain: Float = 1

    var body: some View {
        let params = FireParams(size: SIMD2(Float(size.width), Float(size.height)),
                                center: SIMD2(Float(center.x), Float(center.y)),
                                time: Float(time), icon: Float(icon), scale: 1, gain: gain)
        Group {
            if let renderer = PremiumFireRenderer.shared {
                if offscreen {
                    if let image = renderer.image(params, width: max(1, Int(size.width.rounded())),
                                                   height: max(1, Int(size.height.rounded()))) {
                        Image(decorative: image, scale: 1).resizable().interpolation(.high)
                    } else { Color.clear }
                } else {
                    PremiumFireLayer(renderer: renderer, params: params)
                }
            } else { Color.clear }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
