// The readers and the renderer, compiled with the debug library's index checks, on the sample files: known values, then
// thousands of damaged versions. An access outside a vector, string or view ends the program with an error.
#include "../src/model.cpp"
#include "../src/parsers.cpp"
#include "../src/scene.cpp"
#include "../src/render.cpp"
#include "../src/clock.cpp"
#include <crtdbg.h>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <random>

namespace fs = std::filesystem;
using namespace vv;
static int failures = 0, checks = 0;
static std::string current;                          // what was being read when a check of the library failed

static void check(bool ok, const std::string& what) { checks++; if (!ok) { failures++; printf("  FAILED: %s\n", what.c_str()); } }
static std::string readFile(const fs::path& p) { std::ifstream f(p, std::ios::binary); return {std::istreambuf_iterator<char>(f), {}}; }
static bool near3(Vec a, double x, double y, double z, double by = 0.0015) { return std::fabs(a.x - x) < by && std::fabs(a.y - y) < by && std::fabs(a.z - z) < by; }

static ParseResult read(Molecule& m, const std::string& text, bool complete = true) { return parse(m, text, complete, Deadline(20000)); }

/// Formula, number of bonds after perception and the numbers of double and triple bonds.
static void known(const std::string& name, const std::string& text, const char* formula, int bonds = -1, int doubles = -1, int triples = -1) {
    current = name;
    Molecule m;
    check(read(m, text) == ParseResult::ok, name + ": read");
    check(m.formula() == formula, name + ": formula " + m.formula() + ", expected " + formula);
    Scene s;
    check(buildScene(m, s, 2, Deadline(20000)), name + ": scene");
    int n[5] = {};
    for (const Bond& b : m.bonds) n[b.order <= 4 ? b.order : 0]++;
    if (bonds >= 0) check(int(m.bonds.size()) == bonds, name + ": " + std::to_string(m.bonds.size()) + " bonds, expected " + std::to_string(bonds));
    if (doubles >= 0) check(n[2] == doubles, name + ": " + std::to_string(n[2]) + " double bonds, expected " + std::to_string(doubles));
    if (triples >= 0) check(n[3] == triples, name + ": " + std::to_string(n[3]) + " triple bonds, expected " + std::to_string(triples));
}

static void whole(const std::string& text, bool complete, int size) {
    Molecule m;
    if (parse(m, text, complete, Deadline(3000)) != ParseResult::ok) return;
    for (const Atom& a : m.atoms) if (!(std::fabs(a.p.x) <= kMaxCoordinate && std::fabs(a.p.y) <= kMaxCoordinate && std::fabs(a.p.z) <= kMaxCoordinate)) { check(false, current + ": a position that is no number"); return; }
    Scene s;
    if (!buildScene(m, s, 1, Deadline(3000))) return;
    RenderOptions o;
    o.width = o.height = size; o.crop = true; o.samples = 2;
    Picture p;
    render(s, s.view, o, p, Deadline(3000));
}

static double dihedral(Vec a, Vec b, Vec c, Vec d) {
    const Vec u = b - a, v = c - b, w = d - c, n = cross(u, v), k = cross(v, w);
    return std::atan2(double(dot(cross(n, k), unit(v))), double(dot(n, k))) * 180 / 3.14159265358979;
}

static void knownValues(const fs::path& io) {
    const auto f = [&](const char* p) { return readFile(io / p); };
    known("ethanol.mol", f("mol_ethanol.mol"), "C2H6O", 8, 0, 0);
    known("water.cml", f("cml_water.cml"), "H2O", 2);
    known("array.cml", f("cml_array.cml"), "CH2O", 3, 1);
    known("water.cube", f("cube_water_density.cube"), "H2O", 2);
    known("w1.wfn", f("wfn/w1.wfn"), "H2O", 2);
    known("w1.wfx", f("wfn/w1.wfx"), "H2O", 2);
    known("w1.fchk", f("wfn/w1.fchk"), "H2O", 2);
    known("water.molden", f("orca/water_optfreq.molden.input"), "H2O", 2);
    known("h2co.molden", f("orca/h2co_tddft.molden.input"), "CH2O", 3, 1);
    known("hcn_trj.xyz", f("orca/hcn_irc_IRC_Full_trj.xyz"), "CHN");
    known("z-matrix.gjf", f("input_zmat_variables.gjf"), "H2O2", 3, 0);
    known("water_box.gro", f("md/water_box.gro"), "H20O10");
    known("POSCAR", f("crystal/POSCAR"), "Si8");
    known("nacl.vasp", f("crystal/nacl_vasp4.vasp"), "ClNa");
    known("p21c.cif", f("crystal/p21c_test.cif"), "Cl4Cu2O4");
    Molecule m;
    // w1: O at 0.22166488 bohr = 0.117300 angstrom, in all three kinds of file.
    for (const char* p : {"wfn/w1.wfn", "wfn/w1.wfx", "wfn/w1.fchk"}) { check(read(m, f(p)) == ParseResult::ok && m.atoms[0].z == 8 && near3(m.atoms[0].p, 0, 0, 0.1173), std::string(p) + ": oxygen"); }
    check(read(m, f("cube_water_density.cube")) == ParseResult::ok && near3(m.atoms[1].p, 1.4305 * 0.529177, 0, 0.8868 * 0.529177), "cube: hydrogen in bohr");
    check(read(m, f("md/water_box.gro")) == ParseResult::ok && near3(m.atoms[1].p, 1.96, 1, 1) && m.hasCell, "gro: nanometres");
    check(read(m, f("crystal/p21c_test.cif")) == ParseResult::ok && m.hasCell && std::fabs(m.cell[2].x - 7 * std::cos(100 * 3.14159265 / 180)) < 1e-3, "cif: cell");
    {
        // O-O 1.45, O-H 0.96, H-O-O 100 degrees, dihedral as Gaussian defines it (d1: 180 and 120 about the dummy).
        check(read(m, f("input_zmat_variables.gjf")) == ParseResult::ok && m.atoms.size() == 5, "z-matrix: atoms");
        if (m.atoms.size() == 5) {
            const Vec a = m.atoms[1].p, b = m.atoms[2].p, h = m.atoms[3].p, k = m.atoms[4].p;
            check(std::fabs(length(a - b) - 1.45f) < 1e-3 && std::fabs(length(h - a) - 0.96f) < 1e-3 && std::fabs(length(k - b) - 0.96f) < 1e-3, "z-matrix: distances");
            check(std::fabs(std::fabs(dihedral(k, b, a, h)) - 120) < 0.05, "z-matrix: dihedral");
        }
        // The sign: +60 degrees must come out as +60 (IUPAC: clockwise from the front).
        check(read(m, "#p hf\n\nt\n\n0 1\nH\nO 1 0.96\nO 2 1.45 1 100.\nH 3 0.96 2 100. 1 60.\n\n") == ParseResult::ok && m.atoms.size() == 4 &&
              std::fabs(dihedral(m.atoms[0].p, m.atoms[1].p, m.atoms[2].p, m.atoms[3].p) - 60) < 0.05, "z-matrix: sign of the dihedral");
    }
    check(read(m, f("mmcif_1crn.cif")) == ParseResult::ok && m.ribbon() && m.chainsShown() == 1 && m.foldGiven, "1crn: a protein with its helices and strands");
    int residues = 0, helix = 0, strand = 0;
    for (const Residue& r : m.residues) { residues += r.kind == Polymer::protein; helix += r.fold == Fold::helix; strand += r.fold == Fold::strand; }
    check(residues == 46 && helix >= 15 && strand >= 4, "1crn: " + std::to_string(residues) + " residues, " + std::to_string(helix) + " in helices, " + std::to_string(strand) + " in strands");
    m.foldGiven = false;
    assignFold(m);
    helix = 0;
    for (const Residue& r : m.residues) helix += r.fold == Fold::helix;
    check(helix >= 15 && helix <= 28, "1crn: helices from the trace: " + std::to_string(helix));
    check(read(m, f("pdb_1hew_chitotriose.pdb")) == ParseResult::ok && m.ribbon(), "1hew: a protein");
    check(read(m, f("pdb_alanine.pdb")) == ParseResult::ok && !m.ribbon(), "alanine: atoms, no ribbon");
    check(read(m, f("pdb_models.pdb")) == ParseResult::ok && m.more, "models: the first of several");
    check(read(m, f("sdf_two.sdf")) == ParseResult::ok && m.more, "sdf: the first of several");
    // Small texts of formats without a sample file.
    known("benzene.mol2", "@<TRIPOS>MOLECULE\nbenzene\n 6 6\nSMALL\nNO_CHARGES\n@<TRIPOS>ATOM\n1 C1 1.396 0 0 C.ar\n2 C2 0.698 1.209 0 C.ar\n3 C3 -0.698 1.209 0 C.ar\n4 C4 -1.396 0 0 C.ar\n5 C5 -0.698 -1.209 0 C.ar\n6 C6 0.698 -1.209 0 C.ar\n"
          "@<TRIPOS>BOND\n1 1 2 ar\n2 2 3 ar\n3 3 4 ar\n4 4 5 ar\n5 5 6 ar\n6 6 1 ar\n", "C6", 6, 3);
    known("V3000", "x\n  a\n\n  0  0  0     0  0            999 V3000\nM  V30 BEGIN CTAB\nM  V30 COUNTS 2 1 0 0 0\nM  V30 BEGIN ATOM\nM  V30 7 C 0 0 0 0\nM  V30 9 O 1.2 0 0 0\nM  V30 END ATOM\nM  V30 BEGIN BOND\nM  V30 1 2 7 9\nM  V30 END BOND\nM  V30 END CTAB\nM  END\n", "CO", 1, 1);
    known("session", "{\"format\":\"vibeview-session\",\"version\":1,\"documents\":[{\"title\":\"A \\\"b\\\" \\u00e9\",\"molecule\":{\"atoms\":[{\"atomicNumber\":7,\"id\":0,\"position\":[0,0,0]},{\"atomicNumber\":7,\"position\":[0,0,1.1]}],"
          "\"bonds\":[{\"a\":0,\"b\":1,\"order\":3}],\"title\":\"\"}}]}", "N2", 1, 0, 1);
    known("nitrobenzene.xyz", "14\nnitrobenzene\nC 0 1.21 -0.49\nC 0 1.21 -1.88\nC 0 0 -2.57\nC 0 -1.21 -1.88\nC 0 -1.21 -0.49\nC 0 0 0.18\nN 0 0 1.65\nO 0 1.08 2.22\nO 0 -1.08 2.22\nH 0 2.13 0.08\nH 0 2.15 -2.42\nH 0 0 -3.65\nH 0 -2.15 -2.42\nH 0 -2.13 0.08\n",
          "C6H5NO2", 14, 4);          // N+ and O-, as the app draws it
    known("dimethylacetylene.xyz", "4\nC2H2\nC 0 0 0.60\nC 0 0 -0.60\nH 0 0 1.66\nH 0 0 -1.66\n", "C2H2", 3, 0, 1);
    known("extended.xyz", "2\nLattice=\"4.2 0 0 0 4.2 0 0 0 4.2\" Properties=species:S:1:pos:R:3\nCs 0 0 0\nCl 2.1 2.1 2.1\n", "ClCs");
    const std::string gro = "2 chains in water t= 0.0\n    3\n    1SOL     OW    1   0.100   0.100   0.100\n    1SOL    HW1    2   0.196   0.100   0.100\n    1SOL    HW2    3   0.076   0.193   0.100\n   1.00000   1.00000   1.00000\n";
    known("a GRO title that begins with a number", gro, "H2O", 2);
    // Unicode text from Notepad, old line ends, Fortran exponents.
    std::string wide = "\xFF\xFE";
    for (char c : std::string("2\r\nhydrogen\r\nH 0 0 0\r\nH 0 0 0.74\r\n")) { wide += c; wide += '\0'; }
    known("UTF-16", wide, "H2", 1);
    known("old line ends", "2\rCO\rC 0 0 0\rO 0 0 1.128D+00\r", "CO", 1);
    // What is none of these files.
    for (const char* bad : {"", " ", "3\n", "hello world\n", "0\n\n", "3\n\nC 0 0 0\n", "2\nx\nC 0 0\nC 0 0 1\n", "1\nx\nQq 0 0 0\n", "1\nx\nC nan inf 0\n", "TITLE \"LUT\"\nLUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n",
                            "0.5 1.5 2.5\n0.6 1.7 2.7\n", "{\"a\":1}", "<svg></svg>", "Microsoft C/C++ MSF 7.00\r\n\x1a" "DS", "loop_\n_atom_site.id\n1\n"})
        check(read(m, bad) != ParseResult::ok, std::string("should not be read: ") + bad);
    // Counts that no file can hold.
    for (const char* huge : {"999999999\n\nC 0 0 0\n", "2147483648\n\nC 0 0 0\n", "99999999999999999999\n\nC 0 0 0\n", "t\nt\n 999999999 0 0 0\n 2 1 0 0\n 2 0 1 0\n 2 0 0 1\n 6 6 0 0 0\n", "x\n1.0\n5 0 0\n0 5 0\n0 0 5\nSi\n999999999\nDirect\n0 0 0\n",
                             "x\nSP  RHF  X\nNumber of atoms                            I        999999999\nAtomic numbers                             I   N=   999999999\n 1 1\nCurrent cartesian coordinates              R   N=   2147483647\n 0 0 0\n", "x\n999999999\n    1SOL     OW    1   0.100   0.100   0.100\n"})
        check(read(m, huge) != ParseResult::ok, "a huge count");
    check(read(m, "1e5\n\nC 0 0 0\n") != ParseResult::ok, "a count that is no whole number");
    // Three thousand atoms in one place, and two atoms at the ends of the world.
    std::string heap = "3000\n\n";
    for (int i = 0; i < 3000; i++) heap += "C 1 1 1\n";
    whole(heap, true, 64);
    whole("2\n\nC -99999 0 0\nC 99999 0 0\n", true, 64);
    check(read(m, "2\n\nC 1e300 0 0\nC 0 0 0\n") == ParseResult::ok && m.atoms[0].hidden, "an atom out of reach is left out");
    // Beginning of a longer file: ask for more rather than fail or guess.
    const std::string xyz = "3\nwater\nO 0 0 0\nH 0 0.76 0.59\nH 0 -0.76 0.59\n";
    for (size_t n = 0; n + 1 < xyz.size(); n++) check(read(m, xyz.substr(0, n), false) != ParseResult::ok, "part of an XYZ file is not the file");
    for (size_t n = gro.size() - 30; n < gro.size(); n++) check(read(m, gro.substr(0, n), false) == ParseResult::needMore, "part of the box of a GRO file");
}

int main(int argc, char** argv) {
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);
    _set_abort_behavior(0, _WRITE_ABORT_MSG | _CALL_REPORTFAULT);
    _CrtSetReportMode(_CRT_ASSERT, 0); _CrtSetReportMode(_CRT_ERROR, 0);
    _set_invalid_parameter_handler([](const wchar_t* e, const wchar_t* f, const wchar_t*, unsigned line, uintptr_t) {
        printf("  LIBRARY CHECK FAILED: %ls in %ls:%u while reading %s\n", e ? e : L"?", f ? f : L"?", line, current.c_str());
        fflush(stdout);
        _exit(3);
    });
    if (argc < 2) { printf("explorer-checked <sample folder> [rounds] [seed]\n"); return 2; }
    const fs::path data = argv[1];
    const int rounds = argc > 2 ? atoi(argv[2]) : 40;
    std::mt19937 random(argc > 3 ? unsigned(atoi(argv[3])) : 1);
    knownValues(data / "io");

    std::vector<fs::path> files;
    for (const auto& e : fs::recursive_directory_iterator(data)) if (e.is_regular_file()) files.push_back(e.path());
    std::sort(files.begin(), files.end());
    size_t runs = 0;
    static const char* const odd[] = {"nan", "NaN", "inf", "-1", "0", "1e999", "999999999", "-2147483648", "2147483647", "9223372036854775807", "'", "\"", ";", "\n;", "\n", "\r", "loop_", "_atom_site.Cartn_x", "$$$$", "END", "[", "{", "\\", "\\u", "<", ">", "/>", "=", "(", ")", ","};
    for (const fs::path& p : files) {
        current = p.filename().string();
        std::string text = readFile(p);
        if (text.size() > 60000) text.resize(60000);
        whole(text, true, 64); whole(text, false, 64);
        for (int k = 0; k < rounds; k++, runs++) {
            std::string d = text;
            if (d.empty()) break;
            switch (k % 5) {
            case 0: d.resize(random() % d.size()); break;                                     // cut
            case 1: for (int j = 0; j < 1 << (random() % 8); j++) d[random() % d.size()] = char(random()); break;
            case 2: { const size_t a = random() % d.size(); d.erase(a, random() % 200); break; }
            case 3: for (int j = 0; j < 4; j++) d.insert(random() % (d.size() + 1), odd[random() % std::size(odd)]); break;
            default:                                                                          // numbers by odd words
                for (int j = 0; j < 6; j++) {
                    size_t a = random() % d.size();
                    while (a < d.size() && !digit(d[a])) a++;
                    size_t b = a;
                    while (b < d.size() && (digit(d[b]) || d[b] == '.' || d[b] == '-')) b++;
                    d.replace(a, b - a, odd[random() % 10]);
                }
            }
            whole(d, k % 7 != 0, 48);
        }
    }
    printf("readers with index checks: %d checks, %d failed; %zu damaged files\n", checks, failures, runs);
    return failures ? 1 : 0;
}
