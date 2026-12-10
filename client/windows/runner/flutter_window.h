#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"
#include "window_state.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // Enters or leaves borderless full screen on the window's monitor.
  void SetFullScreen(bool enabled);

  // Answers one request on the "yappa/window" channel.
  void HandleWindowCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // What Yappa's own title bar needs to know about the window.
  flutter::EncodableValue ChromeState();

  // Tells Dart when the window was maximized, made full screen or activated.
  void NotifyChromeState();

  // Opens the system window menu (Restore, Move, Size, Close...) at the
  // mouse pointer.
  void ShowWindowMenu();

  // The window's placement outside full screen.
  WINDOWPLACEMENT CurrentPlacement();

  // Writes the window's size and position for the next start.
  void SaveWindowState();

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Answers Yappa's own window requests (full screen for streams, the title
  // bar's buttons, and remembering the window before a restart).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;

  // Whether Yappa draws the title bar. False when the system one was kept
  // with YAPPA_SYSTEM_TITLE_BAR=1.
  bool custom_chrome_;
  // Set once the window has been shown for the first time.
  bool window_shown_ = false;
  bool active_ = true;
  // The last state told to Dart.
  bool notified_maximized_ = false;
  bool notified_fullscreen_ = false;
  bool notified_active_ = true;
  // True while the person is dragging or resizing the window.
  bool in_size_move_ = false;

  // Saved size, position and state of the window.
  WindowState window_state_;

  bool fullscreen_ = false;
  LONG saved_style_ = 0;
  WINDOWPLACEMENT saved_placement_ = {sizeof(WINDOWPLACEMENT)};
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
