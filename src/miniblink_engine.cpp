#include "miniblink_engine.h"

#include <climits>
#include <system_error>

// Use the header from the exact source revision that built the DLL.
#ifndef WIN32
#define WIN32
#endif
#include "mbvip/core/mb.h"

namespace jisu {
namespace {

void MB_CALL_TYPE BlinkBarrier(void*, void*) {}

std::string Utf8(std::wstring_view s) {
  if (s.empty() || s.size() > INT_MAX) return {};
  const int length = static_cast<int>(s.size());
  const int count = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, s.data(), length, nullptr, 0, nullptr, nullptr);
  if (!count) return {};
  std::string result(static_cast<size_t>(count), '\0');
  if (!WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, s.data(), length, result.data(), count, nullptr, nullptr)) return {};
  return result;
}

}  // namespace

struct MiniBlinkEngine::Impl {
  HMODULE module = nullptr;
  HANDLE profileLock = INVALID_HANDLE_VALUE;
  mbWebView view = 0;
  HWND surface = nullptr;
  std::filesystem::path cookies, storage;
  FN_mbInit init = nullptr;
#define JISU_MINIBLINK_EXPORTS(X) \
  X(mbCreateWebWindow) X(mbGetHostHWND) X(mbDestroyWebView) X(mbShowWindow) X(mbSetFocus) \
  X(mbRunMessageLoop) X(mbExitMessageLoop) X(mbLoadURL) \
  X(mbGoBack) X(mbGoForward) X(mbReload) X(mbSetCookieJarFullPath) X(mbSetLocalStorageFullPath) \
  X(mbPerformCookieCommand) X(mbCallBlinkThreadSync)
#define DECLARE(name) FN_##name name = nullptr;
  JISU_MINIBLINK_EXPORTS(DECLARE)
#undef DECLARE
};

MiniBlinkEngine::MiniBlinkEngine() : impl_(std::make_unique<Impl>()) {}
MiniBlinkEngine::~MiniBlinkEngine() {
  CloseView();
  if (impl_->profileLock != INVALID_HANDLE_VALUE) CloseHandle(impl_->profileLock);
}

bool MiniBlinkEngine::Initialize(const std::filesystem::path& dll, const std::filesystem::path& profile,
                                 std::wstring& error) {
  if (impl_->module || !dll.is_absolute() || !profile.is_absolute()) {
    error = L"Expected an absolute DLL path and an isolated MiniBlink profile.";
    return false;
  }
  impl_->cookies = profile / L"cookies.dat";
  impl_->storage = profile / L"local-storage";
  std::error_code ec;
  std::filesystem::create_directories(impl_->storage, ec);
  if (ec) {
    error = L"Could not create the MiniBlink profile.";
    return false;
  }
  const auto lock = profile / L"profile.lock";
  impl_->profileLock = CreateFileW(lock.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_ALWAYS,
                                   FILE_ATTRIBUTE_NORMAL, nullptr);
  if (impl_->profileLock == INVALID_HANDLE_VALUE) {
    error = L"Could not open the profile. The MiniBlink test window may already be running.";
    return false;
  }
  const auto module = LoadLibraryExW(dll.c_str(), nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!module) {
    error = L"MiniBlink DLL could not be loaded (Windows error " + std::to_wstring(GetLastError()) + L").";
    return false;
  }
  impl_->init = reinterpret_cast<FN_mbInit>(GetProcAddress(module, "mbInit"));
#define RESOLVE(name) impl_->name = reinterpret_cast<FN_##name>(GetProcAddress(module, #name));
  JISU_MINIBLINK_EXPORTS(RESOLVE)
#undef RESOLVE
#define MISSING(name) || !impl_->name
  if (!impl_->init JISU_MINIBLINK_EXPORTS(MISSING)) {
    FreeLibrary(module);
    error = L"The DLL does not export the required MiniBlink 132 API.";
    return false;
  }
#undef MISSING
#undef JISU_MINIBLINK_EXPORTS
  impl_->module = module;
  impl_->init(nullptr);
  return true;
}

bool MiniBlinkEngine::Embed(HWND parent) {
  if (!impl_->module || !parent || impl_->view) return false;
  impl_->view = impl_->mbCreateWebWindow(MB_WINDOW_TYPE_CONTROL, parent, 0, 0, 1, 1);
  if (!impl_->view) return false;
  impl_->surface = impl_->mbGetHostHWND(impl_->view);
  if (!impl_->surface || GetParent(impl_->surface) != parent) {
    CloseView();
    return false;
  }
  impl_->mbSetCookieJarFullPath(impl_->view, impl_->cookies.c_str());
  impl_->mbSetLocalStorageFullPath(impl_->view, impl_->storage.c_str());
  impl_->mbShowWindow(impl_->view, TRUE);
  return true;
}

HWND MiniBlinkEngine::Surface() const { return impl_->surface; }

void MiniBlinkEngine::Layout(const RECT& bounds) {
  if (!impl_->surface || bounds.right <= bounds.left || bounds.bottom <= bounds.top) return;
  // The engine handles real WM_SIZE on its native child window.
  SetWindowPos(impl_->surface, nullptr, bounds.left, bounds.top, bounds.right - bounds.left,
               bounds.bottom - bounds.top, SWP_NOACTIVATE | SWP_NOZORDER);
}

bool MiniBlinkEngine::Navigate(std::wstring_view url) {
  if (!impl_->view || url.find(L'\0') != std::wstring_view::npos) return false;
  const auto value = Utf8(url);
  if (value.empty()) return false;
  impl_->mbLoadURL(impl_->view, value.c_str());
  return true;
}

void MiniBlinkEngine::Back() { if (impl_->view) impl_->mbGoBack(impl_->view); }
void MiniBlinkEngine::Forward() { if (impl_->view) impl_->mbGoForward(impl_->view); }
void MiniBlinkEngine::Reload() { if (impl_->view) impl_->mbReload(impl_->view); }
void MiniBlinkEngine::Focus() { if (impl_->view) impl_->mbSetFocus(impl_->view); }
void MiniBlinkEngine::Run() { impl_->mbRunMessageLoop(); }
void MiniBlinkEngine::Stop() { impl_->mbExitMessageLoop(); }
void MiniBlinkEngine::FlushCookies() {
  if (!impl_->view) return;
  impl_->mbPerformCookieCommand(impl_->view, mbCookieCommandFlushCookiesToFile);
  impl_->mbCallBlinkThreadSync(BlinkBarrier, nullptr, nullptr);
}
void MiniBlinkEngine::CloseView() {
  if (!impl_->view) return;
  const auto handle = impl_->view;
  impl_->view = 0;
  impl_->surface = nullptr;
  impl_->mbDestroyWebView(handle);
}

}  // namespace jisu
