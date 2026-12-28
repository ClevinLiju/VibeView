// The preview pane: the molecule, which the mouse turns and the wheel zooms, over its title, formula and size.
#include "extension.h"
#include <windowsx.h>
#include <algorithm>
#include <atomic>
#include <memory>

namespace {

constexpr wchar_t kWindowClass[] = L"VibeView.MoleculePreview";
SRWLOCK gClassLock = SRWLOCK_INIT;
int gClassUses = 0;

LRESULT CALLBACK windowProcedure(HWND, UINT, WPARAM, LPARAM);

// A window class belongs to the DLL and must be gone before the DLL is.
bool holdClass() {
    AcquireSRWLockExclusive(&gClassLock);
    if (gClassUses == 0) {
        WNDCLASSEXW c{};
        c.cbSize = sizeof c;
        c.style = CS_DBLCLKS;
        c.lpfnWndProc = windowProcedure;
        c.hInstance = gInstance;
        c.hCursor = LoadCursorW(nullptr, IDC_ARROW);
        c.lpszClassName = kWindowClass;
        if (!RegisterClassExW(&c) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) { ReleaseSRWLockExclusive(&gClassLock); return false; }
    }
    gClassUses++;
    ReleaseSRWLockExclusive(&gClassLock);
    return true;
}
void dropClass() {
    AcquireSRWLockExclusive(&gClassLock);
    if (--gClassUses == 0) UnregisterClassW(kWindowClass, gInstance);
    ReleaseSRWLockExclusive(&gClassLock);
}

/// Text of a file for the screen: UTF-8 (anything else becomes a replacement sign), without control characters and
/// without the marks that turn the writing direction around.
std::wstring shown(const std::string& s) {
    const int bytes = int(std::min<size_t>(s.size(), 600));
    std::wstring w(size_t(bytes), L'\0');
    w.resize(bytes ? size_t(std::max(0, MultiByteToWideChar(CP_UTF8, 0, s.data(), bytes, w.data(), bytes))) : 0);
    for (wchar_t& c : w) if (c < 32 || (c >= 0x7F && c < 0xA0) || (c >= 0x202A && c <= 0x202E) || (c >= 0x2066 && c <= 0x2069) || c == 0x2028 || c == 0x2029) c = L' ';
    return w;
}
std::wstring grouped(size_t n) {
    std::wstring s = std::to_wstring(n);
    for (int i = int(s.size()) - 3; i > 0; i -= 3) s.insert(size_t(i), L",");
    return s;
}
std::wstring counted(size_t n, const wchar_t* one, const wchar_t* many) { return grouped(n) + L" " + (n == 1 ? one : many); }

struct Colours { COLORREF back, text, quiet; };
double brightness(COLORREF c) { return (0.299 * GetRValue(c) + 0.587 * GetGValue(c) + 0.114 * GetBValue(c)) / 255; }
COLORREF blend(COLORREF a, COLORREF b, double t) {
    const auto m = [&](int x, int y) { return int(x + (y - x) * t + 0.5); };
    return RGB(m(GetRValue(a), GetRValue(b)), m(GetGValue(a), GetGValue(b)), m(GetBValue(a), GetBValue(b)));
}

class Preview final : public IInitializeWithStream, public IPreviewHandler, public IPreviewHandlerVisuals, public IObjectWithSite, public IOleWindow {
public:
    Preview() { holdModule(); }

    // IUnknown
    IFACEMETHODIMP QueryInterface(REFIID iid, void** out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid == IID_IUnknown || iid == __uuidof(IInitializeWithStream)) *out = static_cast<IInitializeWithStream*>(this);
        else if (iid == __uuidof(IPreviewHandler)) *out = static_cast<IPreviewHandler*>(this);
        else if (iid == __uuidof(IPreviewHandlerVisuals)) *out = static_cast<IPreviewHandlerVisuals*>(this);
        else if (iid == IID_IObjectWithSite) *out = static_cast<IObjectWithSite*>(this);
        else if (iid == IID_IOleWindow) *out = static_cast<IOleWindow*>(this);
        else return E_NOINTERFACE;
        AddRef();
        return S_OK;
    }
    IFACEMETHODIMP_(ULONG) AddRef() override { return ULONG(++uses_); }
    IFACEMETHODIMP_(ULONG) Release() override { const long n = --uses_; if (n == 0) delete this; return ULONG(n); }

    // IInitializeWithStream
    IFACEMETHODIMP Initialize(IStream* stream, DWORD) override {
        if (!stream) return E_INVALIDARG;
        if (stream_) return HRESULT_FROM_WIN32(ERROR_ALREADY_INITIALIZED);
        stream_ = stream;
        stream_->AddRef();
        return S_OK;
    }

    // IPreviewHandler
    IFACEMETHODIMP SetWindow(HWND parent, const RECT* r) override {
        if (parent) parent_ = parent;
        if (r) area_ = *r;
        if (window_) { if (parent) SetParent(window_, parent_); place(); }
        return S_OK;
    }
    IFACEMETHODIMP SetRect(const RECT* r) override {
        if (!r) return E_POINTER;
        area_ = *r;
        place();
        return S_OK;
    }
    IFACEMETHODIMP DoPreview() override {
        if (window_) return S_OK;
        if (!stream_ || !parent_ || !IsWindow(parent_)) return E_UNEXPECTED;
        if (switchedOff()) return E_FAIL;
        return guarded([&]() -> HRESULT {
            const vv::Deadline deadline(5000);
            vv::Molecule mol;
            const HRESULT hr = loadStructure(stream_, mol, deadline);
            if (FAILED(hr)) return hr;
            auto scene = std::make_unique<vv::Scene>();
            const bool ribbon = mol.ribbon();
            if (!vv::buildScene(mol, *scene, 2, deadline)) return E_FAIL;
            describe(mol, ribbon);
            view_ = scene->view;
            zoom_ = 1;
            scene_ = std::move(scene);
            fine_ = true;
            if (!classHeld_ && !(classHeld_ = holdClass())) return E_FAIL;
            const std::wstring name = L"VibeView: " + title_ + L", " + facts_;     // read out by screen readers
            CreateWindowExW(0, kWindowClass, name.c_str(), WS_CHILD | WS_VISIBLE | WS_CLIPSIBLINGS, area_.left, area_.top,
                            std::max(0L, area_.right - area_.left), std::max(0L, area_.bottom - area_.top), parent_, nullptr, gInstance, this);
            if (!window_) { scene_.reset(); return E_FAIL; }
            return S_OK;
        });
    }
    IFACEMETHODIMP Unload() override {
        if (window_) DestroyWindow(window_);
        window_ = nullptr;
        scene_.reset();
        picture_ = vv::Picture();
        releasePointer(stream_);
        return S_OK;
    }
    IFACEMETHODIMP SetFocus() override {
        if (!window_) return S_FALSE;
        ::SetFocus(window_);
        return S_OK;
    }
    IFACEMETHODIMP QueryFocus(HWND* w) override {
        if (!w) return E_INVALIDARG;
        *w = GetFocus();
        return *w ? S_OK : HRESULT_FROM_WIN32(GetLastError() ? GetLastError() : ERROR_NOT_FOUND);
    }
    IFACEMETHODIMP TranslateAccelerator(MSG* m) override {
        if (!m) return E_POINTER;
        return frame_ ? frame_->TranslateAccelerator(m) : S_FALSE;
    }

    // IPreviewHandlerVisuals
    IFACEMETHODIMP SetBackgroundColor(COLORREF c) override { hostBack_ = c; hasBack_ = true; redraw(); return S_OK; }
    IFACEMETHODIMP SetTextColor(COLORREF c) override { hostText_ = c; hasText_ = true; redraw(); return S_OK; }
    IFACEMETHODIMP SetFont(const LOGFONTW* f) override {
        if (!f) return E_POINTER;
        hostFont_ = *f;
        hostFont_.lfFaceName[LF_FACESIZE - 1] = 0;
        hasFont_ = hostFont_.lfFaceName[0] != 0;
        redraw();
        return S_OK;
    }

    // IObjectWithSite
    IFACEMETHODIMP SetSite(IUnknown* site) override {
        releasePointer(frame_);
        releasePointer(site_);
        if (site) {
            site_ = site;
            site_->AddRef();
            if (FAILED(site_->QueryInterface(IID_PPV_ARGS(&frame_)))) frame_ = nullptr;
        }
        return S_OK;
    }
    IFACEMETHODIMP GetSite(REFIID iid, void** out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        return site_ ? site_->QueryInterface(iid, out) : E_FAIL;
    }

    // IOleWindow
    IFACEMETHODIMP GetWindow(HWND* w) override { if (!w) return E_INVALIDARG; *w = window_; return window_ ? S_OK : E_FAIL; }
    IFACEMETHODIMP ContextSensitiveHelp(BOOL) override { return E_NOTIMPL; }

    LRESULT message(HWND w, UINT m, WPARAM wp, LPARAM lp) {
        switch (m) {
        case WM_NCCREATE: window_ = w; break;
        case WM_NCDESTROY: window_ = nullptr; SetWindowLongPtrW(w, GWLP_USERDATA, 0); break;
        case WM_ERASEBKGND: return 1;
        case WM_PAINT: {
            PAINTSTRUCT p;
            if (const HDC dc = BeginPaint(w, &p)) { paint(dc); EndPaint(w, &p); }
            return 0;
        }
        case WM_PRINTCLIENT: paint(reinterpret_cast<HDC>(wp)); return 0;
        case WM_SIZE: case WM_DPICHANGED_AFTERPARENT: case WM_SYSCOLORCHANGE: case WM_THEMECHANGED: rough(); return 0;
        case WM_LBUTTONDOWN: case WM_RBUTTONDOWN:
            ::SetFocus(w);
            SetCapture(w);
            last_ = {GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
            return 0;
        case WM_LBUTTONUP: case WM_RBUTTONUP: if (GetCapture() == w) ReleaseCapture(); return 0;
        case WM_MOUSEMOVE:
            if (GetCapture() == w && (wp & (MK_LBUTTON | MK_RBUTTON))) {
                const POINT p{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
                const float by = 3.2f / float(std::max(80, shorterSide()));
                view_.turn(float(p.x - last_.x) * by, float(last_.y - p.y) * by);
                last_ = p;
                rough();
            }
            return 0;
        case WM_LBUTTONDBLCLK: if (scene_) { view_ = scene_->view; zoom_ = 1; rough(); } return 0;
        case WM_MOUSEWHEEL: magnify(std::pow(1.0015f, float(GET_WHEEL_DELTA_WPARAM(wp)))); return 0;
        case WM_GETDLGCODE: return DLGC_WANTARROWS;
        case WM_KEYDOWN: {
            constexpr float step = 0.17f;            // ten degrees
            switch (wp) {
            case VK_LEFT: view_.turn(-step, 0); break;
            case VK_RIGHT: view_.turn(step, 0); break;
            case VK_UP: view_.turn(0, step); break;
            case VK_DOWN: view_.turn(0, -step); break;
            case VK_ADD: case VK_OEM_PLUS: magnify(1.15f); return 0;
            case VK_SUBTRACT: case VK_OEM_MINUS: magnify(1 / 1.15f); return 0;
            default: return DefWindowProcW(w, m, wp, lp);
            }
            rough();
            return 0;
        }
        case WM_TIMER:
            if (wp == 1) { KillTimer(w, 1); fine_ = true; InvalidateRect(w, nullptr, FALSE); }
            return 0;
        }
        return DefWindowProcW(w, m, wp, lp);
    }

private:
    ~Preview() {
        Unload();
        releasePointer(frame_);
        releasePointer(site_);
        if (classHeld_) dropClass();
        releaseModule();
    }

    void describe(const vv::Molecule& m, bool ribbon) {
        title_ = shown(m.title);
        const size_t b = title_.find_first_not_of(L' ');
        title_ = b == std::wstring::npos ? std::wstring() : title_.substr(b);
        const std::wstring atoms = counted(m.atomCount(), L"atom", L"atoms");
        if (ribbon) {
            size_t residues = 0;
            for (const vv::Residue& r : m.residues) residues += r.kind == vv::Polymer::protein || r.kind == vv::Polymer::nucleic;
            const int chains = m.chainsShown();
            facts_ = counted(size_t(chains), L"chain", L"chains") + L" · " + counted(residues, L"residue", L"residues") + L" · " + atoms;
        } else facts_ = shown(m.formula()) + L" · " + atoms;
        source_ = shown(m.format);
        if (m.truncated) source_ += L" · too big to show whole";
        else if (m.more) source_ += L" · first of several structures";
        if (title_.empty()) { title_ = facts_; facts_ = source_; source_.clear(); }
    }

    int shorterSide() const { RECT r{}; if (window_) GetClientRect(window_, &r); return int(std::min(r.right, r.bottom)); }
    void place() { if (window_) SetWindowPos(window_, nullptr, area_.left, area_.top, std::max(0L, area_.right - area_.left), std::max(0L, area_.bottom - area_.top), SWP_NOZORDER | SWP_NOACTIVATE); }
    void redraw() { if (window_) InvalidateRect(window_, nullptr, FALSE); }
    void magnify(float by) { zoom_ = std::clamp(zoom_ * by, 0.4f, 12.f); rough(); }
    /// Draws quickly now and finely once the mouse rests.
    void rough() {
        fine_ = false;
        if (!window_) return;
        InvalidateRect(window_, nullptr, FALSE);
        SetTimer(window_, 1, 160, nullptr);
    }

    Colours colours() const {
        HIGHCONTRASTW contrast{sizeof contrast};
        if (SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof contrast, &contrast, 0) && (contrast.dwFlags & HCF_HIGHCONTRASTON))
            return {GetSysColor(COLOR_WINDOW), GetSysColor(COLOR_WINDOWTEXT), GetSysColor(COLOR_WINDOWTEXT)};
        DWORD light = 1, size = sizeof light;
        RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &light, &size);
        // VibeView's own scene colours. The host's are taken only when they suit the theme: some hosts say white while
        // the rest of their window is dark.
        COLORREF back = light ? RGB(0xED, 0xEF, 0xF4) : RGB(0x1E, 0x21, 0x26), text = light ? RGB(0x1A, 0x1A, 0x1F) : RGB(0xF2, 0xF2, 0xF2);
        if (hasBack_ && (brightness(hostBack_) > 0.5) == (light != 0)) back = hostBack_;
        if (hasText_ && std::fabs(brightness(hostText_) - brightness(back)) > 0.4) text = hostText_;
        return {back, text, blend(text, back, 0.38)};
    }

    void paint(HDC dc) {
        RECT all{};
        GetClientRect(window_, &all);
        const int w = std::min(all.right, 8000L), h = std::min(all.bottom, 8000L);
        if (w <= 0 || h <= 0) return;
        const int dpi = int(std::max(48u, GetDpiForWindow(window_)));
        const auto px = [&](int v) { return MulDiv(v, dpi, 96); };
        const Colours c = colours();

        LOGFONTW font{};
        NONCLIENTMETRICSW metrics{sizeof metrics};
        if (SystemParametersInfoForDpi(SPI_GETNONCLIENTMETRICS, sizeof metrics, &metrics, 0, UINT(dpi))) font = metrics.lfMessageFont;
        else { font.lfHeight = -px(12); wcscpy_s(font.lfFaceName, L"Segoe UI"); }
        if (hasFont_) {
            font = hostFont_;
            const long tall = std::clamp(std::labs(font.lfHeight), long(px(10)), long(px(24)));
            font.lfHeight = -tall;
        }
        LOGFONTW strong = font;
        strong.lfWeight = FW_SEMIBOLD;
        strong.lfHeight = MulDiv(font.lfHeight, 115, 100);

        const HDC memory = CreateCompatibleDC(dc);
        if (!memory) return;
        BITMAPINFO info{};
        info.bmiHeader.biSize = sizeof info.bmiHeader;
        info.bmiHeader.biWidth = w;
        info.bmiHeader.biHeight = -h;
        info.bmiHeader.biPlanes = 1;
        info.bmiHeader.biBitCount = 32;
        void* bits = nullptr;
        const HBITMAP sheet = CreateDIBSection(memory, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
        const HFONT plain = CreateFontIndirectW(&font), bold = CreateFontIndirectW(&strong);
        if (sheet && bits) {
            const HGDIOBJ before = SelectObject(memory, sheet);
            uint32_t* pixel = static_cast<uint32_t*>(bits);
            const uint32_t back = uint32_t(GetRValue(c.back)) << 16 | uint32_t(GetGValue(c.back)) << 8 | GetBValue(c.back);
            std::fill(pixel, pixel + size_t(w) * size_t(h), back);

            const std::wstring* lines[3] = {&title_, &facts_, &source_};
            const HFONT fonts[3] = {bold, plain, plain};
            int height[3] = {0, 0, 0}, total = 0;
            const HGDIOBJ oldFont = SelectObject(memory, plain);
            for (int i = 0; i < 3; i++) {
                if (lines[i]->empty()) continue;
                TEXTMETRICW t{};
                SelectObject(memory, fonts[i]);
                GetTextMetricsW(memory, &t);
                height[i] = t.tmHeight + px(2);
                total += height[i];
            }
            total += px(20);
            const bool room = h > total + px(60);    // a low pane shows the molecule alone
            const int below = room ? total : 0;
            molecule(pixel, w, h, h - below, back);
            if (room) {
                GdiFlush();
                SetBkMode(memory, TRANSPARENT);
                int y = h - total + px(6);
                for (int i = 0; i < 3; i++) {
                    if (lines[i]->empty()) continue;
                    SelectObject(memory, fonts[i]);
                    ::SetTextColor(memory, i == 0 ? c.text : c.quiet);
                    RECT line{px(14), y, w - px(14), y + height[i]};
                    DrawTextW(memory, lines[i]->c_str(), int(lines[i]->size()), &line, DT_CENTER | DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
                    y += height[i];
                }
            }
            SelectObject(memory, oldFont);
            BitBlt(dc, 0, 0, w, h, memory, 0, 0, SRCCOPY);
            SelectObject(memory, before);
        }
        if (plain) DeleteObject(plain);
        if (bold) DeleteObject(bold);
        if (sheet) DeleteObject(sheet);
        DeleteDC(memory);
    }

    /// Draws the molecule into the upper `height` rows of the sheet.
    void molecule(uint32_t* sheet, int w, int h, int height, uint32_t back) {
        if (!scene_ || height <= 0) return;
        guarded([&]() -> HRESULT {
            // While it turns, heavy structures are drawn with fewer pixels.
            const int part = fine_ ? 1 : coarse_;
            vv::RenderOptions o;
            o.width = std::max(1, w / part);
            o.height = std::max(1, height / part);
            o.zoom = zoom_;
            o.samples = fine_ ? (w * height > 1500000 ? 2 : 3) : 1;
            const ULONGLONG start = GetTickCount64();
            if (!vv::render(*scene_, view_, o, picture_, vv::Deadline(3000))) return E_FAIL;
            const ULONGLONG took = GetTickCount64() - start;
            if (!fine_) { if (took > 45 && coarse_ < 4) coarse_++; else if (took < 12 && coarse_ > 1) coarse_--; }
            const uint32_t br = back & 0xFF00FF, bg = back & 0x00FF00;
            for (int y = 0; y < std::min(height, h); y++) {
                const int sy = std::min(y / part, picture_.height - 1);
                const uint32_t* from = picture_.pixels.data() + size_t(sy) * size_t(picture_.width);
                uint32_t* to = sheet + size_t(y) * size_t(w);
                for (int x = 0; x < w; x++) {
                    const uint32_t p = from[std::min(x / part, picture_.width - 1)], a = (p >> 24) + (p >> 31);      // 0...256
                    if (a == 0) continue;
                    to[x] = ((((p & 0xFF00FF) * a + br * (256 - a)) >> 8) & 0xFF00FF) | ((((p & 0x00FF00) * a + bg * (256 - a)) >> 8) & 0x00FF00);
                }
            }
            return S_OK;
        });
    }

    std::atomic<long> uses_{1};
    IStream* stream_ = nullptr;
    IUnknown* site_ = nullptr;
    IPreviewHandlerFrame* frame_ = nullptr;
    HWND parent_ = nullptr, window_ = nullptr;
    RECT area_{};
    bool classHeld_ = false;

    COLORREF hostBack_ = 0, hostText_ = 0;
    LOGFONTW hostFont_{};
    bool hasBack_ = false, hasText_ = false, hasFont_ = false;

    std::unique_ptr<vv::Scene> scene_;
    vv::Picture picture_;
    vv::Rotation view_;
    float zoom_ = 1;
    bool fine_ = false;
    int coarse_ = 1;
    POINT last_{};
    std::wstring title_, facts_, source_;
};

LRESULT CALLBACK windowProcedure(HWND w, UINT m, WPARAM wp, LPARAM lp) {
    if (m == WM_NCCREATE) SetWindowLongPtrW(w, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW*>(lp)->lpCreateParams));
    Preview* p = reinterpret_cast<Preview*>(GetWindowLongPtrW(w, GWLP_USERDATA));
    if (!p) return DefWindowProcW(w, m, wp, lp);
    LRESULT result = 0;
    if (FAILED(guarded([&]() -> HRESULT { result = p->message(w, m, wp, lp); return S_OK; }))) return 0;
    return result;
}

}  // namespace

HRESULT createPreview(REFIID iid, void** out) {
    Preview* p = new (std::nothrow) Preview;
    if (!p) return E_OUTOFMEMORY;
    const HRESULT hr = p->QueryInterface(iid, out);
    p->Release();
    return hr;
}
