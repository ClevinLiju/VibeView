// A small software renderer: exact spheres and cylinders and the ribbon's triangles into a depth buffer with several
// samples per pixel, then light, ambient occlusion and averaging. The light is VibeView's own (renderer viewport.js:
// key, fill and ambient light, the studio environment, a glossy coat, Khronos' neutral tone mapping), looked up by the
// direction of the surface.
#include "scene.h"
#include <algorithm>
#include <memory>

namespace vv {
namespace {

float toLinear(float c) { return c <= 0.04045f ? c / 12.92f : std::pow((c + 0.055f) / 1.055f, 2.4f); }
float toScreen(float c) { return c <= 0.0031308f ? c * 12.92f : 1.055f * std::pow(c, 1 / 2.4f) - 0.055f; }

constexpr int kLight = 256;                          // the light table's side
constexpr int kScreen = 4096;

struct Tables {
    float linear[256];
    uint8_t screen[kScreen + 1];
    struct Light { float diffuse, shine, rim; } light[kLight * kLight];

    Tables() {
        for (int i = 0; i < 256; i++) linear[i] = toLinear(float(i) / 255);
        for (int i = 0; i <= kScreen; i++) screen[i] = uint8_t(std::clamp(toScreen(float(i) / kScreen) * 255 + 0.5f, 0.f, 255.f));
        // Directions of the key and fill lights: the +z axis turned by the angles of macOS' LightingRig.
        const Vec key = unit({-0.523f, 0.371f, 0.768f}), fill = unit({0.644f, -0.189f, 0.741f});
        const auto studio = [](Vec d) {              // brightness of the environment in a direction (studioEnvironment)
            const float v = 0.5f - std::asin(std::clamp(d.y, -1.f, 1.f)) / 3.14159265f;
            const float base = v < 0.5f ? 0.62f + 0.3f * (0.5f - v) : 0.30f - 0.12f * (v - 0.5f);
            const float top = std::exp(-(v * v) * (v * v) / (0.16f * 0.16f * 0.16f * 0.16f)) * 1.4f;
            return toLinear(std::min(1.f, base + top));
        };
        // The key softbox as the coat mirrors it, a little up and to the left.
        const Vec box = unit({-0.42f, 0.55f, 0.72f});
        for (int j = 0; j < kLight; j++)
            for (int i = 0; i < kLight; i++) {
                float x = (float(i) + 0.5f) / kLight * 2 - 1, y = (float(j) + 0.5f) / kLight * 2 - 1;
                const float l = x * x + y * y;
                if (l > 0.9999f) { const float s = std::sqrt(0.9999f / l); x *= s; y *= s; }
                const Vec n{x, y, std::sqrt(std::max(0.f, 1 - x * x - y * y))};
                const float nk = std::max(0.f, dot(n, key)), nf = std::max(0.f, dot(n, fill));
                // Light from all around, brighter from above (the irradiance of the studio, roughly).
                const float around = 0.33f + 0.21f * n.y;
                Light& t = light[j * kLight + i];
                t.diffuse = 0.82f * nk + 0.18f * nf + 0.48f + 0.9f * around;
                const auto shine = [&](Vec to, float power, float alpha) {
                    const Vec h = unit(to + Vec{0, 0, 1});
                    const float nh = std::max(0.f, dot(n, h)), a2 = alpha * alpha, d = nh * nh * (a2 - 1) + 1;
                    return power * 0.04f * a2 / (4 * d * d);
                };
                const Vec mirror = n * (2 * n.z) - Vec{0, 0, 1};
                const float g = 1 - n.z, edge = g * g * g * g * g, fresnel = 0.04f + 0.5f * edge;
                const float away = std::max(0.f, 1 - dot(mirror, box)) / 0.045f, soft = away > 4 ? 0.f : std::exp(-away * away);
                t.rim = std::min(1.f, 1.25f * (1 - n.z)) * (0.6f + 0.4f * (1 - n.z));
                t.shine = shine(key, 2.6f, 0.13f) + shine(fill, 0.56f, 0.13f) + fresnel * (0.75f * studio(mirror) + 1.1f * soft);
            }
    }
};
const Tables& tables() { static const Tables t; return t; }

struct Buffer {
    int w = 0, h = 0;
    std::unique_ptr<float[]> depth;
    std::unique_ptr<uint32_t[]> colour;
    std::unique_ptr<int16_t[]> normal;               // x and y; z points to the viewer

    bool make(int width, int height) {
        w = width; h = height;
        const size_t n = size_t(w) * size_t(h);
        depth.reset(new float[n]); colour.reset(new uint32_t[n]); normal.reset(new int16_t[2 * n]);
        std::fill(depth.get(), depth.get() + n, -1e30f);
        return true;
    }
    void put(size_t i, float z, float nx, float ny, uint32_t c) {
        depth[i] = z; colour[i] = c;
        normal[2 * i] = int16_t(nx * 32000); normal[2 * i + 1] = int16_t(ny * 32000);
    }
};

// x to the right, y downwards, z towards the viewer, all in samples.

void sphere(Buffer& b, Vec c, float r, uint32_t colour) {
    const int y0 = std::max(0, int(std::ceil(c.y - r - 0.5f))), y1 = std::min(b.h - 1, int(std::floor(c.y + r - 0.5f)));
    const float r2 = r * r, inv = 1 / r;
    for (int y = y0; y <= y1; y++) {
        const float dy = float(y) + 0.5f - c.y, rest = r2 - dy * dy;
        if (rest <= 0) continue;
        const float half = std::sqrt(rest);
        const int x0 = std::max(0, int(std::ceil(c.x - half - 0.5f))), x1 = std::min(b.w - 1, int(std::floor(c.x + half - 0.5f)));
        size_t i = size_t(y) * size_t(b.w) + size_t(x0);
        for (int x = x0; x <= x1; x++, i++) {
            if (c.z + half <= b.depth[i]) continue;
            const float dx = float(x) + 0.5f - c.x, dz = std::sqrt(std::max(0.f, rest - dx * dx)), z = c.z + dz;
            if (z > b.depth[i]) b.put(i, z, dx * inv, -dy * inv, colour);
        }
    }
}

void cylinder(Buffer& b, Vec p, Vec q, float r, uint32_t colour) {
    const Vec d = q - p;
    const float l = length(d);
    if (!(l > 1e-3f)) return;
    const Vec u = d * (1 / l);
    const float a = 1 - u.z * u.z;                   // 0: seen along its axis, hidden behind its ball
    if (a < 1e-4f) return;
    const float across = std::sqrt(a), ex = u.x / across, ey = u.y / across;     // the axis on the screen
    const float fromY = std::min(p.y, q.y) - r, toY = std::max(p.y, q.y) + r, fromX = std::min(p.x, q.x) - r, toX = std::max(p.x, q.x) + r;
    const int y0 = std::max(0, int(std::ceil(fromY - 0.5f))), y1 = std::min(b.h - 1, int(std::floor(toY - 0.5f)));
    for (int y = y0; y <= y1; y++) {
        const float wy = float(y) + 0.5f - p.y;
        float left = fromX, right = toX;
        if (std::fabs(ey) > 1e-4f) {                 // |(x - p.x) ey - wy ex| <= r
            const float m = p.x + wy * ex / ey, half = r / std::fabs(ey);
            left = std::max(left, m - half); right = std::min(right, m + half);
        }
        if (!(left <= right)) continue;
        const int x0 = std::max(0, int(std::ceil(left - 0.5f))), x1 = std::min(b.w - 1, int(std::floor(right - 0.5f)));
        for (int x = x0; x <= x1; x++) {
            // The point where the line of sight meets the cylinder, on the viewer's side.
            const Vec w{float(x) + 0.5f - p.x, wy, -p.z};
            const float wu = dot(w, u);
            const Vec v = w - u * wu;
            const float bb = v.z - 0.0f, cc = dot(v, v) - r * r;          // v is perpendicular to u: v . (z - u u.z) = v.z
            const float disc = bb * bb - a * cc;
            if (disc < 0) continue;
            const float t = (-bb + std::sqrt(disc)) / a, s = wu + t * u.z;
            if (s < 0 || s > l) continue;
            const size_t i = size_t(y) * size_t(b.w) + size_t(x);
            if (t <= b.depth[i]) continue;
            const float inv = 1 / r;
            b.put(i, t, std::clamp((v.x - u.x * u.z * t) * inv, -1.f, 1.f), std::clamp(-(v.y - u.y * u.z * t) * inv, -1.f, 1.f), colour);
        }
    }
}

struct Corner { Vec p, n; uint32_t colour; };

void triangle(Buffer& b, const Corner& A, const Corner& B, const Corner& C) {
    const float area = (B.p.x - A.p.x) * (C.p.y - A.p.y) - (B.p.y - A.p.y) * (C.p.x - A.p.x);
    if (!(std::fabs(area) > 1e-6f)) return;
    const int x0 = std::max(0, int(std::ceil(std::min({A.p.x, B.p.x, C.p.x}) - 0.5f))), x1 = std::min(b.w - 1, int(std::floor(std::max({A.p.x, B.p.x, C.p.x}) - 0.5f)));
    const int y0 = std::max(0, int(std::ceil(std::min({A.p.y, B.p.y, C.p.y}) - 0.5f))), y1 = std::min(b.h - 1, int(std::floor(std::max({A.p.y, B.p.y, C.p.y}) - 0.5f)));
    const float inv = 1 / area;
    for (int y = y0; y <= y1; y++)
        for (int x = x0; x <= x1; x++) {
            const float px = float(x) + 0.5f, py = float(y) + 0.5f;
            const float wa = ((B.p.x - px) * (C.p.y - py) - (B.p.y - py) * (C.p.x - px)) * inv;
            const float wb = ((C.p.x - px) * (A.p.y - py) - (C.p.y - py) * (A.p.x - px)) * inv;
            const float wc = 1 - wa - wb;
            if (wa < -1e-4f || wb < -1e-4f || wc < -1e-4f) continue;
            const float z = A.p.z * wa + B.p.z * wb + C.p.z * wc;
            const size_t i = size_t(y) * size_t(b.w) + size_t(x);
            if (z <= b.depth[i]) continue;
            Vec n = unit(A.n * wa + B.n * wb + C.n * wc);
            if (n.z < 0) n = n * -1;
            b.put(i, z, n.x, n.y, wa >= wb && wa >= wc ? A.colour : wb >= wc ? B.colour : C.colour);
        }
}

/// How much of the surroundings is open at each pixel, from the depth of what is around it (a spiral of samples). Large
/// pictures are worked out on a coarser grid and spread from there, without mixing surfaces of different depth.
void openness(const Buffer& b, int samples, int w, int h, float reach, std::vector<float>& out) {
    const int step = std::max(1, (std::max(w, h) + 255) / 256), cell = step * samples;
    const int cw = (w + step - 1) / step, ch = (h + step - 1) / step;
    struct Spot { float z, nx, ny, nz, open; };
    std::vector<Spot> spot(size_t(cw) * size_t(ch), Spot{-1e30f, 0, 0, 1, 1});
    for (int y = 0; y < ch; y++)                     // the foremost sample of each cell
        for (int x = 0; x < cw; x++) {
            Spot& s = spot[size_t(y) * size_t(cw) + size_t(x)];
            size_t best = 0;
            const int skip = cell > 8 ? 2 : 1;
            for (int j = y * cell; j < std::min(b.h, (y + 1) * cell); j += skip)
                for (int i = x * cell; i < std::min(b.w, (x + 1) * cell); i += skip) {
                    const size_t k = size_t(j) * size_t(b.w) + size_t(i);
                    if (b.depth[k] > s.z) { s.z = b.depth[k]; best = k; }
                }
            if (s.z < -1e29f) continue;
            s.nx = float(b.normal[2 * best]) / 32000; s.ny = -float(b.normal[2 * best + 1]) / 32000;
            s.nz = std::sqrt(std::max(0.f, 1 - s.nx * s.nx - s.ny * s.ny));
        }
    constexpr int kPoints = 20;
    int sx[kPoints], sy[kPoints];
    const float radius = std::clamp(reach / float(cell), 1.5f, 48.f);
    for (int k = 0; k < kPoints; k++) {
        const float f = std::sqrt((float(k) + 0.5f) / kPoints), a = 2.39996323f * float(k);
        sx[k] = int(std::lround(std::cos(a) * f * radius)); sy[k] = int(std::lround(std::sin(a) * f * radius));
    }
    const float fade = 1 / (reach * reach * 4);
    for (int y = 0; y < ch; y++)
        for (int x = 0; x < cw; x++) {
            Spot& s = spot[size_t(y) * size_t(cw) + size_t(x)];
            if (s.z < -1e29f) continue;
            float closed = 0;
            for (int k = 0; k < kPoints; k++) {
                const int xx = x + sx[k], yy = y + sy[k];
                if (xx < 0 || yy < 0 || xx >= cw || yy >= ch) continue;
                const float z = spot[size_t(yy) * size_t(cw) + size_t(xx)].z;
                if (z < -1e29f) continue;
                const float dx = float(sx[k] * cell), dy = float(sy[k] * cell), dz = z - s.z, l2 = dx * dx + dy * dy + dz * dz;
                const float facing = dx * s.nx + dy * s.ny + dz * s.nz;
                if (facing <= 0 || l2 < 1e-3f || l2 * fade >= 1) continue;
                closed += std::max(0.f, facing / std::sqrt(l2) - 0.08f) * (1 - l2 * fade);
            }
            s.open = std::clamp(1 - 1.9f * closed / kPoints, 0.25f, 1.f);
        }
    out.assign(size_t(w) * size_t(h), 1.f);
    if (step == 1) { for (size_t i = 0; i < out.size(); i++) out[i] = spot[i].open; return; }
    const float same = 8 / (reach * reach);
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            const float z = b.depth[(size_t(y) * size_t(samples) + size_t(samples / 2)) * size_t(b.w) + size_t(x) * size_t(samples) + size_t(samples / 2)];
            const float fx = (float(x) + 0.5f) / float(step) - 0.5f, fy = (float(y) + 0.5f) / float(step) - 0.5f;
            const int x0 = int(std::floor(fx)), y0 = int(std::floor(fy));
            float sum = 0, weight = 0;
            for (int j = 0; j < 2; j++) for (int i = 0; i < 2; i++) {
                const int xx = std::clamp(x0 + i, 0, cw - 1), yy = std::clamp(y0 + j, 0, ch - 1);
                const Spot& s = spot[size_t(yy) * size_t(cw) + size_t(xx)];
                if (s.z < -1e29f) continue;
                const float wx = i ? fx - float(x0) : 1 - fx + float(x0), wy = j ? fy - float(y0) : 1 - fy + float(y0);
                const float dz = z < -1e29f ? 0 : s.z - z, k = (wx * wy + 1e-3f) / (1 + dz * dz * same * 16);
                sum += k * s.open; weight += k;
            }
            if (weight > 0) out[size_t(y) * size_t(w) + size_t(x)] = sum / weight;
        }
}

}  // namespace

bool render(const Scene& scene, const Rotation& view, const RenderOptions& o, Picture& out, const Deadline& deadline) {
    const Tables& T = tables();
    int W = std::clamp(o.width, 1, 4096), H = std::clamp(o.height, 1, 4096);
    int S = std::clamp(o.samples, 1, 4);

    // Everything into view coordinates, with the perspective of the app's camera (35 degrees) put into the positions.
    const float R = scene.radius, D = R * 3.6f;
    const auto place = [&](Vec p, float& f) {
        Vec v = view.apply(p - scene.centre);
        f = D / std::max(D * 0.2f, D - v.z);
        return Vec{v.x * f, v.y * f, v.z};
    };
    // Size of the picture: of the molecule itself (crop), or of the sphere around it, so that turning does not zoom.
    float loX = 1e9f, hiX = -1e9f, loY = 1e9f, hiY = -1e9f, f = 1;
    const auto grow = [&](Vec p, float r) {
        const Vec v = place(p, f);
        r *= f;
        loX = std::min(loX, v.x - r); hiX = std::max(hiX, v.x + r); loY = std::min(loY, v.y - r); hiY = std::max(hiY, v.y + r);
    };
    if (o.crop) {
        for (const Ball& b : scene.balls) grow(b.p, b.r);
        for (const Vertex& v : scene.vertices) grow(v.p, 0);
        for (const Stick& s : scene.edges) { grow(s.a, s.r); grow(s.b, s.r); }
    } else { hiX = hiY = R * 1.05f; loX = loY = -hiX; }
    if (!(hiX > loX) || !(hiY > loY)) return false;
    // Small pictures get thicker balls and sticks, or nothing would be left of them.
    float scale = std::min(float(W) / (hiX - loX), float(H) / (hiY - loY));
    float stick = 1, ball = 1;
    if (o.crop) {
        const auto thicken = [&] {
            const float want = std::clamp(float(std::max(W, H)) / 42, 1.0f, 2.4f);     // half a stick's width in pixels
            stick = std::clamp(want / (0.12f * scale), 1.f, 2.2f);
            ball = std::clamp(0.62f + 0.38f * stick, 1.f, 1.45f);
        };
        thicken();
        if (ball > 1) {
            loX = loY = 1e9f; hiX = hiY = -1e9f;
            for (const Ball& b : scene.balls) grow(b.p, b.r * ball);
            for (const Vertex& v : scene.vertices) grow(v.p, 0);
            for (const Stick& s : scene.edges) { grow(s.a, s.r); grow(s.b, s.r); }
            scale = std::min(float(W) / (hiX - loX), float(H) / (hiY - loY));
        }
        // A pixel of air on each side.
        const float inner = float(std::max(W, H)) > 24 ? 1.f : 0.f;
        scale = std::min((float(W) - 2 * inner) / (hiX - loX), (float(H) - 2 * inner) / (hiY - loY));
        scale = std::min(scale, float(std::max(W, H)) / 3.4f);                         // a single atom does not fill it all
        W = std::clamp(int(std::ceil((hiX - loX) * scale + 2 * inner)), 1, W);
        H = std::clamp(int(std::ceil((hiY - loY) * scale + 2 * inner)), 1, H);
    }
    scale *= std::clamp(o.zoom, 0.05f, 40.f);
    while (S > 1 && size_t(W) * size_t(H) * size_t(S) * size_t(S) > (size_t(9) << 20)) S--;       // 9 million samples: 110 MB
    const float k = scale * float(S), cx = float(W) * float(S) / 2 - (loX + hiX) / 2 * k, cy = float(H) * float(S) / 2 + (loY + hiY) / 2 * k;

    Buffer b;
    b.make(W * S, H * S);
    const auto toScreenSpace = [&](Vec p, float& persp) { const Vec v = place(p, persp); return Vec{cx + v.x * k, cy - v.y * k, v.z * k}; };
    size_t n = 0;
    const auto late = [&] { return (++n & 0x3FF) == 0 && deadline.passed(); };
    for (const Ball& a : scene.balls) {
        if (late()) return false;
        const Vec p = toScreenSpace(a.p, f);
        const float r = std::max(0.75f, a.r * ball * f * k);
        if (p.x + r < 0 || p.y + r < 0 || p.x - r > float(b.w) || p.y - r > float(b.h)) continue;
        sphere(b, p, r, a.colour);
    }
    const auto sticks = [&](const std::vector<Stick>& list, float thick, float least) {
        for (const Stick& s : list) {
            if (late()) return false;
            float g;
            const Vec p = toScreenSpace(s.a, f), q = toScreenSpace(s.b, g);
            if (std::max(p.x, q.x) < 0 || std::max(p.y, q.y) < 0 || std::min(p.x, q.x) > float(b.w) || std::min(p.y, q.y) > float(b.h)) continue;
            cylinder(b, p, q, std::max(least, s.r * thick * (f + g) / 2 * k), s.colour);
        }
        return true;
    };
    // Two lines of a double bond need about five pixels to be told apart.
    const bool orders = 0.24f * scale > 2.6f && stick < 1.6f;
    if (!sticks(orders ? scene.lines : scene.sticks, stick, 0.5f)) return false;
    if (!sticks(scene.edges, 1, 0.4f * float(S))) return false;
    if (!scene.triangles.empty()) {
        std::vector<Corner> c(scene.vertices.size());
        for (size_t i = 0; i < c.size(); i++) {
            const Vec m = view.apply(scene.vertices[i].n);
            c[i] = {toScreenSpace(scene.vertices[i].p, f), {m.x, m.y, m.z}, scene.vertices[i].colour};
        }
        for (size_t i = 0; i + 2 < scene.triangles.size(); i += 3) {
            if (late()) return false;
            triangle(b, c[scene.triangles[i]], c[scene.triangles[i + 1]], c[scene.triangles[i + 2]]);
        }
    }

    std::vector<float> open;
    if (o.occlusion) openness(b, S, W, H, (scene.ribbon ? 3.2f : 1.4f) * k, open);
    if (deadline.passed()) return false;

    out.width = W; out.height = H;
    out.pixels.assign(size_t(W) * size_t(H), 0);
    const float share = 1 / float(S * S);
    // White hydrogens on the white of a folder: near-white surfaces get a darker rim, a stronger one in small pictures.
    const float rim = o.crop ? std::clamp(0.98f - float(std::max(W, H)) / 640, 0.55f, 0.92f) : 0;
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            float red = 0, green = 0, blue = 0;
            int covered = 0;
            const float o1 = open.empty() ? 1.f : open[size_t(y) * size_t(W) + size_t(x)];
            for (int j = 0; j < S; j++) {
                size_t i = (size_t(y) * size_t(S) + size_t(j)) * size_t(b.w) + size_t(x) * size_t(S);
                for (int m = 0; m < S; m++, i++) {
                    if (b.depth[i] < -1e29f) continue;
                    covered++;
                    const int lx = std::clamp((int(b.normal[2 * i]) + 32000) * kLight / 64001, 0, kLight - 1), ly = std::clamp((int(b.normal[2 * i + 1]) + 32000) * kLight / 64001, 0, kLight - 1);
                    const Tables::Light& t = T.light[size_t(ly) * kLight + size_t(lx)];
                    const uint32_t c = b.colour[i];
                    const uint32_t least = std::min({(c >> 16) & 255, (c >> 8) & 255, c & 255});
                    const float dim = o1 * (least > 200 ? 1 - rim * t.rim * float(least - 200) / 55 : 1.f);
                    const float diffuse = t.diffuse * dim, shine = t.shine * dim;
                    float p[3] = {T.linear[(c >> 16) & 255] * diffuse + shine, T.linear[(c >> 8) & 255] * diffuse + shine, T.linear[c & 255] * diffuse + shine};
                    // Khronos PBR Neutral: colours up to 0.8 stay, highlights are compressed.
                    const float low = std::min({p[0], p[1], p[2]}), offset = low < 0.08f ? low - 6.25f * low * low : 0.04f;
                    for (float& v : p) v -= offset;
                    const float peak = std::max({p[0], p[1], p[2]});
                    if (peak > 0.76f) {
                        const float d = 0.24f, next = 1 - d * d / (peak + d - 0.76f), g = 1 - 1 / (0.15f * (peak - next) + 1);
                        for (float& v : p) { v *= next / peak; v += (next - v) * g; }
                    }
                    red += p[0]; green += p[1]; blue += p[2];
                }
            }
            if (!covered) continue;
            const float by = kScreen / float(covered);
            const auto level = [&](float v) { return uint32_t(T.screen[std::clamp(int(v * by + 0.5f), 0, kScreen)]); };
            const uint32_t alpha = uint32_t(float(covered) * share * 255 + 0.5f);
            out.pixels[size_t(y) * size_t(W) + size_t(x)] = alpha << 24 | level(red) << 16 | level(green) << 8 | level(blue);
        }
    return true;
}

}  // namespace vv
