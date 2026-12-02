// GLSL 3.30 core shaders for the Linux renderer.
//
// Scene pass (multisampled): out0 = linear radiance (+ alpha), out1 = view-space normal (xyz * 0.5 + 0.5, a = 1 on geometry).
// Then SSAO (+ blur) and a composite pass (outline, AO, tone mapping, sRGB, 2-D overlay).

enum GLShaders {
    static let header = "#version 330 core\n"

    /// Shared lighting (view space; lights follow the camera like the SceneKit rig).
    static let lighting = """
    uniform vec4 uMat;          // roughness, metalness, clear coat, clear-coat roughness
    uniform int uFlat;          // unlit material
    uniform int uUnlit;         // per-draw unlit (overlays, measurement lines)
    uniform vec3 uKeyDir, uFillDir, uRimDir;      // unit vectors toward the lights (view space)
    uniform vec3 uKeyCol, uFillCol, uRimCol;      // radiance (linear)
    uniform vec3 uSky, uGround;                   // hemispheric ambient
    uniform int uFogOn; uniform vec2 uFog; uniform vec3 uFogColor;
    uniform int uShadowOn; uniform sampler2DShadow uShadowMap; uniform mat4 uShadowMat; uniform float uShadowStrength;
    uniform float uShadowTexel;
    uniform int uOrtho;

    const float PI = 3.14159265;

    float ggx(float NdH, float r) { float a = max(r * r, 0.002); float a2 = a * a; float d = NdH * NdH * (a2 - 1.0) + 1.0; return a2 / (PI * d * d); }
    float smithG(float NdV, float NdL, float r) { float k = (r + 1.0) * (r + 1.0) / 8.0; return (NdV / (NdV * (1.0 - k) + k)) * (NdL / (NdL * (1.0 - k) + k)); }
    vec3 schlick(float c, vec3 F0) { return F0 + (1.0 - F0) * pow(1.0 - c, 5.0); }

    vec3 brdf(vec3 albedo, vec3 N, vec3 V, vec3 L, vec3 radiance) {
        float NdL = max(dot(N, L), 0.0);
        if (NdL <= 0.0) return vec3(0.0);
        float rough = uMat.x, metal = uMat.y, cc = uMat.z, ccr = uMat.w;
        vec3 H = normalize(L + V);
        float NdV = max(dot(N, V), 0.02), NdH = max(dot(N, H), 0.0), VdH = max(dot(V, H), 0.0);
        vec3 F0 = mix(vec3(0.04), albedo, metal);
        vec3 F = schlick(VdH, F0);
        vec3 spec = ggx(NdH, rough) * smithG(NdV, NdL, rough) * F / (4.0 * NdV * NdL + 1e-4);
        vec3 kd = (1.0 - F) * (1.0 - metal);
        vec3 c = (kd * albedo / PI + spec) * radiance * NdL;
        if (cc > 0.0) {
            float Fc = 0.04 + 0.96 * pow(1.0 - VdH, 5.0);
            float ccrr = max(ccr, 0.14);
            c += cc * ggx(NdH, ccrr) * smithG(NdV, NdL, ccrr) * Fc / (4.0 * NdV * NdL + 1e-4) * radiance * NdL;
        }
        return c;
    }

    float shadowFactor(vec3 P, vec3 N) {
        if (uShadowOn == 0) return 1.0;
        vec4 s = uShadowMat * vec4(P + N * 0.04, 1.0);
        vec3 c = s.xyz / s.w;
        if (c.x < 0.0 || c.x > 1.0 || c.y < 0.0 || c.y > 1.0 || c.z > 1.0) return 1.0;
        float sum = 0.0;
        for (int dx = -2; dx <= 2; dx++) for (int dy = -2; dy <= 2; dy++)
            sum += texture(uShadowMap, vec3(c.xy + vec2(dx, dy) * uShadowTexel * 1.25, c.z - 0.0015));
        return sum / 25.0;
    }

    vec3 shade(vec3 albedo, vec3 N, vec3 P) {
        if (uFlat == 1 || uUnlit == 1) return albedo;
        vec3 V = uOrtho == 1 ? vec3(0.0, 0.0, 1.0) : normalize(-P);
        if (dot(N, V) < 0.0) N = -N;
        float sh = shadowFactor(P, N);
        vec3 c = brdf(albedo, N, V, uKeyDir, uKeyCol * PI) * mix(1.0, sh, uShadowStrength);
        c += brdf(albedo, N, V, uFillDir, uFillCol * PI);
        c += brdf(albedo, N, V, uRimDir, uRimCol * PI);
        float hemi = N.y * 0.5 + 0.5;
        vec3 amb = mix(uGround, uSky, hemi);
        float metal = uMat.y;
        vec3 F0 = mix(vec3(0.04), albedo, metal);
        vec3 R = reflect(-V, N);
        vec3 env = mix(uGround, uSky * 1.25, smoothstep(-0.2, 0.8, R.y));
        float NdV = max(dot(N, V), 0.0);
        vec3 Fr = F0 + (max(vec3(1.0 - uMat.x), F0) - F0) * pow(1.0 - NdV, 5.0);
        c += albedo * (1.0 - metal) * amb + Fr * env * (1.0 - uMat.x * 0.7) * 0.6 + uMat.z * 0.04 * env;
        return c;
    }

    vec3 fogged(vec3 c, vec3 P, out float fogAmount) {
        fogAmount = 0.0;
        if (uFogOn == 0) return c;
        float d = -P.z;
        fogAmount = clamp((d - uFog.x) / max(uFog.y - uFog.x, 1e-3), 0.0, 1.0) * 0.92;
        return mix(c, uFogColor, fogAmount);
    }
    """

    // MARK: Sphere impostors (atoms, highlight halos)

    static let sphereVertex = header + """
    layout(location = 0) in vec2 aCorner;
    layout(location = 1) in vec3 iCenter;
    layout(location = 2) in float iRadius;
    layout(location = 3) in vec4 iColor;
    layout(location = 4) in vec3 iDisp;
    uniform mat4 uView, uProj;
    uniform float uVib;
    uniform int uOrtho;
    out vec3 vCenter; out float vRadius; out vec4 vColor; out vec3 vPos;
    void main() {
        vec3 c = (uView * vec4(iCenter + uVib * iDisp, 1.0)).xyz;
        float r = iRadius;
        vec3 p;
        if (uOrtho == 1) {
            p = c + vec3(aCorner * r * 1.08, r);
        } else {
            float d = length(c);
            float s = r * d / sqrt(max(d * d - r * r, 1e-6));
            vec3 w = c / max(d, 1e-6);
            vec3 up = abs(w.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
            vec3 u = normalize(cross(w, up)), v = cross(u, w);
            p = c + (u * aCorner.x + v * aCorner.y) * s * 1.08;
            if (d <= r * 1.001) p = c;   // camera inside: collapse
        }
        vCenter = c; vRadius = r; vColor = iColor; vPos = p;
        gl_Position = uProj * vec4(p, 1.0);
    }
    """

    static let sphereFragment = header + lighting + """
    in vec3 vCenter; in float vRadius; in vec4 vColor; in vec3 vPos;
    uniform mat4 uProj;
    uniform float uPixelScale;   // device pixels per unit at distance 1 (perspective) or per unit (ortho)
    uniform int uHalo;           // translucent rim-lit halo (selection / hover)
    uniform int uDepthOnly;
    uniform float uAlpha;        // < 1: translucent (overlay layers, translucent structure), premultiplied
    layout(location = 0) out vec4 oColor;
    layout(location = 1) out vec4 oNormal;
    void main() {
        vec3 o, dir;
        if (uOrtho == 1) { o = vec3(vPos.xy, vCenter.z + 4.0 * vRadius + 1.0); dir = vec3(0.0, 0.0, -1.0); }
        else { o = vec3(0.0); dir = normalize(vPos); }
        vec3 oc = o - vCenter;
        float b = dot(oc, dir);
        float cc = dot(oc, oc) - vRadius * vRadius;
        float h = b * b - cc;
        // distance from the ray to the center, for an analytic anti-aliased silhouette
        float dperp = sqrt(max(dot(oc, oc) - b * b, 0.0));
        float t = -b - sqrt(max(h, 0.0));
        vec3 hit = o + t * dir;
        float ppu = uOrtho == 1 ? uPixelScale : uPixelScale / max(-hit.z, 1e-3);
        float coverage = clamp((vRadius - dperp) * ppu + 0.5, 0.0, 1.0);
        if (coverage <= 0.0) discard;
        vec4 clip = uProj * vec4(hit, 1.0);
        float ndc = clip.z / clip.w;
        if (ndc < -1.0 || ndc > 1.0) discard;
        gl_FragDepth = ndc * 0.5 + 0.5;
        if (uDepthOnly == 1) { oColor = vec4(1.0); oNormal = vec4(0.0); return; }
        vec3 N = normalize(hit - vCenter);
        if (uHalo == 1) {
            vec3 V = uOrtho == 1 ? vec3(0.0, 0.0, 1.0) : normalize(-hit);
            float rim = pow(clamp(1.0 - abs(dot(N, V)), 0.0, 1.0), 2.2);
            float k = clamp(0.12 + 1.5 * rim, 0.0, 1.0);
            oColor = vec4(vColor.rgb * k * vColor.a, vColor.a * k * coverage);
            oNormal = vec4(0.0);
            return;
        }
        float fog;
        vec3 c = fogged(shade(vColor.rgb, N, hit), hit, fog);
        if (uAlpha < 0.999) {
            float a = uAlpha * coverage;
            oColor = vec4(c * a, a * (1.0 - fog));
            oNormal = vec4(0.0);
            return;
        }
        oColor = vec4(c, (1.0 - fog) * coverage);
        oNormal = vec4(N * 0.5 + 0.5, 1.0);
    }
    """

    // MARK: Instanced cylinders / cones (bonds, cell edges, arrows, dashes)

    static let cylinderVertex = header + """
    layout(location = 0) in vec3 aPos;      // template: axis along +y in [0, 1], unit radius
    layout(location = 1) in vec3 aNormal;
    layout(location = 2) in vec3 iStart;
    layout(location = 3) in vec3 iEnd;
    layout(location = 4) in float iRadius;
    layout(location = 5) in vec4 iColor;
    layout(location = 6) in vec3 iDispStart;
    layout(location = 7) in vec3 iDispEnd;
    uniform mat4 uView, uProj;
    uniform float uVib;
    out vec3 vPos; out vec3 vNormal; out vec4 vColor;
    void main() {
        vec3 s = iStart + uVib * iDispStart, e = iEnd + uVib * iDispEnd;
        vec3 axis = e - s;
        float len = length(axis);
        vec3 w = len > 1e-9 ? axis / len : vec3(0.0, 1.0, 0.0);
        vec3 ref = abs(w.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
        vec3 u = normalize(cross(ref, w)), v = cross(w, u);
        vec3 world = s + axis * aPos.y + (u * aPos.x + v * aPos.z) * iRadius;
        vec3 n = normalize(u * aNormal.x + v * aNormal.z + w * aNormal.y);
        vec4 pv = uView * vec4(world, 1.0);
        vPos = pv.xyz;
        vNormal = mat3(uView) * n;
        vColor = iColor;
        gl_Position = uProj * pv;
    }
    """

    // MARK: Meshes (cartoon, isosurfaces)

    static let meshVertex = header + """
    layout(location = 0) in vec3 aPos;
    layout(location = 1) in vec3 aNormal;
    layout(location = 2) in vec4 aColor;
    uniform mat4 uView, uProj;
    uniform float uPointSize;
    out vec3 vPos; out vec3 vNormal; out vec4 vColor;
    void main() {
        vec4 pv = uView * vec4(aPos, 1.0);
        vPos = pv.xyz;
        vNormal = mat3(uView) * aNormal;
        vColor = aColor;
        gl_PointSize = uPointSize;
        gl_Position = uProj * pv;
    }
    """

    /// Shared fragment for cylinders and meshes.
    static let surfaceFragment = header + lighting + """
    in vec3 vPos; in vec3 vNormal; in vec4 vColor;
    uniform int uDepthOnly;
    uniform float uAlpha;        // global opacity multiplier
    uniform int uFresnel;        // transparent isosurfaces: boost opacity at grazing angles
    uniform int uWriteNormal;
    uniform vec2 uClip;          // slab: discard outside [near, far] view depth (0,0 = off)
    layout(location = 0) out vec4 oColor;
    layout(location = 1) out vec4 oNormal;
    void main() {
        if (uClip.y > 0.0 && (-vPos.z < uClip.x || -vPos.z > uClip.y)) discard;
        if (uDepthOnly == 1) { oColor = vec4(1.0); oNormal = vec4(0.0); return; }
        vec3 N = normalize(vNormal);
        if (!gl_FrontFacing && uUnlit == 0) N = -N;
        float fog;
        vec3 c = fogged(shade(vColor.rgb, N, vPos), vPos, fog);
        float a = vColor.a * uAlpha;
        if (uFresnel == 1) {
            vec3 V = uOrtho == 1 ? vec3(0.0, 0.0, 1.0) : normalize(-vPos);
            float f = pow(1.0 - abs(dot(N, V)), 3.0);
            a = clamp(a + (1.0 - a) * f * 0.6, 0.0, 1.0);
        }
        if (a < 0.999) {
            oColor = vec4(c * a, a * (1.0 - fog));   // premultiplied (blend ONE, ONE_MINUS_SRC_ALPHA)
            oNormal = vec4(0.0);
        } else {
            oColor = vec4(c, 1.0 - fog);
            oNormal = uWriteNormal == 1 ? vec4(N * 0.5 + 0.5, 1.0) : vec4(0.0);
        }
    }
    """

    // MARK: Fullscreen passes

    static let fullscreenVertex = header + """
    out vec2 vUV;
    void main() {
        vec2 p = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);
        vUV = p;
        gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
    }
    """

    /// Screen-space ambient occlusion (normal-oriented hemisphere, 16 samples).
    static let ssaoFragment = header + """
    in vec2 vUV;
    uniform sampler2D uDepth, uNormal;
    uniform mat4 uProj, uInvProj;
    uniform vec3 uKernel[16];
    uniform float uRadius, uBias;
    uniform vec2 uNoiseScale;
    out vec4 oAO;
    vec3 viewPos(vec2 uv) {
        float d = texture(uDepth, uv).r;
        vec4 p = uInvProj * vec4(uv * 2.0 - 1.0, d * 2.0 - 1.0, 1.0);
        return p.xyz / p.w;
    }
    float hash(vec2 p) { return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453); }
    void main() {
        vec4 nt = texture(uNormal, vUV);
        if (nt.a < 0.5) { oAO = vec4(1.0); return; }
        vec3 N = normalize(nt.xyz * 2.0 - 1.0);
        vec3 P = viewPos(vUV);
        float ang = hash(floor(vUV * uNoiseScale)) * 6.2831853;
        vec3 rv = vec3(cos(ang), sin(ang), 0.0);
        vec3 T = normalize(rv - N * dot(rv, N));
        if (length(rv - N * dot(rv, N)) < 1e-3) T = normalize(cross(N, vec3(0.0, 1.0, 0.0)));
        vec3 B = cross(N, T);
        mat3 TBN = mat3(T, B, N);
        float occ = 0.0;
        for (int i = 0; i < 16; i++) {
            vec3 s = P + TBN * uKernel[i] * uRadius;
            vec4 off = uProj * vec4(s, 1.0);
            off.xy = off.xy / off.w * 0.5 + 0.5;
            if (off.x < 0.0 || off.x > 1.0 || off.y < 0.0 || off.y > 1.0) continue;
            if (texture(uNormal, off.xy).a < 0.5) continue;
            float sd = viewPos(off.xy).z;
            float range = smoothstep(0.0, 1.0, uRadius / max(abs(P.z - sd), 1e-4));
            occ += (sd >= s.z + uBias ? 1.0 : 0.0) * range;
        }
        oAO = vec4(vec3(1.0 - occ / 16.0), 1.0);
    }
    """

    /// 5x5 depth-aware box blur of the AO term.
    static let blurFragment = header + """
    in vec2 vUV;
    uniform sampler2D uAO, uDepth;
    uniform vec2 uTexel;
    out vec4 oAO;
    void main() {
        float d0 = texture(uDepth, vUV).r;
        float sum = 0.0, w = 0.0;
        for (int x = -2; x <= 2; x++) for (int y = -2; y <= 2; y++) {
            vec2 uv = vUV + vec2(x, y) * uTexel;
            float d = texture(uDepth, uv).r;
            float k = abs(d - d0) < 0.002 ? 1.0 : 0.15;
            sum += texture(uAO, uv).r * k; w += k;
        }
        oAO = vec4(vec3(sum / max(w, 1e-4)), 1.0);
    }
    """

    /// Final composite: AO, outlines, tone mapping, sRGB, then the premultiplied 2-D overlay on top.
    static let compositeFragment = header + """
    in vec2 vUV;
    uniform sampler2D uColor, uNormal, uDepth, uAO, uOverlay;
    uniform int uAOOn, uOutlineOn, uOverlayOn, uTonemap;
    uniform float uAOStrength, uOutlineWidth;
    uniform vec3 uOutlineColor;
    uniform vec2 uTexel;
    uniform float uNear, uFar; uniform int uOrtho;
    uniform int uFlipOverlay;
    out vec4 oColor;
    float linDepth(float d) {
        float z = d * 2.0 - 1.0;
        if (uOrtho == 1) return uNear + (z * 0.5 + 0.5) * (uFar - uNear);
        return 2.0 * uNear * uFar / (uFar + uNear - z * (uFar - uNear));
    }
    vec3 toSRGB(vec3 c) { return mix(c * 12.92, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(0.0031308, c)); }
    void main() {
        vec4 c = texture(uColor, vUV);
        vec3 rgb = c.rgb;
        float alpha = c.a;
        if (uAOOn == 1) {
            float ao = texture(uAO, vUV).r;
            rgb *= mix(1.0, ao, uAOStrength);
        }
        if (uTonemap == 1) {
            const float W = 1.5;
            rgb = rgb * (1.0 + rgb / (W * W)) / (1.0 + rgb);
        }
        // un-premultiply for the sRGB conversion
        vec3 straight = alpha > 1e-5 ? rgb / alpha : rgb;
        straight = toSRGB(clamp(straight, 0.0, 1.0));
        if (uOutlineOn == 1) {
            float d0 = linDepth(texture(uDepth, vUV).r);
            vec4 n0 = texture(uNormal, vUV);
            float edge = 0.0;
            for (int i = 0; i < 8; i++) {
                float a = float(i) * 0.785398;
                vec2 uv = vUV + vec2(cos(a), sin(a)) * uTexel * uOutlineWidth;
                vec4 n1 = texture(uNormal, uv);
                float d1 = linDepth(texture(uDepth, uv).r);
                if (n0.a > 0.5 || n1.a > 0.5) {
                    if ((n0.a > 0.5) != (n1.a > 0.5)) edge = max(edge, 1.0);
                    else {
                        float dd = abs(d1 - d0) / max(min(d0, d1), 1e-3);
                        edge = max(edge, smoothstep(0.035, 0.07, dd));
                        float nd = dot(n0.xyz * 2.0 - 1.0, n1.xyz * 2.0 - 1.0);
                        edge = max(edge, smoothstep(0.55, 0.25, nd) * 0.85);
                    }
                }
            }
            straight = mix(straight, uOutlineColor, edge);
            alpha = max(alpha, edge);
        }
        vec4 outc = vec4(straight * alpha, alpha);
        if (uOverlayOn == 1) {
            vec2 ouv = uFlipOverlay == 1 ? vec2(vUV.x, 1.0 - vUV.y) : vUV;
            vec4 o = texture(uOverlay, ouv);   // premultiplied
            outc = o + outc * (1.0 - o.a);
        }
        oColor = outc;
    }
    """
}
