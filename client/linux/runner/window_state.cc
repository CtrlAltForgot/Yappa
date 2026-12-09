#include "window_state.h"

#include <glib/gstdio.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

namespace {

const char kGroupWindow[] = "window";
const char kGroupRestart[] = "restart";

// A restart note older than this is ignored, so an update that never
// relaunched Yappa cannot make a later, ordinary start come up minimized.
const gint64 kRestartNoteMaxAgeSeconds = 10 * 60;

// How long geometry must stay unchanged before it is written.
const guint kSaveDelayMs = 400;

// How long to watch for redraws when asking whether the window is on screen.
const guint kVisibilityProbeMs = 600;
// A window on screen redraws about 60 times a second; a minimized Wayland
// window stops after the frame it already had in flight.
const guint kVisibilityProbeMinFrames = 4;

}  // namespace

struct _YappaWindowState {
  GtkWindow* window;
  gchar* path;

  // The last size and position of the window while it was neither maximized
  // nor full screen nor minimized.
  gint width;
  gint height;
  gint x;
  gint y;
  gboolean has_size;
  gboolean has_position;
  gboolean maximized;

  // How the next show should happen, from a recent restart note.
  gboolean start_minimized;
  gboolean start_unfocused;

  guint save_source;

  // A running visibility probe.
  guint probe_tick;
  guint probe_timeout;
  guint probe_frames;
  YappaWindowStateReadyFunc probe_ready;
  gpointer probe_user_data;
};

static gboolean is_x11(GtkWindow* window) {
#ifdef GDK_WINDOWING_X11
  return GDK_IS_X11_DISPLAY(gtk_widget_get_display(GTK_WIDGET(window)));
#else
  return FALSE;
#endif
}

static gboolean is_wayland(GtkWindow* window) {
#ifdef GDK_WINDOWING_WAYLAND
  return GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(GTK_WIDGET(window)));
#else
  return FALSE;
#endif
}

static GdkWindowState current_gdk_state(YappaWindowState* self) {
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(self->window));
  return gdk_window == nullptr ? static_cast<GdkWindowState>(0)
                               : gdk_window_get_state(gdk_window);
}

static gboolean is_plain(YappaWindowState* self) {
  const GdkWindowState state = current_gdk_state(self);
  return (state & (GDK_WINDOW_STATE_MAXIMIZED | GDK_WINDOW_STATE_FULLSCREEN |
                   GDK_WINDOW_STATE_ICONIFIED | GDK_WINDOW_STATE_TILED |
                   GDK_WINDOW_STATE_WITHDRAWN)) == 0;
}

// Writes the window state, plus a restart note when `restart_note` is set.
static void write_file(YappaWindowState* self,
                       gboolean restart_note,
                       gboolean minimized,
                       gboolean unfocused) {
  g_autoptr(GKeyFile) file = g_key_file_new();
  if (self->has_size) {
    g_key_file_set_integer(file, kGroupWindow, "width", self->width);
    g_key_file_set_integer(file, kGroupWindow, "height", self->height);
  }
  if (self->has_position) {
    g_key_file_set_integer(file, kGroupWindow, "x", self->x);
    g_key_file_set_integer(file, kGroupWindow, "y", self->y);
  }
  g_key_file_set_boolean(file, kGroupWindow, "maximized", self->maximized);
  if (restart_note) {
    g_key_file_set_boolean(file, kGroupRestart, "minimized", minimized);
    g_key_file_set_boolean(file, kGroupRestart, "unfocused", unfocused);
    g_key_file_set_int64(file, kGroupRestart, "time",
                         g_get_real_time() / G_USEC_PER_SEC);
  }

  g_autofree gchar* directory = g_path_get_dirname(self->path);
  g_mkdir_with_parents(directory, 0700);
  g_autoptr(GError) error = nullptr;
  if (!g_key_file_save_to_file(file, self->path, &error)) {
    g_warning("Could not save the window state: %s", error->message);
  }
}

static void record_geometry(YappaWindowState* self) {
  if (!gtk_widget_get_mapped(GTK_WIDGET(self->window)) || !is_plain(self)) {
    return;
  }
  gtk_window_get_size(self->window, &self->width, &self->height);
  self->has_size = TRUE;
  if (is_x11(self->window)) {
    gtk_window_get_position(self->window, &self->x, &self->y);
    self->has_position = TRUE;
  }
}

static gboolean save_cb(gpointer user_data) {
  YappaWindowState* self = static_cast<YappaWindowState*>(user_data);
  self->save_source = 0;
  // Geometry is read here, not in the configure handler: a maximize delivers
  // the new size before the new state, and by now the state has caught up.
  record_geometry(self);
  write_file(self, FALSE, FALSE, FALSE);
  return G_SOURCE_REMOVE;
}

static void schedule_save(YappaWindowState* self) {
  if (self->save_source != 0) g_source_remove(self->save_source);
  self->save_source = g_timeout_add(kSaveDelayMs, save_cb, self);
}

static gboolean configure_cb(GtkWidget* widget,
                             GdkEvent* event,
                             gpointer user_data) {
  schedule_save(static_cast<YappaWindowState*>(user_data));
  return FALSE;
}

static gboolean window_state_cb(GtkWidget* widget,
                                GdkEventWindowState* event,
                                gpointer user_data) {
  YappaWindowState* self = static_cast<YappaWindowState*>(user_data);
  // Minimizing a maximized window keeps it maximized for when it returns.
  if ((event->new_window_state &
       (GDK_WINDOW_STATE_ICONIFIED | GDK_WINDOW_STATE_WITHDRAWN)) == 0) {
    self->maximized =
        (event->new_window_state & GDK_WINDOW_STATE_MAXIMIZED) != 0;
  }
  schedule_save(self);
  return FALSE;
}

static void stop_probe(YappaWindowState* self) {
  if (self->probe_tick != 0) {
    gtk_widget_remove_tick_callback(GTK_WIDGET(self->window),
                                    self->probe_tick);
    self->probe_tick = 0;
  }
  if (self->probe_timeout != 0) {
    g_source_remove(self->probe_timeout);
    self->probe_timeout = 0;
  }
}

static void state_free(gpointer data) {
  YappaWindowState* self = static_cast<YappaWindowState*>(data);
  if (self->save_source != 0) g_source_remove(self->save_source);
  if (self->probe_timeout != 0) g_source_remove(self->probe_timeout);
  g_free(self->path);
  g_free(self);
}

// Whether a window of this size placed at (x, y) would have its title area
// on some monitor, so a saved position from an unplugged screen is dropped.
static gboolean position_is_on_a_monitor(GtkWindow* window,
                                         gint x,
                                         gint y,
                                         gint width) {
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  const gint monitors = gdk_display_get_n_monitors(display);
  for (gint i = 0; i < monitors; i++) {
    GdkRectangle area;
    gdk_monitor_get_geometry(gdk_display_get_monitor(display, i), &area);
    const gint visible_left = MAX(x, area.x);
    const gint visible_right = MIN(x + width, area.x + area.width);
    if (visible_right - visible_left >= 120 && y >= area.y - 10 &&
        y <= area.y + area.height - 60) {
      return TRUE;
    }
  }
  return FALSE;
}

static void load(YappaWindowState* self) {
  g_autoptr(GKeyFile) file = g_key_file_new();
  if (!g_key_file_load_from_file(file, self->path, G_KEY_FILE_NONE, nullptr)) {
    return;
  }
  const gint width = g_key_file_get_integer(file, kGroupWindow, "width", nullptr);
  const gint height =
      g_key_file_get_integer(file, kGroupWindow, "height", nullptr);
  if (width >= 200 && height >= 200 && width <= 16384 && height <= 16384) {
    self->width = width;
    self->height = height;
    self->has_size = TRUE;
  }
  if (g_key_file_has_key(file, kGroupWindow, "x", nullptr) &&
      g_key_file_has_key(file, kGroupWindow, "y", nullptr)) {
    self->x = g_key_file_get_integer(file, kGroupWindow, "x", nullptr);
    self->y = g_key_file_get_integer(file, kGroupWindow, "y", nullptr);
    self->has_position = TRUE;
  }
  self->maximized =
      g_key_file_get_boolean(file, kGroupWindow, "maximized", nullptr);

  if (g_key_file_has_group(file, kGroupRestart)) {
    const gint64 written =
        g_key_file_get_int64(file, kGroupRestart, "time", nullptr);
    const gint64 age = g_get_real_time() / G_USEC_PER_SEC - written;
    if (age >= 0 && age <= kRestartNoteMaxAgeSeconds) {
      self->start_minimized =
          g_key_file_get_boolean(file, kGroupRestart, "minimized", nullptr);
      self->start_unfocused =
          g_key_file_get_boolean(file, kGroupRestart, "unfocused", nullptr);
    }
    // The note is for one start only.
    write_file(self, FALSE, FALSE, FALSE);
  }
}

YappaWindowState* yappa_window_state_attach(GtkWindow* window,
                                            const gchar* state_file) {
  YappaWindowState* self = g_new0(YappaWindowState, 1);
  self->window = window;
  self->path = state_file != nullptr
                   ? g_strdup(state_file)
                   : g_build_filename(g_get_user_config_dir(), "yappa",
                                      "window-state.ini", nullptr);
  g_object_set_data_full(G_OBJECT(window), "yappa-window-state", self,
                         state_free);

  load(self);

  if (self->has_size) {
    gtk_window_set_default_size(window, self->width, self->height);
  }
  if (self->has_position && is_x11(window) &&
      position_is_on_a_monitor(window, self->x, self->y,
                               self->has_size ? self->width : 400)) {
    gtk_window_move(window, self->x, self->y);
  }
  if (self->maximized) gtk_window_maximize(window);
  if (self->start_minimized || self->start_unfocused) {
    gtk_window_set_focus_on_map(window, FALSE);
  }
  // X11 can map a window already minimized. Wayland cannot, so
  // yappa_window_state_show asks again once the window exists there.
  if (self->start_minimized) gtk_window_iconify(window);

  g_signal_connect(window, "configure-event", G_CALLBACK(configure_cb), self);
  g_signal_connect(window, "window-state-event", G_CALLBACK(window_state_cb),
                   self);
  return self;
}

void yappa_window_state_show(YappaWindowState* self) {
  gtk_widget_show(GTK_WIDGET(self->window));
  if (self->start_minimized) {
    self->start_minimized = FALSE;
    gtk_window_iconify(self->window);
  }
}

static void finish_restart_note(YappaWindowState* self, gboolean minimized) {
  const gboolean unfocused = minimized || !gtk_window_is_active(self->window);
  if (self->save_source != 0) {
    g_source_remove(self->save_source);
    self->save_source = 0;
  }
  record_geometry(self);
  write_file(self, TRUE, minimized, unfocused);
}

static gboolean probe_tick_cb(GtkWidget* widget,
                              GdkFrameClock* clock,
                              gpointer user_data) {
  YappaWindowState* self = static_cast<YappaWindowState*>(user_data);
  self->probe_frames += 1;
  // Ask for another frame. A compositor only lets it through while the
  // window is being shown.
  gtk_widget_queue_draw(widget);
  return G_SOURCE_CONTINUE;
}

static gboolean probe_done_cb(gpointer user_data) {
  YappaWindowState* self = static_cast<YappaWindowState*>(user_data);
  self->probe_timeout = 0;
  const gboolean on_screen = self->probe_frames >= kVisibilityProbeMinFrames;
  stop_probe(self);
  finish_restart_note(self, !on_screen);
  YappaWindowStateReadyFunc ready = self->probe_ready;
  gpointer ready_data = self->probe_user_data;
  self->probe_ready = nullptr;
  self->probe_user_data = nullptr;
  if (ready != nullptr) ready(ready_data);
  return G_SOURCE_REMOVE;
}

void yappa_window_state_prepare_restart(YappaWindowState* self,
                                        YappaWindowStateReadyFunc ready,
                                        gpointer user_data) {
  const GdkWindowState state = current_gdk_state(self);
  const gboolean known_minimized =
      (state & GDK_WINDOW_STATE_ICONIFIED) != 0 ||
      !gtk_widget_get_mapped(GTK_WIDGET(self->window));

  // Wayland never tells an application that it was minimized. What it does
  // do is stop asking a hidden window for new frames, so watch for that.
  if (!known_minimized && is_wayland(self->window) &&
      self->probe_timeout == 0) {
    self->probe_frames = 0;
    self->probe_ready = ready;
    self->probe_user_data = user_data;
    self->probe_tick = gtk_widget_add_tick_callback(
        GTK_WIDGET(self->window), probe_tick_cb, self, nullptr);
    gtk_widget_queue_draw(GTK_WIDGET(self->window));
    self->probe_timeout = g_timeout_add(kVisibilityProbeMs, probe_done_cb, self);
    return;
  }

  finish_restart_note(self, known_minimized);
  if (ready != nullptr) ready(user_data);
}
