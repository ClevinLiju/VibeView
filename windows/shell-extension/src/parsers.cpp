// Small readers for the formats VibeView opens by their own extension. Each reads the first structure of a file. They
// work on a byte range that need not end in a zero, check every field, and allocate by what the text can hold, never by
// a count that the file states.
#include "model.h"
#include <algorithm>
#include <charconv>
#include <climits>
#include <cstdlib>
#include <unordered_map>

namespace vv {
namespace {

using View = std::string_view;
constexpr double kBohr = 0.529177210903;             // angstrom, CODATA 2018 (as in MolIO)

bool blank(char c) { return c == ' ' || c == '\t' || c == '\v' || c == '\f'; }
bool digit(char c) { return c >= '0' && c <= '9'; }
char lower(char c) { return c >= 'A' && c <= 'Z' ? char(c + 32) : c; }

View trim(View s) {
    while (!s.empty() && (blank(s.front()) || s.front() == '\r' || s.front() == '\n')) s.remove_prefix(1);
    while (!s.empty() && (blank(s.back()) || s.back() == '\r' || s.back() == '\n')) s.remove_suffix(1);
    return s;
}
bool same(View a, View b) {                          // ASCII, any case
    if (a.size() != b.size()) return false;
    for (size_t i = 0; i < a.size(); i++) if (lower(a[i]) != lower(b[i])) return false;
    return true;
}
bool starts(View s, View p) { return s.size() >= p.size() && s.substr(0, p.size()) == p; }
bool startsAny(View s, View p) { return s.size() >= p.size() && same(s.substr(0, p.size()), p); }
View column(View s, size_t from, size_t count) { return from < s.size() ? trim(s.substr(from, count)) : View(); }
bool contains(View s, View p) { return s.find(p) != View::npos; }

/// Lines ending in \n, \r\n or \r.
struct Lines {
    View rest;
    explicit Lines(View t) : rest(t) {}
    bool next(View& line) {
        if (rest.empty()) return false;
        size_t i = 0;
        const char* p = rest.data();
        const size_t n = rest.size();
        while (i < n && p[i] != '\n' && p[i] != '\r') i++;
        line = rest.substr(0, i);
        if (i < n) i += (p[i] == '\r' && i + 1 < n && p[i + 1] == '\n') ? 2 : 1;
        rest.remove_prefix(i);
        return true;
    }
};

/// The first `max` fields of a line; returns how many there are.
int split(View s, View* out, int max, bool commas = false) {
    int n = 0;
    size_t i = 0;
    const auto gap = [&](char c) { return blank(c) || c == '\r' || c == '\n' || (commas && c == ','); };
    while (n < max) {
        while (i < s.size() && gap(s[i])) i++;
        if (i >= s.size()) break;
        const size_t b = i;
        while (i < s.size() && !gap(s[i])) i++;
        out[n++] = s.substr(b, i - b);
    }
    return n;
}

/// A decimal number, with Fortran's D exponents and a leading plus. Not NaN, not infinite.
bool number(View s, double& v) {
    if (!s.empty() && s[0] == '+') s.remove_prefix(1);
    if (s.empty() || s.size() > 60) return false;
    char b[64];
    for (size_t i = 0; i < s.size(); i++) b[i] = (s[i] == 'd' || s[i] == 'D') ? 'e' : s[i];
    const auto r = std::from_chars(b, b + s.size(), v);
    return r.ec == std::errc() && r.ptr == b + s.size() && std::isfinite(v);
}
bool integer(View s, long& v) {
    if (!s.empty() && s[0] == '+') s.remove_prefix(1);
    if (s.empty()) return false;
    const auto r = std::from_chars(s.data(), s.data() + s.size(), v);
    return r.ec == std::errc() && r.ptr == s.data() + s.size();
}
bool isInteger(View s) { long v; return integer(s, v); }
bool isNumber(View s) { double v; return number(s, v); }

/// Room for the atoms a file states, as far as its text can hold them.
void reserveAtoms(Molecule& m, long stated, size_t textBytes, size_t bytesEach) {
    if (stated > 0) m.atoms.reserve(std::min({size_t(stated), textBytes / bytesEach + 1, kMaxAtoms}));
}

/// Appends an atom. An atom without a usable position keeps its number (bonds count by it) but is not drawn.
/// False when there are too many.
bool add(Molecule& m, int z, double x, double y, double zz) {
    if (m.atoms.size() >= kMaxAtoms) { m.truncated = true; return false; }
    Atom a;
    a.z = uint8_t(z > 0 && z < 119 ? z : 0);
    if (std::fabs(x) <= kMaxCoordinate && std::fabs(y) <= kMaxCoordinate && std::fabs(zz) <= kMaxCoordinate) a.p = {float(x), float(y), float(zz)};
    else a.hidden = true;                            // also NaN
    if (a.z == 0) a.hidden = true;
    m.atoms.push_back(a);
    return true;
}
void addBond(Molecule& m, long a, long b, int order) {
    const long n = long(m.atoms.size());
    if (a < 0 || b < 0 || a >= n || b >= n || a == b || m.bonds.size() >= kMaxBonds) return;
    m.bonds.push_back({int32_t(std::min(a, b)), int32_t(std::max(a, b)), uint8_t(order >= 1 && order <= 4 ? order : 1)});
}

struct Reader { Molecule& m; View text; bool complete; const Deadline& deadline;
    /// The text ended too early: with the whole file here that is an error, otherwise more of it may help.
    ParseResult cut() const { return complete ? ParseResult::failed : ParseResult::needMore; }
    bool late(size_t n) const { return (n & 0x3FFF) == 0 && deadline.passed(); }
};

// MARK: cells

double determinant(const double c[3][3]) {
    return c[0][0] * (c[1][1] * c[2][2] - c[1][2] * c[2][1]) - c[0][1] * (c[1][0] * c[2][2] - c[1][2] * c[2][0]) + c[0][2] * (c[1][0] * c[2][1] - c[1][1] * c[2][0]);
}
bool setCell(Molecule& m, const double c[3][3]) {
    for (int i = 0; i < 3; i++) for (int k = 0; k < 3; k++) if (!(std::fabs(c[i][k]) < 1e4)) return false;
    if (std::fabs(determinant(c)) < 1e-3) return false;
    for (int i = 0; i < 3; i++) m.cell[i] = {float(c[i][0]), float(c[i][1]), float(c[i][2])};
    m.hasCell = true;
    return true;
}

/// Lattice="ax ay az bx by bz cx cy cz" in the comment line of an extended XYZ file.
void latticeOfComment(Molecule& m, View comment) {
    size_t i = 0;
    for (; i + 9 <= comment.size(); i++) if (startsAny(comment.substr(i), "lattice=\"")) break;
    if (i + 9 > comment.size()) return;
    View s = comment.substr(i + 9);
    s = s.substr(0, s.find('"'));
    View f[9];
    double c[3][3];
    if (split(s, f, 9) != 9) return;
    for (int k = 0; k < 9; k++) if (!number(f[k], c[k / 3][k % 3])) return;
    setCell(m, c);
}

// MARK: XYZ

ParseResult xyz(const Reader& r) {
    Lines lines(r.text);
    View line, f[4];
    do { if (!lines.next(line)) return r.cut(); } while (trim(line).empty());
    long n;
    if (split(line, f, 1) != 1 || !integer(f[0], n) || n <= 0) return ParseResult::failed;
    if (!lines.next(line)) return r.cut();
    r.m.title = std::string(trim(line).substr(0, 500));
    r.m.format = "XYZ";
    latticeOfComment(r.m, line);
    reserveAtoms(r.m, n, lines.rest.size(), 8);
    for (long k = 0; k < n; k++) {
        if (r.late(size_t(k))) return ParseResult::failed;
        if (!lines.next(line)) return r.cut();
        if (!r.complete && lines.rest.empty()) return ParseResult::needMore;        // perhaps half a line
        double x, y, z;
        if (split(line, f, 4) < 4) return ParseResult::failed;
        const int e = elementOfLabel(f[0]);
        if (e < 0 || !number(f[1], x) || !number(f[2], y) || !number(f[3], z)) return ParseResult::failed;
        if (!add(r.m, e, x, y, z)) return ParseResult::ok;
    }
    r.m.more = !trim(lines.rest.substr(0, 4096)).empty();
    return ParseResult::ok;
}

// MARK: MDL molfile and SD file

ParseResult molV3000(const Reader& r, Lines lines) {
    View line, f[16];
    std::unordered_map<long, int> index;
    enum { none, atoms, bonds } part = none;
    size_t count = 0;
    while (lines.next(line)) {
        if (r.late(++count)) return ParseResult::failed;
        if (!r.complete && lines.rest.empty()) return ParseResult::needMore;
        const int n = split(line, f, 16);
        if (n >= 2 && f[0] == "M" && f[1] == "END") { r.m.more = contains(lines.rest.substr(0, 1 << 16), "$$$$\n") && lines.rest.size() > 64; return ParseResult::ok; }
        if (n < 3 || f[0] != "M" || f[1] != "V30") continue;
        if (f[2] == "BEGIN" && n > 3) { part = f[3] == "ATOM" ? atoms : f[3] == "BOND" ? bonds : none; continue; }
        if (f[2] == "END") { part = none; continue; }
        if (part == atoms && n >= 7) {
            long id; double x, y, z;
            if (!integer(f[2], id) || !number(f[4], x) || !number(f[5], y) || !number(f[6], z)) return ParseResult::failed;
            const int e = elementOfLabel(f[3]);
            index[id] = int(r.m.atoms.size());
            if (!add(r.m, e < 0 ? 0 : e, x, y, z)) return ParseResult::ok;
        } else if (part == bonds && n >= 6) {
            long type, a, b;
            if (!integer(f[3], type) || !integer(f[4], a) || !integer(f[5], b)) return ParseResult::failed;
            const auto ia = index.find(a), ib = index.find(b);
            if (ia != index.end() && ib != index.end()) addBond(r.m, ia->second, ib->second, int(std::clamp(type, 1L, 4L)));
        }
    }
    return r.cut();
}

ParseResult mol(const Reader& r) {
    Lines lines(r.text);
    View line, counts;
    if (!lines.next(line)) return r.cut();
    r.m.title = std::string(trim(line).substr(0, 500));
    if (!lines.next(line) || !lines.next(line) || !lines.next(counts)) return r.cut();
    r.m.format = "MDL Molfile";
    r.m.bondsGiven = true;
    if (contains(counts, "V3000")) return molV3000(r, lines);
    long n, nb;
    if (!integer(column(counts, 0, 3), n) || !integer(column(counts, 3, 3), nb) || n < 0 || nb < 0) return ParseResult::failed;
    for (long k = 0; k < n; k++) {
        if (!lines.next(line)) return r.cut();
        if (!r.complete && lines.rest.empty()) return ParseResult::needMore;
        double x, y, z;
        View symbol = column(line, 31, 3);
        if (!number(column(line, 0, 10), x) || !number(column(line, 10, 10), y) || !number(column(line, 20, 10), z) || symbol.empty()) {
            View f[4];                               // written with free spacing
            if (split(line, f, 4) < 4 || !number(f[0], x) || !number(f[1], y) || !number(f[2], z)) return ParseResult::failed;
            symbol = f[3];
        }
        const int e = elementOfLabel(symbol);
        if (!add(r.m, e < 0 ? 0 : e, x, y, z)) return ParseResult::ok;
    }
    for (long k = 0; k < nb; k++) {
        if (!lines.next(line)) return r.cut();
        long a, b, type;
        if (!integer(column(line, 0, 3), a) || !integer(column(line, 3, 3), b) || !integer(column(line, 6, 3), type)) {
            View f[3];
            if (split(line, f, 3) < 3 || !integer(f[0], a) || !integer(f[1], b) || !integer(f[2], type)) return ParseResult::failed;
        }
        addBond(r.m, a - 1, b - 1, int(std::clamp(type, 1L, 4L)));
    }
    const size_t end = lines.rest.substr(0, 1 << 16).find("$$$$");
    r.m.more = end != View::npos && !trim(lines.rest.substr(end + 4, 4096)).empty();
    return r.m.atoms.empty() ? ParseResult::failed : ParseResult::ok;
}

// MARK: Tripos MOL2

ParseResult mol2(const Reader& r) {
    Lines lines(r.text);
    View line, f[8];
    enum { none, head, atoms, bonds } part = none;
    std::unordered_map<long, int> index;
    size_t count = 0;
    int molecules = 0;
    r.m.format = "Tripos MOL2";
    r.m.bondsGiven = true;
    while (lines.next(line)) {
        if (r.late(++count)) return ParseResult::failed;
        if (!r.complete && lines.rest.empty()) return ParseResult::needMore;
        if (starts(line, "@<TRIPOS>")) {
            const View s = trim(line.substr(9));
            if (s == "MOLECULE" && ++molecules > 1) { r.m.more = true; break; }
            part = s == "MOLECULE" ? head : s == "ATOM" ? atoms : s == "BOND" ? bonds : none;
            continue;
        }
        if (part == head) { r.m.title = std::string(trim(line).substr(0, 500)); part = none; continue; }
        if (part == atoms) {
            const int n = split(line, f, 6);
            if (n == 0) continue;
            long id; double x, y, z;
            if (n < 6 || !integer(f[0], id) || !number(f[2], x) || !number(f[3], y) || !number(f[4], z)) return ParseResult::failed;
            const int e = elementExact(f[5].substr(0, f[5].find('.')));      // "C.ar"
            index[id] = int(r.m.atoms.size());
            if (!add(r.m, e < 0 ? 0 : e, x, y, z)) break;
        } else if (part == bonds) {
            long a, b;
            if (split(line, f, 4) < 4 || !integer(f[1], a) || !integer(f[2], b)) continue;
            const auto ia = index.find(a), ib = index.find(b);
            if (ia != index.end() && ib != index.end()) addBond(r.m, ia->second, ib->second, f[3] == "ar" ? 4 : f[3] == "2" ? 2 : f[3] == "3" ? 3 : 1);
        }
    }
    return r.m.atoms.empty() ? r.cut() : ParseResult::ok;
}

// MARK: CML (a scan over the tags: names, attributes and the text of <name>)

std::string unescaped(View s) {
    std::string out;
    for (size_t i = 0; i < s.size(); i++) {
        if (s[i] == '&') {
            static const std::pair<View, char> names[] = {{"&lt;", '<'}, {"&gt;", '>'}, {"&amp;", '&'}, {"&quot;", '"'}, {"&apos;", '\''}};
            bool hit = false;
            for (auto& [n, c] : names) if (starts(s.substr(i), n)) { out += c; i += n.size() - 1; hit = true; break; }
            if (hit) continue;
        }
        out += s[i];
    }
    return out;
}

struct Tag {
    View name;                                       // without a namespace prefix; "/molecule" for an end tag
    std::vector<std::pair<View, View>> attributes;
    View get(View key) const { for (auto& [k, v] : attributes) if (k == key) return v; return {}; }
};

/// The next tag from `i` on; `i` moves behind it. False at the end, or at a tag that is cut off.
bool nextTag(View s, size_t& i, Tag& tag) {
    for (;;) {
        i = s.find('<', i);
        if (i == View::npos) { i = s.size(); return false; }
        if (starts(s.substr(i), "<!--")) {
            const size_t e = s.find("-->", i + 4);
            if (e == View::npos) { i = s.size(); return false; }
            i = e + 3; continue;
        }
        if (i + 1 < s.size() && (s[i + 1] == '?' || s[i + 1] == '!')) {
            const size_t e = s.find('>', i);
            if (e == View::npos) { i = s.size(); return false; }
            i = e + 1; continue;
        }
        break;
    }
    const auto space = [](char c) { return blank(c) || c == '\r' || c == '\n'; };
    const auto word = [&](size_t& k) { const size_t b = k; while (k < s.size() && !space(s[k]) && s[k] != '>' && s[k] != '=' && !(s[k] == '/' && k > b)) k++; return s.substr(b, k - b); };
    i++;
    const bool closing = i < s.size() && s[i] == '/';
    const size_t slash = i;
    View name = word(i);
    if (closing && name.size() <= 1) { i = slash + 1; const View rest = word(i); name = s.substr(slash, 1 + rest.size()); }
    const size_t colon = name.find(':');
    static const View closedMolecule = "/molecule";
    if (colon != View::npos) name = closing ? (name.substr(colon + 1) == "molecule" ? closedMolecule : View("/")) : name.substr(colon + 1);
    tag.name = name;
    tag.attributes.clear();
    while (i < s.size()) {
        while (i < s.size() && (space(s[i]) || s[i] == '/')) i++;
        if (i >= s.size()) return false;
        if (s[i] == '>') { i++; return true; }
        const size_t before = i;
        View key = word(i);
        if (const size_t c = key.find(':'); c != View::npos) key = key.substr(c + 1);
        while (i < s.size() && space(s[i])) i++;
        if (i < s.size() && s[i] == '=') {
            i++;
            while (i < s.size() && space(s[i])) i++;
            if (i >= s.size()) return false;
            const char q = s[i];
            if (q == '"' || q == '\'') {
                const size_t e = s.find(q, i + 1);
                if (e == View::npos) { i = s.size(); return false; }
                if (tag.attributes.size() < 64) tag.attributes.push_back({key, s.substr(i + 1, e - i - 1)});
                i = e + 1;
            } else { const View v = word(i); if (tag.attributes.size() < 64) tag.attributes.push_back({key, v}); }
        }
        if (i == before) i++;                        // always forward
    }
    return false;
}

std::vector<View> words(View s) {
    std::vector<View> out;
    View f[1];
    while (split(s, f, 1) == 1 && out.size() <= kMaxAtoms) { out.push_back(f[0]); s = s.substr(size_t(f[0].data() - s.data()) + f[0].size()); }
    return out;
}

int cmlOrder(View o) {
    if (o == "2" || same(o, "D")) return 2;
    if (o == "3" || same(o, "T")) return 3;
    if (same(o, "A") || o == "1.5") return 4;
    return 1;
}

ParseResult cml(const Reader& r) {
    size_t i = 0, count = 0;
    Tag tag;
    std::unordered_map<View, int> index;
    bool inside = false;
    int depth = 0;
    r.m.format = "CML";
    r.m.bondsGiven = true;
    const auto coordinate = [](View a, View b, double& v) { return number(trim(a), v) || number(trim(b), v); };
    while (nextTag(r.text, i, tag)) {
        if (r.late(++count)) return ParseResult::failed;
        if (tag.name == "molecule") {
            if (inside && !r.m.atoms.empty()) depth++;
            if (!inside) { inside = true; r.m.title = unescaped(tag.get("title").substr(0, 500)); }
        } else if (tag.name == "/molecule") {
            if (depth > 0) { depth--; continue; }
            if (!r.m.atoms.empty()) {
                r.m.more = r.text.find("molecule", i) != View::npos;
                return ParseResult::ok;
            }
        } else if (tag.name == "name" && r.m.title.empty()) {
            const size_t e = r.text.find('<', i);
            if (e != View::npos) r.m.title = unescaped(trim(r.text.substr(i, std::min<size_t>(e - i, 500))));
        } else if (tag.name == "atom") {
            double x = 0, y = 0, z = 0;
            const int e = elementExact(tag.get("elementType"));
            const bool placed = coordinate(tag.get("x3"), tag.get("x2"), x) && coordinate(tag.get("y3"), tag.get("y2"), y);
            if (!number(trim(tag.get("z3")), z)) z = 0;
            index[tag.get("id")] = int(r.m.atoms.size());
            if (!add(r.m, placed && e > 0 ? e : 0, x, y, z)) return ParseResult::ok;
        } else if (tag.name == "atomArray" && !(tag.get("elementType")).empty()) {
            const auto el = words(tag.get("elementType")), id = words(tag.get("atomID"));
            auto xs = words(tag.get("x3")), ys = words(tag.get("y3"));
            const auto zs = words(tag.get("z3"));
            if (xs.empty()) { xs = words(tag.get("x2")); ys = words(tag.get("y2")); }
            if (xs.size() < el.size() || ys.size() < el.size()) return ParseResult::failed;
            for (size_t k = 0; k < el.size(); k++) {
                double x, y, z = 0;
                if (!number(xs[k], x) || !number(ys[k], y)) return ParseResult::failed;
                if (k < zs.size()) number(zs[k], z);
                if (k < id.size()) index[id[k]] = int(r.m.atoms.size());
                if (!add(r.m, std::max(0, elementExact(el[k])), x, y, z)) return ParseResult::ok;
            }
        } else if (tag.name == "bond") {
            View f[2];
            if (split(tag.get("atomRefs2"), f, 2) == 2) {
                const auto a = index.find(f[0]), b = index.find(f[1]);
                if (a != index.end() && b != index.end()) addBond(r.m, a->second, b->second, cmlOrder(trim(tag.get("order"))));
            }
        } else if (tag.name == "bondArray" && !(tag.get("atomRef1")).empty()) {
            const auto a = words(tag.get("atomRef1")), b = words(tag.get("atomRef2")), o = words(tag.get("order"));
            for (size_t k = 0; k < a.size() && k < b.size(); k++) {
                const auto ia = index.find(a[k]), ib = index.find(b[k]);
                if (ia != index.end() && ib != index.end()) addBond(r.m, ia->second, ib->second, k < o.size() ? cmlOrder(o[k]) : 1);
            }
        }
    }
    if (!r.complete) return ParseResult::needMore;
    return r.m.atoms.empty() ? ParseResult::failed : ParseResult::ok;
}

// MARK: Gaussian input (Cartesian or Z-matrix, connectivity)

/// Fields between blanks and commas, except inside brackets: "C(PDBName=CA,ResNum=1) 0 1.0 2.0 3.0".
int inputFields(View s, View* out, int max) {
    s = s.substr(0, s.find('!'));
    int n = 0, depth = 0;
    size_t begin = View::npos;
    for (size_t i = 0; i <= s.size(); i++) {
        const char c = i < s.size() ? s[i] : ' ';
        if (c == '(') depth++; else if (c == ')') depth = std::max(0, depth - 1);
        const bool gap = i == s.size() || (depth == 0 && (blank(c) || c == ','));
        if (!gap && begin == View::npos) begin = i;
        if (gap && begin != View::npos) { if (n == max) return n; out[n++] = s.substr(begin, i - begin); begin = View::npos; }
    }
    return n;
}

struct ZRow { int z; View ref[3], value[3]; bool cartesian; };

ParseResult gaussianInput(const Reader& r) {
    Lines lines(r.text);
    View line, f[12];
    bool connectivity = false, route = false;
    r.m.format = "Gaussian input";
    while (lines.next(line)) {                       // link 0 lines and the route section
        const View t = trim(line);
        if (!route) { if (t.empty() || t[0] == '%' || t[0] == '!') continue; if (t[0] != '#') return ParseResult::failed; route = true; }
        if (t.empty()) break;
        for (size_t i = 0; i < t.size(); i++) if (startsAny(t.substr(i), "connectivity")) connectivity = true;
    }
    if (!route) return r.cut();
    while (lines.next(line) && !trim(line).empty()) if (r.m.title.size() < 500) r.m.title += (r.m.title.empty() ? "" : " ") + std::string(trim(line).substr(0, 500));
    if (!lines.next(line)) return r.cut();           // charge and multiplicity
    if (inputFields(line, f, 2) < 2 || !isInteger(f[0]) || !isInteger(f[1])) return ParseResult::failed;

    std::vector<ZRow> rows;
    std::unordered_map<View, int> labels;
    bool internal = false;
    const auto layer = [](View s) { return s.size() == 1 && (lower(s[0]) == 'h' || lower(s[0]) == 'm' || lower(s[0]) == 'l'); };
    while (lines.next(line)) {
        if (!r.complete && lines.rest.empty()) return ParseResult::needMore;
        if (trim(line).empty()) break;
        const int n = inputFields(line, f, 12);
        if (n == 0) continue;
        if (rows.size() >= kMaxAtoms) { r.m.truncated = true; break; }
        ZRow row{};
        row.z = elementOfLabel(f[0]);
        if (row.z < 0) return ParseResult::failed;
        int at = -1;                                 // where the Cartesian coordinates start
        if (n >= 5 && layer(f[4])) at = 1;
        else if (n >= 5 && (f[1] == "0" || f[1] == "-1") && (n == 5 || layer(f[5]))) at = 2;
        else if (n == 4) at = 1;
        if (at > 0) { row.cartesian = true; for (int k = 0; k < 3; k++) row.value[k] = f[at + k]; }
        else {
            const int need = int(std::min<size_t>(rows.size(), 3));
            if (n < 1 + 2 * need) return ParseResult::failed;
            for (int k = 0; k < need; k++) { row.ref[k] = f[1 + 2 * k]; row.value[k] = f[2 + 2 * k]; }
            internal = true;
        }
        labels.insert({f[0], int(rows.size())});
        rows.push_back(row);
    }
    // Variables of a Z-matrix: "r1=1.45", "r1 1.45", under "Variables:" and "Constants:".
    std::unordered_map<View, double> variables;
    const auto known = [&](View s, double& v) {
        if (number(s, v)) return true;
        const bool minus = !s.empty() && s[0] == '-';
        if (minus || (!s.empty() && s[0] == '+')) s.remove_prefix(1);
        const auto i = variables.find(s);
        if (i == variables.end()) return false;
        v = minus ? -i->second : i->second;
        return true;
    };
    bool names = internal;
    for (const ZRow& row : rows) if (row.cartesian) for (View v : row.value) names = names || !isNumber(v);
    if (names) {
        Lines ahead = lines;
        while (ahead.next(line)) {
            View t = trim(line.substr(0, line.find('!')));
            if (t.empty() || startsAny(t, "variables") || startsAny(t, "constants")) { lines = ahead; continue; }
            if (startsAny(t, "--link1--")) break;
            const size_t eq = t.find('=');
            View key, value;
            View g[2];
            if (eq != View::npos) { key = trim(t.substr(0, eq)); if (split(t.substr(eq + 1), g, 1)) value = g[0]; }
            else if (split(t, g, 2) == 2) { key = g[0]; value = g[1]; }
            double v;
            if (key.empty() || digit(key[0]) || !number(value, v) || variables.size() > kMaxAtoms) break;
            variables[key] = v;
            lines = ahead;
        }
    }
    // Positions, dummy atoms ("X") included: later rows refer to them.
    struct D { double x, y, z; };
    const auto sub = [](D a, D b) { return D{a.x - b.x, a.y - b.y, a.z - b.z}; };
    const auto crossD = [](D a, D b) { return D{a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}; };
    const auto norm = [](D a) { const double l = std::sqrt(a.x * a.x + a.y * a.y + a.z * a.z); return l > 1e-9 ? D{a.x / l, a.y / l, a.z / l} : D{0, 0, 0}; };
    std::vector<D> pos;
    std::vector<int> atomOf(rows.size(), -1);
    pos.reserve(rows.size());
    constexpr double deg = 3.14159265358979323846 / 180;
    for (size_t k = 0; k < rows.size(); k++) {
        const ZRow& row = rows[k];
        double v[3] = {0, 0, 0};
        D p{0, 0, 0};
        if (row.cartesian) {
            for (int j = 0; j < 3; j++) if (!known(row.value[j], v[j])) return ParseResult::failed;
            p = {v[0], v[1], v[2]};
        } else {
            const int need = int(std::min<size_t>(k, 3));
            size_t ref[3] = {0, 0, 0};
            for (int j = 0; j < need; j++) {
                long id;
                if (integer(row.ref[j], id)) { if (id < 1 || size_t(id) > k) return ParseResult::failed; ref[j] = size_t(id - 1); }
                else { const auto i = labels.find(row.ref[j]); if (i == labels.end() || size_t(i->second) >= k) return ParseResult::failed; ref[j] = size_t(i->second); }
                if (!known(row.value[j], v[j])) return ParseResult::failed;
            }
            if (need >= 1) {
                const D a = pos[ref[0]];
                if (need == 1) p = {a.x, a.y, a.z + v[0]};
                else {
                    const D b = pos[ref[1]];
                    const D ab = norm(sub(b, a));
                    D side;                          // across a-b, in the plane of the dihedral's third atom
                    D c = need == 3 ? pos[ref[2]] : D{b.x + 1, b.y, b.z};
                    D nrm = norm(crossD(ab, sub(c, b)));
                    if (nrm.x == 0 && nrm.y == 0 && nrm.z == 0) { c = {b.x, b.y + 1, b.z}; nrm = norm(crossD(ab, sub(c, b))); }
                    side = crossD(nrm, ab);          // from the axis towards c
                    const double th = v[1] * deg, ph = need == 3 ? v[2] * deg : 0;
                    const double s = std::sin(th), ct = std::cos(th);
                    // (b - a) x (c - b) = nrm; a positive dihedral turns clockwise looking from a to b.
                    p.x = a.x + v[0] * (ct * ab.x + s * (std::cos(ph) * side.x - std::sin(ph) * nrm.x));
                    p.y = a.y + v[0] * (ct * ab.y + s * (std::cos(ph) * side.y - std::sin(ph) * nrm.y));
                    p.z = a.z + v[0] * (ct * ab.z + s * (std::cos(ph) * side.z - std::sin(ph) * nrm.z));
                }
            }
        }
        pos.push_back(p);
        atomOf[k] = int(r.m.atoms.size());
        if (!add(r.m, row.z, p.x, p.y, p.z)) break;
    }
    if (r.m.atoms.empty()) return ParseResult::failed;
    if (connectivity) {
        std::vector<Bond> none;
        bool started = false;
        while (lines.next(line)) {
            if (trim(line).empty()) { if (started) break; continue; }
            View g[24];
            const int n = split(line, g, 24);
            long a, b; double o;
            if (!integer(g[0], a) || a < 1 || size_t(a) > rows.size()) break;
            started = true;
            for (int k = 1; k + 1 < n; k += 2)
                if (integer(g[k], b) && b >= 1 && size_t(b) <= rows.size() && number(g[k + 1], o)) addBond(r.m, atomOf[a - 1], atomOf[b - 1], o == 1.5 ? 4 : o == 2 ? 2 : o == 3 ? 3 : 1);
        }
        if (started) r.m.bondsGiven = true;
        else if (!r.complete) return ParseResult::needMore;
    }
    return ParseResult::ok;
}

// MARK: Gaussian cube

ParseResult cube(const Reader& r) {
    Lines lines(r.text);
    View line, f[5];
    if (!lines.next(line)) return r.cut();
    r.m.title = std::string(trim(line).substr(0, 500));
    if (!lines.next(line) || !lines.next(line)) return r.cut();
    r.m.format = "Gaussian cube";
    long n, grid = 0;
    double x, y, z;
    if (split(line, f, 4) < 4 || !integer(f[0], n) || !number(f[1], x) || !number(f[2], y) || !number(f[3], z) || n == LONG_MIN) return ParseResult::failed;
    n = std::labs(n);                                // negative: orbitals follow
    double unit = kBohr;
    for (int k = 0; k < 3; k++) {
        if (!lines.next(line)) return r.cut();
        if (split(line, f, 4) < 4 || !integer(f[0], grid) || !number(f[1], x) || !number(f[2], y) || !number(f[3], z)) return ParseResult::failed;
        if (k == 0 && grid < 0) unit = 1;            // negative counts: angstrom (MolIO CubeFile.swift)
    }
    reserveAtoms(r.m, n, lines.rest.size(), 10);
    for (long k = 0; k < n; k++) {
        if (r.late(size_t(k))) return ParseResult::failed;
        if (!lines.next(line)) return r.cut();
        if (!r.complete && lines.rest.empty()) return ParseResult::needMore;
        long e;
        if (split(line, f, 5) < 5 || !integer(f[0], e) || !number(f[2], x) || !number(f[3], y) || !number(f[4], z)) return ParseResult::failed;
        if (!add(r.m, int(std::clamp(e, 0L, 119L)), x * unit, y * unit, z * unit)) break;
    }
    return r.m.atoms.empty() ? ParseResult::failed : ParseResult::ok;
}

// MARK: Molden

ParseResult molden(const Reader& r) {
    Lines lines(r.text);
    View line, f[6];
    enum { none, title, atoms } part = none;
    double unit = 1;
    r.m.format = "Molden";
    size_t count = 0;
    while (lines.next(line)) {
        if (r.late(++count)) return ParseResult::failed;
        if (!r.complete && lines.rest.empty()) return ParseResult::needMore;
        const View t = trim(line);
        if (!t.empty() && t[0] == '[') {
            if (part == atoms && !r.m.atoms.empty()) return ParseResult::ok;
            if (startsAny(t, "[title]")) part = title;
            else if (startsAny(t, "[atoms]")) {
                part = atoms;
                unit = 1;
                for (size_t i = 7; i + 2 <= t.size(); i++) if (same(t.substr(i, 2), "AU")) unit = kBohr;
            } else part = none;
            continue;
        }
        if (part == title && !t.empty() && r.m.title.empty()) r.m.title = std::string(t.substr(0, 500));
        if (part != atoms || t.empty()) continue;
        long e; double x, y, z;
        if (split(t, f, 6) < 6 || !integer(f[2], e) || !number(f[3], x) || !number(f[4], y) || !number(f[5], z)) return ParseResult::failed;
        if (!add(r.m, int(std::clamp(e, 0L, 119L)), x * unit, y * unit, z * unit)) return ParseResult::ok;
    }
    return r.complete && !r.m.atoms.empty() ? ParseResult::ok : r.cut();
}

// MARK: Gaussian formatted checkpoint

ParseResult fchk(const Reader& r) {
    Lines lines(r.text);
    View line;
    if (!lines.next(line)) return r.cut();
    r.m.title = std::string(trim(line).substr(0, 500));
    r.m.format = "Formatted checkpoint";
    std::vector<long> z;
    std::vector<double> x;
    size_t count = 0;
    while (lines.next(line)) {
        if (r.late(++count)) return ParseResult::failed;
        const bool numbers = starts(line, "Atomic numbers "), xyz = starts(line, "Current cartesian coordinates ");
        if (!numbers && !xyz) continue;
        const size_t eq = line.find("N=");
        long n;
        if (eq == View::npos || !integer(trim(line.substr(eq + 2)), n) || n <= 0) return ParseResult::failed;
        size_t want = std::min(size_t(n), kMaxAtoms * (xyz ? 3 : 1));
        View f[8];
        while (want > 0) {
            if (!lines.next(line)) return r.cut();
            if (!r.complete && lines.rest.empty()) return ParseResult::needMore;
            const int k = split(line, f, 8);
            if (k == 0) return ParseResult::failed;
            for (int i = 0; i < k && want > 0; i++, want--) {
                long e; double v;
                if (xyz) { if (!number(f[i], v)) return ParseResult::failed; x.push_back(v); }
                else { if (!integer(f[i], e)) return ParseResult::failed; z.push_back(e); }
            }
            if (r.late(++count)) return ParseResult::failed;
        }
        if (xyz) break;
    }
    if (z.empty() || x.size() < 3 * z.size()) return r.cut();
    for (size_t i = 0; i < z.size(); i++) if (!add(r.m, int(std::clamp(z[i], 0L, 119L)), x[3 * i] * kBohr, x[3 * i + 1] * kBohr, x[3 * i + 2] * kBohr)) break;
    return ParseResult::ok;
}

// MARK: AIM wavefunctions

ParseResult wfn(const Reader& r) {
    Lines lines(r.text);
    View line, f[3];
    if (!lines.next(line)) return r.cut();
    r.m.title = std::string(trim(line).substr(0, 500));
    if (!lines.next(line)) return r.cut();
    r.m.format = "AIM wavefunction";
    while (lines.next(line)) {
        if (!r.complete && lines.rest.empty()) return ParseResult::needMore;
        const size_t centre = line.find("(CENTRE"), charge = line.find("CHARGE");
        if (centre == View::npos || charge == View::npos) break;
        const size_t close = line.find(')', centre);
        double x, y, z, q = 0;
        if (close == View::npos || close > charge) return ParseResult::failed;
        const View body = line.substr(close + 1, charge - close - 1);
        if (!(number(column(line, 24, 12), x) && number(column(line, 36, 12), y) && number(column(line, 48, 12), z)) &&
            !(split(body, f, 3) == 3 && number(f[0], x) && number(f[1], y) && number(f[2], z))) return ParseResult::failed;
        if (const size_t eq = line.find('=', charge); eq != View::npos) number(trim(line.substr(eq + 1)), q);
        int e = split(line, f, 1) == 1 ? elementOfLabel(f[0]) : -1;
        if (e <= 0) e = q > 0 && q < 119 ? int(q + 0.5) : 0;
        if (!add(r.m, e, x * kBohr, y * kBohr, z * kBohr)) break;
    }
    return r.m.atoms.empty() ? r.cut() : ParseResult::ok;
}

ParseResult wfx(const Reader& r) {
    const auto section = [&](View name, View& body) {
        const std::string open = "<" + std::string(name) + ">", close = "</" + std::string(name) + ">";
        const size_t b = r.text.find(open);
        if (b == View::npos) return false;
        const size_t e = r.text.find(close, b);
        if (e == View::npos) return false;
        body = r.text.substr(b + open.size(), e - b - open.size());
        return true;
    };
    View title, z, x;
    if (!section("Atomic Numbers", z) || !section("Nuclear Cartesian Coordinates", x)) return r.cut();
    if (section("Title", title)) r.m.title = std::string(trim(title).substr(0, 500));
    r.m.format = "AIM wavefunction";
    const auto numbers = words(z);
    View f[3];
    for (View n : numbers) {
        long e; double p[3];
        if (!integer(n, e) || split(x, f, 3) != 3) return ParseResult::failed;
        for (int k = 0; k < 3; k++) if (!number(f[k], p[k])) return ParseResult::failed;
        x = x.substr(size_t(f[2].data() - x.data()) + f[2].size());
        if (!add(r.m, int(std::clamp(e, 0L, 119L)), p[0] * kBohr, p[1] * kBohr, p[2] * kBohr)) break;
    }
    return r.m.atoms.empty() ? ParseResult::failed : ParseResult::ok;
}

// MARK: residues of proteins and nucleic acids

bool aminoAcid(View n) {
    static const View names[] = {"ALA", "ARG", "ASN", "ASP", "CYS", "GLN", "GLU", "GLY", "HIS", "ILE", "LEU", "LYS", "MET", "PHE", "PRO", "SER", "THR", "TRP", "TYR", "VAL",
                                 "MSE", "SEC", "PYL", "ASX", "GLX", "HID", "HIE", "HIP", "HSD", "HSE", "HSP", "CYX", "ASH", "GLH", "LYN", "UNK"};
    for (View a : names) if (n == a) return true;
    return false;
}

/// Collects atoms into residues while a file is read, and decides afterwards which ones a ribbon can follow.
struct Residues {
    Molecule& m;
    std::unordered_map<std::string, int> chains;
    char insertion = 0;

    static void copy(char (&to)[8], View from) { const size_t n = std::min<size_t>(from.size(), 7); std::memcpy(to, from.data(), n); to[n] = 0; }

    void place(View residue, View chain, long number, char code, View atom) {
        const int index = int(m.atoms.size()) - 1;
        residue = residue.substr(0, 7); chain = chain.substr(0, 7);
        const int id = int(std::clamp(number, -1000000000L, 1000000000L));
        if (m.residues.empty() || m.residues.back().number != id || insertion != code || View(m.residues.back().chain) != chain || View(m.residues.back().name) != residue) {
            Residue r;
            copy(r.name, residue); copy(r.chain, chain);
            r.number = id;
            r.first = index;
            if (!m.residues.empty() && View(m.residues.back().chain) == chain) r.chainIndex = m.residues.back().chainIndex;
            else r.chainIndex = chains.insert({std::string(chain), int(chains.size())}).first->second;
            insertion = code;
            m.residues.push_back(r);
        }
        Residue& r = m.residues.back();
        r.count++;
        m.atoms[index].residue = int(m.residues.size()) - 1;
        if (m.atoms[index].hidden) return;
        if (atom == "CA" && m.atoms[index].z == 6) r.ca = index;
        else if (atom == "C") r.c = index;
        else if (atom == "N") r.n = index;
        else if (atom == "O") r.o = index;
        else if (atom == "P") r.p = index;
        else if (atom == "C4'" || atom == "C4*") r.c4 = index;
        else if (atom == "C1'" || atom == "C1*") r.c1 = index;
        // The end of the base that pairs: N1 of a purine (it has an N9), N3 of a pyrimidine.
        else if (atom == "N9") { r.purine = true; if (r.base < 0) r.base = index; }
        else if (atom == "N1") r.base = index;
        else if (atom == "N3" && !r.purine) r.base = index;
    }

    void classify() {
        for (Residue& r : m.residues) {
            const View n = r.name;
            if (n == "HOH" || n == "WAT" || n == "DOD" || n == "SOL" || n == "TIP3" || n == "TIP" || n == "H2O" || n == "TP3") r.kind = Polymer::water;
            else if (r.ca >= 0 && ((r.n >= 0 && r.c >= 0) || aminoAcid(n))) r.kind = Polymer::protein;
            else if (r.c4 >= 0 && r.c1 >= 0 && r.base >= 0 && (r.p >= 0 || n.size() <= 3)) r.kind = Polymer::nucleic;
        }
        // An amino acid or nucleotide on its own (a ligand, a free alanine) is drawn as atoms.
        for (size_t i = 0; i < m.residues.size(); i++) {
            Residue& r = m.residues[i];
            if (r.kind != Polymer::protein && r.kind != Polymer::nucleic) continue;
            const auto joined = [&](size_t a, size_t b) {
                const Residue &p = m.residues[a], &q = m.residues[b];
                if (p.kind != q.kind || p.chainIndex != q.chainIndex) return false;
                const int x = p.kind == Polymer::protein ? p.ca : p.c4, y = p.kind == Polymer::protein ? q.ca : q.c4;
                return length(m.atoms[x].p - m.atoms[y].p) < (p.kind == Polymer::protein ? 4.6f : 9.0f);
            };
            if (!(i > 0 && joined(i - 1, i)) && !(i + 1 < m.residues.size() && joined(i, i + 1))) lone.push_back(i);
        }
        for (size_t i : lone) m.residues[i].kind = Polymer::none;
    }
    std::vector<size_t> lone;
};

struct FoldRange { std::string chain; long from, to; Fold fold; };
void applyFold(Molecule& m, const std::vector<FoldRange>& ranges) {
    if (ranges.empty()) return;
    m.foldGiven = true;
    std::unordered_map<std::string, std::vector<const FoldRange*>> byChain;
    for (const FoldRange& f : ranges) byChain[f.chain].push_back(&f);
    size_t budget = 50000000;                        // a made-up file could list millions of overlapping ranges
    for (Residue& r : m.residues) {
        if (r.kind != Polymer::protein) continue;
        const auto it = byChain.find(r.chain);
        if (it == byChain.end()) continue;
        if (budget < it->second.size()) return;
        budget -= it->second.size();
        for (const FoldRange* f : it->second) if (r.number >= f->from && r.number <= f->to) { r.fold = f->fold; if (f->fold == Fold::helix) break; }
    }
}

/// The element of a PDB atom without columns 77-78: one-letter elements start in the second column of the name.
int elementOfAtomName(View raw, View residue, bool hetero) {
    View n = raw;
    const bool shifted = !n.empty() && n[0] == ' ';
    n = trim(n);
    while (!n.empty() && digit(n[0])) n.remove_prefix(1);
    if (n.empty()) return 0;
    if (!hetero || shifted || aminoAcid(residue)) { const int z = elementExact(n.substr(0, 1)); if (z > 0) return z; }
    return std::max(0, elementOfLabel(n));
}

// MARK: PDB and PDBQT

ParseResult pdb(const Reader& r, bool pdbqt) {
    Lines lines(r.text);
    View line;
    Residues residues{r.m};
    std::vector<FoldRange> folds;
    std::unordered_map<long, int> serials;
    std::vector<std::pair<long, long>> links;
    size_t count = 0;
    char alternate = 0;
    View lastResidue;
    std::string id;
    r.m.format = pdbqt ? "AutoDock PDBQT" : "Protein Data Bank";
    bool ended = false;
    while (lines.next(line)) {
        if (r.late(++count)) return ParseResult::failed;
        const bool het = starts(line, "HETATM");
        if (het || starts(line, "ATOM  ")) {
            if (ended) { r.m.more = true; continue; }
            if (line.size() < 54) { if (lines.rest.empty()) break; return ParseResult::failed; }
            double x, y, z;
            if (!number(column(line, 30, 8), x) || !number(column(line, 38, 8), y) || !number(column(line, 46, 8), z)) { x = NAN; y = z = 0; }
            const View resKey = line.substr(17, 10);
            if (resKey != lastResidue) { lastResidue = resKey; alternate = 0; }
            const char alt = line[16];
            if (alt != ' ') { if (!alternate) alternate = alt; if (alt != alternate) continue; }
            const View residue = column(line, 17, 3), rawName = line.substr(12, 4);
            int e = pdbqt ? -1 : elementExact(column(line, 76, 2));
            if (e < 0) e = elementOfAtomName(rawName, residue, het);
            if (!add(r.m, e, x, y, z)) break;
            long serial, number = 0;
            integer(column(line, 22, 4), number);
            if (integer(column(line, 6, 5), serial)) serials.insert({serial, int(r.m.atoms.size()) - 1});
            residues.place(residue, column(line, 20, 2), number, line[26], trim(rawName));
        } else if (starts(line, "ENDMDL")) ended = !r.m.atoms.empty();
        else if (starts(line, "HELIX ")) {
            long a, b;
            if (integer(column(line, 21, 4), a) && integer(column(line, 33, 4), b)) folds.push_back({std::string(column(line, 18, 2)), a, b, Fold::helix});
        } else if (starts(line, "SHEET ")) {
            long a, b;
            if (integer(column(line, 22, 4), a) && integer(column(line, 33, 4), b)) folds.push_back({std::string(column(line, 20, 2)), a, b, Fold::strand});
        } else if (starts(line, "TITLE ")) {
            if (r.m.title.size() < 500) { const View t = column(line, 10, 70); if (!r.m.title.empty() && !t.empty()) r.m.title += ' '; r.m.title += std::string(t); }
        } else if (starts(line, "HEADER")) id = std::string(column(line, 62, 4));
        else if (starts(line, "CONECT") && links.size() < kMaxBonds) {
            long a, b;
            if (!integer(column(line, 6, 5), a)) continue;
            for (size_t c = 11; c + 5 <= 31 && c < line.size(); c += 5) if (integer(column(line, c, 5), b)) links.push_back({a, b});
        }
    }
    if (r.m.atoms.empty() || (!r.complete && !ended && !r.m.truncated)) return r.cut();
    if (!id.empty()) r.m.title = r.m.title.empty() ? id : id + ": " + r.m.title;
    residues.classify();
    applyFold(r.m, folds);
    // CONECT records add the bonds to metals and between odd residues; a bond listed twice is a double bond.
    std::unordered_map<uint64_t, int> times;
    for (auto [a, b] : links) {
        const auto i = serials.find(a), j = serials.find(b);
        if (i != serials.end() && j != serials.end() && i->second != j->second) times[(uint64_t(uint32_t(i->second)) << 32) | uint32_t(j->second)]++;
    }
    for (auto [key, n] : times) {
        const int a = int(key >> 32), b = int(key & 0xFFFFFFFFu);
        if (a < b || !times.count((uint64_t(uint32_t(b)) << 32) | uint32_t(a))) addBond(r.m, a, b, std::min(n, 3));
    }
    return ParseResult::ok;
}

// MARK: GROMACS GRO

ParseResult gro(const Reader& r) {
    Lines lines(r.text);
    View line, f[3];
    if (!lines.next(line)) return r.cut();
    r.m.title = std::string(trim(line).substr(0, 500));
    if (!lines.next(line)) return r.cut();
    long n;
    if (!integer(trim(line), n) || n <= 0) return ParseResult::failed;
    r.m.format = "GROMACS";
    reserveAtoms(r.m, n, lines.rest.size(), 30);
    Residues residues{r.m};
    size_t width = 0;
    for (long k = 0; k < n; k++) {
        if (r.late(size_t(k))) return ParseResult::failed;
        if (!lines.next(line)) return r.cut();
        if (!r.complete && lines.rest.empty()) return ParseResult::needMore;
        if (width == 0) {                            // the column width follows from the distance between the points
            const size_t a = line.find('.', 20), b = a == View::npos ? a : line.find('.', a + 1);
            if (b == View::npos) return ParseResult::failed;
            width = b - a;
        }
        double x, y, z;
        if (!number(column(line, 20, width), x) || !number(column(line, 20 + width, width), y) || !number(column(line, 20 + 2 * width, width), z)) return ParseResult::failed;
        const View residue = column(line, 5, 5), atom = column(line, 10, 5);
        int e;
        if (aminoAcid(residue.substr(0, 3)) || residue == "SOL" || residue == "HOH" || residue == "WAT") e = std::max(0, elementExact(atom.empty() ? View() : atom.substr(digit(atom[0]) ? 1 : 0, 1)));
        else e = std::max(0, elementOfLabel(atom));
        if (!add(r.m, e, x * 10, y * 10, z * 10)) break;
        long number = 0;
        integer(column(line, 0, 5), number);
        residues.place(residue, "", number, ' ', atom);
    }
    if (lines.next(line)) {
        if (!r.complete && lines.rest.empty()) return ParseResult::needMore;        // perhaps half a line
        View b[9];
        const int c = split(line, b, 9);
        double v[9] = {};
        bool good = c == 3 || c == 9;
        for (int k = 0; k < c && good; k++) good = number(b[k], v[k]);
        // v1(x) v2(y) v3(z) v1(y) v1(z) v2(x) v2(z) v3(x) v3(y), in nm
        const double cell[3][3] = {{v[0] * 10, v[3] * 10, v[4] * 10}, {v[5] * 10, v[1] * 10, v[6] * 10}, {v[7] * 10, v[8] * 10, v[2] * 10}};
        if (good) setCell(r.m, cell);
        r.m.more = !trim(lines.rest.substr(0, 4096)).empty();
    }
    residues.classify();
    return ParseResult::ok;
}

// MARK: VASP POSCAR and CONTCAR

ParseResult poscar(const Reader& r) {
    Lines lines(r.text);
    View line, f[16];
    View title;
    if (!lines.next(title) || !lines.next(line)) return r.cut();
    r.m.title = std::string(trim(title).substr(0, 500));
    r.m.format = "VASP structure";
    double s[3] = {1, 1, 1}, c[3][3];
    int n = split(line, f, 3);
    if (n < 1 || !number(f[0], s[0])) return ParseResult::failed;
    if (n >= 3 && number(f[1], s[1]) && number(f[2], s[2])) n = 3; else { n = 1; s[1] = s[2] = s[0]; }
    for (int i = 0; i < 3; i++) {
        if (!lines.next(line)) return r.cut();
        if (split(line, f, 3) < 3) return ParseResult::failed;
        for (int k = 0; k < 3; k++) if (!number(f[k], c[i][k])) return ParseResult::failed;
    }
    if (n == 1 && s[0] < 0) {                        // a negative factor is the volume of the cell
        const double v = std::fabs(determinant(c));
        if (v < 1e-12) return ParseResult::failed;
        s[0] = s[1] = s[2] = std::cbrt(-s[0] / v);
    }
    for (int i = 0; i < 3; i++) for (int k = 0; k < 3; k++) c[i][k] *= s[k];
    if (!setCell(r.m, c)) return ParseResult::failed;
    if (!lines.next(line)) return r.cut();
    std::vector<View> symbols;
    std::vector<View> counts = words(line);
    if (counts.empty()) return ParseResult::failed;
    if (!isInteger(counts[0])) { symbols = counts; if (!lines.next(line)) return r.cut(); counts = words(line); }
    else for (View t : words(title)) if (elementExact(t) > 0) symbols.push_back(t);      // VASP 4: elements in the title
    if (symbols.size() < counts.size()) return ParseResult::failed;
    if (!lines.next(line)) return r.cut();
    if (!trim(line).empty() && lower(trim(line)[0]) == 's' && !lines.next(line)) return r.cut();
    const View mode = trim(line);
    const bool cartesian = !mode.empty() && (lower(mode[0]) == 'c' || lower(mode[0]) == 'k');
    for (size_t e = 0; e < counts.size(); e++) {
        long k;
        if (!integer(counts[e], k) || k < 0) { if (e > 0) break; return ParseResult::failed; }
        const View symbol = symbols[e].substr(0, symbols[e].find_first_of("_/"));
        const int z = std::max(0, elementOfLabel(symbol));
        for (; k > 0; k--) {
            if (r.late(size_t(k))) return ParseResult::failed;
            if (!lines.next(line)) return r.cut();
            if (!r.complete && lines.rest.empty()) return ParseResult::needMore;
            double v[3];
            if (split(line, f, 3) < 3) return ParseResult::failed;
            for (int i = 0; i < 3; i++) if (!number(f[i], v[i])) return ParseResult::failed;
            double p[3];
            for (int i = 0; i < 3; i++) p[i] = cartesian ? v[i] * s[i] : v[0] * c[0][i] + v[1] * c[1][i] + v[2] * c[2][i];
            if (!add(r.m, z, p[0], p[1], p[2])) return ParseResult::ok;
        }
    }
    return r.m.atoms.empty() ? ParseResult::failed : ParseResult::ok;
}

// MARK: CIF (crystals and PDBx/mmCIF)

/// The tokens of a CIF file: quotes, text fields between lines that start with ";", comments.
struct CifTokens {
    View s;
    size_t i = 0;
    bool lineStart = true;
    bool quoted = false;

    bool next(View& out) {
        quoted = false;
        while (i < s.size()) {
            const char c = s[i];
            if (c == '\n' || c == '\r') { i++; lineStart = true; continue; }
            if (blank(c)) { i++; lineStart = false; continue; }
            if (c == '#') { while (i < s.size() && s[i] != '\n' && s[i] != '\r') i++; continue; }
            if (c == ';' && lineStart) {
                const size_t b = ++i;
                for (;;) {
                    const size_t e = s.find(';', i);
                    if (e == View::npos) { i = s.size(); return false; }
                    if (e > 0 && (s[e - 1] == '\n' || s[e - 1] == '\r')) { out = s.substr(b, e - b); i = e + 1; break; }
                    i = e + 1;
                }
                lineStart = false; quoted = true;
                return true;
            }
            lineStart = false;
            const size_t b = i;
            if (c == '\'' || c == '"') {
                // A quote ends only where a blank or the end of the line follows it.
                for (i++; i < s.size() && s[i] != '\n' && s[i] != '\r'; i++)
                    if (s[i] == c && (i + 1 >= s.size() || blank(s[i + 1]) || s[i + 1] == '\n' || s[i + 1] == '\r')) break;
                out = s.substr(b + 1, i - b - 1);
                if (i < s.size() && s[i] == c) i++;
                quoted = true;
                return true;
            }
            while (i < s.size() && !blank(s[i]) && s[i] != '\n' && s[i] != '\r') i++;
            out = s.substr(b, i - b);
            return true;
        }
        return false;
    }
    static bool reserved(View t) { return startsAny(t, "loop_") || startsAny(t, "data_") || startsAny(t, "save_"); }
};

bool cifNumber(View s, double& v) { return number(s.substr(0, s.find('(')), v); }      // "5.4307(2)"

struct SymmetryOperation { double m[3][3] = {}, t[3] = {}; };

/// "x, y, z" or "-x+1/2, y, -z".
bool symmetryOperation(View s, SymmetryOperation& op) {
    int row = 0;
    double sign = 1, value = 0;
    bool pending = false;
    size_t i = 0;
    const auto flush = [&] { if (pending) { op.t[row] += sign * value; pending = false; sign = 1; } };
    // Some files number the operations: "1 x,y,z".
    s = trim(s);
    while (i < s.size() && digit(s[i])) i++;
    if (i == s.size() || !blank(s[i])) i = 0;
    for (; i < s.size(); i++) {
        const char c = lower(s[i]);
        if (blank(c) || c == '*') continue;
        if (c == ',') { flush(); sign = 1; if (++row > 2) return false; }
        else if (c == '+' || c == '-') { flush(); sign = c == '-' ? -1 : 1; }
        else if (c >= 'x' && c <= 'z') { op.m[row][c - 'x'] += sign * (pending ? value : 1); pending = false; sign = 1; }
        else if (digit(c) || c == '.') {
            size_t e = i;
            while (e < s.size() && (digit(s[e]) || s[e] == '.')) e++;
            if (!number(s.substr(i, e - i), value)) return false;
            if (e < s.size() && s[e] == '/') {
                const size_t d = ++e;
                double below;
                while (e < s.size() && digit(s[e])) e++;
                if (!number(s.substr(d, e - d), below) || below == 0) return false;
                value /= below;
            }
            pending = true;
            i = e - 1;
        } else return false;
    }
    flush();
    return row == 2;
}

/// "O2-" is oxygen, "Fe3+" iron, "C12A" carbon, "Cl1" chlorine (MolIO CrystalFormats.swift).
int crystalElement(View s) {
    size_t n = 0;
    while (n < s.size() && lower(s[n]) >= 'a' && lower(s[n]) <= 'z') n++;
    if (n == 0) return 0;
    if (n >= 2) {
        const int z = elementExact(s.substr(0, 2));
        const bool lowerSecond = s[1] >= 'a' && s[1] <= 'z';
        if (z > 0 && (lowerSecond || n == s.size() || s.find_first_of("+-") != View::npos)) return z;
    }
    return std::max(0, elementExact(s.substr(0, 1)));
}

ParseResult cif(const Reader& r) {
    CifTokens tokens{r.text};
    View t;
    double cell[6] = {0, 0, 0, 90, 90, 90};
    static const View cellKeys[6] = {"_cell_length_a", "_cell_length_b", "_cell_length_c", "_cell_angle_alpha", "_cell_angle_beta", "_cell_angle_gamma"};
    std::vector<SymmetryOperation> operations;
    struct Site { int z; double f[3]; };
    std::vector<Site> sites;
    std::vector<FoldRange> folds;
    Residues residues{r.m};
    std::string id, title, name, formula;
    int blocks = 0;
    size_t count = 0;
    bool have = tokens.next(t);
    bool macromolecule = false;

    // One value of an item or a row of a loop goes through the same places.
    enum Slot { skip, group, element, atom, alt, residue, chain, chainL, seq, seqL, code, px, py, pz, model, fx, fy, fz, label, type, operation,
                helix, chainFrom, seqFrom, seqTo, slots };
    const auto symmetryKey = [](View k) { return same(k, "_symmetry_equiv_pos_as_xyz") || same(k, "_space_group_symop_operation_xyz") || same(k, "_symmetry_equiv.pos_as_xyz") || same(k, "_space_group_symop.operation_xyz"); };
    const auto slotOf = [&](View k) -> Slot {
        if (startsAny(k, "_atom_site.")) {
            const View c = k.substr(11);
            static const std::pair<View, Slot> names[] = {{"group_PDB", group}, {"type_symbol", element}, {"label_atom_id", atom}, {"label_alt_id", alt}, {"auth_comp_id", residue}, {"label_comp_id", residue},
                {"auth_asym_id", chain}, {"label_asym_id", chainL}, {"auth_seq_id", seq}, {"label_seq_id", seqL}, {"pdbx_PDB_ins_code", code}, {"Cartn_x", px}, {"Cartn_y", py}, {"Cartn_z", pz}, {"pdbx_PDB_model_num", model},
                {"fract_x", fx}, {"fract_y", fy}, {"fract_z", fz}};
            for (auto& [n, s] : names) if (same(c, n)) return s;
            return skip;
        }
        if (same(k, "_atom_site_fract_x")) return fx;
        if (same(k, "_atom_site_fract_y")) return fy;
        if (same(k, "_atom_site_fract_z")) return fz;
        if (same(k, "_atom_site_label")) return label;
        if (same(k, "_atom_site_type_symbol")) return type;
        if (symmetryKey(k)) return operation;
        if (same(k, "_struct_conf.conf_type_id")) return helix;
        if (same(k, "_struct_conf.beg_auth_asym_id") || same(k, "_struct_sheet_range.beg_auth_asym_id")) return chainFrom;
        if (same(k, "_struct_conf.beg_auth_seq_id") || same(k, "_struct_sheet_range.beg_auth_seq_id")) return seqFrom;
        if (same(k, "_struct_conf.end_auth_seq_id") || same(k, "_struct_sheet_range.end_auth_seq_id")) return seqTo;
        return skip;
    };
    bool sheet = false, full = false;
    char alternate = 0;
    long firstModel = LONG_MIN;
    int lastResidue = -1;
    const auto row = [&](const View (&v)[slots], const bool (&has)[slots]) {
        if (has[px] && has[py] && has[pz]) {
            macromolecule = true;
            if (has[model]) { long k; if (integer(v[model], k)) { if (firstModel == LONG_MIN) firstModel = k; if (k != firstModel) { r.m.more = true; return; } } }
            double x, y, z;
            if (!number(v[px], x) || !number(v[py], y) || !number(v[pz], z)) return;
            int e = has[element] ? elementExact(v[element]) : -1;
            if (e < 0) e = std::max(0, elementOfLabel(v[atom]));
            const View a = v[alt];
            const bool alternative = has[alt] && !a.empty() && a != "." && a != "?";
            if (alternative && alternate && a[0] != alternate && lastResidue == int(r.m.residues.size()) - 1) {
                // Another position of the same residue: a new residue starts its own choice below.
                long k = 0;
                integer(has[seq] ? v[seq] : v[seqL], k);
                if (!r.m.residues.empty() && r.m.residues.back().number == k) return;
            }
            if (!add(r.m, e, x, y, z)) { full = true; return; }
            long k = 0;
            integer(has[seq] ? v[seq] : v[seqL], k);
            const size_t before = r.m.residues.size();
            residues.place(v[residue], has[chain] ? v[chain] : v[chainL], k, v[code].empty() ? ' ' : v[code][0], v[atom]);
            if (r.m.residues.size() != before) alternate = 0;
            if (alternative && !alternate) alternate = a[0];
            lastResidue = int(r.m.residues.size()) - 1;
        } else if (has[fx] && has[fy] && has[fz]) {
            Site s;
            if (!cifNumber(v[fx], s.f[0]) || !cifNumber(v[fy], s.f[1]) || !cifNumber(v[fz], s.f[2])) return;
            const View sym = has[type] ? v[type] : has[element] ? v[element] : v[label];
            s.z = crystalElement(sym);
            if (s.z == 0 && has[label]) s.z = crystalElement(v[label]);
            if (s.z > 0 && sites.size() < kMaxAtoms) sites.push_back(s);
        } else if (has[operation]) {
            SymmetryOperation op;
            if (operations.size() < 200 && symmetryOperation(v[operation], op)) operations.push_back(op);
        } else if (has[chainFrom] && has[seqFrom] && has[seqTo]) {
            long a, b;
            const bool coil = has[helix] && !startsAny(v[helix], "HELX");
            if (!coil && integer(v[seqFrom], a) && integer(v[seqTo], b) && folds.size() < kMaxAtoms) folds.push_back({std::string(v[chainFrom].substr(0, 7)), a, b, sheet ? Fold::strand : Fold::helix});
        }
    };

    View single[slots];
    bool singleHas[slots] = {};
    bool hasSingle = false;
    while (have && !full) {
        if (r.late(++count)) return ParseResult::failed;
        if (!tokens.quoted && startsAny(t, "data_")) {
            if (++blocks > 1 && (!sites.empty() || !r.m.atoms.empty())) { r.m.more = true; break; }
            name = std::string(t.substr(5, 100));
            have = tokens.next(t);
        } else if (!tokens.quoted && same(t, "loop_")) {
            std::vector<Slot> columns;
            sheet = false;
            while ((have = tokens.next(t)) && !tokens.quoted && !t.empty() && t[0] == '_') {
                if (startsAny(t, "_struct_sheet_range.")) sheet = true;
                if (columns.size() < 1000) columns.push_back(slotOf(t));
            }
            if (columns.empty()) continue;
            bool wanted = false;
            for (Slot s : columns) wanted = wanted || s != skip;
            View v[slots];
            bool has[slots] = {};
            size_t k = 0;
            while (have && (tokens.quoted || t.empty() || !(t[0] == '_' || CifTokens::reserved(t)))) {
                if (wanted) {
                    const Slot s = columns[k];
                    if (s != skip) { if (!(s == residue && has[residue] && k > 0)) v[s] = t; has[s] = true; }
                    if (++k == columns.size()) { row(v, has); k = 0; std::fill(std::begin(has), std::end(has), false); std::fill(std::begin(v), std::end(v), View()); if (full) break; }
                }
                if (r.late(++count)) return ParseResult::failed;
                have = tokens.next(t);
            }
        } else if (!tokens.quoted && !t.empty() && t[0] == '_') {
            const View key = t;
            have = tokens.next(t);
            if (!have) break;
            if (!tokens.quoted && !t.empty() && (t[0] == '_' || CifTokens::reserved(t))) continue;
            for (int k = 0; k < 6; k++) {
                // "_cell.length_a" in mmCIF
                if (same(key, cellKeys[k]) || (key.size() == cellKeys[k].size() && key.size() > 5 && key[5] == '.' && same(key.substr(6), cellKeys[k].substr(6)))) cifNumber(t, cell[k]);
            }
            if (same(key, "_entry.id")) id = std::string(t.substr(0, 40));
            else if (same(key, "_struct.title")) title = std::string(trim(t).substr(0, 500));
            else if (title.empty() && (same(key, "_chemical_name_common") || same(key, "_chemical_name_systematic")) && t != "?" && t != ".") title = std::string(trim(t).substr(0, 500));
            else if (same(key, "_chemical_formula_sum")) formula = std::string(trim(t).substr(0, 200));
            const Slot s = slotOf(key);
            // One helix or one operation is written as single items.
            if (s != skip) { if (startsAny(key, "_struct_sheet_range.")) sheet = true; single[s] = t; singleHas[s] = true; hasSingle = true; }
            have = tokens.next(t);
        } else have = tokens.next(t);
    }
    if (hasSingle) row(single, singleHas);
    if (!r.complete && !full) return ParseResult::needMore;

    if (macromolecule && !r.m.atoms.empty()) {
        r.m.format = "PDBx/mmCIF";
        r.m.title = id.empty() ? title : title.empty() ? id : id + ": " + title;
        residues.classify();
        applyFold(r.m, folds);
        return ParseResult::ok;
    }
    // A crystal: every site through every symmetry operation, wrapped into the cell, doubles left out.
    if (sites.empty() || !(cell[0] > 0 && cell[1] > 0 && cell[2] > 0)) return ParseResult::failed;
    constexpr double deg = 3.14159265358979323846 / 180;
    const double ca = std::cos(cell[3] * deg), cb = std::cos(cell[4] * deg), cg = std::cos(cell[5] * deg), sg = std::sin(cell[5] * deg);
    if (std::fabs(sg) < 1e-6) return ParseResult::failed;
    const double cy = cell[2] * (ca - cb * cg) / sg, cz2 = cell[2] * cell[2] * (1 - cb * cb) - cy * cy;
    if (!(cz2 > 0)) return ParseResult::failed;
    const double c[3][3] = {{cell[0], 0, 0}, {cell[1] * cg, cell[1] * sg, 0}, {cell[2] * cb, cy, std::sqrt(cz2)}};
    if (!setCell(r.m, c)) return ParseResult::failed;
    r.m.format = "Crystal structure";
    r.m.title = !title.empty() ? title : !formula.empty() ? formula : name;
    if (operations.empty()) { SymmetryOperation one; for (int k = 0; k < 3; k++) one.m[k][k] = 1; operations.push_back(one); }
    size_t comparisons = 0;
    for (const Site& s : sites) {
        const size_t first = r.m.atoms.size();
        for (const SymmetryOperation& op : operations) {
            double f[3];
            for (int k = 0; k < 3; k++) {
                f[k] = op.m[k][0] * s.f[0] + op.m[k][1] * s.f[1] + op.m[k][2] * s.f[2] + op.t[k];
                f[k] -= std::floor(f[k]);
                if (!(f[k] >= 0 && f[k] <= 1 - 1e-6)) f[k] = 0;
            }
            double p[3];
            for (int k = 0; k < 3; k++) p[k] = f[0] * c[0][k] + f[1] * c[1][k] + f[2] * c[2][k];
            // Images of one site fall together on symmetry elements; also across the faces of the cell.
            bool twice = false;
            for (size_t j = first; j < r.m.atoms.size() && !twice; j++) {
                comparisons++;
                const Vec d = r.m.atoms[j].p - Vec(float(p[0]), float(p[1]), float(p[2]));
                for (int a = -1; a <= 1 && !twice; a++) for (int b = -1; b <= 1 && !twice; b++) for (int e = -1; e <= 1 && !twice; e++) {
                    const Vec q = d + r.m.cell[0] * float(a) + r.m.cell[1] * float(b) + r.m.cell[2] * float(e);
                    twice = dot(q, q) < 0.01f;
                }
            }
            if (!twice && !add(r.m, s.z, p[0], p[1], p[2])) return ParseResult::ok;
            if ((comparisons & 0xFFF) == 0 && r.deadline.passed()) return ParseResult::failed;
        }
    }
    return r.m.atoms.empty() ? ParseResult::failed : ParseResult::ok;
}

// MARK: VibeView sessions (JSON): the first document's molecule

struct Json {
    View s;
    size_t i = 0;
    bool bad = false;

    void space() { while (i < s.size() && (blank(s[i]) || s[i] == '\n' || s[i] == '\r')) i++; }
    bool take(char c) { space(); if (i < s.size() && s[i] == c) { i++; return true; } return false; }
    char peek() { space(); return i < s.size() ? s[i] : 0; }
    /// The text between the quotes, escapes left as they are.
    View string() {
        if (!take('"')) { bad = true; return {}; }
        const size_t b = i;
        while (i < s.size() && s[i] != '"') i += s[i] == '\\' ? 2 : 1;
        if (i >= s.size()) { i = s.size(); bad = true; return {}; }
        return s.substr(b, i++ - b);
    }
    View literal() {
        space();
        const size_t b = i;
        while (i < s.size() && s[i] != ',' && s[i] != ']' && s[i] != '}' && !blank(s[i]) && s[i] != '\n' && s[i] != '\r') i++;
        return s.substr(b, i - b);
    }
    bool number(double& v) { return vv::number(literal(), v); }
    /// Passes one value of any kind without recursion.
    void skip() {
        int depth = 0;
        do {
            space();
            if (i >= s.size()) { bad = true; return; }
            const char c = s[i];
            if (c == '"') string();
            else if (c == '{' || c == '[') { depth++; i++; }
            else if (c == '}' || c == ']') { depth--; i++; }
            else if (c == ',' || c == ':') i++;
            else if (literal().empty()) { i++; }
            if (bad) return;
        } while (depth > 0);
    }
    /// Calls `f(key)` for each member of an object; `f` must consume the value.
    template <class F> void object(F f) {
        if (!take('{')) { skip(); return; }
        if (take('}')) return;
        do {
            const View key = string();
            if (bad || !take(':')) { bad = true; return; }
            const size_t before = i;
            f(key);
            if (bad || i == before) { bad = true; return; }
        } while (take(','));
        if (!take('}')) bad = true;
    }
    template <class F> void array(F f) {
        if (!take('[')) { skip(); return; }
        if (take(']')) return;
        do {
            const size_t before = i;
            f();
            if (bad || i == before) { bad = true; return; }
        } while (take(','));
        if (!take(']')) bad = true;
    }
};

std::string jsonText(View s) {
    std::string out;
    for (size_t i = 0; i < s.size() && out.size() < 500; i++) {
        if (s[i] != '\\' || i + 1 >= s.size()) { out += s[i]; continue; }
        const char c = s[++i];
        if (c == 'u') {
            unsigned v = 0;
            for (int k = 0; k < 4 && i + 1 < s.size(); k++) {
                const char h = lower(s[++i]);
                v = v * 16 + unsigned(digit(h) ? h - '0' : h >= 'a' && h <= 'f' ? h - 'a' + 10 : 0);
            }
            if (v < 0x80) out += char(v);
            else if (v < 0x800) { out += char(0xC0 | (v >> 6)); out += char(0x80 | (v & 63)); }
            else if (v < 0xD800 || v > 0xDFFF) { out += char(0xE0 | (v >> 12)); out += char(0x80 | ((v >> 6) & 63)); out += char(0x80 | (v & 63)); }
        } else out += c == 'n' || c == 't' || c == 'r' ? ' ' : c;
    }
    return out;
}

ParseResult session(const Reader& r) {
    Json j{r.text};
    bool done = false, late = false;
    std::string format, title;
    size_t count = 0;
    const auto readMolecule = [&] {
        if (done || j.peek() != '{') { j.skip(); return; }
        Molecule& m = r.m;
        m = Molecule();
        m.bondsGiven = true;
        j.object([&](View key) {
            if (key == "atoms") j.array([&] {
                if (r.late(++count)) { late = true; j.bad = true; return; }
                double z = 0, p[3] = {0, 0, 0};
                int n = 0;
                j.object([&](View k) {
                    if (k == "atomicNumber") { if (!j.number(z)) j.bad = true; }
                    else if (k == "position") j.array([&] { double v; if (!j.number(v)) { j.bad = true; return; } if (n < 3) p[n] = v; n++; });
                    else j.skip();
                });
                if (n != 3) p[0] = NAN;
                if (!j.bad) add(m, z > 0 && z < 119 ? int(z) : 0, p[0], p[1], p[2]);
            });
            else if (key == "bonds") j.array([&] {
                if (r.late(++count)) { late = true; j.bad = true; return; }
                double a = -1, b = -1, o = 1;
                j.object([&](View k) { if (k == "a") j.number(a); else if (k == "b") j.number(b); else if (k == "order") j.number(o); else j.skip(); });
                // The atoms come first in the file (its keys are sorted).
                if (a >= 0 && b >= 0 && a < 1e9 && b < 1e9) addBond(m, long(a), long(b), o == 1.5 ? 4 : o == 2 ? 2 : o == 3 ? 3 : 1);
            });
            else if (key == "title") { if (j.peek() == '"') m.title = jsonText(j.string()); else j.skip(); }
            else if (key == "cell" && j.peek() == '{') {
                double c[3][3] = {};
                int n = 0;
                j.object([&](View k) {
                    if (k == "a" || k == "b" || k == "c") { int i = 0; const int at = k[0] - 'a'; j.array([&] { double v; if (!j.number(v)) { j.bad = true; return; } if (i < 3) c[at][i] = v; i++; n++; }); }
                    else j.skip();
                });
                if (n == 9 && !j.bad) setCell(m, c);
            } else j.skip();
        });
        if (!j.bad && !m.atoms.empty()) done = true;
    };
    int documents = 0;
    j.object([&](View key) {
        if (key == "documents") j.array([&] {
            documents++;
            j.object([&](View k) {
                if (k == "molecule") readMolecule();
                else if (k == "title" && documents == 1 && j.peek() == '"') title = jsonText(j.string());
                else j.skip();
            });
        });
        else if (key == "molecule") readMolecule();
        else if (key == "format" && j.peek() == '"') format = std::string(j.string().substr(0, 40));
        else j.skip();
    });
    if (late) return ParseResult::failed;
    if (j.bad) return r.cut();
    if (format != "vibeview-session" || !done) return ParseResult::failed;
    r.m.format = "VibeView session";
    if (!title.empty()) r.m.title = title;
    r.m.more = documents > 1;
    return ParseResult::ok;
}

// MARK: which format

/// UTF-16 (Notepad's "Unicode") to one byte per character; the formats are ASCII outside their titles.
std::string narrowed(View s) {
    const bool big = uint8_t(s[0]) == 0xFE;
    std::string out;
    out.reserve(s.size() / 2);
    for (size_t i = 2; i + 1 < s.size(); i += 2) {
        const unsigned c = big ? uint8_t(s[i]) << 8 | uint8_t(s[i + 1]) : uint8_t(s[i + 1]) << 8 | uint8_t(s[i]);
        out += c < 0x80 && c > 0 ? char(c) : '?';
    }
    return out;
}

ParseResult dispatch(const Reader& r) {
    const View head = r.text.substr(0, 1 << 16);
    if (head.substr(0, 4096).find('\0') != View::npos) return ParseResult::failed;     // binary, e.g. a debugger's .pdb
    const View first = trim(head);
    if (first.empty()) return r.cut();

    if (first[0] == '{') return session(r);
    if (contains(head, "@<TRIPOS>")) return mol2(r);
    for (size_t i = head.find('['); i != View::npos && i < 4096; i = head.find('[', i + 1)) if (startsAny(head.substr(i), "[molden format]")) return molden(r);
    if (contains(head, "<Number of Nuclei>") || contains(head, "<Nuclear Names>")) return wfx(r);
    if (first[0] == '<') return contains(head, "molecule") || contains(head, "cml") ? cml(r) : ParseResult::failed;
    if (first[0] == '%' || first[0] == '#') {
        // A CIF may start with comments, a Gaussian input with its route: "#p b3lyp/6-31g(d) opt".
        Lines lines(head);
        View line;
        while (lines.next(line)) {
            const View t = trim(line);
            if (t.empty() || (t[0] == '#' && first[0] == '#')) continue;
            if (startsAny(t, "data_")) return cif(r);
            break;
        }
        return gaussianInput(r);
    }
    if (startsAny(first, "data_")) return cif(r);

    Lines lines(head);
    View l[7], line, f[6];
    int n = 0;
    while (n < 7 && lines.next(line)) l[n++] = line;
    if (n > 3 && (contains(l[3], "V2000") || contains(l[3], "V3000"))) return mol(r);
    if (n > 1 && contains(l[1], " MOL ORBITALS") && contains(l[1], " NUCLEI")) return wfn(r);
    for (int k = 1; k < std::min(n, 5); k++) if (starts(l[k], "Number of atoms ")) return fchk(r);

    // Record names of a PDB file.
    {
        Lines all(head);
        int records = 0;
        bool docking = false;
        while (all.next(line)) {
            if (starts(line, "ATOM  ") || starts(line, "HETATM")) {
                double x;
                if (line.size() >= 54 && number(column(line, 30, 8), x) && number(column(line, 38, 8), x)) return pdb(r, docking);
            }
            if (starts(line, "ROOT") || starts(line, "REMARK VINA")) docking = true;
            if (starts(line, "HEADER") || starts(line, "TITLE ") || starts(line, "REMARK") || starts(line, "CRYST1") || starts(line, "MODEL ") || starts(line, "SEQRES")) records++;
        }
        if (records > 2) return pdb(r, docking);       // the atoms come after 64 KB of remarks
    }
    // The title of a GRO file may begin with a number too ("2 chains in water"); its atoms begin with a residue ("1SOL").
    const bool gromacs = n > 2 && isInteger(trim(l[1])) && l[2].size() >= 44 && l[2].find('.', 20) != View::npos;
    const bool residueFirst = gromacs && split(l[2], f, 1) == 1 && elementOfLabel(f[0]) < 0;
    View one[1];
    if (!residueFirst && split(first.substr(0, 200), one, 1) == 1 && isInteger(one[0]) && !(n > 5 && split(l[2], f, 5) == 4 && isInteger(f[0]) && !isInteger(f[1]) && isNumber(f[1]))) return xyz(r);
    // Cube: atoms and origin, then three lines of points and a vector.
    if (n > 5) {
        bool grid = true;
        for (int k = 2; k < 6; k++) grid = grid && split(l[k], f, 5) >= 4 && isInteger(f[0]) && isNumber(f[1]) && isNumber(f[2]) && isNumber(f[3]);
        if (grid) return cube(r);
    }
    if (gromacs) return gro(r);
    if (n > 6) {
        bool lattice = split(l[1], f, 3) >= 1 && isNumber(f[0]);
        for (int k = 2; k < 5; k++) lattice = lattice && split(l[k], f, 3) == 3 && isNumber(f[0]) && isNumber(f[1]) && isNumber(f[2]);
        if (lattice) return poscar(r);
    }
    // A molfile without its version, as old programs write them.
    if (n > 4) {
        long a, b;
        if (integer(column(l[3], 0, 3), a) && integer(column(l[3], 3, 3), b) && a > 0 && split(l[4], f, 4) == 4 && isNumber(f[0]) && isNumber(f[1]) && isNumber(f[2]) && elementOfLabel(f[3]) >= 0) return mol(r);
    }
    return ParseResult::failed;
}

}  // namespace

ParseResult parse(Molecule& m, View text, bool complete, const Deadline& deadline) {
    m = Molecule();
    std::string narrow;
    if (text.size() >= 4 && ((uint8_t(text[0]) == 0xFF && uint8_t(text[1]) == 0xFE) || (uint8_t(text[0]) == 0xFE && uint8_t(text[1]) == 0xFF))) { narrow = narrowed(text); text = narrow; }
    else if (starts(text, "\xEF\xBB\xBF")) text.remove_prefix(3);
    const ParseResult result = dispatch(Reader{m, text, complete, deadline});
    if (result != ParseResult::ok) return result;
    if (m.atomCount() == 0) return ParseResult::failed;
    return ParseResult::ok;
}

}  // namespace vv
