#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>
#include <variant>

#include "flutter/generated_plugin_registrant.h"

namespace {

// Whether the person asked to keep the system title bar.
bool SystemTitleBarRequested() {
  wchar_t value[8] = {};
  const DWORD length =
      GetEnvironmentVariableW(L"YAPPA_SYSTEM_TITLE_BAR", value, 8);
  return length > 0 && !(length == 1 && value[0] == L'0');
}

// Windows 11 draws a borderless window's top edge cleanly. Windows 10 leaves
// a white line there unless one pixel of the system frame is kept.
bool IsWindows11OrNewer() {
  using RtlGetVersionFunction = LONG WINAPI(OSVERSIONINFOW*);
  HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
  if (ntdll == nullptr) {
    return false;
  }
  auto rtl_get_version = reinterpret_cast<RtlGetVersionFunction*>(
      GetProcAddress(ntdll, "RtlGetVersion"));
  if (rtl_get_version == nullptr) {
    return false;
  }
  OSVERSIONINFOW version = {};
  version.dwOSVersionInfoSize = sizeof(OSVERSIONINFOW);
  if (rtl_get_version(&version) != 0) {
    return false;
  }
  return version.dwMajorVersion > 10 ||
         (version.dwMajorVersion == 10 && version.dwBuildNumber >= 22000);
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project), custom_chrome_(!SystemTitleBarRequested()) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  HWND hwnd = GetHandle();
  // Bring back the size and position from the last run before Flutter
  // measures the window.
  window_state_.Restore(hwnd);
  if (custom_chrome_) {
    // Makes Windows ask again how much of the window is frame, now that
    // this window answers that there is no title bar.
    SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                     SWP_NOACTIVATE | SWP_FRAMECHANGED);
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "yappa/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HandleWindowCall(call, std::move(result));
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    // Shows the window maximized, minimized or in the background when that
    // is how it was left.
    window_state_.Show(GetHandle());
    window_shown_ = true;
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::HandleWindowCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  HWND hwnd = GetHandle();
  const std::string& method = call.method_name();
  const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());

  if (method == "setFullScreen") {
    const bool* enabled = nullptr;
    if (args != nullptr) {
      const auto found = args->find(flutter::EncodableValue("enabled"));
      enabled =
          found == args->end() ? nullptr : std::get_if<bool>(&found->second);
    }
    if (enabled == nullptr) {
      result->Error("bad-arguments", "Expected {enabled: bool}.");
      return;
    }
    SetFullScreen(*enabled);
    NotifyChromeState();
  } else if (method == "prepareRestart") {
    window_state_.SaveForRestart(hwnd, CurrentPlacement());
  } else if (method == "getChromeState") {
    result->Success(ChromeState());
    return;
  } else if (method == "startDrag") {
    // Hands the mouse press in progress to Windows as a title bar drag, so
    // snapping to screen edges works as usual.
    ReleaseCapture();
    PostMessage(hwnd, WM_SYSCOMMAND, SC_MOVE | HTCAPTION, 0);
  } else if (method == "startResize") {
    const std::string* edge = nullptr;
    if (args != nullptr) {
      const auto found = args->find(flutter::EncodableValue("edge"));
      edge = found == args->end()
                 ? nullptr
                 : std::get_if<std::string>(&found->second);
    }
    WPARAM direction = 0;
    if (edge != nullptr && *edge == "top") {
      direction = WMSZ_TOP;
    } else if (edge != nullptr && *edge == "topLeft") {
      direction = WMSZ_TOPLEFT;
    } else if (edge != nullptr && *edge == "topRight") {
      direction = WMSZ_TOPRIGHT;
    } else {
      result->Error("bad-arguments", "Expected {edge: top|topLeft|topRight}.");
      return;
    }
    ReleaseCapture();
    PostMessage(hwnd, WM_SYSCOMMAND, SC_SIZE | direction, 0);
  } else if (method == "showWindowMenu") {
    ShowWindowMenu();
  } else if (method == "minimize") {
    ShowWindow(hwnd, SW_MINIMIZE);
  } else if (method == "toggleMaximize") {
    ShowWindow(hwnd, IsZoomed(hwnd) ? SW_RESTORE : SW_MAXIMIZE);
  } else if (method == "close") {
    PostMessage(hwnd, WM_CLOSE, 0, 0);
  } else if (method == "activate") {
    // A desktop notification was clicked: bring Yappa to the front.
    if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
    SetForegroundWindow(hwnd);
  } else if (method == "idleMillis") {
    // How long since the last keyboard or mouse input anywhere on this
    // computer, for automatic Away.
    LASTINPUTINFO info{};
    info.cbSize = sizeof(info);
    if (!GetLastInputInfo(&info)) {
      result->Error("unavailable", "GetLastInputInfo failed.");
      return;
    }
    const DWORD idle = GetTickCount() - info.dwTime;
    result->Success(flutter::EncodableValue(static_cast<int64_t>(idle)));
    return;
  } else {
    result->NotImplemented();
    return;
  }
  result->Success(flutter::EncodableValue(true));
}

flutter::EncodableValue FlutterWindow::ChromeState() {
  HWND hwnd = GetHandle();
  flutter::EncodableMap state;
  state[flutter::EncodableValue("custom")] =
      flutter::EncodableValue(custom_chrome_);
  state[flutter::EncodableValue("maximized")] =
      flutter::EncodableValue(hwnd != nullptr && IsZoomed(hwnd) != FALSE);
  state[flutter::EncodableValue("fullscreen")] =
      flutter::EncodableValue(fullscreen_);
  state[flutter::EncodableValue("active")] = flutter::EncodableValue(active_);
  // The Flutter view covers the top edge, so the title bar offers it.
  state[flutter::EncodableValue("resizeFromTitleBar")] =
      flutter::EncodableValue(true);
  return flutter::EncodableValue(state);
}

void FlutterWindow::NotifyChromeState() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr || !window_channel_) {
    return;
  }
  const bool maximized = IsZoomed(hwnd) != FALSE;
  if (maximized == notified_maximized_ &&
      fullscreen_ == notified_fullscreen_ && active_ == notified_active_) {
    return;
  }
  notified_maximized_ = maximized;
  notified_fullscreen_ = fullscreen_;
  notified_active_ = active_;
  window_channel_->InvokeMethod(
      "chromeStateChanged",
      std::make_unique<flutter::EncodableValue>(ChromeState()));
}

void FlutterWindow::ShowWindowMenu() {
  HWND hwnd = GetHandle();
  HMENU menu = hwnd == nullptr ? nullptr : GetSystemMenu(hwnd, FALSE);
  if (menu == nullptr) {
    return;
  }
  const bool maximized = IsZoomed(hwnd) != FALSE;
  const UINT when_maximized = MF_BYCOMMAND | (maximized ? MF_ENABLED : MF_GRAYED);
  const UINT when_normal = MF_BYCOMMAND | (maximized ? MF_GRAYED : MF_ENABLED);
  EnableMenuItem(menu, SC_RESTORE, when_maximized);
  EnableMenuItem(menu, SC_MOVE, when_normal);
  EnableMenuItem(menu, SC_SIZE, when_normal);
  EnableMenuItem(menu, SC_MAXIMIZE, when_normal);
  SetMenuDefaultItem(menu, SC_CLOSE, FALSE);

  POINT cursor = {};
  GetCursorPos(&cursor);
  ReleaseCapture();
  const BOOL command =
      TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, cursor.x, cursor.y,
                     0, hwnd, nullptr);
  if (command != 0) {
    PostMessage(hwnd, WM_SYSCOMMAND, static_cast<WPARAM>(command), 0);
  }
}

WINDOWPLACEMENT FlutterWindow::CurrentPlacement() {
  if (fullscreen_) {
    // Full screen is temporary; remember the window underneath it.
    return saved_placement_;
  }
  WINDOWPLACEMENT placement = {};
  placement.length = sizeof(WINDOWPLACEMENT);
  GetWindowPlacement(GetHandle(), &placement);
  return placement;
}

void FlutterWindow::SaveWindowState() {
  // Nothing to remember until the saved state has been applied and shown.
  if (GetHandle() == nullptr || !window_shown_) {
    return;
  }
  const WINDOWPLACEMENT placement = CurrentPlacement();
  if (placement.rcNormalPosition.right > placement.rcNormalPosition.left) {
    window_state_.Save(placement);
  }
}

void FlutterWindow::SetFullScreen(bool enabled) {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr || enabled == fullscreen_) {
    return;
  }

  if (enabled) {
    MONITORINFO monitor = {sizeof(MONITORINFO)};
    saved_placement_.length = sizeof(WINDOWPLACEMENT);
    if (!GetWindowPlacement(hwnd, &saved_placement_) ||
        !GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                        &monitor)) {
      return;
    }
    saved_style_ = GetWindowLong(hwnd, GWL_STYLE);
    // Set first so the resize below is not saved as the window's own size.
    fullscreen_ = true;
    SetWindowLong(hwnd, GWL_STYLE, saved_style_ & ~WS_OVERLAPPEDWINDOW);
    const RECT& area = monitor.rcMonitor;
    SetWindowPos(hwnd, HWND_TOP, area.left, area.top, area.right - area.left,
                 area.bottom - area.top,
                 SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  } else {
    SetWindowLong(hwnd, GWL_STYLE, saved_style_);
    SetWindowPlacement(hwnd, &saved_placement_);
    SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                     SWP_FRAMECHANGED);
  }
  fullscreen_ = enabled;
}

void FlutterWindow::OnDestroy() {
  window_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_NCCALCSIZE && custom_chrome_ &&
      (GetWindowLong(hwnd, GWL_STYLE) & WS_THICKFRAME) != 0) {
    // Yappa draws its own title bar, so the whole top of the window is
    // content. The invisible resize borders at the left, right and bottom
    // stay, which keeps resizing, snapping and the window shadow working.
    RECT* area = wparam != 0
                     ? &reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam)->rgrc[0]
                     : reinterpret_cast<RECT*>(lparam);
    const UINT dpi = GetDpiForWindow(hwnd);
    const int padding = GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
    const int frame_x = GetSystemMetricsForDpi(SM_CXSIZEFRAME, dpi) + padding;
    const int frame_y = GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) + padding;
    area->left += frame_x;
    area->right -= frame_x;
    area->bottom -= frame_y;
    if (IsZoomed(hwnd)) {
      // A maximized window hangs over the screen edges by its frame.
      area->top += frame_y;
    } else if (!IsWindows11OrNewer()) {
      area->top += 1;
    }
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_ACTIVATE:
      active_ = LOWORD(wparam) != WA_INACTIVE;
      NotifyChromeState();
      break;
    case WM_ENTERSIZEMOVE:
      in_size_move_ = true;
      break;
    case WM_EXITSIZEMOVE:
      in_size_move_ = false;
      SaveWindowState();
      break;
    case WM_SIZE:
      NotifyChromeState();
      // Maximizing and restoring arrive here without a drag.
      if (!in_size_move_ && wparam != SIZE_MINIMIZED && !fullscreen_) {
        SaveWindowState();
      }
      break;
    case WM_CLOSE:
      SaveWindowState();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
