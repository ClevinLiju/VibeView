import Foundation
import simd
import CGL
import CCairo
import CPixbuf
import MolCore

public enum ImageFormat: String, Sendable, CaseIterable {
    case png, tiff, jpeg, heic

    public init?(fileExtension ext: String) {
        switch ext.lowercased() {
        case "png": self = .png
        case "jpg", "jpeg": self = .jpeg
        case "tif", "tiff": self = .tiff
        case "heic", "heif": self = .heic
        default: return nil
        }
    }
    public var supportsAlpha: Bool { self != .jpeg }
}

public struct ImageExportOptions: Sendable {
    public var widthPoints: Double = 800
    public var heightPoints: Double = 600
    public var dpi: Double = 144
    public var transparentBackground = false
    public var format: ImageFormat = .png
    public var compressionQuality: Double = 0.95
    /// Render at N× the output size and downsample (on top of 4× MSAA). 1...4.
    public var supersampling: Int = 2
    public var look: RenderLook? = nil
    public init() {}
    public var pixelSize: CGSize { CGSize(width: (widthPoints * dpi / 72).rounded(), height: (heightPoints * dpi / 72).rounded()) }

    public static func pixels(width: Int, height: Int, dpi: Double = 300) -> ImageExportOptions {
        var o = ImageExportOptions(); o.dpi = dpi
        o.widthPoints = Double(width) * 72 / dpi; o.heightPoints = Double(height) * 72 / dpi
        return o
    }
    public static var uhd4K: ImageExportOptions { var o = pixels(width: 3840, height: 2160); o.transparentBackground = true; return o }
    public static var publication: ImageExportOptions { var o = pixels(width: 4200, height: 3000, dpi: 600); o.look = .whitePaper; return o }
}

public enum RenderExportError: Error, LocalizedError {
    case renderFailed(String), encodeFailed(String), unsupported(String)
    public var errorDescription: String? {
        switch self {
        case .renderFailed(let s): "rendering failed: \(s)"
        case .encodeFailed(let s): "could not write the image: \(s)"
        case .unsupported(let s): s
        }
    }
}

/// Straight-alpha RGBA8 image, rows top to bottom.
public struct RGBAImage: Sendable {
    public var width: Int, height: Int
    public var pixels: [UInt8]
    public var dpi: Double = 72
    public func pixel(_ x: Int, _ y: Int) -> SIMD4<UInt8> {
        let o = (y * width + x) * 4
        return SIMD4(pixels[o], pixels[o + 1], pixels[o + 2], pixels[o + 3])
    }

    /// Encode to PNG / JPEG / TIFF with GdkPixbuf (HEIC is not available on Linux).
    public func write(to url: URL, format: ImageFormat, quality: Double = 0.95) throws {
        if format == .heic { throw RenderExportError.unsupported("HEIC export is not available on Linux; use .png, .jpg or .tiff") }
        var data = pixels
        let hasAlpha = format != .jpeg
        if !hasAlpha {
            // drop alpha (composite over white for any transparency)
            var rgb = [UInt8](repeating: 0, count: width * height * 3)
            for i in 0..<(width * height) {
                let a = Double(data[i * 4 + 3]) / 255
                for c in 0..<3 { rgb[i * 3 + c] = UInt8((Double(data[i * 4 + c]) * a + 255 * (1 - a)).rounded()) }
            }
            data = rgb
        }
        let channels = hasAlpha ? 4 : 3
        let ok: Bool = data.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            guard let pb = gdk_pixbuf_new_from_data(base, GDK_COLORSPACE_RGB, hasAlpha ? 1 : 0, 8, Int32(width), Int32(height),
                                                    Int32(width * channels), nil, nil) else { return false }
            defer { g_object_unref(UnsafeMutableRawPointer(pb)) }
            var err: UnsafeMutablePointer<CChar>? = nil
            let dpiStr = String(Int(dpi.rounded()))
            let r: Int32
            switch format {
            case .png: r = vibeview_pixbuf_save(pb, url.path, "png", "x-dpi", dpiStr, "y-dpi", dpiStr, &err)
            case .jpeg: r = vibeview_pixbuf_save(pb, url.path, "jpeg", "quality", String(Int(max(1, min(100, quality * 100)))), "x-dpi", dpiStr, &err)
            case .tiff: r = vibeview_pixbuf_save(pb, url.path, "tiff", "x-dpi", dpiStr, "y-dpi", dpiStr, &err)
            case .heic: r = 0
            }
            if r == 0 {
                let msg = err.map { String(cString: $0) } ?? "unknown error"
                if let e = err { g_free(e) }
                lastEncodeError = msg
                return false
            }
            return true
        }
        if !ok { throw RenderExportError.encodeFailed(lastEncodeError ?? url.lastPathComponent) }
    }
}
nonisolated(unsafe) private var lastEncodeError: String?

/// Headless EGL context (pbuffer or surfaceless) for offscreen rendering without a window.
final class OffscreenGLContext {
    let display: EGLDisplay
    let context: EGLContext
    let surface: EGLSurface?

    init() throws {
        typealias GetPlatformDisplay = @convention(c) (EGLenum, UnsafeMutableRawPointer?, UnsafePointer<EGLint>?) -> EGLDisplay?
        var dpy: EGLDisplay? = nil
        var major: EGLint = 0, minor: EGLint = 0
        func tryInit(_ d: EGLDisplay?) -> Bool {
            guard let d else { return false }
            return eglInitialize(d, &major, &minor) == EGL_TRUE
        }
        // 1. the default display (works under X11/Wayland sessions)
        let def = eglGetDisplay(nil)
        if tryInit(def) { dpy = def }
        // 2. surfaceless platform (Mesa) for headless machines
        if dpy == nil, let p = eglGetProcAddress("eglGetPlatformDisplayEXT") {
            let f = unsafeBitCast(p, to: GetPlatformDisplay.self)
            let d = f(EGLenum(EGL_PLATFORM_SURFACELESS_MESA), nil, nil)
            if tryInit(d) { dpy = d }
        }
        guard let display = dpy else { throw GLError.context("no EGL display (is a GPU driver installed?)") }
        self.display = display
        guard eglBindAPI(EGLenum(EGL_OPENGL_API)) == EGL_TRUE else { throw GLError.context("eglBindAPI(OpenGL) failed") }
        var attrs: [EGLint] = [EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT,
                               EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_DEPTH_SIZE, 24, EGL_NONE]
        var config: EGLConfig? = nil
        var n: EGLint = 0
        if eglChooseConfig(display, &attrs, &config, 1, &n) != EGL_TRUE || n == 0 {
            var a2: [EGLint] = [EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT, EGL_NONE]
            _ = eglChooseConfig(display, &a2, &config, 1, &n)
        }
        var ctxAttrs: [EGLint] = [EGL_CONTEXT_MAJOR_VERSION, 3, EGL_CONTEXT_MINOR_VERSION, 3,
                                  EGL_CONTEXT_OPENGL_PROFILE_MASK, EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT, EGL_NONE]
        guard let ctx = eglCreateContext(display, config, nil, &ctxAttrs) else {
            throw GLError.context("eglCreateContext failed (0x\(String(eglGetError(), radix: 16)))")
        }
        context = ctx
        var pbAttrs: [EGLint] = [EGL_WIDTH, 16, EGL_HEIGHT, 16, EGL_NONE]
        let surf = n > 0 ? eglCreatePbufferSurface(display, config, &pbAttrs) : nil
        surface = surf
        guard eglMakeCurrent(display, surface, surface, context) == EGL_TRUE else {
            throw GLError.context("eglMakeCurrent failed (0x\(String(eglGetError(), radix: 16)))")
        }
    }

    func makeCurrent() -> Bool { eglMakeCurrent(display, surface, surface, context) == EGL_TRUE }

    deinit {
        eglMakeCurrent(display, nil, nil, nil)
        if let s = surface { eglDestroySurface(display, s) }
        eglDestroyContext(display, context)
    }
}

@MainActor private var sharedOffscreen: (ctx: OffscreenGLContext, res: GLResources)?

extension MoleculeRenderer {
    /// GL resources for an export: the live view's context when the app provides it, else a shared EGL context.
    private func exportResources() throws -> GLResources {
        if let mk = makeContextCurrent, mk() {
            if live == nil { live = try GLResources() }
            return live!
        }
        if let s = sharedOffscreen, s.ctx.makeCurrent() { return s.res }
        let ctx = try OffscreenGLContext()
        let res = try GLResources()
        sharedOffscreen = (ctx, res)
        return res
    }

    /// Render the current scene offscreen at `opts.pixelSize` (straight-alpha RGBA, top row first).
    ///
    /// Framing matches the live view: a narrower export widens the field of view so nothing visible is cropped.
    public func renderImage(_ opts: ImageExportOptions) throws -> RGBAImage {
        let size = opts.pixelSize
        let W = Int(size.width), H = Int(size.height)
        guard W >= 1, H >= 1, W <= 16384, H <= 16384 else { throw RenderExportError.unsupported("invalid image size \(W)×\(H)") }
        let saved = options
        if let look = opts.look { var o = options; o.apply(look); options = o }
        defer { if opts.look != nil { options = saved } }

        let res = try exportResources()
        // Internal resolution: supersampled, at most 8192 px per side.
        var ss = max(1, min(4, opts.supersampling))
        while ss > 1 && (W * ss > 8192 || H * ss > 8192) { ss -= 1 }
        let iw = W * ss, ih = H * ss
        let samples = iw * ih <= 36_000_000 ? 4 : 1
        var maxSamples: GLint = 4
        glGetIntegerv(E(GL_MAX_SAMPLES), &maxSamples)
        // FOV: keep everything visible in the live view (vertical-fit framing like the macOS exporter).
        let viewAspect = viewAspect
        let exportAspect = Double(W) / Double(H)
        let fovScale = exportAspect < viewAspect ? viewAspect / exportAspect : 1
        let pxPerPoint = opts.dpi / 72
        exportPixelScale = pxPerPoint * Double(ss)
        defer { exportPixelScale = nil }
        refreshDirtyOverlays()
        let out = try GLColorTarget(width: iw, height: ih, internalFormat: GL_RGBA8, format: GL_RGBA, type: GL_UNSIGNED_BYTE)
        defer { out.release() }
        let overlay = OverlayPainter.paint(renderer: self, width: iw, height: ih, scale: pxPerPoint * Double(ss),
                                           export: .init(fovScale: fovScale, scale: pxPerPoint * Double(ss)))
        try res.render(renderer: self, output: out.fbo, width: iw, height: ih, samples: min(samples, Int(maxSamples)),
                       fovScale: fovScale, overlay: overlay, transparent: opts.transparentBackground, options: options)
        // Downsample with a box filter on the CPU (exact average of ss×ss blocks).
        var raw = [UInt8](repeating: 0, count: iw * ih * 4)
        glBindFramebuffer(E(GL_READ_FRAMEBUFFER), out.fbo)
        glPixelStorei(E(GL_PACK_ALIGNMENT), 1)
        glReadPixels(0, 0, GLsizei(iw), GLsizei(ih), E(GL_RGBA), E(GL_UNSIGNED_BYTE), &raw)
        glBindFramebuffer(E(GL_FRAMEBUFFER), 0)
        var px = [UInt8](repeating: 0, count: W * H * 4)
        let n = Double(ss * ss)
        for y in 0..<H {
            for x in 0..<W {
                var acc = SIMD4<Double>(0, 0, 0, 0)
                for sy in 0..<ss {
                    let row = (ih - 1 - (y * ss + sy)) * iw   // flip: GL rows are bottom-up
                    for sx in 0..<ss {
                        let o = (row + x * ss + sx) * 4
                        acc += SIMD4(Double(raw[o]), Double(raw[o + 1]), Double(raw[o + 2]), Double(raw[o + 3]))
                    }
                }
                acc /= n
                let a = acc.w
                let o = (y * W + x) * 4
                // premultiplied -> straight
                if a > 0.5 {
                    px[o] = UInt8(min(255, acc.x * 255 / a)); px[o + 1] = UInt8(min(255, acc.y * 255 / a)); px[o + 2] = UInt8(min(255, acc.z * 255 / a))
                }
                px[o + 3] = UInt8(min(255, a.rounded()))
            }
        }
        var img = RGBAImage(width: W, height: H, pixels: px)
        img.dpi = opts.dpi
        if makeContextCurrent != nil { requestDisplay() }
        return img
    }

    /// Render and write an image file (format from `opts.format`).
    public func exportImage(to url: URL, options opts: ImageExportOptions) throws {
        var o = opts
        if let f = ImageFormat(fileExtension: url.pathExtension) { o.format = f }
        if !o.format.supportsAlpha { o.transparentBackground = false }
        let img = try renderImage(o)
        try img.write(to: url, format: o.format, quality: o.compressionQuality)
    }
}

// MARK: - Animation export (ffmpeg)

public enum AnimationFormat: String, Sendable, CaseIterable { case gif, mov, mp4 }

public enum AnimationExporter {
    public enum SpinAxis: String, Sendable { case x, y }

    /// Locates ffmpeg (PATH, /usr/bin, /usr/local/bin, snap).
    public static func ffmpegURL() -> URL? {
        let env = ProcessInfo.processInfo.environment
        var dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += ["/usr/bin", "/usr/local/bin", "/snap/bin"]
        for d in dirs where FileManager.default.isExecutableFile(atPath: "\(d)/ffmpeg") { return URL(fileURLWithPath: "\(d)/ffmpeg") }
        return nil
    }

    /// H.264-capable encoders of this ffmpeg build (cached per executable).
    nonisolated(unsafe) private static var encoderCache: [String: Set<String>] = [:]
    static func h264Encoders(_ ff: URL) -> Set<String> {
        if let c = encoderCache[ff.path] { return c }
        let p = Process()
        p.executableURL = ff
        p.arguments = ["-hide_banner", "-encoders"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        var found = Set<String>()
        if (try? p.run()) != nil {
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            for name in ["libx264", "libopenh264", "mpeg4"] where text.contains(" \(name) ") { found.insert(name) }
        }
        encoderCache[ff.path] = found
        return found
    }

    /// Renders `frameCount` frames (the callback poses frame k) and encodes them with ffmpeg.
    @MainActor public static func export(renderer: MoleculeRenderer, url: URL, format: AnimationFormat, frameCount: Int, fps: Double,
                                         options: ImageExportOptions? = nil, loopCount: Int = 0, quality: Double? = nil,
                                         pose: (Int) -> Void) throws {
        guard frameCount > 0 else { throw RenderExportError.unsupported("no frames to export") }
        guard let ff = ffmpegURL() else {
            throw RenderExportError.unsupported("ffmpeg is required for GIF/MP4 export on Linux (sudo apt install ffmpeg)")
        }
        let vs = renderer.viewSize
        var opts = options ?? ImageExportOptions.pixels(width: Int(max(vs.width, 320)), height: Int(max(vs.height, 240)), dpi: 72)
        var w = Int(opts.pixelSize.width), h = Int(opts.pixelSize.height)
        if format != .gif { w -= w % 2; h -= h % 2 }   // yuv420p needs even sizes
        let ss = opts.supersampling, look = opts.look, transparent = opts.transparentBackground && format == .gif
        opts = ImageExportOptions.pixels(width: w, height: h, dpi: 72)
        opts.supersampling = ss; opts.look = look; opts.transparentBackground = transparent
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-anim-\(UUID().uuidString).rgba")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fh = try FileHandle(forWritingTo: tmp)
        for k in 0..<frameCount {
            pose(k)
            let img = try renderer.renderImage(opts)
            fh.write(Data(img.pixels))
        }
        try fh.close()
        var args = ["-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "\(w)x\(h)", "-r", String(format: "%.3f", fps),
                    "-i", tmp.path]
        switch format {
        case .gif:
            args += ["-filter_complex", "[0:v]split[a][b];[a]palettegen=reserve_transparent=1[p];[b][p]paletteuse=dither=sierra2_4a",
                     "-loop", String(loopCount)]
        case .mp4, .mov:
            let q = max(0, min(1, quality ?? 0.8))
            let encoders = h264Encoders(ff)
            if encoders.contains("libx264") {
                // quality 0...1 -> CRF 35...14
                args += ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", String(Int((35 - 21 * q).rounded()))]
            } else if encoders.contains("libopenh264") {
                // Ubuntu's stock ffmpeg ships OpenH264 instead of x264: bitrate from pixels/s and quality.
                let bps = Int(Double(w * h) * fps * (0.08 + 0.25 * q))
                args += ["-c:v", "libopenh264", "-pix_fmt", "yuv420p", "-b:v", String(max(200_000, bps))]
            } else {
                args += ["-c:v", "mpeg4", "-pix_fmt", "yuv420p", "-q:v", String(Int((12 - 10 * q).rounded()))]
            }
            if format == .mp4 { args += ["-movflags", "+faststart"] }
        }
        args.append(url.path)
        let p = Process()
        p.executableURL = ff
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw RenderExportError.encodeFailed("ffmpeg: \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    @MainActor public static func exportSpin(renderer: MoleculeRenderer, url: URL, format: AnimationFormat, frameCount: Int, fps: Double,
                                             turns: Int = 1, axis: SpinAxis = .y, options: ImageExportOptions? = nil,
                                             loopCount: Int = 0, quality: Double? = nil) throws {
        let start = renderer.camera.state
        defer { renderer.camera.state = start }
        let total = Double(max(1, turns)) * 2 * .pi
        try export(renderer: renderer, url: url, format: format, frameCount: frameCount, fps: fps, options: options,
                   loopCount: loopCount, quality: quality) { k in
            renderer.camera.state = start
            let step = total * Double(k) / Double(frameCount) / renderer.camera.orbitSensitivity
            switch axis {
            case .y: renderer.camera.orbit(dx: step, dy: 0)
            case .x: renderer.camera.orbit(dx: 0, dy: step)
            }
        }
    }

    @MainActor public static func exportVibration(renderer: MoleculeRenderer, mode: NormalMode, url: URL, format: AnimationFormat,
                                                  framesPerCycle: Int = 24, cycles: Int = 1, amplitude: Double? = nil, fps: Double = 24,
                                                  options: ImageExportOptions? = nil, loopCount: Int = 0, quality: Double? = nil) throws {
        let wasPlaying = renderer.vibration.isPlaying ? renderer.vibration.mode : nil
        let savedAmp = renderer.vibration.amplitude
        if let a = amplitude { renderer.vibration.amplitude = a }
        renderer.vibration.play(mode)
        defer {
            renderer.vibration.amplitude = savedAmp
            if let m = wasPlaying { renderer.vibration.play(m) } else { renderer.vibration.stop() }
        }
        let n = max(2, framesPerCycle) * max(1, cycles)
        let c = renderer.vibration.cyclesPerSecond
        try export(renderer: renderer, url: url, format: format, frameCount: n, fps: fps, options: options,
                   loopCount: loopCount, quality: quality) { k in
            renderer.vibration.tick(time: Double(k) / Double(max(2, framesPerCycle)) / c)
        }
    }

    @MainActor public static func exportTrajectory(renderer: MoleculeRenderer, frames: [Molecule], url: URL, format: AnimationFormat,
                                                   fps: Double = 10, passes: Int = 1, options: ImageExportOptions? = nil,
                                                   loopCount: Int = 0, quality: Double? = nil) throws {
        guard !frames.isEmpty else { throw RenderExportError.unsupported("no frames") }
        let original = renderer.molecule
        defer { renderer.setMolecule(original, fitCamera: false) }
        let n = frames.count * max(1, passes)
        try export(renderer: renderer, url: url, format: format, frameCount: n, fps: fps, options: options,
                   loopCount: loopCount, quality: quality) { k in
            let f = frames[k % frames.count]
            if f.atoms.count == renderer.molecule.atoms.count && f.bonds == renderer.molecule.bonds { renderer.updatePositions(f.positions) }
            else { renderer.setMolecule(f, fitCamera: false) }
        }
    }
}
