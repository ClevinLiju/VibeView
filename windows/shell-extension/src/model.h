// The structure read from one file: what the picture needs and nothing else. All input is untrusted; the limits
// here bound memory and time whatever a file says about itself.
#pragma once
#include <cmath>
#include <cstdint>
#include <cstring>
#include <string>
#include <string_view>
#include <vector>

namespace vv {

constexpr size_t kMaxBytes = 64u << 20;      // read from a file, at most
constexpr size_t kMaxAtoms = 400000;         // later atoms are left out (Molecule::truncated)
constexpr size_t kMaxBonds = 1600000;
constexpr double kMaxCoordinate = 1e5;       // angstrom; anything beyond is not a structure

struct Vec {
    float x = 0, y = 0, z = 0;
    Vec() = default;
    constexpr Vec(float a, float b, float c) : x(a), y(b), z(c) {}
    Vec operator+(Vec o) const { return {x + o.x, y + o.y, z + o.z}; }
    Vec operator-(Vec o) const { return {x - o.x, y - o.y, z - o.z}; }
    Vec operator*(float s) const { return {x * s, y * s, z * s}; }
    Vec& operator+=(Vec o) { x += o.x; y += o.y; z += o.z; return *this; }
};
inline float dot(Vec a, Vec b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
inline Vec cross(Vec a, Vec b) { return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}; }
inline float length(Vec a) { return std::sqrt(dot(a, a)); }
/// Unit vector, or `other` when the vector has no direction.
inline Vec unit(Vec a, Vec other = {0, 0, 1}) { const float l = length(a); return l > 1e-6f ? a * (1 / l) : other; }

struct Element { const char* symbol; float covalent, vdw; uint32_t colour; uint8_t valences[4]; };
const Element& element(int z);                    // 0 (dummy) for anything out of range
int elementExact(std::string_view symbol);        // "cl", "CL", "Cl" -> 17; -1 when unknown
int elementOfLabel(std::string_view label);       // "C1", "Cl(Fragment=2)", "16"; -1 when unknown

enum class Polymer : uint8_t { none, protein, nucleic, water };
enum class Fold : uint8_t { loop, helix, strand };

struct Atom {
    Vec p;
    uint8_t z = 0;
    bool hidden = false;       // no usable position, a dummy atom, or drawn by the ribbon
    int32_t residue = -1;
};
struct Residue {
    char name[8] = {}, chain[8] = {};             // cut to seven characters
    int32_t number = 0;
    int32_t chainIndex = 0;
    int32_t ca = -1, c = -1, n = -1, o = -1, p = -1, c4 = -1, c1 = -1, base = -1;   // atom indices
    int32_t first = 0, count = 0;
    bool purine = false;
    Polymer kind = Polymer::none;
    Fold fold = Fold::loop;
};
struct Bond { int32_t a, b; uint8_t order; };     // 1, 2, 3, or 4 for aromatic

struct Molecule {
    std::vector<Atom> atoms;
    std::vector<Residue> residues;
    std::vector<Bond> bonds;
    bool bondsGiven = false;                      // the file states its bonds
    bool foldGiven = false;                       // the file states helices and strands
    bool hasCell = false;
    Vec cell[3];
    std::string title;                            // UTF-8 (or whatever bytes the file has)
    const char* format = "";                      // shown in the preview pane
    bool truncated = false;                       // the file has more atoms than were read
    bool more = false;                            // the file has further structures or frames

    std::string formula() const;                  // Hill order, dummies left out
    size_t atomCount() const;                     // without dummies
    bool ribbon() const;                          // drawn as a cartoon (20 residues or 8 nucleotides, as in the app)
    int chainsShown() const;
};

/// Stops work that takes too long; asked every few thousand steps.
/// A limit for the work of this thread. It counts processor time, so that a busy computer does not make a good file fail
/// (Explorer remembers failures), but never more than four times as long by the clock.
class Deadline {
public:
    explicit Deadline(int milliseconds);
    bool passed() const;
private:
    uint64_t limit_, start_, before_;
};

enum class ParseResult { ok, needMore, failed };

/// Reads the first structure. `complete` is false when `text` is only the start of the file: then needMore asks for a
/// longer piece. The format is found from the content alone.
ParseResult parse(Molecule& mol, std::string_view text, bool complete, const Deadline& deadline);

void perceiveBonds(Molecule& mol, const Deadline& deadline);         // bonds by distance, among atoms that are not hidden
void assignOrders(Molecule& mol, bool aromaticOnly);                 // double and triple bonds from valences and lengths
void assignFold(Molecule& mol);                                      // helices and strands from the C-alpha trace

}  // namespace vv
