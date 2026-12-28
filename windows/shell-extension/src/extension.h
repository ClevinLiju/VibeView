// Shared by the COM objects of the DLL.
#pragma once
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#define STRICT
#include <windows.h>
#include <objbase.h>
#include <objidl.h>
#include <ocidl.h>
#include <oleidl.h>
#include <propsys.h>
#include <shobjidl_core.h>
#include <thumbcache.h>
#include <new>
#include "scene.h"

// {BC268142-F0C0-4376-9D93-9E3B9DBE701D} and {B07FA4F7-021B-4B7E-87A9-604525818DC0}; also in explorer.nsh.
inline constexpr CLSID kThumbnailClass = {0xBC268142, 0xF0C0, 0x4376, {0x9D, 0x93, 0x9E, 0x3B, 0x9D, 0xBE, 0x70, 0x1D}};
inline constexpr CLSID kPreviewClass = {0xB07FA4F7, 0x021B, 0x4B7E, {0x87, 0xA9, 0x60, 0x45, 0x25, 0x81, 0x8D, 0xC0}};

extern HINSTANCE gInstance;
void holdModule();
void releaseModule();

/// Settings ▸ General ▸ File Explorer in VibeView: HKCU\Software\VibeView, ExplorerPictures = 0.
bool switchedOff();

/// Reads and parses a file, never more of it than needed. No exceptions: a failure is an HRESULT.
HRESULT loadStructure(IStream* stream, vv::Molecule& mol, const vv::Deadline& deadline);

HRESULT createPreview(REFIID iid, void** out);

/// Runs `f`, which may allocate, and turns any exception into an HRESULT: none may cross a COM boundary.
template <class F> HRESULT guarded(F f) noexcept {
    try { return f(); }
    catch (const std::bad_alloc&) { return E_OUTOFMEMORY; }
    catch (...) { return E_FAIL; }
}

template <class T> void releasePointer(T*& p) { if (p) { T* q = p; p = nullptr; q->Release(); } }
