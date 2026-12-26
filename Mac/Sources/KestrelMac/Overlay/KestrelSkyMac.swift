import AppKit
import MetalKit
import SwiftUI

/// The real photographed kestrel bent by BirdRig/BirdFlight over its sky, rendered with Metal.
struct KestrelSkyMac: View {
    var mood = BirdMood.ready
    var level = 0.0
    var steps = 0
    var paused = false
    /// Where the bird's body center sits in view coordinates (top-left origin).
    var birdCenter = CGPoint(x: 52, y: 31)
    /// Bounding box the bird should fit within, so wings and tail never clip.
    var birdStage = CGSize(width: 92, height: 54)
    /// Darker scrim when body text is shown over the sky.
    var reading = false

    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.accessibilityReduceTransparency) private var reducedTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            MacFlightPalette.skyBase
            SkySurfaceMac(
                mood: mood,
                level: level,
                steps: steps,
                paused: paused,
                still: reducedMotion,
                birdCenter: birdCenter,
                birdStage: birdStage
            )
            // Keep the real Kestrel sky bright behind the bird, deepening gently below for white copy contrast.
            let stops: [Gradient.Stop] = {
                if contrast == .increased {
                    return [
                        .init(color: MacFlightPalette.ink.opacity(0.38), location: 0.0),
                        .init(color: MacFlightPalette.ink.opacity(reading ? 0.56 : 0.48), location: 0.42),
                        .init(color: MacFlightPalette.ink.opacity(0.72), location: 1.0),
                    ]
                }
                if reading {
                    let top: Double = reducedTransparency ? 0.16 : 0.08
                    let mid: Double = reducedTransparency ? 0.34 : 0.24
                    let bottom: Double = reducedTransparency ? 0.52 : 0.46
                    return [
                        .init(color: MacFlightPalette.ink.opacity(top), location: 0.0),
                        .init(color: MacFlightPalette.ink.opacity(mid), location: 0.36),
                        .init(color: MacFlightPalette.ink.opacity(bottom), location: 1.0),
                    ]
                }
                let top: Double = reducedTransparency ? 0.16 : 0.08
                let bottom: Double = reducedTransparency ? 0.32 : 0.16
                return [
                    .init(color: MacFlightPalette.ink.opacity(top), location: 0.0),
                    .init(color: MacFlightPalette.ink.opacity(bottom), location: 1.0),
                ]
            }()
            LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
                .animation(reducedMotion ? nil : .smooth(duration: 0.28), value: reading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SkySurfaceMac: NSViewRepresentable {
    let mood: BirdMood
    let level: Double
    let steps: Int
    let paused: Bool
    let still: Bool
    let birdCenter: CGPoint
    let birdStage: CGSize

    func makeCoordinator() -> SkyArtistMac? {
        SkyArtistMac(device: MTLCreateSystemDefaultDevice())
    }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator?.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0.36, green: 0.48, blue: 0.67, alpha: 1)
        view.framebufferOnly = true
        view.wantsLayer = true
        view.layer?.isOpaque = true
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        let policy = ThermalEnvelope.shared.policy
        view.preferredFramesPerSecond = min(60, mood == .ready ? min(30, policy.metalFPS) : policy.metalFPS)
        view.delegate = context.coordinator
        if let artist = context.coordinator {
            artist.birdCenter = birdCenter
            artist.birdStage = birdStage
            artist.watchThermal(view: view)
            artist.load { [weak view] in view?.needsDisplay = true }
        }
        // Start paused until shown so idle CPU stays at 0%.
        let rests = paused || still || policy.pauseMetal
        view.enableSetNeedsDisplay = rests
        view.isPaused = rests
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        guard let artist = context.coordinator else {
            view.isPaused = true
            return
        }
        let policy = ThermalEnvelope.shared.policy
        let becameVisible = artist.externalPaused && !paused
        let changed = artist.flight.mood != mood
            || artist.still != (still || policy.pauseMetal)
            || artist.birdCenter != birdCenter
            || artist.birdStage != birdStage
            || becameVisible
        artist.flight.mood = mood
        artist.level = level
        artist.still = still || policy.pauseMetal
        artist.externalPaused = paused
        artist.birdCenter = birdCenter
        artist.birdStage = birdStage
        if steps > artist.steps { artist.flight.step() }
        artist.steps = steps

        let targetFPS = min(60, mood == .ready ? min(30, policy.metalFPS) : policy.metalFPS)
        if view.preferredFramesPerSecond != targetFPS {
            view.preferredFramesPerSecond = targetFPS
        }
        let rests = paused || artist.still
        if view.isPaused != rests || view.enableSetNeedsDisplay != rests {
            view.enableSetNeedsDisplay = rests
            view.isPaused = rests
            artist.last = 0
        }
        if rests, !paused, changed {
            view.needsDisplay = true
        }
    }
}

/// Renders sky.jpg, the diving dot trail, and bird.webp bent by BirdRig/BirdFlight.
final class SkyArtistMac: NSObject, MTKViewDelegate {
    let device: MTLDevice
    var flight = BirdFlight()
    var level = 0.0
    var steps = 0
    var still = false
    var externalPaused = false
    var last = 0.0
    var birdCenter = CGPoint(x: 52, y: 31)
    var birdStage = CGSize(width: 92, height: 54)

    private var thermalToken: UUID?
    private let queue: MTLCommandQueue
    private let pictures: MTLRenderPipelineState
    private let dots: MTLRenderPipelineState
    private let indices: MTLBuffer
    private let buffers: [MTLBuffer]
    private let free = DispatchSemaphore(value: 3)
    private var turn = 0
    private var sky: MTLTexture?
    private var bird: MTLTexture?

    /// Sky quad (6 verts), the bird mesh, then the diving dot trail.
    private static let flat = 6
    private static let mostDots = 36 * 9

    deinit {
        if let token = thermalToken { ThermalEnvelope.shared.removeObserver(token) }
    }

    init?(device: MTLDevice?) {
        guard let device,
              let queue = device.makeCommandQueue(),
              let library = Self.loadLibrary(device: device) else {
            return nil
        }
        func pipeline(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState? {
            let plan = MTLRenderPipelineDescriptor()
            plan.vertexFunction = library.makeFunction(name: vertex)
            plan.fragmentFunction = library.makeFunction(name: fragment)
            let color = plan.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: plan)
        }
        let size = (Self.flat + BirdRig.vertexCount + Self.mostDots) * MemoryLayout<SkyVertex>.stride
        let buffers = (0..<3).compactMap { _ in device.makeBuffer(length: size, options: .storageModeShared) }
        guard let pictures = pipeline("skyPicture", "skyPictureColor"),
              let dots = pipeline("skyDot", "skyDotColor"),
              buffers.count == 3,
              let indices = BirdRig.indices.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }) else {
            return nil
        }
        self.device = device
        self.queue = queue
        self.pictures = pictures
        self.dots = dots
        self.indices = indices
        self.buffers = buffers
        super.init()
    }

    private static func loadLibrary(device: MTLDevice) -> MTLLibrary? {
        if let bundled = device.makeDefaultLibrary() {
            return bundled
        }
        if let metallibURL = MacResources.url(forResource: "default", withExtension: "metallib"),
           let lib = try? device.makeLibrary(URL: metallibURL) {
            return lib
        }
        // Fallback when running unbundled (`swift run`): compile iOS/App/KestrelSky.metal directly.
        if let sourceURL = MacResources.url(forResource: "KestrelSky", withExtension: "metal"),
           let source = try? String(contentsOf: sourceURL, encoding: .utf8),
           let lib = try? device.makeLibrary(source: source, options: nil) {
            return lib
        }
        return nil
    }

    func watchThermal(view: MTKView) {
        if let token = thermalToken { ThermalEnvelope.shared.removeObserver(token) }
        thermalToken = ThermalEnvelope.shared.observe { [weak self, weak view] policy in
            Task { @MainActor in
                guard let self, let view else { return }
                let targetFPS = min(60, self.flight.mood == .ready ? min(30, policy.metalFPS) : policy.metalFPS)
                if view.preferredFramesPerSecond != targetFPS {
                    view.preferredFramesPerSecond = targetFPS
                }
                let rests = self.externalPaused || self.still || policy.pauseMetal
                if view.isPaused != rests || view.enableSetNeedsDisplay != rests {
                    view.enableSetNeedsDisplay = rests
                    view.isPaused = rests
                    self.last = 0
                    if rests { view.needsDisplay = true }
                }
            }
        }
    }

    func load(_ ready: @escaping @MainActor () -> Void) {
        let device = device, queue = queue
        Task.detached(priority: .userInitiated) { [weak self] in
            let sky = Self.picture("sky", "jpg", device, queue)
            let bird = Self.picture("bird", "webp", device, queue)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.sky = sky
                self.bird = bird
                ready()
            }
        }
    }

    private static func picture(_ name: String, _ ext: String, _ device: MTLDevice, _ queue: MTLCommandQueue) -> MTLTexture? {
        guard let url = MacResources.url(forResource: name, withExtension: ext),
              let nsImage = NSImage(contentsOf: url),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let page = CGContext(
                  data: nil,
                  width: cgImage.width,
                  height: cgImage.height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        page.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        let plan = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: cgImage.width,
            height: cgImage.height,
            mipmapped: true
        )
        plan.usage = .shaderRead
        guard let data = page.data, let texture = device.makeTexture(descriptor: plan) else { return nil }
        texture.replace(
            region: MTLRegionMake2D(0, 0, cgImage.width, cgImage.height),
            mipmapLevel: 0,
            withBytes: data,
            bytesPerRow: page.bytesPerRow
        )
        if let work = queue.makeCommandBuffer(), let blit = work.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            work.commit()
        }
        return texture
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        if view.isPaused { view.needsDisplay = true }
    }

    func draw(in view: MTKView) {
        let size = view.bounds.size
        guard size.width > 0, size.height > 0, let sky, let bird else { return }
        // Don't burn GPU when hidden.
        if externalPaused && view.window?.isVisible == false { return }

        let time = CACurrentMediaTime()
        let frame = still ? flight.still() : flight.advance(last == 0 ? 1 / 60 : time - last, level: level)
        last = time

        guard free.wait(timeout: .now()) == .success else { return }
        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let work = queue.makeCommandBuffer(),
              let pen = work.makeRenderCommandEncoder(descriptor: pass) else {
            free.signal()
            return
        }
        work.addCompletedHandler { [free] _ in free.signal() }

        turn = (turn + 1) % 3
        let buffer = buffers[turn]
        let all = buffer.contents().assumingMemoryBound(to: SkyVertex.self)
        let wide = Double(size.width), high = Double(size.height)

        // Cover the capsule with the real sky photo.
        let cover = max(wide / Double(sky.width), high / Double(sky.height))
        let sw = Double(sky.width) * cover, sh = Double(sky.height) * cover
        let sx = (wide - sw) / 2, sy = (high - sh) / 2
        for (n, corner) in [(0.0, 0.0), (1, 0), (0, 1), (1, 0), (1, 1), (0, 1)].enumerated() {
            all[n] = SkyVertex(
                place: SIMD2(Float(sx + corner.0 * sw), Float(sy + corner.1 * sh)),
                from: SIMD2(Float(corner.0), Float(corner.1)),
                light: 1
            )
        }

        // Fit the real kestrel into the compact stage so wings, head, and tail stay crisp and unclipped.
        let stageW = Double(max(44, birdStage.width))
        let stageH = Double(max(36, birdStage.height))
        let birdScale = min(stageW / 590.0, stageH / 255.0)

        var placed = frame
        // Keep the bird anchored to the stage with subtle natural breeze drift scaled down for the compact capsule.
        let driftX = (frame.pose.x - frame.pose.x.rounded() + (frame.pose.x - 197.0)) * 0.08
        let driftY = (frame.pose.y - 400.0) * 0.03
        // Body middle sits slightly above vertical center (head 81 above vs tail 136 below), so offset up slightly.
        let visualCenterOffsetY = -20.0
        placed.pose.x = Double(birdCenter.x) / birdScale + driftX
        placed.pose.y = Double(birdCenter.y) / birdScale + visualCenterOffsetY + driftY
        // Slightly tame vertical bob in compact mode so head/tail stay inside the pill.
        placed.bob = frame.bob * 0.55

        BirdRig.write(placed, scale: birdScale, to: all + Self.flat)

        let density = Float(view.window?.backingScaleFactor ?? 2.0)
        let dotted = still ? 0 : trail(placed, scale: birdScale, density: density, to: all + Self.flat + BirdRig.vertexCount)

        var room = SIMD2(Float(wide), Float(high))
        pen.setVertexBuffer(buffer, offset: 0, index: 0)
        pen.setVertexBytes(&room, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)

        pen.setRenderPipelineState(pictures)
        pen.setFragmentTexture(sky, index: 0)
        pen.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)

        if dotted > 0 {
            pen.setRenderPipelineState(dots)
            pen.drawPrimitives(type: .point, vertexStart: Self.flat + BirdRig.vertexCount, vertexCount: dotted)
            pen.setRenderPipelineState(pictures)
        }

        pen.setFragmentTexture(bird, index: 0)
        pen.drawIndexedPrimitives(
            type: .triangle,
            indexCount: BirdRig.indices.count,
            indexType: .uint16,
            indexBuffer: indices,
            indexBufferOffset: 0,
            instanceCount: 1,
            baseVertex: Self.flat,
            baseInstance: 0
        )

        pen.endEncoding()
        work.present(drawable)
        work.commit()
    }

    /// The dots of the logo, streaming behind the bird while diving.
    private func trail(_ frame: BirdFlight.Frame, scale: Double, density: Float, to out: UnsafeMutablePointer<SkyVertex>) -> Int {
        guard flight.trail > 0.02 else { return 0 }
        let angle = frame.pose.angle - 1.31
        let ahead = SIMD2(cos(angle), sin(angle))
        let aside = SIMD2(-ahead.y, ahead.x)
        var count = 0
        for i in 0..<36 {
            let back = 36 + Double(i) * 10 + flight.run.truncatingRemainder(dividingBy: 10)
            for j in -4...4 {
                guard count < Self.mostDots else { return count }
                let place = (SIMD2(frame.pose.x, frame.pose.y) - ahead * back + aside * Double(j) * 9) * scale
                // Fades out before the top of the capsule, which would cut the dots off.
                let edge = min(1, max(0, (place.y - 3) / 12))
                let shown = flight.trail * 0.78 * max(0, 1 - back / 360) * (1 - abs(Double(j)) / 6) * edge
                guard shown > 0.04 else { continue }
                let dotSize = max(1.6, Float(6.2 * (1 - back / 520) * scale)) * density
                out[count] = SkyVertex(place: SIMD2<Float>(place), from: SIMD2(dotSize, 0), light: Float(shown))
                count += 1
            }
        }
        return count
    }
}
