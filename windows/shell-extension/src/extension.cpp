// The DLL that Windows Explorer loads in its helper processes (dllhost.exe for thumbnails, prevhost.exe for the
// preview pane). It reads nothing but the stream it is given, starts nothing and opens no connection.
#include "extension.h"
#include <atomic>
#include <algorithm>

HINSTANCE gInstance = nullptr;
static std::atomic<long> gUses{0};
void holdModule() { gUses++; }
void releaseModule() { gUses--; }

bool switchedOff() {
    DWORD value = 1, size = sizeof value;
    return RegGetValueW(HKEY_CURRENT_USER, L"Software\\VibeView", L"ExplorerPictures", RRF_RT_REG_DWORD, nullptr, &value, &size) == ERROR_SUCCESS && value == 0;
}

HRESULT loadStructure(IStream* stream, vv::Molecule& mol, const vv::Deadline& deadline) {
    if (!stream) return E_UNEXPECTED;
    const LARGE_INTEGER zero{};
    stream->Seek(zero, STREAM_SEEK_SET, nullptr);    // a stream that cannot seek is at its start anyway
    std::string text;
    bool end = false;
    // Formats with their atoms at the top (cube, checkpoint, Molden files can have hundreds of megabytes) are done
    // with the first piece; the others are read on, four times as much each time.
    for (size_t want = 256u << 10;; want = std::min(want * 4, vv::kMaxBytes)) {
        while (!end && text.size() < want) {
            const size_t have = text.size();
            const ULONG ask = ULONG(std::min<size_t>(want - have, 1u << 20));
            text.resize(have + ask);
            ULONG got = 0;
            const HRESULT hr = stream->Read(text.data() + have, ask, &got);
            if (got > ask) got = 0;
            text.resize(have + (SUCCEEDED(hr) ? got : 0));
            if (FAILED(hr)) return hr;
            if (got == 0) end = true;
            if (deadline.passed()) return HRESULT_FROM_WIN32(ERROR_TIMEOUT);
        }
        const bool whole = end || text.size() >= vv::kMaxBytes;
        switch (vv::parse(mol, text, whole, deadline)) {
        case vv::ParseResult::ok:
            if (!end && whole) mol.truncated = true;
            return S_OK;
        case vv::ParseResult::failed: return HRESULT_FROM_WIN32(ERROR_INVALID_DATA);
        case vv::ParseResult::needMore: if (whole) return HRESULT_FROM_WIN32(ERROR_INVALID_DATA);
        }
    }
}

namespace {

class Thumbnail final : public IInitializeWithStream, public IThumbnailProvider {
public:
    Thumbnail() { holdModule(); }

    IFACEMETHODIMP QueryInterface(REFIID iid, void** out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid == IID_IUnknown || iid == __uuidof(IInitializeWithStream)) *out = static_cast<IInitializeWithStream*>(this);
        else if (iid == __uuidof(IThumbnailProvider)) *out = static_cast<IThumbnailProvider*>(this);
        else return E_NOINTERFACE;
        AddRef();
        return S_OK;
    }
    IFACEMETHODIMP_(ULONG) AddRef() override { return ULONG(++uses_); }
    IFACEMETHODIMP_(ULONG) Release() override { const long n = --uses_; if (n == 0) delete this; return ULONG(n); }

    IFACEMETHODIMP Initialize(IStream* stream, DWORD) override {
        if (!stream) return E_INVALIDARG;
        if (stream_) return HRESULT_FROM_WIN32(ERROR_ALREADY_INITIALIZED);
        stream_ = stream;
        stream_->AddRef();
        return S_OK;
    }

    IFACEMETHODIMP GetThumbnail(UINT size, HBITMAP* bitmap, WTS_ALPHATYPE* alpha) override {
        if (!bitmap || !alpha) return E_POINTER;
        *bitmap = nullptr;
        *alpha = WTSAT_UNKNOWN;
        if (!stream_) return E_UNEXPECTED;
        if (size == 0) return E_INVALIDARG;
        if (switchedOff()) return E_FAIL;
        return guarded([&]() -> HRESULT {
            const vv::Deadline deadline(2500);
            const int side = int(std::clamp<UINT>(size, 16, 1024));
            vv::Picture picture;
            {
                vv::Molecule mol;
                const HRESULT hr = loadStructure(stream_, mol, deadline);
                if (FAILED(hr)) return hr;
                vv::Scene scene;
                if (!vv::buildScene(mol, scene, side > 128 ? 2 : 1, deadline)) return E_FAIL;
                vv::RenderOptions options;
                options.width = options.height = side;
                options.crop = true;
                options.samples = side <= 256 ? 4 : side <= 512 ? 3 : 2;
                if (!vv::render(scene, scene.view, options, picture, deadline)) return E_FAIL;
            }
            BITMAPINFO info{};
            info.bmiHeader.biSize = sizeof info.bmiHeader;
            info.bmiHeader.biWidth = picture.width;
            info.bmiHeader.biHeight = -picture.height;               // rows from the top
            info.bmiHeader.biPlanes = 1;
            info.bmiHeader.biBitCount = 32;
            info.bmiHeader.biCompression = BI_RGB;
            void* bits = nullptr;
            const HBITMAP made = CreateDIBSection(nullptr, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
            if (!made || !bits) { if (made) DeleteObject(made); return E_OUTOFMEMORY; }
            // WTSAT_ARGB: the colours are not multiplied by their opacity. The documentation does not say so, but Windows'
            // own thumbnails of transparent PNG files are made like that.
            std::copy(picture.pixels.begin(), picture.pixels.end(), static_cast<uint32_t*>(bits));
            *bitmap = made;
            *alpha = WTSAT_ARGB;
            return S_OK;
        });
    }

private:
    ~Thumbnail() { releasePointer(stream_); releaseModule(); }
    std::atomic<long> uses_{1};
    IStream* stream_ = nullptr;
};

class Factory final : public IClassFactory {
public:
    explicit Factory(bool preview) : preview_(preview) { holdModule(); }
    IFACEMETHODIMP QueryInterface(REFIID iid, void** out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (iid != IID_IUnknown && iid != IID_IClassFactory) return E_NOINTERFACE;
        *out = static_cast<IClassFactory*>(this);
        AddRef();
        return S_OK;
    }
    IFACEMETHODIMP_(ULONG) AddRef() override { return ULONG(++uses_); }
    IFACEMETHODIMP_(ULONG) Release() override { const long n = --uses_; if (n == 0) delete this; return ULONG(n); }
    IFACEMETHODIMP CreateInstance(IUnknown* outer, REFIID iid, void** out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (outer) return CLASS_E_NOAGGREGATION;
        if (preview_) return createPreview(iid, out);
        Thumbnail* t = new (std::nothrow) Thumbnail;
        if (!t) return E_OUTOFMEMORY;
        const HRESULT hr = t->QueryInterface(iid, out);
        t->Release();
        return hr;
    }
    IFACEMETHODIMP LockServer(BOOL lock) override { if (lock) holdModule(); else releaseModule(); return S_OK; }
private:
    ~Factory() { releaseModule(); }
    std::atomic<long> uses_{1};
    const bool preview_;
};

}  // namespace

STDAPI DllGetClassObject(REFCLSID clsid, REFIID iid, void** out) {
    if (!out) return E_POINTER;
    *out = nullptr;
    if (clsid != kThumbnailClass && clsid != kPreviewClass) return CLASS_E_CLASSNOTAVAILABLE;
    Factory* f = new (std::nothrow) Factory(clsid == kPreviewClass);
    if (!f) return E_OUTOFMEMORY;
    const HRESULT hr = f->QueryInterface(iid, out);
    f->Release();
    return hr;
}

STDAPI DllCanUnloadNow() { return gUses == 0 ? S_OK : S_FALSE; }

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) gInstance = instance;
    return TRUE;
}
