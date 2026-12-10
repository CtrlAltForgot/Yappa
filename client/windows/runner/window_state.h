#ifndef RUNNER_WINDOW_STATE_H_
#define RUNNER_WINDOW_STATE_H_

#include <windows.h>

#include <string>

// Remembers the Yappa window's size, position and maximized state between
// runs, and brings a restarted Yappa (after an update) back minimized or
// unfocused when that is how it was left. The Windows counterpart of
// linux/runner/window_state.cc.
//
// The state lives in %APPDATA%\Yappa\window-state.ini.
class WindowState {
 public:
  WindowState();

  // Reads the saved state and gives `window`, which must not be shown yet,
  // its saved size and position.
  void Restore(HWND window);

  // Shows the window the way the saved state asks for: maximized when it was
  // maximized, and minimized or without taking focus after a restart that
  // left it so. Use this for the first show.
  void Show(HWND window);

  // Writes where the window is now. `placement` is the window's placement
  // outside full screen.
  void Save(const WINDOWPLACEMENT& placement);

  // Like Save, and also notes whether the window is minimized or in the
  // background so the next start, if it follows within a few minutes, comes
  // back the same way.
  void SaveForRestart(HWND window, const WINDOWPLACEMENT& placement);

 private:
  void Write(const WINDOWPLACEMENT& placement, bool restart_note,
             bool minimized, bool unfocused);

  std::wstring path_;
  bool maximized_ = false;
  bool start_minimized_ = false;
  bool start_unfocused_ = false;
};

#endif  // RUNNER_WINDOW_STATE_H_
