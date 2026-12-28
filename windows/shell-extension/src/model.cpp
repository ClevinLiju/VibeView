#include "model.h"
#include <algorithm>

namespace vv {

static const Element kElements[] = {
#include "elements.inc"
};
constexpr int kElementCount = sizeof(kElements) / sizeof(kElements[0]);

const Element& element(int z) { return kElements[z >= 0 && z < kElementCount ? z : 0]; }

static char upper(char c) { return c >= 'a' && c <= 'z' ? char(c - 32) : c; }
static bool letter(char c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }

int elementExact(std::string_view s) {
    if (s.empty() || s.size() > 2) return -1;
    const char a = upper(s[0]), b = s.size() > 1 ? upper(s[1]) : 0;
    for (int z = 0; z < kElementCount; z++) {
        const char* e = kElements[z].symbol;
        if (e[0] == a && upper(e[1]) == b) return z;
    }
    if (!b && (a == 'D' || a == 'T')) return 1;                   // deuterium, tritium
    if ((a == 'B' && b == 'Q') || (a == 'G' && b == 'H')) return 0;   // ghost atoms
    return -1;
}

int elementOfLabel(std::string_view s) {
    if (s.empty()) return -1;
    if (s[0] >= '0' && s[0] <= '9') {
        int z = 0;
        for (char c : s) {
            if (c < '0' || c > '9' || z > 999) return -1;
            z = z * 10 + (c - '0');
        }
        return z < kElementCount ? z : -1;
    }
    if (!letter(s[0])) return -1;
    if (s.size() > 1 && letter(s[1])) {
        const int z = elementExact(s.substr(0, 2));
        if (z >= 0) return z;
    }
    return elementExact(s.substr(0, 1));
}

std::string Molecule::formula() const {
    std::vector<size_t> n(kElementCount, 0);
    for (const Atom& a : atoms) if (a.z < kElementCount) n[a.z]++;
    std::vector<int> order;
    if (n[6]) { order.push_back(6); if (n[1]) order.push_back(1); }
    std::vector<int> rest;
    for (int z = 1; z < kElementCount; z++) if (n[z] && !(n[6] && (z == 6 || z == 1))) rest.push_back(z);
    std::sort(rest.begin(), rest.end(), [](int a, int b) { return std::strcmp(kElements[a].symbol, kElements[b].symbol) < 0; });
    order.insert(order.end(), rest.begin(), rest.end());
    std::string out;
    for (int z : order) { out += kElements[z].symbol; if (n[z] > 1) out += std::to_string(n[z]); }
    return out;
}

size_t Molecule::atomCount() const {
    size_t n = 0;
    for (const Atom& a : atoms) n += a.z != 0;
    return n;
}

bool Molecule::ribbon() const {
    int protein = 0, nucleic = 0;
    for (const Residue& r : residues) { protein += r.kind == Polymer::protein; nucleic += r.kind == Polymer::nucleic; }
    return protein >= 20 || nucleic >= 8;
}

int Molecule::chainsShown() const {
    std::vector<int> seen;
    for (const Residue& r : residues) if (r.kind == Polymer::protein || r.kind == Polymer::nucleic) seen.push_back(r.chainIndex);
    std::sort(seen.begin(), seen.end());
    return int(std::unique(seen.begin(), seen.end()) - seen.begin());
}

// MARK: bonds by distance (MolCore BondPerception.swift: 0.4 Å < d < sum of covalent radii + 0.45 Å; two hydrogens
// only up to 0.9 Å; every hydrogen keeps its shortest bond)

void perceiveBonds(Molecule& m, const Deadline& deadline) {
    std::vector<int> use;
    use.reserve(m.atoms.size());
    float maxR = 0;
    Vec lo{1e9f, 1e9f, 1e9f}, hi{-1e9f, -1e9f, -1e9f};
    for (int i = 0; i < int(m.atoms.size()); i++) {
        const Atom& a = m.atoms[i];
        if (a.hidden || a.z == 0) continue;
        use.push_back(i);
        maxR = std::max(maxR, element(a.z).covalent);
        lo = {std::min(lo.x, a.p.x), std::min(lo.y, a.p.y), std::min(lo.z, a.p.z)};
        hi = {std::max(hi.x, a.p.x), std::max(hi.y, a.p.y), std::max(hi.z, a.p.z)};
    }
    if (use.size() < 2) return;
    const float cut = 2 * maxR + 0.45f;
    // At most 64 cells a side: absurdly spread-out atoms make bigger cells, not more of them.
    const Vec span = hi - lo;
    const float cell = std::max({cut, span.x / 64, span.y / 64, span.z / 64});
    const int nx = std::min(65, int(span.x / cell) + 1), ny = std::min(65, int(span.y / cell) + 1), nz = std::min(65, int(span.z / cell) + 1);
    const auto at = [&](Vec p, int& x, int& y, int& z) {
        x = std::clamp(int((p.x - lo.x) / cell), 0, nx - 1);
        y = std::clamp(int((p.y - lo.y) / cell), 0, ny - 1);
        z = std::clamp(int((p.z - lo.z) / cell), 0, nz - 1);
    };
    std::vector<int> start(size_t(nx) * ny * nz + 1, 0), cellOf(use.size()), sorted(use.size());
    for (size_t k = 0; k < use.size(); k++) {
        int x, y, z; at(m.atoms[use[k]].p, x, y, z);
        cellOf[k] = (z * ny + y) * nx + x;
        start[size_t(cellOf[k]) + 1]++;
    }
    for (size_t c = 1; c < start.size(); c++) start[c] += start[c - 1];
    std::vector<int> fill(start.begin(), start.end() - 1);
    for (size_t k = 0; k < use.size(); k++) sorted[fill[cellOf[k]]++] = use[k];

    std::vector<Bond> found;
    std::vector<float> best(m.atoms.size(), 1e9f);
    std::vector<int> partner(m.atoms.size(), -1);
    std::vector<float> dist;
    size_t steps = 0;
    for (size_t k = 0; k < use.size(); k++) {
        const int i = use[k];
        const Atom& a = m.atoms[i];
        const float ra = element(a.z).covalent;
        int x, y, z; at(a.p, x, y, z);
        for (int zz = std::max(0, z - 1); zz <= std::min(nz - 1, z + 1); zz++)
            for (int yy = std::max(0, y - 1); yy <= std::min(ny - 1, y + 1); yy++)
                for (int xx = std::max(0, x - 1); xx <= std::min(nx - 1, x + 1); xx++) {
                    const size_t c = (size_t(zz) * ny + yy) * nx + xx;
                    for (int s = start[c]; s < start[c + 1]; s++) {
                        // Thousands of atoms in one spot would make this quadratic: ask the clock.
                        if ((++steps & 0xFFFFF) == 0 && deadline.passed()) return;
                        const int j = sorted[s];
                        if (j <= i) continue;
                        const Atom& b = m.atoms[j];
                        const Vec d = a.p - b.p;
                        const float d2 = dot(d, d), limit = ra + element(b.z).covalent + 0.45f;
                        if (d2 <= 0.16f || d2 >= limit * limit) continue;
                        const float r = std::sqrt(d2);
                        if (a.z == 1 && b.z == 1 && r > 0.9f) continue;
                        if (found.size() >= kMaxBonds) return;
                        found.push_back({i, j, 1});
                        if (a.z == 1 && r < best[i]) { best[i] = r; partner[i] = j; }
                        if (b.z == 1 && r < best[j]) { best[j] = r; partner[j] = i; }
                    }
                }
    }
    m.bonds.clear();
    for (const Bond& b : found) {
        if (m.atoms[b.a].z == 1 && partner[b.a] != b.b) continue;
        if (m.atoms[b.b].z == 1 && partner[b.b] != b.a) continue;
        m.bonds.push_back(b);
    }
}

// MARK: bond orders. A small version of MolCore BondOrders.swift: atoms that still have free valences are paired along
// the shortest bonds, then the pairs are rearranged along alternating paths until no more fit.

namespace {
struct Matcher {
    const std::vector<std::vector<std::pair<int, int>>>& next;      // atom -> (neighbour, bond)
    std::vector<int>& left;                                         // free valences
    std::vector<int>& extra;                                        // extra order of each bond
    std::vector<int> stamp;
    int round = 0;
    int budget = 200000;

    /// An alternating path from `a` to another atom with a free valence: add a bond, take one away, add one ...
    bool grow(int a, int depth) {
        if (depth > 60 || --budget < 0) return false;
        stamp[a] = round;
        for (auto [b, k] : next[a]) {
            if (stamp[b] == round || extra[k] >= 2) continue;
            if (left[b] > 0) { extra[k]++; left[b]--; return true; }
        }
        for (auto [b, k] : next[a]) {
            if (stamp[b] == round || extra[k] > 0) continue;
            for (auto [c, l] : next[b]) {
                if (extra[l] == 0 || c == a || stamp[c] == round) continue;
                stamp[b] = round;
                if (grow(c, depth + 1)) { extra[l]--; extra[k]++; return true; }
            }
        }
        return false;
    }
};

int freeValence(int z, int degree) {
    if (z == 7 && degree >= 4) return 0;
    for (int v : element(z).valences) if (v && v >= degree) return std::min(v - degree, 3);
    return 0;
}
bool organic(int z) {
    switch (z) { case 1: case 5: case 6: case 7: case 8: case 9: case 14: case 15: case 16: case 17: case 34: case 35: case 53: return true; default: return false; }
}
}  // namespace

void assignOrders(Molecule& m, bool aromaticOnly) {
    if (m.bonds.empty() || m.atoms.size() >= 2000) {                 // same limit as the app
        for (Bond& b : m.bonds) if (b.order == 4) b.order = 1;
        return;
    }
    const int n = int(m.atoms.size());
    std::vector<int> degree(n, 0), used(n, 0);
    for (const Bond& b : m.bonds) {
        degree[b.a]++; degree[b.b]++;
        if (b.order == 2 || b.order == 3) { used[b.a] += b.order - 1; used[b.b] += b.order - 1; }
    }
    std::vector<std::vector<std::pair<int, int>>> next(n);
    std::vector<std::pair<float, int>> byLength;
    std::vector<int> left(n, 0), extra(m.bonds.size(), 0);
    std::vector<char> open(m.bonds.size(), 0);
    for (int k = 0; k < int(m.bonds.size()); k++) {
        const Bond& b = m.bonds[k];
        const int za = m.atoms[b.a].z, zb = m.atoms[b.b].z;
        if (aromaticOnly ? b.order != 4 : !(organic(za) && organic(zb) && b.order == 1)) continue;
        open[k] = 1;
        next[b.a].push_back({b.b, k}); next[b.b].push_back({b.a, k});
        const float r = element(za).covalent + element(zb).covalent;
        byLength.push_back({r > 0 ? length(m.atoms[b.a].p - m.atoms[b.b].p) / r : 1, k});
    }
    for (int i = 0; i < n; i++) {
        if (next[i].empty()) continue;
        left[i] = std::max(0, freeValence(m.atoms[i].z, degree[i]) - used[i]);
        if (aromaticOnly) left[i] = std::min(left[i], 1);
    }
    std::sort(byLength.begin(), byLength.end());
    for (const float limit : {0.95f, 0.84f})
        for (auto [r, k] : byLength) {
            if (!aromaticOnly && r >= limit) break;
            const Bond& b = m.bonds[k];
            if (extra[k] >= (aromaticOnly ? 1 : 2) || left[b.a] <= 0 || left[b.b] <= 0) continue;
            extra[k]++; left[b.a]--; left[b.b]--;
        }
    Matcher match{next, left, extra, std::vector<int>(n, 0)};
    const auto settle = [&] {
        for (int i = 0; i < n; i++) {
            while (left[i] > 0) {
                match.round++;
                left[i]--;                                          // not its own partner
                if (!match.grow(i, 0)) { left[i]++; break; }
            }
        }
    };
    settle();
    if (!aromaticOnly) {
        // Nitro, sulfonyl, phosphate, perchlorate: a hub next to an unsatisfied atom takes more bonds.
        for (int i = 0; i < n; i++) {
            if (left[i] <= 0) continue;
            for (auto [j, k] : next[i]) {
                const int z = m.atoms[j].z;
                int most = 0;
                if (z == 7) most = degree[j] == 3 ? 4 : 0;
                else if (z == 15) most = 5;
                else if (z == 16 || z == 34) most = 6;
                else if (z == 17 || z == 35 || z == 53) most = 7;
                int total = degree[j];
                for (auto [c, l] : next[j]) total += extra[l];
                if (total < most && extra[k] == 0) { extra[k]++; left[i]--; break; }
            }
        }
    }
    for (size_t k = 0; k < m.bonds.size(); k++) if (open[k]) m.bonds[k].order = uint8_t(1 + std::min(extra[k], 2));
    for (Bond& b : m.bonds) if (b.order == 4) b.order = 1;
}

// MARK: helices and strands from the distances between C-alphas (the criteria of TM-align's make_sec, Zhang and
// Skolnick 2005), for files without HELIX and SHEET records

void assignFold(Molecule& m) {
    const int n = int(m.residues.size());
    const auto ca = [&](int r) { return m.atoms[m.residues[r].ca].p; };
    std::vector<Fold> fold(n, Fold::loop);
    for (int r = 2; r + 2 < n; r++) {
        bool whole = true;
        for (int k = r - 2; k <= r + 2; k++) whole = whole && m.residues[k].kind == Polymer::protein && m.residues[k].ca >= 0 && m.residues[k].chainIndex == m.residues[r].chainIndex;
        if (!whole) continue;
        const float d13 = length(ca(r - 2) - ca(r)), d14 = length(ca(r - 2) - ca(r + 1)), d15 = length(ca(r - 2) - ca(r + 2));
        const float d24 = length(ca(r - 1) - ca(r + 1)), d25 = length(ca(r - 1) - ca(r + 2)), d35 = length(ca(r) - ca(r + 2));
        const auto near = [](float d, float ideal, float by) { return std::fabs(d - ideal) < by; };
        if (near(d15, 6.37f, 2.1f) && near(d14, 5.18f, 2.1f) && near(d25, 5.18f, 2.1f) && near(d13, 5.45f, 2.1f) && near(d24, 5.45f, 2.1f) && near(d35, 5.45f, 2.1f)) fold[r] = Fold::helix;
        else if (near(d15, 13, 1.42f) && near(d14, 10.4f, 1.42f) && near(d25, 10.4f, 1.42f) && near(d13, 6.1f, 1.42f) && near(d24, 6.1f, 1.42f) && near(d35, 6.1f, 1.42f)) fold[r] = Fold::strand;
    }
    // Short pieces are noise: a helix has at least four residues, a strand three.
    for (int r = 0; r < n;) {
        int e = r;
        while (e < n && fold[e] == fold[r] && m.residues[e].chainIndex == m.residues[r].chainIndex) e++;
        if ((fold[r] == Fold::helix && e - r < 4) || (fold[r] == Fold::strand && e - r < 3)) std::fill(fold.begin() + r, fold.begin() + e, Fold::loop);
        r = e;
    }
    for (int r = 0; r < n; r++) m.residues[r].fold = fold[r];
}

}  // namespace vv
