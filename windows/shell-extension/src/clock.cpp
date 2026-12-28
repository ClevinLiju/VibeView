// The time limit of model.h.
#include "model.h"
#define WIN32_LEAN_AND_MEAN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

namespace vv {
namespace {
uint64_t worked() {                                  // processor time of this thread, in milliseconds
    FILETIME made, ended, kernel, user;
    if (!GetThreadTimes(GetCurrentThread(), &made, &ended, &kernel, &user)) return 0;
    const auto all = [](FILETIME t) { return uint64_t(t.dwHighDateTime) << 32 | t.dwLowDateTime; };
    return (all(kernel) + all(user)) / 10000;
}
}  // namespace

Deadline::Deadline(int milliseconds) : limit_(uint64_t(milliseconds)), start_(GetTickCount64()), before_(worked()) {}

bool Deadline::passed() const {
    const uint64_t waited = GetTickCount64() - start_;
    if (waited < limit_) return false;
    return waited >= 4 * limit_ || worked() - before_ >= limit_;
}
}  // namespace vv
