#include "window_state.h"

#include <cstdlib>
#include <ctime>

namespace {

constexpr wchar_t kWindowSection[] = L"window";
constexpr wchar_t kRestartSection[] = L"restart";

// A restart note older than this is ignored, so an update that never
// relaunched Yappa cannot make a later, ordinary start come up minimized.
constexpr long long kRestartNoteMaxAgeSeconds = 10 * 60;

// Marks a number that is missing from the file.
constexpr long long kMissing = -1000000;

std::wstring StateFilePath() {
  wchar_t app_data[MAX_PATH] = {};
  const DWORD length = GetEnvironmentVariableW(L"APPDATA", app_data, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) {
    return std::wstring();
  }
  std::wstring directory = std::wstring(app_data) + L"\\Yappa";
  CreateDirectoryW(directory.c_str(), nullptr);
  return directory + L"\\window-state.ini";
}

// Reads a whole number, or `fallback` when the key is missing or not one.
long long ReadInt(const std::wstring& path, const wchar_t* section,
                  const wchar_t* key, long long fallback) {
  wchar_t text[32] = {};
  const DWORD length =
      GetPrivateProfileStringW(section, key, L"", text, 32, path.c_str());
  if (length == 0) {
    return fallback;
  }
  wchar_t* end = nullptr;
  const long long value = wcstoll(text, &end, 10);
  return end == text ? fallback : value;
}

void WriteText(const std::wstring& path, const wchar_t* section,
               const wchar_t* key, const std::wstring& value) {
  WritePrivateProfileStringW(section, key, value.c_str(), path.c_str());
}

void WriteInt(const std::wstring& path, const wchar_t* section,
              const wchar_t* key, long long value) {
  WriteText(path, section, key, std::to_wstring(value));
}

bool IsMaximizedPlacement(const WINDOWPLACEMENT& placement) {
  return placement.showCmd == SW_SHOWMAXIMIZED ||
         (placement.showCmd == SW_SHOWMINIMIZED &&
          (placement.flags & WPF_RESTORETOMAXIMIZED) != 0);
}

}  // namespace

WindowState::WindowState() : path_(StateFilePath()) {}

void WindowState::Restore(HWND window) {
  if (path_.empty()) {
    return;
  }
  const long long left = ReadInt(path_, kWindowSection, L"left", kMissing);
  const long long top = ReadInt(path_, kWindowSection, L"top", kMissing);
  const long long right = ReadInt(path_, kWindowSection, L"right", kMissing);
  const long long bottom = ReadInt(path_, kWindowSection, L"bottom", kMissing);
  maximized_ = ReadInt(path_, kWindowSection, L"maximized", 0) != 0;

  if (left != kMissing && top != kMissing && right != kMissing &&
      bottom != kMissing && right - left >= 200 && bottom - top >= 200 &&
      right - left <= 32768 && bottom - top <= 32768 &&
      left > -100000 && left < 100000 && top > -100000 && top < 100000) {
    WINDOWPLACEMENT placement = {};
    placement.length = sizeof(WINDOWPLACEMENT);
    if (GetWindowPlacement(window, &placement)) {
      placement.rcNormalPosition.left = static_cast<LONG>(left);
      placement.rcNormalPosition.top = static_cast<LONG>(top);
      placement.rcNormalPosition.right = static_cast<LONG>(right);
      placement.rcNormalPosition.bottom = static_cast<LONG>(bottom);
      // Keeps the window hidden for now. Windows moves a position that is
      // no longer on any screen back into view.
      placement.showCmd = SW_HIDE;
      placement.flags = 0;
      SetWindowPlacement(window, &placement);
    }
  }

  const long long written = ReadInt(path_, kRestartSection, L"time", 0);
  if (written != 0) {
    const long long age = static_cast<long long>(std::time(nullptr)) - written;
    if (age >= 0 && age <= kRestartNoteMaxAgeSeconds) {
      start_minimized_ = ReadInt(path_, kRestartSection, L"minimized", 0) != 0;
      start_unfocused_ = ReadInt(path_, kRestartSection, L"unfocused", 0) != 0;
    }
    // The note is for one start only.
    WritePrivateProfileStringW(kRestartSection, nullptr, nullptr,
                               path_.c_str());
  }
}

void WindowState::Show(HWND window) {
  WINDOWPLACEMENT placement = {};
  placement.length = sizeof(WINDOWPLACEMENT);
  if (!GetWindowPlacement(window, &placement)) {
    ShowWindow(window, SW_SHOWNORMAL);
    return;
  }
  placement.flags = 0;
  if (start_minimized_) {
    placement.showCmd = SW_SHOWMINNOACTIVE;
    if (maximized_) {
      placement.flags = WPF_RESTORETOMAXIMIZED;
    }
  } else if (maximized_) {
    placement.showCmd = SW_SHOWMAXIMIZED;
  } else if (start_unfocused_) {
    placement.showCmd = SW_SHOWNOACTIVATE;
  } else {
    placement.showCmd = SW_SHOWNORMAL;
  }
  const bool behind = start_unfocused_ && !start_minimized_;
  start_minimized_ = false;
  start_unfocused_ = false;
  SetWindowPlacement(window, &placement);
  if (behind) {
    // A maximized window cannot be shown without activating it, so put it
    // behind what the person is working in instead.
    SetWindowPos(window, HWND_BOTTOM, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
  }
}

void WindowState::Save(const WINDOWPLACEMENT& placement) {
  Write(placement, false, false, false);
}

void WindowState::SaveForRestart(HWND window,
                                 const WINDOWPLACEMENT& placement) {
  const bool minimized = IsIconic(window) != FALSE;
  const bool unfocused = minimized || GetForegroundWindow() != window;
  Write(placement, true, minimized, unfocused);
}

void WindowState::Write(const WINDOWPLACEMENT& placement, bool restart_note,
                        bool minimized, bool unfocused) {
  if (path_.empty()) {
    return;
  }
  const bool maximized = IsMaximizedPlacement(placement);
  const RECT& rect = placement.rcNormalPosition;
  WriteInt(path_, kWindowSection, L"left", rect.left);
  WriteInt(path_, kWindowSection, L"top", rect.top);
  WriteInt(path_, kWindowSection, L"right", rect.right);
  WriteInt(path_, kWindowSection, L"bottom", rect.bottom);
  WriteInt(path_, kWindowSection, L"maximized", maximized ? 1 : 0);
  if (restart_note) {
    const long long now = static_cast<long long>(std::time(nullptr));
    WriteInt(path_, kRestartSection, L"minimized", minimized ? 1 : 0);
    WriteInt(path_, kRestartSection, L"unfocused", unfocused ? 1 : 0);
    WriteInt(path_, kRestartSection, L"time", now);
  }
}
