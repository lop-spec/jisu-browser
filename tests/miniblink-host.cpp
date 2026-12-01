// A native host for integration tests. This executable does not load WebView2
// or join the daily browser's profile, instance lock, or agent bridge.
#include "miniblink_engine.h"

#include <commctrl.h>
#include <shellapi.h>
#include <shlobj.h>

#include <algorithm>
#include <cwchar>
#include <filesystem>
#include <iterator>
#include <memory>
#include <string>
#include <string_view>

namespace {
constexpr int kAddress = 101, kBack = 102, kForward = 103, kReload = 104, kGo = 105;
constexpr UINT_PTR kCloseTimer = 1;

struct Host {
  jisu::MiniBlinkEngine engine;
  HWND edit = nullptr;
  bool fixture = false;
  bool closing = false;
  int result = 0;
};

void Arrange(HWND hwnd, Host& host) {
  RECT area{};
  GetClientRect(hwnd, &area);
  const int h = MulDiv(34, GetDpiForWindow(hwnd), 96);
  const int w = MulDiv(44, GetDpiForWindow(hwnd), 96);
  for (int n = 0; n < 3; ++n) MoveWindow(GetDlgItem(hwnd, kBack + n), n * w, 0, w, h, TRUE);
  MoveWindow(GetDlgItem(hwnd, kGo), std::max(3*w, static_cast<int>(area.right) - w), 0, w, h, TRUE);
  if (host.edit) MoveWindow(host.edit, 3*w, 2, std::max(1L, area.right - 4L*w), h-4, TRUE);
  host.engine.Layout(RECT{0, h, area.right, area.bottom});
}

void GoFromAddress(HWND hwnd, Host& host) {
  const int n = GetWindowTextLengthW(host.edit);
  if (n <= 0 || n > 32768) return;
  std::wstring url(static_cast<size_t>(n) + 1, L'\0');
  const int got = GetWindowTextW(host.edit, url.data(), n + 1);
  url.resize(got);
  if (!host.engine.Navigate(url)) {
    MessageBoxW(hwnd, L"The address could not be opened.", L"MiniBlink test host", MB_OK | MB_ICONINFORMATION);
  } else {
    host.engine.Focus();
  }
}

LRESULT CALLBACK AddressProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp, UINT_PTR, DWORD_PTR data) {
  if (msg == WM_CHAR && wp == VK_RETURN) {
    auto& host = *reinterpret_cast<Host*>(data);
    GoFromAddress(GetParent(hwnd), host);
    return 0;
  }
  return DefSubclassProc(hwnd, msg, wp, lp);
}

LRESULT CALLBACK WindowProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
  if (msg == WM_NCCREATE) {
    auto* create = reinterpret_cast<const CREATESTRUCTW*>(lp);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(create->lpCreateParams));
  }
  auto* host = reinterpret_cast<Host*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (host) {
    switch (msg) {
      case WM_SIZE: Arrange(hwnd, *host); return 0;
      case WM_COMMAND:
        switch (LOWORD(wp)) {
          case kBack: host->engine.Back(); return 0;
          case kForward: host->engine.Forward(); return 0;
          case kReload: host->engine.Reload(); return 0;
          case kGo: GoFromAddress(hwnd, *host); return 0;
        }
        break;
      case WM_TIMER:
        if (wp != kCloseTimer) break;
        KillTimer(hwnd, kCloseTimer);
        if (const auto surface = host->engine.Surface()) {
          RECT size{};
          GetClientRect(surface, &size);
          if (size.right < 350 || size.bottom < 220) host->result = 3;
        } else {
          host->result = 3;
        }
        [[fallthrough]];
      case WM_CLOSE:
        if (!host->closing) {
          host->closing = true;
          host->engine.FlushCookies();
          host->engine.Stop();
        }
        return 0;
    }
  }
  return DefWindowProcW(hwnd, msg, wp, lp);
}

bool CreateAddressBar(HWND window, Host& host, HINSTANCE instance) {
  auto create = [&](const wchar_t* type, const wchar_t* text, DWORD style, int id, DWORD ex = 0) {
    return CreateWindowExW(ex, type, text, WS_CHILD | WS_VISIBLE | style, 0, 0, 1, 1,
                           window, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), instance, nullptr);
  };
  if (!create(L"BUTTON", L"Back", 0, kBack) || !create(L"BUTTON", L"Next", 0, kForward) ||
      !create(L"BUTTON", L"Reload", 0, kReload) || !create(L"BUTTON", L"Go", 0, kGo)) return false;
  host.edit = create(L"EDIT", L"", ES_AUTOHSCROLL, kAddress, WS_EX_CLIENTEDGE);
  if (!host.edit || !SetWindowSubclass(host.edit, AddressProc, 1, reinterpret_cast<DWORD_PTR>(&host))) return false;
  SendMessageW(host.edit, EM_SETLIMITTEXT, 32768, 0);
  const auto font = reinterpret_cast<WPARAM>(GetStockObject(DEFAULT_GUI_FONT));
  for (int id = kAddress; id <= kGo; ++id) SendMessageW(GetDlgItem(window, id), WM_SETFONT, font, TRUE);
  return true;
}

}  // namespace

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int show) {
  int argc = 0;
  auto* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
  if (!argv) return 2;
  const auto free = [](wchar_t** value) { LocalFree(value); };
  const std::unique_ptr<wchar_t*, decltype(free)> args(argv, free);
  wchar_t executable[32768];
  const auto count = GetModuleFileNameW(nullptr, executable, static_cast<DWORD>(std::size(executable)));
  if (!count || count == std::size(executable)) return 2;
  const std::filesystem::path dll = std::filesystem::path(executable).parent_path() / L"mb132_x64.dll";
  std::filesystem::path profile;
  std::wstring url;
  Host host{};
  if (argc == 5) {
    if (_wcsicmp(dll.c_str(), argv[1]) != 0) return 2;
    host.fixture = true;
    wchar_t* end = nullptr;
    const auto port = std::wcstoul(argv[3], &end, 10);
    const std::wstring_view phase(argv[4]);
    if (!port || port > 65535 || *end || (phase != L"write" && phase != L"read")) return 2;
    profile = std::filesystem::path(argv[2]);
    url = L"http://127.0.0.1:" + std::to_wstring(port) + (phase == L"write" ? L"/write" : L"/read");
  } else if (argc <= 2) {
    PWSTR local = nullptr;
    if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local))) return 2;
    profile = std::filesystem::path(local) / L"JisuBrowser-MiniBlink-Host";
    CoTaskMemFree(local);
    if (argc == 2) url = argv[1];
  } else {
    return 2;
  }
  std::wstring error;
  if (!host.engine.Initialize(dll, profile, error)) {
    if (!host.fixture) MessageBoxW(nullptr, error.c_str(), L"MiniBlink test host", MB_OK | MB_ICONERROR);
    return 2;
  }
  const wchar_t* className = L"JisuMiniBlinkHost";
  WNDCLASSW wc{};
  wc.lpfnWndProc = WindowProc;
  wc.hInstance = instance;
  wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  wc.hbrBackground = GetSysColorBrush(COLOR_WINDOW);
  wc.lpszClassName = className;
  if (!RegisterClassW(&wc)) return 2;
  const HWND window = CreateWindowExW(0, className, L"Jisu Browser - MiniBlink test host",
                                      WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, CW_USEDEFAULT, CW_USEDEFAULT,
                                      1024, 768, nullptr, nullptr, instance, &host);
  if (!window || !CreateAddressBar(window, host, instance) || !host.engine.Embed(window)) return 2;
  ShowWindow(window, host.fixture ? SW_SHOWNOACTIVATE : show);
  Arrange(window, host);
  if (!url.empty()) {
    SetWindowTextW(host.edit, url.c_str());
    if (!host.engine.Navigate(url)) return 2;
  }
  if (host.fixture && !SetTimer(window, kCloseTimer, 10000, nullptr)) return 2;
  host.engine.Run();
  host.engine.CloseView();
  DestroyWindow(window);
  return host.result;
}
