#ifndef RUNNER_WINDOW_STATE_H_
#define RUNNER_WINDOW_STATE_H_

#include <gtk/gtk.h>

// Remembers the Yappa window's size, position and maximized state between
// runs, and brings a restarted Yappa (after an update) back minimized or
// unfocused when that is how it was left.
//
// The state lives in $XDG_CONFIG_HOME/yappa/window-state.ini. Wayland does
// not let an application read or choose its position, so position is only
// restored on X11.

G_BEGIN_DECLS

typedef struct _YappaWindowState YappaWindowState;

typedef void (*YappaWindowStateReadyFunc)(gpointer user_data);

// Loads the saved state, applies it to `window` (which must not be shown
// yet) and starts tracking changes. The result belongs to the window and is
// freed with it. `state_file` may be null for the default location.
YappaWindowState* yappa_window_state_attach(GtkWindow* window,
                                            const gchar* state_file);

// Shows the window the way the saved state asks for. Use this instead of
// gtk_widget_show for the first show.
void yappa_window_state_show(YappaWindowState* state);

// Records how the window looks right now so the next start, if it follows
// within a few minutes, comes back the same way: minimized when it is
// minimized, and without taking focus when it does not have it. `ready` runs
// once the note is written.
void yappa_window_state_prepare_restart(YappaWindowState* state,
                                        YappaWindowStateReadyFunc ready,
                                        gpointer user_data);

G_END_DECLS

#endif  // RUNNER_WINDOW_STATE_H_
