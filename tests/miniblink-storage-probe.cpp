// This host only loads synthetic loopback test pages, with a disposable profile.
#ifndef WIN32
#define WIN32
#endif
#include "mbvip/core/mb.h"

#include <cstdio>
#include <cwchar>
#include <filesystem>
#include <string>
#include <string_view>

namespace {
void MB_CALL_TYPE onUiTimer(mbWebView, void*) { mbExitMessageLoop(); }
void MB_CALL_TYPE onBlinkBarrier(void*, void*) {}
}

int wmain(int argc, wchar_t** argv) {
  if (argc != 5) return 2;
  wchar_t* end = nullptr;
  const auto port = std::wcstoul(argv[3], &end, 10);
  const std::wstring_view mode(argv[4]);
  if (!port || port > 65535 || *end || (mode != L"write" && mode != L"read")) return 2;

  namespace fs = std::filesystem;
  const auto dll = fs::absolute(argv[1]);
  const auto profile = fs::absolute(argv[2]);
  const auto storage = profile / L"local-storage";
  const auto cookies = profile / L"probe-cookies.dat";
  fs::create_directories(storage);

  g_hMiniblinkMod = LoadLibraryExW(dll.c_str(), nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!g_hMiniblinkMod) {
    std::fprintf(stderr, "LoadLibraryExW failed: %lu\n", GetLastError());
    return 2;
  }
  mbFillFuncPtr();
  if (!GetProcAddress(g_hMiniblinkMod, "mbInit") || !mbCreateWebWindow || !mbLoadURL || !mbShowWindow ||
      !mbRunMessageLoop || !mbExitMessageLoop || !mbSetCookieJarFullPath || !mbSetLocalStorageFullPath ||
      !mbPerformCookieCommand || !mbCallBlinkThreadSync || !mbDestroyWebView || !mbPostToUiThreadDelay) {
    std::fputs("MiniBlink DLL is missing a required storage-test export\n", stderr);
    return 2;
  }

  mbInit(nullptr);
  const auto view = mbCreateWebWindow(MB_WINDOW_TYPE_POPUP, nullptr, 0, 0, 640, 480);
  if (!view) return 2;
  mbSetCookieJarFullPath(view, cookies.c_str());
  mbSetLocalStorageFullPath(view, storage.c_str());
  const std::string url = "http://127.0.0.1:" + std::to_string(port) + (mode == L"write" ? "/write" : "/read");
  mbLoadURL(view, url.c_str());
  mbShowWindow(view, TRUE);
  // Let the normal message loop run, including MiniBlink's 1.5 s delayed localStorage write.
  // The fixture, not this timer or the process exit code, confirms page success.
  mbPostToUiThreadDelay(onUiTimer, nullptr, 10000);
  mbRunMessageLoop();

  if (mode == L"write") {
    mbPerformCookieCommand(view, mbCookieCommandFlushCookiesToFile);
    mbCallBlinkThreadSync(onBlinkBarrier, nullptr, nullptr);
  }
  mbDestroyWebView(view);
  return 0;
}
