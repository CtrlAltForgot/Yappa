#include "window_state.h"

#include <gio/gio.h>
#include <glib/gstdio.h>
#include <unistd.h>

#include <cstring>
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

// KDE's window manager, asked over D-Bus to run the small script below.
const char kKWinService[] = "org.kde.KWin";
const char kKWinScriptingPath[] = "/Scripting";
const char kKWinScriptingInterface[] = "org.kde.kwin.Scripting";
const char kKWinScriptInterface[] = "org.kde.kwin.Script";
const char kKWinScriptName[] = "yappa-window-restore";

// Where the script reports the window's position back to this process.
const char kReportPath[] = "/com/yappa/WindowState";
const char kReportIntrospection[] =
    "<node><interface name='com.yappa.WindowState'>"
    "<method name='Report'>"
    "<arg type='i' name='x' direction='in'/>"
    "<arg type='i' name='y' direction='in'/>"
    "</method></interface></node>";

// Runs inside KWin. It finds this process's window, puts it back where it
// was (when a position was saved), and from then on reports where the
// window is whenever it has been moved. Written to work with the scripting
// interface of both Plasma 5 and Plasma 6; anything KWin does not know is
// skipped.
//
// %1$d: process id. %2$s: this process's D-Bus name. %3$s: whether a saved
// position exists. %4$d, %5$d: the saved position. %6$d, %7$d: the saved
// size. %8$s: whether the window starts maximized. %9$s: whether to log
// what the script does (YAPPA_DEBUG_WINDOW=1), to KWin's own output.
const char kKWinScriptTemplate[] = R"JS((function () {
  var PID = %1$d, SERVICE = "%2$s";
  var HAS_POSITION = %3$s, X = %4$d, Y = %5$d, W = %6$d, H = %7$d;
  var MAXIMIZED = %8$s, DEBUG = %9$s;
  function log() {
    if (!DEBUG) return;
    try {
      console.info("yappa-window-restore",
                   Array.prototype.slice.call(arguments).join(" "));
    } catch (e) {}
  }
  var placed = !HAS_POSITION;
  // A window that starts maximized goes to its place when it is first
  // brought back to its normal size.
  var placeWhenRestored = false;
  var seen = [];

  function report(w) {
    try {
      if (w.move || w.resize || w.fullScreen || w.minimized) return;
      var g = w.frameGeometry;
      callDBus(SERVICE, "/com/yappa/WindowState", "com.yappa.WindowState",
               "Report", Math.round(g.x), Math.round(g.y));
    } catch (e) {}
  }

  function onScreen(width) {
    try {
      var area = workspace.virtualScreenGeometry;
      if (!area || !area.width) return true;
      return X + width >= area.x + 120 && X <= area.x + area.width - 120 &&
             Y >= area.y - 10 && Y <= area.y + area.height - 60;
    } catch (e) {
      return true;
    }
  }

  function holds(g, x, y) {
    return x >= g.x && x < g.x + g.width && y >= g.y && y < g.y + g.height;
  }

  // Sends a maximized window to the screen its saved place is on.
  function sendToSavedScreen(w) {
    var cx = X + W / 2, cy = Y + H / 2;
    try {
      if (workspace.screens) {
        for (var i = 0; i < workspace.screens.length; i++) {
          var output = workspace.screens[i];
          if (holds(output.geometry, cx, cy)) {
            if (w.output !== output) workspace.sendClientToScreen(w, output);
            return;
          }
        }
      } else if (workspace.numScreens) {
        for (var n = 0; n < workspace.numScreens; n++) {
          var area = workspace.clientArea(KWin.ScreenArea, n,
                                          workspace.currentDesktop);
          if (holds(area, cx, cy)) {
            if (w.screen !== n) workspace.sendClientToScreen(w, n);
            return;
          }
        }
      }
    } catch (e) {}
  }

  function place(w) {
    if (placed) return;
    placed = true;
    try {
      if (!onScreen(W)) return;
      var g = w.frameGeometry;
      log("place", MAXIMIZED, g.x, g.y, g.width, g.height);
      if (MAXIMIZED) {
        sendToSavedScreen(w);
        placeWhenRestored = true;
        return;
      }
      w.frameGeometry = {x: X, y: Y, width: g.width, height: g.height};
    } catch (e) {
      log("place failed", e);
    }
  }

  // True once a window that started maximized is back at its normal size
  // and has been put in its saved place.
  function placeRestored(w) {
    if (!placeWhenRestored) return false;
    try {
      if (w.move || w.resize) {
        // The person is dragging it somewhere themselves.
        placeWhenRestored = false;
        return false;
      }
      var g = w.frameGeometry;
      log("restored?", g.x, g.y, g.width, g.height);
      if (Math.abs(g.width - W) > 2 || Math.abs(g.height - H) > 2) {
        return false;
      }
      placeWhenRestored = false;
      w.frameGeometry = {x: X, y: Y, width: g.width, height: g.height};
      return true;
    } catch (e) {
      placeWhenRestored = false;
      return false;
    }
  }

  function adopt(w) {
    try {
      if (w) log("window", w.pid, w.normalWindow, w.caption);
      if (!w || w.pid !== PID || !w.normalWindow) return;
      if (seen.indexOf(w) >= 0) return;
      seen.push(w);
      place(w);
      var changed = function () {
        // Moving the window fires this again with the new place.
        if (!placeRestored(w)) report(w);
      };
      if (w.interactiveMoveResizeFinished) {
        w.interactiveMoveResizeFinished.connect(changed);
      } else if (w.clientFinishUserMovedResized) {
        w.clientFinishUserMovedResized.connect(changed);
      }
      if (w.frameGeometryChanged) w.frameGeometryChanged.connect(changed);
      report(w);
    } catch (e) {
      log("adopt failed", e);
    }
  }

  var windows = workspace.windowList ? workspace.windowList()
                                     : workspace.clientList();
  for (var i = 0; i < windows.length; i++) adopt(windows[i]);
  if (workspace.windowAdded) {
    workspace.windowAdded.connect(adopt);
  } else if (workspace.clientAdded) {
    workspace.clientAdded.connect(adopt);
  }
})();
)JS";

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

  // KDE on Wayland: the session bus, the object the KWin script reports to,
  // and a reported position waiting to be accepted.
  GDBusConnection* bus;
  guint report_registration;
  gboolean kwin_script_loaded;
  gboolean has_reported_position;
  gint reported_x;
  gint reported_y;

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
    // A position reported while maximized or full screen is not the
    // window's own place.
    self->has_reported_position = FALSE;
    return;
  }
  gtk_window_get_size(self->window, &self->width, &self->height);
  self->has_size = TRUE;
  if (is_x11(self->window)) {
    gtk_window_get_position(self->window, &self->x, &self->y);
    self->has_position = TRUE;
  } else if (self->has_reported_position) {
    // The compositor's word on where the window is. Taken here, where the
    // window is known not to be maximized, so a maximized window's corner is
    // never remembered as its own place.
    self->x = self->reported_x;
    self->y = self->reported_y;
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

// Whether this is a KDE Plasma session on Wayland, where Yappa can neither
// read nor choose its window's position itself, but KWin can be asked to.
static gboolean is_kde_wayland(GtkWindow* window) {
  if (!is_wayland(window)) return FALSE;
  const gchar* desktop = g_getenv("XDG_CURRENT_DESKTOP");
  if (desktop != nullptr) {
    g_autofree gchar* upper = g_ascii_strup(desktop, -1);
    if (strstr(upper, "KDE") != nullptr) return TRUE;
  }
  return g_getenv("KDE_FULL_SESSION") != nullptr;
}

static void report_method_call_cb(GDBusConnection* connection,
                                  const gchar* sender,
                                  const gchar* object_path,
                                  const gchar* interface_name,
                                  const gchar* method_name,
                                  GVariant* parameters,
                                  GDBusMethodInvocation* invocation,
                                  gpointer user_data) {
  YappaWindowState* self = static_cast<YappaWindowState*>(user_data);
  if (g_strcmp0(method_name, "Report") == 0) {
    gint x = 0;
    gint y = 0;
    g_variant_get(parameters, "(ii)", &x, &y);
    // Held until the next save, which only accepts it while the window is
    // neither maximized nor full screen: the maximized state can arrive
    // after the position does.
    self->reported_x = x;
    self->reported_y = y;
    self->has_reported_position = TRUE;
    schedule_save(self);
  }
  g_dbus_method_invocation_return_value(invocation, nullptr);
}

static const GDBusInterfaceVTable kReportVTable = {report_method_call_cb,
                                                   nullptr, nullptr, {0}};

// A script on its way into KWin: its id there and the file it came from.
struct KWinScriptRun {
  gint id;
  gchar* path;
  // How many more times to ask again when KWin says the script is already
  // loaded, which it does while it is still dropping an earlier copy.
  gint retries;
};

// KWin has read the script (or refused it); the file is no longer needed.
static void kwin_script_run_free(KWinScriptRun* run) {
  g_unlink(run->path);
  g_free(run->path);
  g_free(run);
}

static void kwin_run_fallback_cb(GObject* source,
                                 GAsyncResult* result,
                                 gpointer user_data) {
  KWinScriptRun* run = static_cast<KWinScriptRun*>(user_data);
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source), result, &error);
  if (reply == nullptr) {
    g_debug("KWin did not run the window script: %s", error->message);
  }
  kwin_script_run_free(run);
}

// Plasma 6 exposes a loaded script at /Scripting/Script<id>, Plasma 5 at
// /<id>. Try the first and fall back to the second.
static void kwin_run_cb(GObject* source,
                        GAsyncResult* result,
                        gpointer user_data) {
  KWinScriptRun* run = static_cast<KWinScriptRun*>(user_data);
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source), result, &error);
  if (reply != nullptr) {
    kwin_script_run_free(run);
    return;
  }
  g_autofree gchar* path = g_strdup_printf("/%d", run->id);
  g_dbus_connection_call(G_DBUS_CONNECTION(source), kKWinService, path,
                         kKWinScriptInterface, "run", nullptr, nullptr,
                         G_DBUS_CALL_FLAGS_NO_AUTO_START, 3000, nullptr,
                         kwin_run_fallback_cb, run);
}

static gboolean kwin_reload_cb(gpointer user_data);
static void kwin_load_cb(GObject* source,
                         GAsyncResult* result,
                         gpointer user_data);

static void kwin_load(GDBusConnection* bus, KWinScriptRun* run) {
  g_dbus_connection_call(bus, kKWinService, kKWinScriptingPath,
                         kKWinScriptingInterface, "loadScript",
                         g_variant_new("(ss)", run->path, kKWinScriptName),
                         G_VARIANT_TYPE("(i)"),
                         G_DBUS_CALL_FLAGS_NO_AUTO_START, 3000, nullptr,
                         kwin_load_cb, run);
}

// The copy left behind by an earlier Yappa is gone (or was never there);
// now load this one.
static void kwin_unload_cb(GObject* source,
                           GAsyncResult* result,
                           gpointer user_data) {
  g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source), result, nullptr);
  kwin_load(G_DBUS_CONNECTION(source), static_cast<KWinScriptRun*>(user_data));
}

static void kwin_unload_then_load(GDBusConnection* bus, KWinScriptRun* run) {
  g_dbus_connection_call(bus, kKWinService, kKWinScriptingPath,
                         kKWinScriptingInterface, "unloadScript",
                         g_variant_new("(s)", kKWinScriptName), nullptr,
                         G_DBUS_CALL_FLAGS_NO_AUTO_START, 3000, nullptr,
                         kwin_unload_cb, run);
}

static gboolean kwin_reload_cb(gpointer user_data) {
  g_autoptr(GDBusConnection) bus =
      g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, nullptr);
  KWinScriptRun* run = static_cast<KWinScriptRun*>(user_data);
  if (bus == nullptr) {
    kwin_script_run_free(run);
  } else {
    kwin_unload_then_load(bus, run);
  }
  return G_SOURCE_REMOVE;
}

static void kwin_load_cb(GObject* source,
                         GAsyncResult* result,
                         gpointer user_data) {
  KWinScriptRun* run = static_cast<KWinScriptRun*>(user_data);
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
      G_DBUS_CONNECTION(source), result, &error);
  if (reply == nullptr) {
    g_debug("KWin did not load the window script: %s", error->message);
    kwin_script_run_free(run);
    return;
  }
  g_variant_get(reply, "(i)", &run->id);
  if (run->id < 0) {
    if (run->retries > 0) {
      run->retries -= 1;
      g_timeout_add(400, kwin_reload_cb, run);
    } else {
      kwin_script_run_free(run);
    }
    return;
  }
  g_autofree gchar* path = g_strdup_printf("/Scripting/Script%d", run->id);
  g_dbus_connection_call(G_DBUS_CONNECTION(source), kKWinService, path,
                         kKWinScriptInterface, "run", nullptr, nullptr,
                         G_DBUS_CALL_FLAGS_NO_AUTO_START, 3000, nullptr,
                         kwin_run_cb, run);
}

// Asks KWin to put the window back and to keep reporting where it is.
static void start_kwin_position_tracking(YappaWindowState* self) {
  g_autoptr(GError) error = nullptr;
  self->bus = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &error);
  if (self->bus == nullptr) {
    g_debug("No session bus for window position: %s", error->message);
    return;
  }
  const gchar* own_name = g_dbus_connection_get_unique_name(self->bus);
  if (own_name == nullptr) return;

  g_autoptr(GDBusNodeInfo) node =
      g_dbus_node_info_new_for_xml(kReportIntrospection, nullptr);
  if (node == nullptr) return;
  self->report_registration = g_dbus_connection_register_object(
      self->bus, kReportPath, node->interfaces[0], &kReportVTable, self,
      nullptr, nullptr);
  if (self->report_registration == 0) return;

  const gboolean has_place = self->has_position && self->has_size;
  g_autofree gchar* script = g_strdup_printf(
      kKWinScriptTemplate, static_cast<int>(getpid()), own_name,
      has_place ? "true" : "false", has_place ? self->x : 0,
      has_place ? self->y : 0, has_place ? self->width : 0,
      has_place ? self->height : 0, self->maximized ? "true" : "false",
      g_getenv("YAPPA_DEBUG_WINDOW") != nullptr ? "true" : "false");
  g_autofree gchar* file_name =
      g_strdup_printf("yappa-window-restore-%d.js", static_cast<int>(getpid()));
  g_autofree gchar* script_path =
      g_build_filename(g_get_user_runtime_dir(), file_name, nullptr);
  if (!g_file_set_contents(script_path, script, -1, nullptr)) return;
  KWinScriptRun* run = g_new0(KWinScriptRun, 1);
  run->id = -1;
  run->path = g_strdup(script_path);
  run->retries = 2;

  // Drops a copy left behind by a Yappa that did not exit cleanly, then
  // loads this one.
  self->kwin_script_loaded = TRUE;
  kwin_unload_then_load(self->bus, run);
}

static void stop_kwin_position_tracking(YappaWindowState* self) {
  if (self->bus == nullptr) return;
  if (self->kwin_script_loaded) {
    // Waits briefly so the request leaves before the process does.
    g_autoptr(GVariant) reply = g_dbus_connection_call_sync(
        self->bus, kKWinService, kKWinScriptingPath, kKWinScriptingInterface,
        "unloadScript", g_variant_new("(s)", kKWinScriptName), nullptr,
        G_DBUS_CALL_FLAGS_NO_AUTO_START, 500, nullptr, nullptr);
    self->kwin_script_loaded = FALSE;
  }
  if (self->report_registration != 0) {
    g_dbus_connection_unregister_object(self->bus, self->report_registration);
    self->report_registration = 0;
  }
  g_clear_object(&self->bus);
}

static void state_free(gpointer data) {
  YappaWindowState* self = static_cast<YappaWindowState*>(data);
  stop_kwin_position_tracking(self);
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
  // Wayland keeps window positions to itself, but KDE's window manager will
  // place the window and report its position when asked.
  if (is_kde_wayland(window)) {
    start_kwin_position_tracking(self);
    // Closing the window ends the process without freeing this state, so
    // take the script out of KWin when the window goes.
    g_signal_connect_swapped(window, "destroy",
                             G_CALLBACK(stop_kwin_position_tracking), self);
  }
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
