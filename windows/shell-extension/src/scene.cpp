#include "scene.h"
#include <algorithm>

namespace vv {

void Rotation::turn(float right, float up) {
    const float c = std::cos(right), s = std::sin(right), d = std::cos(up), t = std::sin(up);
    const Vec x1 = x * c + z * s, z1 = z * c - x * s;           // about the vertical
    const Vec y1 = y * d - z1 * t;                               // about the horizontal
    x = unit(x1, {1, 0, 0});
    y = unit(y1 - x * dot(y1, x), {0, 1, 0});
    z = cross(x, y);
}

namespace {

// Colours of the cartoon (renderer colour-palette.js): one colour per chain, or blue to red along a single chain.
constexpr uint32_t kChains[] = {0x7570b3, 0x1b9e77, 0xd95f02, 0xe7298a, 0x66a61e, 0xe6ab02, 0xa6761d, 0x1f78b4, 0xb2df8a, 0xfb9a99, 0x6a3d9a, 0x33a02c};
constexpr uint32_t kRainbow[] = {0x3a4cc0, 0x3b8bd0, 0x35b6b0, 0x5cc35a, 0xb7cf3a, 0xf2c230, 0xf28a2a, 0xd7301f};

uint32_t mix(uint32_t a, uint32_t b, float t) {
    uint32_t out = 0;
    for (int s = 0; s <= 16; s += 8) {
        const float x = float((a >> s) & 255), y = float((b >> s) & 255);
        out |= uint32_t(x + (y - x) * t + 0.5f) << s;
    }
    return out;
}
uint32_t rainbow(float t) {
    const float x = std::clamp(t, 0.f, 1.f) * 7;
    const int i = std::min(6, int(x));
    return mix(kRainbow[i], kRainbow[i + 1], x - float(i));
}

struct Profile { float w, h, n; };                   // half width and thickness (angstrom), roundness (cartoon.js)
constexpr Profile kLoop{0.26f, 0.26f, 2}, kHelix{1.2f, 0.24f, 2.6f}, kStrand{1.05f, 0.26f, 5}, kNucleic{1.15f, 0.24f, 2.6f};
constexpr float kArrow = 1.7f, kRung = 0.24f;

struct Ribbon {
    Scene& s;
    int around, steps;

    void ring(Vec p, Vec along, Vec side, Profile f, uint32_t colour) {
        side = unit(side - along * dot(side, along), unit(cross(along, {0.31f, 0.52f, 0.79f}), {1, 0, 0}));
        const Vec up = cross(along, side);
        for (int k = 0; k < around; k++) {
            const float a = 6.2831853f * float(k) / float(around), c = std::cos(a), d = std::sin(a);
            const float e = 2 / f.n;
            const float x = std::copysign(std::pow(std::fabs(c), e), c), y = std::copysign(std::pow(std::fabs(d), e), d);
            const float nx = std::copysign(std::pow(std::fabs(c), 2 - e), c) / f.w, ny = std::copysign(std::pow(std::fabs(d), 2 - e), d) / f.h;
            s.vertices.push_back({p + side * (x * f.w) + up * (y * f.h), unit(side * nx + up * ny), colour});
        }
    }
    void join() {                                    // the last two rings
        const uint32_t n = uint32_t(s.vertices.size()), a = n - 2 * uint32_t(around), b = n - uint32_t(around);
        for (uint32_t k = 0; k < uint32_t(around); k++) {
            const uint32_t l = (k + 1) % uint32_t(around);
            for (uint32_t v : {a + k, a + l, b + k, a + l, b + l, b + k}) s.triangles.push_back(v);
        }
    }
    void cap(Vec normal) {                           // closes the last ring
        const uint32_t b = uint32_t(s.vertices.size()) - uint32_t(around), c = uint32_t(s.vertices.size());
        for (int k = 0; k < around; k++) { Vertex v = s.vertices[b + uint32_t(k)]; v.n = normal; s.vertices.push_back(v); }
        for (uint32_t k = 1; k + 1 < uint32_t(around); k++) for (uint32_t v : {c, c + k, c + k + 1}) s.triangles.push_back(v);
    }

    struct Node { Vec p, side; Fold fold; uint32_t colour; };

    void run(std::vector<Node>& node, bool nucleic) {
        const int n = int(node.size());
        if (n < 2) return;
        // Take the pleat out of strands, and keep neighbouring width directions on one side.
        std::vector<Vec> smooth(n);
        for (int i = 0; i < n; i++) smooth[i] = !nucleic && node[i].fold == Fold::strand && i > 0 && i + 1 < n ? (node[i - 1].p + node[i].p * 2 + node[i + 1].p) * 0.25f : node[i].p;
        for (int i = 0; i < n; i++) {
            const Vec along = unit(smooth[std::min(n - 1, i + 1)] - smooth[std::max(0, i - 1)]);
            Vec d = node[i].side;
            if (dot(d, d) < 1e-6f) d = cross(smooth[std::max(0, i - 1)] - smooth[i], smooth[std::min(n - 1, i + 1)] - smooth[i]);
            d = d - along * dot(d, along);
            node[i].side = unit(d, i > 0 ? node[i - 1].side : unit(cross(along, {0.31f, 0.52f, 0.79f}), {1, 0, 0}));
            if (i > 0 && dot(node[i].side, node[i - 1].side) < 0) node[i].side = node[i].side * -1;
        }
        // One pass of smoothing: loops twist less.
        std::vector<Vec> sides(n);
        for (int i = 0; i < n; i++) sides[i] = unit(node[std::max(0, i - 1)].side + node[i].side * 2 + node[std::min(n - 1, i + 1)].side, node[i].side);
        const auto profile = [&](int i) { return nucleic ? kNucleic : node[i].fold == Fold::helix ? kHelix : node[i].fold == Fold::strand ? kStrand : kLoop; };
        const auto point = [&](int i, float t) {     // Catmull-Rom
            const Vec a = i > 0 ? smooth[i - 1] : smooth[i] * 2 - smooth[i + 1], b = smooth[i], c = smooth[i + 1], d = i + 2 < n ? smooth[i + 2] : c * 2 - b;
            return (b * 2 + (c - a) * t + (a * 2 - b * 5 + c * 4 - d) * (t * t) + (b * 3 - a - c * 3 + d) * (t * t * t)) * 0.5f;
        };
        const auto direction = [&](int i, float t) {
            const Vec a = i > 0 ? smooth[i - 1] : smooth[i] * 2 - smooth[i + 1], b = smooth[i], c = smooth[i + 1], d = i + 2 < n ? smooth[i + 2] : c * 2 - b;
            return unit((c - a) + (a * 2 - b * 5 + c * 4 - d) * (2 * t) + (b * 3 - a - c * 3 + d) * (3 * t * t), unit(c - b));
        };
        ring(point(0, 0), direction(0, 0), sides[0], profile(0), node[0].colour);
        cap(direction(0, 0) * -1);
        ring(point(0, 0), direction(0, 0), sides[0], profile(0), node[0].colour);
        for (int i = 0; i + 1 < n; i++) {
            const Profile p = profile(i), q = profile(i + 1);
            const bool head = !nucleic && node[i].fold == Fold::strand && node[i + 1].fold == Fold::strand && (i + 2 >= n || node[i + 2].fold != Fold::strand);
            if (head) {                              // the arrow's shoulders
                Profile wide = kStrand; wide.w *= kArrow;
                ring(point(i, 0), direction(i, 0), sides[i], wide, node[i].colour);
                const Vec back = direction(i, 0) * -1;
                join();
                for (uint32_t k = uint32_t(s.vertices.size()) - uint32_t(around); k < s.vertices.size(); k++) s.vertices[k].n = back;
                ring(point(i, 0), direction(i, 0), sides[i], wide, node[i].colour);
            }
            for (int k = 1; k <= steps; k++) {
                const float t = float(k) / float(steps), u = t * t * (3 - 2 * t);
                Profile f{p.w + (q.w - p.w) * u, p.h + (q.h - p.h) * u, p.n + (q.n - p.n) * u};
                if (head) f = {kStrand.w * kArrow + (kLoop.w - kStrand.w * kArrow) * t, kStrand.h, kStrand.n};
                // After an arrow the strand is over: what follows starts thin.
                else if (!nucleic && node[i].fold == Fold::strand && node[i + 1].fold != Fold::strand) f = {kLoop.w + (q.w - kLoop.w) * u, kLoop.h, kLoop.n + (q.n - kLoop.n) * u};
                ring(point(i, t), direction(i, t), sides[i] + (sides[i + 1] - sides[i]) * t, f, mix(node[i].colour, node[i + 1].colour, t));
                join();
            }
        }
        cap(direction(n - 2, 1));
    }
};

void buildRibbon(const Molecule& m, Scene& s, int detail, const Deadline& deadline) {
    int polymer = 0;
    for (const Residue& r : m.residues) polymer += r.kind == Polymer::protein || r.kind == Polymer::nucleic;
    // About the same number of triangles whatever the size of the protein.
    const int level = polymer > 12000 ? 0 : polymer > 3000 ? std::min(detail, 1) : detail;
    Ribbon ribbon{s, level == 0 ? 6 : level == 1 ? 8 : 16, level == 0 ? 2 : level == 1 ? 4 : 8};
    const bool single = m.chainsShown() <= 1;
    const auto usable = [&](const Residue& r) { return r.kind == Polymer::protein ? r.ca >= 0 : r.kind == Polymer::nucleic && r.c4 >= 0; };
    std::vector<Ribbon::Node> node;
    const int n = int(m.residues.size());
    int done = 0;
    for (int i = 0; i < n;) {
        const Residue& first = m.residues[i];
        if (!usable(first)) { i++; continue; }
        const bool nucleic = first.kind == Polymer::nucleic;
        node.clear();
        int k = i;
        for (; k < n; k++) {
            const Residue& r = m.residues[k];
            if (!usable(r) || r.kind != first.kind || r.chainIndex != first.chainIndex) break;
            const Vec p = m.atoms[nucleic ? (r.p >= 0 ? r.p : r.c4) : r.ca].p;
            if (!node.empty() && length(p - node.back().p) > (nucleic ? 9.0f : 4.6f)) break;
            Vec side;
            if (nucleic) side = m.atoms[r.c1].p - m.atoms[r.c4].p;
            else if (r.c >= 0 && r.o >= 0) side = m.atoms[r.o].p - m.atoms[r.c].p;
            node.push_back({p, side, r.fold, single ? rainbow(float(done) / float(std::max(1, polymer - 1))) : kChains[r.chainIndex % 12]});
            if (nucleic) s.sticks.push_back({m.atoms[r.c4].p, m.atoms[r.base].p, kRung, node.back().colour});
            done++;
        }
        ribbon.run(node, nucleic);
        i = std::max(k, i + 1);
        if (deadline.passed()) return;
    }
}

/// Directions of the widest, middle and thinnest extent of the points (Jacobi rotations of the covariance matrix).
void principalAxes(const std::vector<Vec>& points, Vec centre, Vec axis[3], double spread[3]) {
    double a[3][3] = {}, v[3][3] = {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}};
    for (Vec p : points) {
        const Vec d = p - centre;
        const double e[3] = {d.x, d.y, d.z};
        for (int i = 0; i < 3; i++) for (int k = 0; k < 3; k++) a[i][k] += e[i] * e[k];
    }
    for (int sweep = 0; sweep < 30; sweep++)
        for (int p = 0; p < 2; p++)
            for (int q = p + 1; q < 3; q++) {
                if (std::fabs(a[p][q]) < 1e-12 * (std::fabs(a[p][p]) + std::fabs(a[q][q])) || a[p][q] == 0) continue;
                const double th = (a[q][q] - a[p][p]) / (2 * a[p][q]);
                const double t = (th >= 0 ? 1 : -1) / (std::fabs(th) + std::sqrt(th * th + 1)), c = 1 / std::sqrt(t * t + 1), s = t * c;
                for (int k = 0; k < 3; k++) { const double x = a[k][p], y = a[k][q]; a[k][p] = c * x - s * y; a[k][q] = s * x + c * y; }
                for (int k = 0; k < 3; k++) { const double x = a[p][k], y = a[q][k]; a[p][k] = c * x - s * y; a[q][k] = s * x + c * y; }
                for (int k = 0; k < 3; k++) { const double x = v[k][p], y = v[k][q]; v[k][p] = c * x - s * y; v[k][q] = s * x + c * y; }
            }
    int order[3] = {0, 1, 2};
    std::sort(order, order + 3, [&](int i, int k) { return a[i][i] > a[k][k]; });
    for (int i = 0; i < 3; i++) { axis[i] = {float(v[0][order[i]]), float(v[1][order[i]]), float(v[2][order[i]])}; spread[i] = a[order[i]][order[i]]; }
}

}  // namespace

bool buildScene(Molecule& m, Scene& s, int detail, const Deadline& deadline) {
    s = Scene();
    s.ribbon = m.ribbon();
    if (s.ribbon) {
        if (!m.foldGiven) assignFold(m);
        for (Atom& a : m.atoms) if (a.residue >= 0 && m.residues[a.residue].kind != Polymer::none) a.hidden = true;
        buildRibbon(m, s, detail, deadline);
    }
    if (deadline.passed()) return false;
    if (!m.bondsGiven) {
        const std::vector<Bond> stated = std::move(m.bonds);      // CONECT records
        m.bonds.clear();
        perceiveBonds(m, deadline);
        if (!stated.empty()) {
            std::vector<uint64_t> have;
            for (const Bond& b : m.bonds) have.push_back(uint64_t(uint32_t(b.a)) << 32 | uint32_t(b.b));
            std::sort(have.begin(), have.end());
            for (const Bond& b : stated) if (!std::binary_search(have.begin(), have.end(), uint64_t(uint32_t(b.a)) << 32 | uint32_t(b.b))) m.bonds.push_back(b);
        }
        if (!m.residues.empty()) {                   // the two O of a carboxylate can be too close in a crystal's file
            std::vector<int> carbon(m.atoms.size(), -1);
            for (const Bond& b : m.bonds) {
                if (m.atoms[b.a].z == 6 && m.atoms[b.b].z == 8) carbon[b.b] = b.a;
                if (m.atoms[b.b].z == 6 && m.atoms[b.a].z == 8) carbon[b.a] = b.b;
            }
            std::erase_if(m.bonds, [&](const Bond& b) { return m.atoms[b.a].z == 8 && m.atoms[b.b].z == 8 && carbon[b.a] >= 0 && carbon[b.a] == carbon[b.b]; });
        }
        // Files of proteins often leave the hydrogens out; valences then say nothing.
        size_t hydrogen = 0, carbon = 0;
        for (const Atom& a : m.atoms) if (!a.hidden) { hydrogen += a.z == 1; carbon += a.z == 6; }
        if (!m.hasCell && (m.residues.empty() || hydrogen * 2 > carbon)) assignOrders(m, false);
    } else assignOrders(m, true);
    if (deadline.passed()) return false;

    std::vector<Vec> points;
    for (const Atom& a : m.atoms) {
        if (a.hidden) continue;
        const Element& e = element(a.z);
        s.balls.push_back({a.p, std::max(0.25f * e.vdw, 0.12f * 1.15f), e.colour});
        points.push_back(a.p);
    }
    // Neighbours, for the plane in which a double bond's two lines lie.
    std::vector<int> start(m.atoms.size() + 1, 0), list(m.bonds.size() * 2);
    for (const Bond& b : m.bonds) { start[size_t(b.a) + 1]++; start[size_t(b.b) + 1]++; }
    for (size_t i = 1; i < start.size(); i++) start[i] += start[i - 1];
    {
        std::vector<int> at(start.begin(), start.end() - 1);
        for (const Bond& b : m.bonds) { list[at[b.a]++] = b.b; list[at[b.b]++] = b.a; }
    }
    for (const Bond& b : m.bonds) {
        const Atom &p = m.atoms[b.a], &q = m.atoms[b.b];
        if (p.hidden || q.hidden) continue;
        const Vec d = q.p - p.p;
        const float l = length(d);
        if (l < 0.05f || l > 12) continue;           // a wrong bond list draws no web across the picture
        const uint32_t cp = element(p.z).colour, cq = element(q.z).colour;
        const Vec middle = (p.p + q.p) * 0.5f;
        s.sticks.push_back({p.p, middle, 0.12f, cp});
        s.sticks.push_back({middle, q.p, 0.12f, cq});
        const int lines = b.order == 2 ? 2 : b.order == 3 ? 3 : 1;
        if (lines == 1) { s.lines.push_back({p.p, middle, 0.12f, cp}); s.lines.push_back({middle, q.p, 0.12f, cq}); continue; }
        const Vec along = d * (1 / l);
        Vec ref;
        int best = -1;
        for (int end = 0; end < 2; end++) {
            const int x = end ? b.b : b.a, y = end ? b.a : b.b;
            for (int k = start[x]; k < std::min(start[x + 1], start[x] + 16); k++) {
                if (list[k] == y) continue;
                const Vec w = m.atoms[list[k]].p - m.atoms[x].p;
                const Vec across = w - along * dot(w, along);
                const int score = (m.atoms[list[k]].z != 1 ? 2 : 0) + (end == 0 ? 1 : 0);
                if (score > best && dot(across, across) > 1e-2f) { best = score; ref = across; }
            }
        }
        if (best < 0) ref = cross(along, std::fabs(along.z) < 0.9f ? Vec{0, 0, 1} : Vec{0, 1, 0});
        ref = unit(ref, {1, 0, 0});
        // Lines of half the radius at -1 and 1, or at -1.3, 0 and 1.3 bond radii (viewport.js).
        for (int k = 0; k < lines; k++) {
            const Vec o = ref * (0.12f * (lines == 2 ? float(2 * k - 1) : 1.3f * float(k - 1)));
            s.lines.push_back({p.p + o, middle + o, 0.06f, cp});
            s.lines.push_back({middle + o, q.p + o, 0.06f, cq});
        }
    }
    for (size_t i = 0; i < s.vertices.size(); i += 7) points.push_back(s.vertices[i].p);
    if (points.empty()) return false;
    const bool flat = std::all_of(points.begin(), points.end(), [&](Vec p) { return p.z == points[0].z; }) && points.size() > 2;

    if (m.hasCell) {
        for (int i = 0; i < 8; i++) {
            const Vec c = m.cell[0] * float(i & 1) + m.cell[1] * float((i >> 1) & 1) + m.cell[2] * float((i >> 2) & 1);
            points.push_back(c);
            for (int k = 0; k < 3; k++) if (!(i >> k & 1)) s.edges.push_back({c, c + m.cell[k], 0.03f, 0x8a9099});
        }
    }
    Vec lo = points[0], hi = points[0];
    for (Vec p : points) {
        lo = {std::min(lo.x, p.x), std::min(lo.y, p.y), std::min(lo.z, p.z)};
        hi = {std::max(hi.x, p.x), std::max(hi.y, p.y), std::max(hi.z, p.z)};
    }
    s.centre = (lo + hi) * 0.5f;
    float far = 0;
    for (Vec p : points) far = std::max(far, length(p - s.centre));
    s.radius = std::max(1.0f, far + 0.6f);

    if (m.hasCell) {                                 // c upwards, looking a little from above and from the side
        s.view.x = unit(m.cell[0], {1, 0, 0});
        const Vec up = m.cell[2] - s.view.x * dot(m.cell[2], s.view.x);
        s.view.y = unit(up, {0, 1, 0});
        s.view.z = cross(s.view.x, s.view.y);
        s.view.turn(-0.42f, 0.24f);
        return true;
    }
    if (points.size() > 1) {
        Vec mean;
        for (Vec p : points) mean += (p - s.centre) * (1 / float(points.size()));
        Vec axis[3];
        double spread[3];
        principalAxes(points, s.centre + mean, axis, spread);
        Vec x = axis[0], y = axis[1];
        if (spread[1] < 1e-6) y = cross(x, std::fabs(x.z) < 0.9f ? Vec{0, 0, 1} : Vec{0, 1, 0});
        if (x.x < 0) x = x * -1;
        if (y.y < 0) y = y * -1;
        s.view.x = unit(x, {1, 0, 0});
        s.view.y = unit(y - s.view.x * dot(y, s.view.x), {0, 1, 0});
        s.view.z = cross(s.view.x, s.view.y);
    }
    if (!flat && !s.ribbon && points.size() > 2) s.view.turn(-0.28f, 0.2f);      // not quite flat on: depth shows
    return true;
}

}  // namespace vv
