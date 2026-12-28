// Drives vibeview-explorer.dll the way Explorer's helper processes do, but without registering anything: LoadLibrary,
// DllGetClassObject, a stream, then the interfaces. No window is ever shown.
//
//   explorer-test <dll> all <sample folder> <output folder>       every check
//   explorer-test <dll> thumb <file> <size> <out.png>
//   explorer-test <dll> sheet <out.png> <size,size,...> <files>   on white and on Explorer's dark background
//   explorer-test <dll> preview <file> <w>x<h> <out.png> [turn]
#define NOMINMAX
#include <windows.h>
#include <objbase.h>
#include <shobjidl_core.h>
#include <propsys.h>
#include <shlwapi.h>
#include <thumbcache.h>
#include <wincodec.h>
#include <psapi.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <random>
#include <string>
#include <thread>
#include <vector>

namespace fs = std::filesystem;
static const CLSID kThumbnail = {0xBC268142, 0xF0C0, 0x4376, {0x9D, 0x93, 0x9E, 0x3B, 0x9D, 0xBE, 0x70, 0x1D}};
static const CLSID kPreview = {0xB07FA4F7, 0x021B, 0x4B7E, {0x87, 0xA9, 0x60, 0x45, 0x25, 0x81, 0x8D, 0xC0}};

using GetClassObject = HRESULT(STDAPICALLTYPE*)(REFCLSID, REFIID, void**);
using CanUnload = HRESULT(STDAPICALLTYPE*)();
static GetClassObject gGet;
static CanUnload gCanUnload;
static int gFailures = 0, gChecks = 0;

static void check(bool ok, const std::string& what) {
    gChecks++;
    if (!ok) { gFailures++; printf("  FAILED: %s\n", what.c_str()); }
}
template <class T> struct Com {
    T* p = nullptr;
    Com() = default;
    Com(const Com&) = delete;
    Com& operator=(const Com&) = delete;
    ~Com() { if (p) p->Release(); }
    T* operator->() const { return p; }
    T** out() { return &p; }
};
struct Image { int w = 0, h = 0; std::vector<uint32_t> px; };       // BGRA, not multiplied by the opacity

static std::string readFile(const fs::path& p) { std::ifstream f(p, std::ios::binary); return {std::istreambuf_iterator<char>(f), {}}; }

static HRESULT make(const CLSID& c, REFIID iid, void** out) {
    Com<IClassFactory> f;
    const HRESULT hr = gGet(c, IID_PPV_ARGS(f.out()));
    return FAILED(hr) ? hr : f->CreateInstance(nullptr, iid, out);
}
static HRESULT thumbnail(const std::string& data, UINT size, Image* image) {
    Com<IInitializeWithStream> init;
    HRESULT hr = make(kThumbnail, IID_PPV_ARGS(init.out()));
    if (FAILED(hr)) return hr;
    Com<IStream> s;
    s.p = SHCreateMemStream(reinterpret_cast<const BYTE*>(data.data()), UINT(data.size()));
    if (!s.p) return E_OUTOFMEMORY;
    if (FAILED(hr = init->Initialize(s.p, STGM_READ))) return hr;
    Com<IThumbnailProvider> t;
    if (FAILED(hr = init->QueryInterface(IID_PPV_ARGS(t.out())))) return hr;
    HBITMAP b = nullptr;
    WTS_ALPHATYPE a = WTSAT_UNKNOWN;
    hr = t->GetThumbnail(size, &b, &a);
    if (FAILED(hr)) { if (b) return E_UNEXPECTED; return hr; }
    DIBSECTION d{};
    if (GetObjectW(b, sizeof d, &d) != sizeof d || d.dsBm.bmBitsPixel != 32 || a != WTSAT_ARGB) hr = E_UNEXPECTED;
    else if (image) {
        image->w = d.dsBm.bmWidth; image->h = d.dsBm.bmHeight;
        image->px.assign(static_cast<uint32_t*>(d.dsBm.bmBits), static_cast<uint32_t*>(d.dsBm.bmBits) + size_t(image->w) * size_t(image->h));
    }
    DeleteObject(b);
    return hr;
}

static bool writePng(const fs::path& path, const Image& m, bool alpha) {
    Com<IWICImagingFactory> f;
    if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(f.out())))) return false;
    Com<IWICStream> s; Com<IWICBitmapEncoder> e; Com<IWICBitmapFrameEncode> frame; Com<IWICBitmap> bitmap; Com<IWICFormatConverter> convert;
    if (path.has_parent_path()) fs::create_directories(path.parent_path());
    if (FAILED(f->CreateStream(s.out())) || FAILED(s->InitializeFromFilename(path.c_str(), GENERIC_WRITE))) return false;
    if (FAILED(f->CreateEncoder(GUID_ContainerFormatPng, nullptr, e.out())) || FAILED(e->Initialize(s.p, WICBitmapEncoderNoCache))) return false;
    if (FAILED(e->CreateNewFrame(frame.out(), nullptr)) || FAILED(frame->Initialize(nullptr))) return false;
    if (FAILED(f->CreateBitmapFromMemory(UINT(m.w), UINT(m.h), alpha ? GUID_WICPixelFormat32bppBGRA : GUID_WICPixelFormat32bppBGR, UINT(m.w) * 4, UINT(m.px.size() * 4), reinterpret_cast<BYTE*>(const_cast<uint32_t*>(m.px.data())), bitmap.out()))) return false;
    WICPixelFormatGUID format = alpha ? GUID_WICPixelFormat32bppBGRA : GUID_WICPixelFormat24bppBGR;
    if (FAILED(f->CreateFormatConverter(convert.out())) || FAILED(convert->Initialize(bitmap.p, format, WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom))) return false;
    frame->SetSize(UINT(m.w), UINT(m.h));
    frame->SetPixelFormat(&format);
    return SUCCEEDED(frame->WriteSource(convert.p, nullptr)) && SUCCEEDED(frame->Commit()) && SUCCEEDED(e->Commit());
}
static void lay(Image& sheet, const Image& m, int x, int y) {
    for (int j = 0; j < m.h; j++) for (int i = 0; i < m.w; i++) {
        if (x + i >= sheet.w || y + j >= sheet.h) continue;
        uint32_t& to = sheet.px[size_t(y + j) * size_t(sheet.w) + size_t(x + i)];
        const uint32_t p = m.px[size_t(j) * size_t(m.w) + size_t(i)], a = p >> 24;
        uint32_t o = 0;
        for (int s = 0; s <= 16; s += 8) o |= ((((p >> s) & 255) * a + ((to >> s) & 255) * (255 - a) + 127) / 255) << s;
        to = o;
    }
}

// MARK: previews

static HWND hiddenParent(int w, int h) {
    static const wchar_t name[] = L"explorer-test";
    WNDCLASSW c{};
    c.lpfnWndProc = DefWindowProcW; c.hInstance = GetModuleHandleW(nullptr); c.lpszClassName = name;
    RegisterClassW(&c);
    return CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, name, L"", WS_POPUP, -20000, -20000, w, h, nullptr, nullptr, c.hInstance, nullptr);
}
static void pump(int ms) {
    const ULONGLONG end = GetTickCount64() + ULONGLONG(ms);
    do {
        MSG m;
        while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) { TranslateMessage(&m); DispatchMessageW(&m); }
        if (ms) Sleep(5);
    } while (GetTickCount64() < end);
}
static bool capture(HWND w, Image& out) {
    RECT r{};
    GetClientRect(w, &r);
    if (r.right <= 0 || r.bottom <= 0) return false;
    const HDC dc = CreateCompatibleDC(nullptr);
    BITMAPINFO info{};
    info.bmiHeader = {sizeof(BITMAPINFOHEADER), r.right, -r.bottom, 1, 32, BI_RGB, 0, 0, 0, 0, 0};
    void* bits = nullptr;
    const HBITMAP b = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
    const HGDIOBJ old = SelectObject(dc, b);
    SendMessageW(w, WM_PRINTCLIENT, WPARAM(dc), PRF_CLIENT);
    GdiFlush();
    out.w = r.right; out.h = r.bottom;
    out.px.assign(static_cast<uint32_t*>(bits), static_cast<uint32_t*>(bits) + size_t(r.right) * size_t(r.bottom));
    SelectObject(dc, old); DeleteObject(b); DeleteDC(dc);
    return true;
}
static thread_local const char* gStep = "";              // where the last preview of this thread went wrong
static thread_local DWORD gError = 0;                    // and Windows' error code after DoPreview
static HRESULT unexpected(const char* step) { gStep = step; return E_UNEXPECTED; }

static HRESULT preview(const std::string& data, int w, int h, Image* first, Image* turned, int black = -1) {
    Com<IPreviewHandler> p;
    HRESULT hr = make(kPreview, IID_PPV_ARGS(p.out()));
    if (FAILED(hr)) return hr;
    Com<IInitializeWithStream> init; Com<IOleWindow> ole; Com<IPreviewHandlerVisuals> visuals; Com<IObjectWithSite> site;
    if (FAILED(p->QueryInterface(IID_PPV_ARGS(init.out()))) || FAILED(p->QueryInterface(IID_PPV_ARGS(ole.out()))) ||
        FAILED(p->QueryInterface(IID_PPV_ARGS(visuals.out()))) || FAILED(p->QueryInterface(IID_PPV_ARGS(site.out())))) return E_NOINTERFACE;
    Com<IStream> s;
    s.p = SHCreateMemStream(reinterpret_cast<const BYTE*>(data.data()), UINT(data.size()));
    const HWND parent = hiddenParent(w, h);
    if (!parent) { gStep = "no window to show it in"; return HRESULT_FROM_WIN32(GetLastError()); }
    RECT r{0, 0, w, h};
    init->Initialize(s.p, STGM_READ);
    site->SetSite(nullptr);
    p->SetWindow(parent, &r);
    if (black >= 0) { visuals->SetBackgroundColor(black ? RGB(32, 32, 32) : RGB(255, 255, 255)); visuals->SetTextColor(black ? RGB(255, 255, 255) : RGB(0, 0, 0)); }
    SetLastError(0);
    hr = p->DoPreview();
    gError = GetLastError();
    HWND own = nullptr;
    if (SUCCEEDED(hr)) {
        if (FAILED(ole->GetWindow(&own)) || GetParent(own) != parent) hr = unexpected("the preview has no window of its own");
        else {
            if (first && !capture(own, *first)) hr = unexpected("the preview cannot be drawn");
            if (turned) {
                SendMessageW(own, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(w / 2, h / 2));
                for (int k = 1; k <= 8; k++) SendMessageW(own, WM_MOUSEMOVE, MK_LBUTTON, MAKELPARAM(w / 2 + 12 * k, h / 2 + 5 * k));
                SendMessageW(own, WM_LBUTTONUP, 0, MAKELPARAM(w / 2 + 96, h / 2 + 40));
                SendMessageW(own, WM_MOUSEWHEEL, MAKEWPARAM(0, 240), 0);
                SendMessageW(own, WM_KEYDOWN, VK_LEFT, 0);
                SendMessageW(own, WM_TIMER, 1, 0);                   // the mouse rests: the fine picture
                if (!capture(own, *turned)) hr = E_UNEXPECTED;
                r = {0, 0, w * 2 / 3, h / 2};
                p->SetRect(&r);
                Image lower;
                if (!capture(own, lower) || lower.w != r.right || lower.h != r.bottom) hr = E_UNEXPECTED;
            }
        }
    } else if (SUCCEEDED(ole->GetWindow(&own))) hr = unexpected("a window stayed behind a failure");
    p->Unload();
    if (SUCCEEDED(ole->GetWindow(&own))) hr = unexpected("the window stayed after Unload");
    DestroyWindow(parent);
    return hr;
}

// MARK: the checks

/// Processor time of this thread: other work on the computer does not count. In steps of 16 ms.
static double milliseconds() {
    FILETIME made, ended, kernel, user;
    GetThreadTimes(GetCurrentThread(), &made, &ended, &kernel, &user);
    const auto all = [](FILETIME t) { return double(t.dwHighDateTime) * 4294967296.0 + double(t.dwLowDateTime); };
    return (all(kernel) + all(user)) / 10000;
}

/// A made-up protein of `residues` alanines and leucines in helices packed on a grid, about eight atoms each.
static std::string protein(int residues) {
    std::string s = "HEADER    MADE-UP PROTEIN                         01-JAN-00   0XXX\n";
    char line[100];
    int serial = 1;
    for (int r = 0; r < residues; r++) {
        const int helix = r / 30, in = r % 30;
        const double ox = (helix % 14) * 11.0, oy = ((helix / 14) % 14) * 11.0, oz = (helix / 196) * 55.0;
        static const struct { const char* name; char element; double radius, angle, up; } atoms[] = {
            {" N  ", 'N', 1.55, -28, -0.9}, {" CA ", 'C', 2.29, 0, 0}, {" C  ", 'C', 1.66, 26, 1.1}, {" O  ", 'O', 2.0, 25, 2.3},
            {" CB ", 'C', 3.3, -9, -1.0}, {" CG ", 'C', 4.4, 6, -0.6}, {" CD1", 'C', 5.3, -4, -1.4}, {" CD2", 'C', 5.1, 18, -1.2}};
        for (const auto& a : atoms) {
            const double t = (100.0 * in + a.angle) * 3.14159265 / 180;
            snprintf(line, sizeof line, "ATOM  %5d %s LEU %c%4d    %8.3f%8.3f%8.3f  1.00 20.00           %c\n", serial++ % 100000, a.name, 'A' + (r / 1500) % 26, r % 1500 + 1,
                     ox + a.radius * cos(t), oy + a.radius * sin(t), oz + 1.5 * in + a.up, a.element);
            s += line;
        }
    }
    return s + "END\n";
}

static const char* kSupported[] = {".xyz", ".pdb", ".mol", ".sdf", ".cml", ".cif", ".gjf", ".cube", ".fchk", ".wfn", ".wfx", ".gro", ".vasp"};

static void leaks(const std::vector<std::string>& files, int rounds) {
    const auto use = [&](int n) {
        for (int i = 0; i < n; i++) {
            const std::string& d = files[size_t(i) % files.size()];
            thumbnail(d, 32, nullptr);
            thumbnail(d.substr(0, d.size() / 2), 32, nullptr);
            if (i % 8 == 0) { Image a, b; preview(d, 220, 260, &a, i % 64 ? nullptr : &b); }
        }
        pump(0);
    };
    use(int(files.size()) * 3);                      // caches of the first calls
    const HANDLE me = GetCurrentProcess();
    PROCESS_MEMORY_COUNTERS_EX m0{}, m1{};
    DWORD handles0 = 0, handles1 = 0;
    const DWORD gdi0 = GetGuiResources(me, GR_GDIOBJECTS), user0 = GetGuiResources(me, GR_USEROBJECTS);
    GetProcessHandleCount(me, &handles0);
    GetProcessMemoryInfo(me, reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&m0), sizeof m0);
    use(rounds);
    const DWORD gdi1 = GetGuiResources(me, GR_GDIOBJECTS), user1 = GetGuiResources(me, GR_USEROBJECTS);
    GetProcessHandleCount(me, &handles1);
    GetProcessMemoryInfo(me, reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&m1), sizeof m1);
    const double grown = (double(m1.PrivateUsage) - double(m0.PrivateUsage)) / 1048576;
    printf("leaks: %d rounds: GDI %lu -> %lu, USER %lu -> %lu, handles %lu -> %lu, private memory %+.1f MB\n", rounds, gdi0, gdi1, user0, user1, handles0, handles1, grown);
    check(gdi1 <= gdi0 + 2, "GDI objects leak");
    check(user1 <= user0 + 2, "USER objects leak");
    check(handles1 <= handles0 + 8, "handles leak");
    check(grown < 16, "memory leaks");
}

/// Several threads at once, as dllhost.exe does it.
static void several(const std::vector<std::string>& good) {
    std::atomic<int> wrong{0}, calls{0};
    std::vector<std::thread> threads;
    std::vector<Image> reference;
    for (const std::string& g : good) { Image m; thumbnail(g, 96, &m); reference.push_back(std::move(m)); }
    const auto report = [&](unsigned t, size_t i, size_t k, const char* what, HRESULT hr, DWORD error = 0) {
        if (wrong++ < 40) printf("    thread %u, call %zu, sample %zu: %s (0x%08lX, error %lu)\n", t, i, k, what, static_cast<unsigned long>(hr), error);
    };
    for (unsigned t = 0; t < 8; t++) threads.emplace_back([&, t] {
        (void)CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
        for (size_t i = 0; i < good.size() * 3; i++, calls++) {
            const size_t k = (i * 7 + t * 5) % good.size();
            Image m;
            const HRESULT hr = thumbnail(good[k], 96, &m);
            if (FAILED(hr)) report(t, i, k, "no thumbnail", hr);
            else if (m.px != reference[k].px) report(t, i, k, "another thumbnail", hr);
            if (i % 11 == 0) {
                Image a;
                gStep = "";
                gError = 0;
                const HRESULT shown = preview(good[k], 160, 200, &a, nullptr);
                if (FAILED(shown)) report(t, i, k, *gStep ? gStep : "no preview", shown, gError);
            }
        }
        CoUninitialize();
    });
    for (auto& t : threads) t.join();
    printf("threads: %d calls on 8 threads, %d wrong\n", calls.load(), wrong.load());
    check(wrong == 0, "threads");
}

static int all(const fs::path& data, const fs::path& out) {
    std::vector<fs::path> files;
    for (const auto& e : fs::recursive_directory_iterator(data)) if (e.is_regular_file()) files.push_back(e.path());
    std::sort(files.begin(), files.end());
    std::vector<std::string> good;

    // Every supported sample gives pictures, everything else a clean failure.
    double slowest = 0;
    std::string slowestName;
    for (const fs::path& f : files) {
        const std::string text = readFile(f), name = f.filename().string();
        std::string ext = f.extension().string();
        const bool expected = std::find(std::begin(kSupported), std::end(kSupported), ext) != std::end(kSupported) || name.ends_with(".molden.input") || ext == ".molden" || name == "POSCAR";
        // xtbopt.log is an XYZ file by content; .log files are never registered.
        const bool other = (ext == ".log" && name != "xtbopt.log") || ext == ".out" || ext == ".inp" || ext == ".csv" || ext == ".smi" || ext == ".xtc" || ext == ".trr" || ext == ".dcd" || ext == ".hess" || ext == ".md";
        for (UINT size : {16u, 32u, 48u, 96u, 256u, 1024u}) {
            Image m;
            const double t = milliseconds();
            const HRESULT hr = thumbnail(text, size, &m);
            const double took = milliseconds() - t;
            if (SUCCEEDED(hr) && size == 256 && took > slowest) { slowest = took; slowestName = name; }
            if (expected) check(SUCCEEDED(hr), name + " at " + std::to_string(size));
            if (other) check(FAILED(hr), name + " is no molecule file");
            if (SUCCEEDED(hr)) {
                size_t drawn = 0, edge = 0, straight = 0;
                for (uint32_t p : m.px) { const uint32_t a = p >> 24; drawn += a > 0; edge += a > 0 && a < 100; straight += a > 0 && a < 100 && std::max({(p >> 16) & 255, (p >> 8) & 255, p & 255}) > a; }
                check(m.w <= int(size) && m.h <= int(size) && std::max(m.w, m.h) >= int(size) / 4 && drawn * 40 > m.px.size() && straight * 2 >= edge, name + ": picture at " + std::to_string(size));
                if (size == 256) writePng(out / (name + ".png"), m, true);
            }
        }
        if (expected) {
            good.push_back(text);
            Image a, b;
            check(SUCCEEDED(preview(text, 420, 560, &a, &b)), name + ": preview");
            check(a.px != b.px, name + ": turning the molecule");
        } else if (other) check(FAILED(preview(text, 420, 560, nullptr, nullptr)), name + ": preview of something else");
    }
    printf("samples: %zu files, %zu with pictures; slowest at 256 px: %.0f ms of processor time (%s)\n", files.size(), good.size(), slowest, slowestName.c_str());
    check(good.size() >= 30, "samples found");

    // Speed.
    for (int residues : {300, 6250}) {
        const std::string text = protein(residues);
        double t = milliseconds();
        Image m;
        check(SUCCEEDED(thumbnail(text, 256, &m)), "protein");
        const double took = milliseconds() - t;
        writePng(out / ("protein-" + std::to_string(residues) + ".png"), m, true);
        t = milliseconds();
        check(SUCCEEDED(thumbnail(text, 1024, &m)), "protein, large");
        printf("protein of %d atoms: %.0f ms of processor time at 256 px, %.0f ms at 1024 px\n", residues * 8, took, milliseconds() - t);
        check(took < 3000, "a protein takes too long");
    }

    // Damaged files, through the interfaces (the readers have their own, stricter test: checked.cpp).
    std::mt19937 random(20240607);
    int runs = 0;
    for (const std::string& g : good) {
        const std::string text = g.substr(0, 200000);
        for (int k = 0; k < 12; k++, runs++) {
            std::string d = text;
            if (k < 4) d.resize(random() % (d.size() + 1));
            else for (int j = 0; j < 1 << (k - 4); j++) if (!d.empty()) d[random() % d.size()] = char(random());
            thumbnail(d, 48, nullptr);
            if (k % 6 == 0) preview(d, 200, 200, nullptr, nullptr);
        }
    }
    for (int k = 0; k < 300; k++, runs++) {
        std::string d(random() % 5000, '\0');
        for (char& c : d) c = k % 2 ? char(random()) : "0123456789.-+eED \n\t#%;'\"<>[]{}_loopdataATOMHCNO"[random() % 48];
        check(FAILED(thumbnail(d, 64, nullptr)) || k % 2 == 0, "random bytes gave a picture");
    }
    check(FAILED(thumbnail("", 256, nullptr)), "an empty file");
    printf("damaged files: %d without a crash\n", runs);

    for (int k = 0; k < 4; k++) several(good);

    // Wrong use of the interfaces.
    {
        Com<IThumbnailProvider> t; Com<IInitializeWithStream> i; Com<IStream> s;
        check(SUCCEEDED(make(kThumbnail, IID_PPV_ARGS(t.out()))), "provider");
        HBITMAP b = nullptr; WTS_ALPHATYPE a;
        check(FAILED(t->GetThumbnail(64, &b, &a)) && !b, "no stream");
        check(FAILED(t->GetThumbnail(64, nullptr, nullptr)), "null pointers");
        t->QueryInterface(IID_PPV_ARGS(i.out()));
        s.p = SHCreateMemStream(reinterpret_cast<const BYTE*>(good[0].data()), UINT(good[0].size()));
        check(FAILED(i->Initialize(nullptr, 0)) && SUCCEEDED(i->Initialize(s.p, 0)) && FAILED(i->Initialize(s.p, 0)), "initialised twice");
        check(FAILED(t->GetThumbnail(0, &b, &a)) && !b, "size 0");
        check(SUCCEEDED(t->GetThumbnail(100000, &b, &a)) && b, "huge size");
        if (b) DeleteObject(b);
        b = nullptr;
        check(SUCCEEDED(t->GetThumbnail(64, &b, &a)) && b, "asked twice");
        if (b) DeleteObject(b);
        void* none = nullptr;
        check(gGet(CLSID_WICImagingFactory, IID_IClassFactory, &none) == CLASS_E_CLASSNOTAVAILABLE && !none, "another class");
        check(gCanUnload() == S_FALSE, "in use");
        Com<IPreviewHandler> p;
        check(SUCCEEDED(make(kPreview, IID_PPV_ARGS(p.out()))), "preview handler");
        check(FAILED(p->DoPreview()) && FAILED(p->SetRect(nullptr)) && SUCCEEDED(p->Unload()) && SUCCEEDED(p->Unload()), "preview without a file");
    }
    leaks(good, 3000);
    check(gCanUnload() == S_OK, "objects left behind");
    return gFailures;
}

int wmain(int argc, wchar_t** argv) {
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX);
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    if (argc < 3) { printf("explorer-test <dll> all|thumb|sheet|preview ...\n"); return 2; }
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return 2;
    const HMODULE dll = LoadLibraryExW(fs::absolute(argv[1]).c_str(), nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!dll) { printf("cannot load the DLL (error %lu)\n", GetLastError()); return 2; }
    gGet = reinterpret_cast<GetClassObject>(reinterpret_cast<void*>(GetProcAddress(dll, "DllGetClassObject")));
    gCanUnload = reinterpret_cast<CanUnload>(reinterpret_cast<void*>(GetProcAddress(dll, "DllCanUnloadNow")));
    if (!gGet || !gCanUnload) { printf("exports missing\n"); return 2; }
    const std::wstring mode = argv[2];
    int code = 0;
    if (mode == L"all" && argc >= 5) {
        all(argv[3], argv[4]);
        // Unloading and loading again: the window class must not stay behind.
        const std::string water = "3\nwater\nO 0 0 0\nH 0 0.76 0.59\nH 0 -0.76 0.59\n";
        for (int k = 0; k < 3; k++) {
            check(SUCCEEDED(preview(water, 200, 200, nullptr, nullptr)) && gCanUnload() == S_OK, "preview after loading again");
            FreeLibrary(dll);
            check(!GetModuleHandleW(L"vibeview-explorer.dll"), "unloaded");
            if (LoadLibraryExW(fs::absolute(argv[1]).c_str(), nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32) != dll) break;
        }
        printf("%d checks, %d failed\n", gChecks, gFailures);
        code = gFailures ? 1 : 0;
    } else if (mode == L"threads" && argc >= 4) {        // explorer-test <dll> threads <folder> [rounds]
        std::vector<std::string> good;
        for (const auto& e : fs::recursive_directory_iterator(argv[3])) if (e.is_regular_file()) {
            std::string text = readFile(e.path());
            if (SUCCEEDED(thumbnail(text, 48, nullptr))) good.push_back(std::move(text));
        }
        for (int k = argc > 4 ? _wtoi(argv[4]) : 1; k > 0; k--) several(good);
        code = gFailures ? 1 : 0;
    } else if (mode == L"thumb" && argc >= 6) {
        Image m;
        const double t = milliseconds();
        const HRESULT hr = thumbnail(readFile(argv[3]), UINT(_wtoi(argv[4])), &m);
        printf("0x%08lX %dx%d %.1f ms\n", static_cast<unsigned long>(hr), m.w, m.h, milliseconds() - t);
        code = SUCCEEDED(hr) && writePng(argv[5], m, true) ? 0 : 1;
    } else if (mode == L"sheet" && argc >= 6) {
        std::vector<int> sizes;
        for (const wchar_t* s = argv[4]; s && *s; s = wcschr(s, L',') ? wcschr(s, L',') + 1 : nullptr) sizes.push_back(_wtoi(s));
        int wide = 8, tall = 0;
        for (int s : sizes) { wide += s + 8; tall = std::max(tall, s + 8); }
        Image sheet;
        sheet.w = wide * 2; sheet.h = tall * (argc - 5) + 8;
        for (int y = 0; y < sheet.h; y++) for (int x = 0; x < sheet.w; x++) sheet.px.push_back(x < wide ? 0xFFFFFF : 0x191919);
        for (int i = 5; i < argc; i++) {
            const std::string text = readFile(argv[i]);
            int x = 8;
            for (int s : sizes) {
                Image m;
                if (SUCCEEDED(thumbnail(text, UINT(s), &m))) for (int side : {0, wide}) lay(sheet, m, side + x + (s - m.w) / 2, 8 + (i - 5) * tall + (tall - 8 - m.h) / 2);
                else printf("no picture of %ls\n", argv[i]);
                x += s + 8;
            }
        }
        code = writePng(argv[3], sheet, false) ? 0 : 1;
    } else if (mode == L"preview" && argc >= 6) {
        int w = 420, h = 560;
        swscanf_s(argv[4], L"%dx%d", &w, &h);
        Image a, b;
        const bool turn = argc > 6 && !wcscmp(argv[6], L"turn");
        const double t = milliseconds();
        const HRESULT hr = preview(readFile(argv[3]), w, h, &a, turn ? &b : nullptr);
        printf("0x%08lX %.0f ms\n", static_cast<unsigned long>(hr), milliseconds() - t);
        code = SUCCEEDED(hr) && writePng(argv[5], turn ? b : a, false) ? 0 : 1;
    } else code = 2;
    CoUninitialize();
    return code;
}
