#pragma once

#include <windows.h>

#include <filesystem>
#include <memory>
#include <string>
#include <string_view>

namespace jisu {

// Owned by the UI thread. MiniBlink 132 owns that thread's message loop; its
// pinned build does not implement mbUninit, so the loaded module lives until exit.
class MiniBlinkEngine final {
 public:
  MiniBlinkEngine();
  ~MiniBlinkEngine();
  MiniBlinkEngine(const MiniBlinkEngine&) = delete;
  MiniBlinkEngine& operator=(const MiniBlinkEngine&) = delete;

  bool Initialize(const std::filesystem::path& dll, const std::filesystem::path& profile, std::wstring& error);
  bool Embed(HWND parent);
  HWND Surface() const;
  void Layout(const RECT& bounds);
  bool Navigate(std::wstring_view url);
  void Back();
  void Forward();
  void Reload();
  void Focus();
  void Run();
  void Stop();
  void FlushCookies();
  void CloseView();

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

}  // namespace jisu
