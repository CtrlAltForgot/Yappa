#ifndef RUNNER_WINDOW_CHROME_H_
#define RUNNER_WINDOW_CHROME_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Lets Yappa draw its own title bar. The system title bar is removed while
// GTK keeps the window's shadow and resize borders, and the "yappa/window"
// channel gains what a title bar needs: startDrag, minimize, toggleMaximize,
// close, showWindowMenu and getChromeState, plus a "chromeStateChanged" call
// to Dart whenever the window is maximized, made full screen or activated.
//
// Setting YAPPA_SYSTEM_TITLE_BAR=1 keeps the system title bar instead.

G_BEGIN_DECLS

typedef struct _YappaWindowChrome YappaWindowChrome;

// Removes the system title bar from `window`, which must not be realized
// yet, and starts tracking it. The result belongs to the window and is freed
// with it.
YappaWindowChrome* yappa_window_chrome_attach(GtkWindow* window);

// Sends window state changes to Dart on `channel` from now on.
void yappa_window_chrome_set_channel(YappaWindowChrome* chrome,
                                     FlMethodChannel* channel);

// Answers `method_call` when it is one of the title bar requests. Returns
// FALSE, without answering, for any other request.
gboolean yappa_window_chrome_handle_call(YappaWindowChrome* chrome,
                                         FlMethodCall* method_call);

G_END_DECLS

#endif  // RUNNER_WINDOW_CHROME_H_
