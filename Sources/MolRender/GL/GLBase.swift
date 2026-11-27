import Foundation
import CGL

// Thin helpers over the OpenGL 3.3 core C API (Linux renderer).
// GL constants come in from C as Int32 macros; `GLenum(...)` conversions are centralized here.

@inline(__always) func E(_ v: Int32) -> GLenum { GLenum(bitPattern: v) }
@inline(__always) func E(_ v: UInt32) -> GLenum { v }

public enum GLError: Error, CustomStringConvertible {
    case shader(String), link(String), framebuffer(String), context(String)
    public var description: String {
        switch self {
        case .shader(let s): "shader compile error: \(s)"
        case .link(let s): "program link error: \(s)"
        case .framebuffer(let s): "framebuffer error: \(s)"
        case .context(let s): "OpenGL context error: \(s)"
        }
    }
}

/// A linked GLSL program with cached uniform locations.
final class GLProgram {
    let id: GLuint
    private var locations: [String: GLint] = [:]

    init(vertex: String, fragment: String, name: String) throws {
        func compile(_ type: Int32, _ src: String) throws -> GLuint {
            let sh = glCreateShader(E(type))
            src.withCString { p in
                var ptr: UnsafePointer<GLchar>? = p
                glShaderSource(sh, 1, &ptr, nil)
            }
            glCompileShader(sh)
            var ok: GLint = 0
            glGetShaderiv(sh, E(GL_COMPILE_STATUS), &ok)
            if ok == 0 {
                var len: GLint = 0
                glGetShaderiv(sh, E(GL_INFO_LOG_LENGTH), &len)
                var buf = [GLchar](repeating: 0, count: Int(max(len, 1)))
                glGetShaderInfoLog(sh, len, nil, &buf)
                glDeleteShader(sh)
                throw GLError.shader("\(name) (\(type == GL_VERTEX_SHADER ? "vertex" : "fragment")): " + String(cString: buf))
            }
            return sh
        }
        let vs = try compile(GL_VERTEX_SHADER, vertex)
        let fs = try compile(GL_FRAGMENT_SHADER, fragment)
        let p = glCreateProgram()
        glAttachShader(p, vs); glAttachShader(p, fs)
        glLinkProgram(p)
        glDeleteShader(vs); glDeleteShader(fs)
        var ok: GLint = 0
        glGetProgramiv(p, E(GL_LINK_STATUS), &ok)
        if ok == 0 {
            var len: GLint = 0
            glGetProgramiv(p, E(GL_INFO_LOG_LENGTH), &len)
            var buf = [GLchar](repeating: 0, count: Int(max(len, 1)))
            glGetProgramInfoLog(p, len, nil, &buf)
            glDeleteProgram(p)
            throw GLError.link("\(name): " + String(cString: buf))
        }
        id = p
    }

    deinit { /* programs are released with their context */ }

    func use() { glUseProgram(id) }

    func loc(_ name: String) -> GLint {
        if let l = locations[name] { return l }
        let l = glGetUniformLocation(id, name)
        locations[name] = l
        return l
    }
    func set(_ name: String, _ v: Float) { glUniform1f(loc(name), v) }
    func set(_ name: String, _ v: Int32) { glUniform1i(loc(name), v) }
    func set(_ name: String, _ v: Bool) { glUniform1i(loc(name), v ? 1 : 0) }
    func set(_ name: String, _ v: SIMD2<Float>) { glUniform2f(loc(name), v.x, v.y) }
    func set(_ name: String, _ v: SIMD3<Float>) { glUniform3f(loc(name), v.x, v.y, v.z) }
    func set(_ name: String, _ v: SIMD4<Float>) { glUniform4f(loc(name), v.x, v.y, v.z, v.w) }
    func set(_ name: String, _ m: Mat4) { var a = m.m; glUniformMatrix4fv(loc(name), 1, GLboolean(GL_FALSE), &a) }
    func set(_ name: String, _ m: Mat3) { var a = m.m; glUniformMatrix3fv(loc(name), 1, GLboolean(GL_FALSE), &a) }
}

/// Column-major 4x4 float matrix for uniforms.
struct Mat4: Equatable {
    var m: [Float]
    static let identity = Mat4(m: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])

    subscript(c: Int, r: Int) -> Float {
        get { m[c * 4 + r] }
        set { m[c * 4 + r] = newValue }
    }

    static func * (a: Mat4, b: Mat4) -> Mat4 {
        var r = Mat4(m: [Float](repeating: 0, count: 16))
        for c in 0..<4 { for row in 0..<4 {
            var s: Float = 0
            for k in 0..<4 { s += a[k, row] * b[c, k] }
            r[c, row] = s
        } }
        return r
    }

    func transform(_ v: SIMD4<Double>) -> SIMD4<Double> {
        var out = SIMD4<Double>(0, 0, 0, 0)
        for r in 0..<4 {
            out[r] = Double(self[0, r]) * v.x + Double(self[1, r]) * v.y + Double(self[2, r]) * v.z + Double(self[3, r]) * v.w
        }
        return out
    }

    /// Perspective projection (vertical fov in radians), OpenGL clip conventions.
    static func perspective(fovY: Double, aspect: Double, near: Double, far: Double) -> Mat4 {
        let f = 1 / tan(fovY / 2)
        var r = Mat4(m: [Float](repeating: 0, count: 16))
        r[0, 0] = Float(f / aspect)
        r[1, 1] = Float(f)
        r[2, 2] = Float((far + near) / (near - far))
        r[2, 3] = -1
        r[3, 2] = Float(2 * far * near / (near - far))
        return r
    }

    static func orthographic(halfWidth: Double, halfHeight: Double, near: Double, far: Double) -> Mat4 {
        var r = Mat4.identity
        r[0, 0] = Float(1 / halfWidth)
        r[1, 1] = Float(1 / halfHeight)
        r[2, 2] = Float(-2 / (far - near))
        r[3, 2] = Float(-(far + near) / (far - near))
        return r
    }

    /// Rigid view transform from a camera orientation (columns right/up/back) and eye position.
    static func view(right: SIMD3<Double>, up: SIMD3<Double>, back: SIMD3<Double>, eye: SIMD3<Double>) -> Mat4 {
        var r = Mat4.identity
        r[0, 0] = Float(right.x); r[1, 0] = Float(right.y); r[2, 0] = Float(right.z)
        r[0, 1] = Float(up.x); r[1, 1] = Float(up.y); r[2, 1] = Float(up.z)
        r[0, 2] = Float(back.x); r[1, 2] = Float(back.y); r[2, 2] = Float(back.z)
        r[3, 0] = Float(-(right.x * eye.x + right.y * eye.y + right.z * eye.z))
        r[3, 1] = Float(-(up.x * eye.x + up.y * eye.y + up.z * eye.z))
        r[3, 2] = Float(-(back.x * eye.x + back.y * eye.y + back.z * eye.z))
        return r
    }

    /// The upper-left 3x3 block.
    var mat3: Mat3 { Mat3(m: [m[0], m[1], m[2], m[4], m[5], m[6], m[8], m[9], m[10]]) }

    /// General inverse (Gauss-Jordan in double precision).
    var inverse: Mat4 {
        var a = [[Double]](repeating: [Double](repeating: 0, count: 8), count: 4)
        for r in 0..<4 { for c in 0..<4 { a[r][c] = Double(self[c, r]) }; a[r][4 + r] = 1 }
        for col in 0..<4 {
            var piv = col
            for r in col + 1..<4 where abs(a[r][col]) > abs(a[piv][col]) { piv = r }
            a.swapAt(col, piv)
            let p = a[col][col]
            guard abs(p) > 1e-300 else { return .identity }
            for k in 0..<8 { a[col][k] /= p }
            for r in 0..<4 where r != col {
                let f = a[r][col]
                if f != 0 { for k in 0..<8 { a[r][k] -= f * a[col][k] } }
            }
        }
        var out = Mat4.identity
        for r in 0..<4 { for c in 0..<4 { out[c, r] = Float(a[r][4 + c]) } }
        return out
    }
}

struct Mat3 { var m: [Float] }

/// A vertex array with interleaved float attributes in one buffer (static or dynamic).
final class GLMesh {
    private(set) var vao: GLuint = 0
    private(set) var vbo: GLuint = 0
    private(set) var ebo: GLuint = 0
    private(set) var count: Int32 = 0
    private(set) var indexed = false
    let primitive: GLenum

    /// `layout`: component counts per attribute (location = array index), floats, interleaved.
    init(floats: [Float], layout: [Int], indices: [UInt32]? = nil, primitive: Int32 = GL_TRIANGLES) {
        self.primitive = E(primitive)
        glGenVertexArrays(1, &vao)
        glBindVertexArray(vao)
        glGenBuffers(1, &vbo)
        glBindBuffer(E(GL_ARRAY_BUFFER), vbo)
        floats.withUnsafeBytes { glBufferData(E(GL_ARRAY_BUFFER), $0.count, $0.baseAddress, E(GL_STATIC_DRAW)) }
        let stride = layout.reduce(0, +)
        var offset = 0
        for (i, n) in layout.enumerated() {
            glEnableVertexAttribArray(GLuint(i))
            glVertexAttribPointer(GLuint(i), GLint(n), E(GL_FLOAT), GLboolean(GL_FALSE), GLsizei(stride * 4),
                                  UnsafeRawPointer(bitPattern: offset * 4))
            offset += n
        }
        if let idx = indices {
            glGenBuffers(1, &ebo)
            glBindBuffer(E(GL_ELEMENT_ARRAY_BUFFER), ebo)
            idx.withUnsafeBytes { glBufferData(E(GL_ELEMENT_ARRAY_BUFFER), $0.count, $0.baseAddress, E(GL_STATIC_DRAW)) }
            count = Int32(idx.count)
            indexed = true
        } else {
            count = stride > 0 ? Int32(floats.count / stride) : 0
        }
        glBindVertexArray(0)
    }

    func draw(instances: Int = 0) {
        guard count > 0 else { return }
        glBindVertexArray(vao)
        if instances > 0 {
            if indexed { glDrawElementsInstanced(primitive, count, E(GL_UNSIGNED_INT), nil, GLsizei(instances)) }
            else { glDrawArraysInstanced(primitive, 0, count, GLsizei(instances)) }
        } else {
            if indexed { glDrawElements(primitive, count, E(GL_UNSIGNED_INT), nil) }
            else { glDrawArrays(primitive, 0, count) }
        }
        glBindVertexArray(0)
    }

    /// Attaches an instance buffer: float attributes starting at `firstLocation`, advancing once per instance.
    func attachInstances(_ buffer: GLuint, layout: [Int], firstLocation: Int) {
        glBindVertexArray(vao)
        glBindBuffer(E(GL_ARRAY_BUFFER), buffer)
        let stride = layout.reduce(0, +)
        var offset = 0
        for (k, n) in layout.enumerated() {
            let loc = GLuint(firstLocation + k)
            glEnableVertexAttribArray(loc)
            glVertexAttribPointer(loc, GLint(n), E(GL_FLOAT), GLboolean(GL_FALSE), GLsizei(stride * 4),
                                  UnsafeRawPointer(bitPattern: offset * 4))
            glVertexAttribDivisor(loc, 1)
            offset += n
        }
        glBindVertexArray(0)
    }

    func release() {
        if vbo != 0 { glDeleteBuffers(1, &vbo); vbo = 0 }
        if ebo != 0 { glDeleteBuffers(1, &ebo); ebo = 0 }
        if vao != 0 { glDeleteVertexArrays(1, &vao); vao = 0 }
    }
}

/// A per-instance float buffer bound to a template mesh (spheres, cylinders, cones).
final class GLInstances {
    let template: GLMesh
    let layout: [Int]
    private(set) var buffer: GLuint = 0
    private(set) var count = 0
    var stride: Int { layout.reduce(0, +) }

    init(template: GLMesh, layout: [Int], firstLocation: Int) {
        self.template = template
        self.layout = layout
        glGenBuffers(1, &buffer)
        template.attachInstances(buffer, layout: layout, firstLocation: firstLocation)
    }

    func upload(_ data: [Float]) {
        glBindBuffer(E(GL_ARRAY_BUFFER), buffer)
        data.withUnsafeBytes { glBufferData(E(GL_ARRAY_BUFFER), max($0.count, 4), $0.baseAddress, E(GL_DYNAMIC_DRAW)) }
        count = stride > 0 ? data.count / stride : 0
    }

    func draw() { if count > 0 { template.draw(instances: count) } }

    func release() { if buffer != 0 { glDeleteBuffers(1, &buffer); buffer = 0 }; template.release() }
}

/// Offscreen render target: optional multisampled color + normal + depth, resolved into textures.
final class GLTarget {
    let width: Int32, height: Int32, samples: Int32
    var fbo: GLuint = 0
    var colorTex: GLuint = 0, normalTex: GLuint = 0, depthTex: GLuint = 0
    // Multisampled attachments (when samples > 1)
    var msFBO: GLuint = 0, msColor: GLuint = 0, msNormal: GLuint = 0, msDepth: GLuint = 0

    init(width: Int, height: Int, samples: Int, withNormals: Bool = true) throws {
        self.width = Int32(max(1, width)); self.height = Int32(max(1, height)); self.samples = Int32(samples)
        func tex(_ internalFormat: Int32, _ format: Int32, _ type: Int32, filter: Int32 = GL_LINEAR) -> GLuint {
            var t: GLuint = 0
            glGenTextures(1, &t)
            glBindTexture(E(GL_TEXTURE_2D), t)
            glTexImage2D(E(GL_TEXTURE_2D), 0, internalFormat, self.width, self.height, 0, E(format), E(type), nil)
            glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_MIN_FILTER), filter)
            glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_MAG_FILTER), filter)
            glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_WRAP_S), GL_CLAMP_TO_EDGE)
            glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_WRAP_T), GL_CLAMP_TO_EDGE)
            return t
        }
        colorTex = tex(GL_RGBA16F, GL_RGBA, GL_FLOAT)
        if withNormals { normalTex = tex(GL_RGBA16F, GL_RGBA, GL_FLOAT, filter: GL_NEAREST) }
        depthTex = tex(GL_DEPTH_COMPONENT24, GL_DEPTH_COMPONENT, GL_UNSIGNED_INT, filter: GL_NEAREST)
        glGenFramebuffers(1, &fbo)
        glBindFramebuffer(E(GL_FRAMEBUFFER), fbo)
        glFramebufferTexture2D(E(GL_FRAMEBUFFER), E(GL_COLOR_ATTACHMENT0), E(GL_TEXTURE_2D), colorTex, 0)
        if withNormals { glFramebufferTexture2D(E(GL_FRAMEBUFFER), E(GL_COLOR_ATTACHMENT1), E(GL_TEXTURE_2D), normalTex, 0) }
        glFramebufferTexture2D(E(GL_FRAMEBUFFER), E(GL_DEPTH_ATTACHMENT), E(GL_TEXTURE_2D), depthTex, 0)
        try Self.check("resolve")
        if samples > 1 {
            func rb(_ fmt: Int32) -> GLuint {
                var r: GLuint = 0
                glGenRenderbuffers(1, &r)
                glBindRenderbuffer(E(GL_RENDERBUFFER), r)
                glRenderbufferStorageMultisample(E(GL_RENDERBUFFER), GLsizei(samples), E(fmt), self.width, self.height)
                return r
            }
            msColor = rb(GL_RGBA16F)
            if withNormals { msNormal = rb(GL_RGBA16F) }
            msDepth = rb(GL_DEPTH_COMPONENT24)
            glGenFramebuffers(1, &msFBO)
            glBindFramebuffer(E(GL_FRAMEBUFFER), msFBO)
            glFramebufferRenderbuffer(E(GL_FRAMEBUFFER), E(GL_COLOR_ATTACHMENT0), E(GL_RENDERBUFFER), msColor)
            if withNormals { glFramebufferRenderbuffer(E(GL_FRAMEBUFFER), E(GL_COLOR_ATTACHMENT1), E(GL_RENDERBUFFER), msNormal) }
            glFramebufferRenderbuffer(E(GL_FRAMEBUFFER), E(GL_DEPTH_ATTACHMENT), E(GL_RENDERBUFFER), msDepth)
            try Self.check("multisample")
        }
        glBindFramebuffer(E(GL_FRAMEBUFFER), 0)
    }

    static func check(_ what: String) throws {
        let st = glCheckFramebufferStatus(E(GL_FRAMEBUFFER))
        if st != E(GL_FRAMEBUFFER_COMPLETE) { throw GLError.framebuffer("\(what) framebuffer incomplete (0x\(String(st, radix: 16)))") }
    }

    /// Framebuffer to draw the scene into.
    var drawFBO: GLuint { samples > 1 ? msFBO : fbo }
    var hasNormals: Bool { normalTex != 0 }

    func bindForDrawing() {
        glBindFramebuffer(E(GL_FRAMEBUFFER), drawFBO)
        glViewport(0, 0, width, height)
        if hasNormals {
            var bufs: [GLenum] = [E(GL_COLOR_ATTACHMENT0), E(GL_COLOR_ATTACHMENT1)]
            glDrawBuffers(2, &bufs)
        } else {
            var bufs: [GLenum] = [E(GL_COLOR_ATTACHMENT0)]
            glDrawBuffers(1, &bufs)
        }
    }

    /// Resolve the multisampled attachments into the textures.
    func resolve() {
        guard samples > 1 else { return }
        glBindFramebuffer(E(GL_READ_FRAMEBUFFER), msFBO)
        glBindFramebuffer(E(GL_DRAW_FRAMEBUFFER), fbo)
        glReadBuffer(E(GL_COLOR_ATTACHMENT0))
        var b0: [GLenum] = [E(GL_COLOR_ATTACHMENT0)]
        glDrawBuffers(1, &b0)
        glBlitFramebuffer(0, 0, width, height, 0, 0, width, height, GLbitfield(GL_COLOR_BUFFER_BIT), E(GL_NEAREST))
        if hasNormals {
            glReadBuffer(E(GL_COLOR_ATTACHMENT1))
            var b1: [GLenum] = [E(GL_NONE), E(GL_COLOR_ATTACHMENT1)]
            glDrawBuffers(2, &b1)
            glBlitFramebuffer(0, 0, width, height, 0, 0, width, height, GLbitfield(GL_COLOR_BUFFER_BIT), E(GL_NEAREST))
        }
        glBlitFramebuffer(0, 0, width, height, 0, 0, width, height, GLbitfield(GL_DEPTH_BUFFER_BIT), E(GL_NEAREST))
        glBindFramebuffer(E(GL_FRAMEBUFFER), 0)
    }

    func release() {
        var t = [colorTex, normalTex, depthTex].filter { $0 != 0 }
        if !t.isEmpty { glDeleteTextures(GLsizei(t.count), &t) }
        var r = [msColor, msNormal, msDepth].filter { $0 != 0 }
        if !r.isEmpty { glDeleteRenderbuffers(GLsizei(r.count), &r) }
        var f = [fbo, msFBO].filter { $0 != 0 }
        if !f.isEmpty { glDeleteFramebuffers(GLsizei(f.count), &f) }
        colorTex = 0; normalTex = 0; depthTex = 0; msColor = 0; msNormal = 0; msDepth = 0; fbo = 0; msFBO = 0
    }
}

/// Single-texture framebuffer (AO, blur, shadow map, final output).
final class GLColorTarget {
    let width: Int32, height: Int32
    var fbo: GLuint = 0, tex: GLuint = 0

    /// `depthOnly`: a depth texture (shadow map) instead of a color texture.
    init(width: Int, height: Int, internalFormat: Int32, format: Int32, type: Int32, depthOnly: Bool = false, filter: Int32 = GL_LINEAR) throws {
        self.width = Int32(max(1, width)); self.height = Int32(max(1, height))
        glGenTextures(1, &tex)
        glBindTexture(E(GL_TEXTURE_2D), tex)
        glTexImage2D(E(GL_TEXTURE_2D), 0, internalFormat, self.width, self.height, 0, E(format), E(type), nil)
        glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_MIN_FILTER), filter)
        glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_MAG_FILTER), filter)
        glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_WRAP_S), GL_CLAMP_TO_EDGE)
        glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_WRAP_T), GL_CLAMP_TO_EDGE)
        if depthOnly {
            glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_COMPARE_MODE), GL_COMPARE_REF_TO_TEXTURE)
            glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_COMPARE_FUNC), GL_LEQUAL)
        }
        glGenFramebuffers(1, &fbo)
        glBindFramebuffer(E(GL_FRAMEBUFFER), fbo)
        if depthOnly {
            glFramebufferTexture2D(E(GL_FRAMEBUFFER), E(GL_DEPTH_ATTACHMENT), E(GL_TEXTURE_2D), tex, 0)
            glDrawBuffer(E(GL_NONE)); glReadBuffer(E(GL_NONE))
        } else {
            glFramebufferTexture2D(E(GL_FRAMEBUFFER), E(GL_COLOR_ATTACHMENT0), E(GL_TEXTURE_2D), tex, 0)
        }
        try GLTarget.check("auxiliary")
        glBindFramebuffer(E(GL_FRAMEBUFFER), 0)
    }

    func bind() {
        glBindFramebuffer(E(GL_FRAMEBUFFER), fbo)
        glViewport(0, 0, width, height)
    }

    func release() {
        if tex != 0 { glDeleteTextures(1, &tex); tex = 0 }
        if fbo != 0 { glDeleteFramebuffers(1, &fbo); fbo = 0 }
    }
}

/// Uploads (or replaces) an RGBA8 texture.
func uploadTexture(_ tex: inout GLuint, width: Int, height: Int, bgra: UnsafeRawPointer?) {
    if tex == 0 {
        glGenTextures(1, &tex)
        glBindTexture(E(GL_TEXTURE_2D), tex)
        glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_MIN_FILTER), GL_LINEAR)
        glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_MAG_FILTER), GL_LINEAR)
        glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_WRAP_S), GL_CLAMP_TO_EDGE)
        glTexParameteri(E(GL_TEXTURE_2D), E(GL_TEXTURE_WRAP_T), GL_CLAMP_TO_EDGE)
    }
    glBindTexture(E(GL_TEXTURE_2D), tex)
    glPixelStorei(E(GL_UNPACK_ALIGNMENT), 4)
    glTexImage2D(E(GL_TEXTURE_2D), 0, GL_RGBA8, GLsizei(width), GLsizei(height), 0, E(GL_BGRA), E(GL_UNSIGNED_BYTE), bgra)
}
