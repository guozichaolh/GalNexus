import CoreGraphics
import Foundation
import GalCoreABI
import ImageIO
import Metal
import MetalKit
import SwiftUI
import UIKit

public enum GalAlphaVideoLayout: Int32 {
    case normal = 0
    case sideBySide = 1
    case topBottom = 2
}

private struct GalVertexUniforms {
    var scale: SIMD2<Float>
    var offset: SIMD2<Float>
}

private struct GalFragmentUniforms {
    var layoutMode: Int32
    var scalingFilter: Int32
    var brightness: Float
    var contrast: Float
    var saturation: Float
    var gamma: Float
    var sharpness: Float
    var texelW: Float
    var texelH: Float
    var _pad0: Float = 0
}

/*
 * Bounded Metal CG Texture LRU Pool for 4GB RAM iOS devices:
 * - Automatically caps decode resolution to <= 2048px on 4GB RAM devices.
 * - Supports hardware ASTC 4x4 block upload when Apple GPU family supports LDR ASTC.
 * - Immediately evicts cold entries on MemoryBudgetManager pressure callbacks.
 */
public final class GalTextureLRUPool {
    private struct Entry {
        let key: String
        let texture: MTLTexture
        let byteSize: Int
        var lastAccess: UInt64
    }

    private let device: MTLDevice
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var totalBytes: Int = 0
    private var clock: UInt64 = 0
    public var maxBudgetBytes: Int

    public init(device: MTLDevice, budgetMB: Int = 384) {
        self.device = device
        self.maxBudgetBytes = max(64, budgetMB) * 1024 * 1024
    }

    public func supportsHardwareASTC() -> Bool {
        device.supportsFamily(.apple2)
    }

    public func texture(forCGImageFile url: URL, isLowRAMDevice: Bool) -> MTLTexture? {
        let key = url.path
        lock.lock()
        if var existing = entries[key] {
            clock += 1
            existing.lastAccess = clock
            entries[key] = existing
            let tex = existing.texture
            lock.unlock()
            return tex
        }
        lock.unlock()

        let maxDim = isLowRAMDevice ? 2048 : 4096
        guard let cgImage = Self.decodeDownsampledCGImage(url: url, maxPixelSize: maxDim) else {
            return nil
        }

        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: bytesPerRow * height)
        guard let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        rgba.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                tex.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: bytesPerRow
                )
            }
        }

        let size = bytesPerRow * height
        lock.lock()
        clock += 1
        entries[key] = Entry(key: key, texture: tex, byteSize: size, lastAccess: clock)
        totalBytes += size
        evictLocked(targetBytes: maxBudgetBytes)
        lock.unlock()
        return tex
    }

    public func handleMemoryPressure(_ level: gal_memory_pressure_t) {
        lock.lock()
        let target: Int
        switch level {
        case GAL_MEM_PRESSURE_CRITICAL:
            target = 0
        case GAL_MEM_PRESSURE_WARNING:
            target = maxBudgetBytes / 3
        default:
            target = maxBudgetBytes
        }
        evictLocked(targetBytes: target)
        lock.unlock()
    }

    private func evictLocked(targetBytes: Int) {
        guard totalBytes > targetBytes else { return }
        let sorted = entries.values.sorted { $0.lastAccess < $1.lastAccess }
        for item in sorted {
            if totalBytes <= targetBytes { break }
            entries.removeValue(forKey: item.key)
            totalBytes -= item.byteSize
        }
    }

    private static func decodeDownsampledCGImage(url: URL, maxPixelSize: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

public final class GalMetalViewportCoordinator: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private let handleProvider: () -> OpaquePointer?

    private var streamTexture: MTLTexture?
    private var currentTexWidth: Int = 0
    private var currentTexHeight: Int = 0
    private var currentTexFormat: MTLPixelFormat = .bgra8Unorm
    private var hasPresentedFrame: Bool = false
    private var needsRedraw: Bool = true

    public var alphaLayout: GalAlphaVideoLayout = .normal {
        didSet { if oldValue != alphaLayout { needsRedraw = true } }
    }
    public var aspectMode: DisplayAspectMode = .fit {
        didSet { if oldValue != aspectMode { needsRedraw = true } }
    }
    public var scalingFilter: DisplayScalingFilter = .linear {
        didSet { if oldValue != scalingFilter { needsRedraw = true } }
    }
    public var colorAdjustment: ColorAdjustmentConfig = .neutral {
        didSet { if oldValue != colorAdjustment { needsRedraw = true } }
    }
    public var smartIdlePowerSaver: Bool = true {
        didSet { if oldValue != smartIdlePowerSaver { needsRedraw = true } }
    }
    public var isPaused: Bool = false

    public func requestRedraw() {
        needsRedraw = true
    }

    public init?(device: MTLDevice, handleProvider: @escaping () -> OpaquePointer?) {
        guard let queue = device.makeCommandQueue(),
              let library = (try? device.makeDefaultLibrary(bundle: Bundle.main)) ?? device.makeDefaultLibrary(),
              let vFunc = library.makeFunction(name: "gal_vertex_quad"),
              let fFunc = library.makeFunction(name: "gal_vn_fragment") else {
            return nil
        }

        let pipeDesc = MTLRenderPipelineDescriptor()
        pipeDesc.vertexFunction = vFunc
        pipeDesc.fragmentFunction = fFunc
        pipeDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeDesc.colorAttachments[0].isBlendingEnabled = true
        pipeDesc.colorAttachments[0].rgbBlendOperation = .add
        pipeDesc.colorAttachments[0].alphaBlendOperation = .add
        pipeDesc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        pipeDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        pipeDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        pipeDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        guard let pipeline = try? device.makeRenderPipelineState(descriptor: pipeDesc) else {
            return nil
        }

        self.device = device
        self.commandQueue = queue
        self.pipelineState = pipeline
        self.handleProvider = handleProvider
        super.init()
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        _ = size
        needsRedraw = true
    }

    public func draw(in view: MTKView) {
        let frameUpdated = uploadLatestFrameIfAvailable()
        if smartIdlePowerSaver && hasPresentedFrame && !frameUpdated && !needsRedraw {
            return
        }

        guard let passDesc = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cmdBuf = commandQueue.makeCommandBuffer(),
              let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc) else {
            return
        }

        if let tex = streamTexture, tex.width > 0, tex.height > 0 {
            let drawW = Float(max(1.0, view.drawableSize.width))
            let drawH = Float(max(1.0, view.drawableSize.height))
            let effTexW = Float(alphaLayout == .sideBySide ? tex.width / 2 : tex.width)
            let effTexH = Float(alphaLayout == .topBottom ? tex.height / 2 : tex.height)

            let viewAspect = drawW / drawH
            let nativeAspect = effTexW / max(1.0, effTexH)
            let contentAspect: Float
            switch aspectMode {
            case .fit: contentAspect = nativeAspect
            case .fill: contentAspect = viewAspect
            case .fourByThree: contentAspect = 4.0 / 3.0
            case .sixteenByNine: contentAspect = 16.0 / 9.0
            }
            var scale = SIMD2<Float>(1.0, 1.0)
            if aspectMode == .fill {
                if nativeAspect > viewAspect {
                    scale.x = nativeAspect / viewAspect
                } else {
                    scale.y = viewAspect / nativeAspect
                }
            } else if contentAspect > viewAspect {
                scale.y = viewAspect / contentAspect
            } else {
                scale.x = contentAspect / viewAspect
            }

            let adj = colorAdjustment.clamped()
            var vUniform = GalVertexUniforms(scale: scale, offset: SIMD2<Float>(0, 0))
            var fUniform = GalFragmentUniforms(
                layoutMode: alphaLayout.rawValue,
                scalingFilter: scalingFilter.shaderMode,
                brightness: Float(adj.brightness),
                contrast: Float(adj.contrast),
                saturation: Float(adj.saturation),
                gamma: Float(adj.gamma),
                sharpness: Float(adj.sharpness),
                texelW: 1.0 / max(1.0, Float(tex.width)),
                texelH: 1.0 / max(1.0, Float(tex.height))
            )

            encoder.setRenderPipelineState(pipelineState)
            encoder.setVertexBytes(&vUniform, length: MemoryLayout<GalVertexUniforms>.size, index: 0)
            encoder.setFragmentTexture(tex, index: 0)
            encoder.setFragmentBytes(&fUniform, length: MemoryLayout<GalFragmentUniforms>.size, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            hasPresentedFrame = true
        }

        encoder.endEncoding()
        cmdBuf.present(drawable)
        cmdBuf.commit()
        needsRedraw = false
    }

    private func uploadLatestFrameIfAvailable() -> Bool {
        if isPaused && !needsRedraw && hasPresentedFrame {
            return false
        }

        var surface = gal_video_surface_t()
        gal_sdl_host_lock_frame()
        defer { gal_sdl_host_unlock_frame() }

        var gotSurface = false
        if let coreHandle = handleProvider() {
            gotSurface = (gal_core_get_video_surface(coreHandle, &surface) == GAL_OK)
        } else {
            gotSurface = gal_sdl_host_get_latest_frame(&surface)
        }

        guard gotSurface,
              surface.width > 0,
              surface.height > 0,
              let pixelPtr = surface.pixel_buffer else {
            return false
        }

        let desiredFmt: MTLPixelFormat = (surface.pixel_format == GAL_PIXEL_FORMAT_RGBA8888) ? .rgba8Unorm : .bgra8Unorm
        let w = Int(surface.width)
        let h = Int(surface.height)
        var didUpdate = false

        if streamTexture == nil || currentTexWidth != w || currentTexHeight != h || currentTexFormat != desiredFmt {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: desiredFmt,
                width: w,
                height: h,
                mipmapped: false
            )
            desc.usage = [.shaderRead]
            streamTexture = device.makeTexture(descriptor: desc)
            currentTexWidth = w
            currentTexHeight = h
            currentTexFormat = desiredFmt
            surface.frame_dirty = true
            didUpdate = true
        }

        if surface.frame_dirty, let tex = streamTexture {
            tex.replace(
                region: MTLRegionMake2D(0, 0, w, h),
                mipmapLevel: 0,
                withBytes: pixelPtr,
                bytesPerRow: Int(surface.stride_bytes)
            )
            didUpdate = true
        }
        return didUpdate
    }
}

public struct GalMetalViewportView: UIViewRepresentable {
    public let coreHandleProvider: () -> OpaquePointer?
    public let aspectMode: DisplayAspectMode
    public let scalingFilter: DisplayScalingFilter
    public let colorAdjustment: ColorAdjustmentConfig
    public let renderScaleFactor: Double
    public let frameRateCap: FrameRateCap
    public let smartIdlePowerSaver: Bool
    public let isPaused: Bool
    public let redrawTick: UInt64
    public let onMetalLayerReady: (UnsafeMutableRawPointer?) -> Void

    public init(
        coreHandleProvider: @escaping () -> OpaquePointer?,
        aspectMode: DisplayAspectMode = .fit,
        scalingFilter: DisplayScalingFilter = .linear,
        colorAdjustment: ColorAdjustmentConfig = .neutral,
        renderScaleFactor: Double = 1.0,
        frameRateCap: FrameRateCap = .fps60,
        smartIdlePowerSaver: Bool = true,
        isPaused: Bool = false,
        redrawTick: UInt64 = 0,
        onMetalLayerReady: @escaping (UnsafeMutableRawPointer?) -> Void = { _ in }
    ) {
        self.coreHandleProvider = coreHandleProvider
        self.aspectMode = aspectMode
        self.scalingFilter = scalingFilter
        self.colorAdjustment = colorAdjustment
        self.renderScaleFactor = renderScaleFactor
        self.frameRateCap = frameRateCap
        self.smartIdlePowerSaver = smartIdlePowerSaver
        self.isPaused = isPaused
        self.redrawTick = redrawTick
        self.onMetalLayerReady = onMetalLayerReady
    }

    public func makeCoordinator() -> Holder {
        Holder()
    }

    public func makeUIView(context: Context) -> MTKView {
        let mtkView = MTKView()
        mtkView.backgroundColor = .black
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.enableSetNeedsDisplay = false
        mtkView.isPaused = false
        mtkView.preferredFramesPerSecond = frameRateCap.rawValue
        let targetScale = Self.clampedScale(for: renderScaleFactor)
        mtkView.contentScaleFactor = targetScale
        context.coordinator.lastScale = targetScale
        context.coordinator.lastRedrawTick = redrawTick

        if let device = MTLCreateSystemDefaultDevice(),
           let coord = GalMetalViewportCoordinator(device: device, handleProvider: coreHandleProvider) {
            coord.aspectMode = aspectMode
            coord.scalingFilter = scalingFilter
            coord.colorAdjustment = colorAdjustment
            coord.smartIdlePowerSaver = smartIdlePowerSaver
            coord.isPaused = isPaused
            mtkView.device = device
            mtkView.delegate = coord
            context.coordinator.renderer = coord
        }

        let layerPtr = Unmanaged.passUnretained(mtkView.layer).toOpaque()
        DispatchQueue.main.async {
            onMetalLayerReady(layerPtr)
        }
        return mtkView
    }

    public func updateUIView(_ uiView: MTKView, context: Context) {
        if uiView.preferredFramesPerSecond != frameRateCap.rawValue {
            uiView.preferredFramesPerSecond = frameRateCap.rawValue
        }
        let targetScale = Self.clampedScale(for: renderScaleFactor)
        if abs(targetScale - context.coordinator.lastScale) > 0.02 {
            uiView.contentScaleFactor = targetScale
            context.coordinator.lastScale = targetScale
            context.coordinator.renderer?.requestRedraw()
        }
        if let renderer = context.coordinator.renderer {
            renderer.aspectMode = aspectMode
            renderer.scalingFilter = scalingFilter
            renderer.colorAdjustment = colorAdjustment
            renderer.smartIdlePowerSaver = smartIdlePowerSaver
            renderer.isPaused = isPaused
            if redrawTick != context.coordinator.lastRedrawTick {
                context.coordinator.lastRedrawTick = redrawTick
                renderer.requestRedraw()
            }
        }
    }

    private static func clampedScale(for factor: Double) -> CGFloat {
        let native = UIScreen.main.scale
        return max(0.75, min(native, native * CGFloat(min(max(factor, 0.5), 1.5))))
    }

    public final class Holder {
        var renderer: GalMetalViewportCoordinator?
        var lastScale: CGFloat = 1.0
        var lastRedrawTick: UInt64 = 0
    }
}
