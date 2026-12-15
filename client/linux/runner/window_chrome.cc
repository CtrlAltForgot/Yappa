#include "window_chrome.h"

#include <cstring>

struct _YappaWindowChrome {
  GtkWindow* window;
  // Whether Yappa draws the title bar. False when the system one was kept.
  gboolean custom;
  // Not owned: the application keeps the channel for as long as the window.
  FlMethodChannel* channel;

  // The most recent mouse press inside the window. A window manager only
  // starts moving a window, or opens its menu, for the press that asked.
  GdkEvent* last_press;
  gulong press_hook;

  // The last state told to Dart.
  gboolean maximized;
  gboolean fullscreen;
  gboolean active;
};

static FlValue* state_value(YappaWindowChrome* self) {
  FlValue* state = fl_value_new_map();
  fl_value_set_string_take(state, "custom", fl_value_new_bool(self->custom));
  fl_value_set_string_take(state, "maximized",
                           fl_value_new_bool(self->maximized));
  fl_value_set_string_take(state, "fullscreen",
                           fl_value_new_bool(self->fullscreen));
  fl_value_set_string_take(state, "active", fl_value_new_bool(self->active));
  // GTK keeps resize borders around the whole window, the top edge included.
  fl_value_set_string_take(state, "resizeFromTitleBar",
                           fl_value_new_bool(FALSE));
  return state;
}

static gboolean window_state_cb(GtkWidget* widget,
                                GdkEventWindowState* event,
                                gpointer user_data) {
  YappaWindowChrome* self = static_cast<YappaWindowChrome*>(user_data);
  const GdkWindowState state = event->new_window_state;
  const gboolean maximized = (state & GDK_WINDOW_STATE_MAXIMIZED) != 0;
  const gboolean fullscreen = (state & GDK_WINDOW_STATE_FULLSCREEN) != 0;
  const gboolean active = (state & GDK_WINDOW_STATE_FOCUSED) != 0;
  if (maximized == self->maximized && fullscreen == self->fullscreen &&
      active == self->active) {
    return FALSE;
  }
  self->maximized = maximized;
  self->fullscreen = fullscreen;
  self->active = active;
  if (self->channel != nullptr) {
    g_autoptr(FlValue) value = state_value(self);
    fl_method_channel_invoke_method(self->channel, "chromeStateChanged", value,
                                    nullptr, nullptr, nullptr);
  }
  return FALSE;
}

// Runs for every mouse press on any widget; keeps the ones in our window.
static gboolean press_hook_cb(GSignalInvocationHint* hint,
                              guint n_param_values,
                              const GValue* param_values,
                              gpointer user_data) {
  YappaWindowChrome* self = static_cast<YappaWindowChrome*>(user_data);
  if (n_param_values < 2) return TRUE;
  GtkWidget* widget = GTK_WIDGET(g_value_get_object(&param_values[0]));
  GdkEvent* event = static_cast<GdkEvent*>(g_value_get_boxed(&param_values[1]));
  if (widget == nullptr || event == nullptr ||
      event->type != GDK_BUTTON_PRESS ||
      gtk_widget_get_toplevel(widget) != GTK_WIDGET(self->window)) {
    return TRUE;
  }
  g_clear_pointer(&self->last_press, gdk_event_free);
  self->last_press = gdk_event_copy(event);
  return TRUE;
}

static void chrome_free(gpointer data) {
  YappaWindowChrome* self = static_cast<YappaWindowChrome*>(data);
  if (self->press_hook != 0) {
    g_signal_remove_emission_hook(
        g_signal_lookup("button-press-event", GTK_TYPE_WIDGET),
        self->press_hook);
  }
  g_clear_pointer(&self->last_press, gdk_event_free);
  g_free(self);
}

YappaWindowChrome* yappa_window_chrome_attach(GtkWindow* window) {
  YappaWindowChrome* self = g_new0(YappaWindowChrome, 1);
  self->window = window;
  self->active = TRUE;
  g_object_set_data_full(G_OBJECT(window), "yappa-window-chrome", self,
                         chrome_free);

  const gchar* keep_system_bar = g_getenv("YAPPA_SYSTEM_TITLE_BAR");
  self->custom = keep_system_bar == nullptr || keep_system_bar[0] == '\0' ||
                 g_strcmp0(keep_system_bar, "0") == 0;

  gtk_window_set_title(window, "Yappa");
  if (!self->custom) return self;

  // A title bar widget that is never shown. Giving the window its own title
  // bar makes GTK draw the window frame itself (shadow and resize borders,
  // on X11 and Wayland alike) instead of asking the desktop for a title bar,
  // and because the widget stays hidden nothing is drawn above Flutter.
  GtkWidget* hidden_bar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
  gtk_widget_set_no_show_all(hidden_bar, TRUE);
  gtk_window_set_titlebar(window, hidden_bar);

  // The frame GTK draws follows the desktop theme, whose rounded top corners
  // and light borders are made for a GTK title bar. Square it off to match
  // the Flutter view, and where the desktop cannot draw shadows (X11 without
  // compositing) swap the theme's thick border for a thin dark one.
  gtk_style_context_add_class(gtk_widget_get_style_context(GTK_WIDGET(window)),
                              "yappa-frameless");
  GtkCssProvider* provider = gtk_css_provider_new();
  gtk_css_provider_load_from_data(
      provider,
      "window.yappa-frameless decoration { border-radius: 0; }"
      "window.yappa-frameless.solid-csd decoration,"
      "window.yappa-frameless.solid-csd decoration:backdrop {"
      "  padding: 3px; border: 1px solid #313947; border-radius: 0;"
      "  background-color: #0B0D11; box-shadow: none; }",
      -1, nullptr);
  gtk_style_context_add_provider_for_screen(
      gtk_widget_get_screen(GTK_WIDGET(window)), GTK_STYLE_PROVIDER(provider),
      GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
  g_object_unref(provider);

  g_signal_connect(window, "window-state-event", G_CALLBACK(window_state_cb),
                   self);
  self->press_hook = g_signal_add_emission_hook(
      g_signal_lookup("button-press-event", GTK_TYPE_WIDGET), 0, press_hook_cb,
      self, nullptr);
  return self;
}

void yappa_window_chrome_set_channel(YappaWindowChrome* self,
                                     FlMethodChannel* channel) {
  self->channel = channel;
}

// Flutter saw the press but will never see the release, because the window
// manager takes the mouse over. Without a release Flutter would treat the
// button as still held and ignore the next click, so hand it one.
static void release_last_press(YappaWindowChrome* self) {
  if (self->last_press == nullptr) return;
  GdkEvent* release = gdk_event_copy(self->last_press);
  release->type = GDK_BUTTON_RELEASE;
  release->button.type = GDK_BUTTON_RELEASE;
  gtk_main_do_event(release);
  gdk_event_free(release);
  g_clear_pointer(&self->last_press, gdk_event_free);
}

static void start_drag(YappaWindowChrome* self) {
  if (self->last_press == nullptr) return;
  const GdkEventButton* press = &self->last_press->button;
  gtk_window_begin_move_drag(self->window, press->button,
                             static_cast<gint>(press->x_root),
                             static_cast<gint>(press->y_root), press->time);
  release_last_press(self);
}

static void show_window_menu(YappaWindowChrome* self) {
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(self->window));
  if (self->last_press == nullptr || gdk_window == nullptr) return;
  gdk_window_show_window_menu(gdk_window, self->last_press);
  release_last_press(self);
}

static void toggle_maximize(YappaWindowChrome* self) {
  if (gtk_window_is_maximized(self->window)) {
    gtk_window_unmaximize(self->window);
  } else {
    gtk_window_maximize(self->window);
  }
}

gboolean yappa_window_chrome_handle_call(YappaWindowChrome* self,
                                         FlMethodCall* method_call) {
  const gchar* method = fl_method_call_get_name(method_call);
  g_autoptr(FlValue) result = nullptr;

  if (strcmp(method, "getChromeState") == 0) {
    result = state_value(self);
  } else if (strcmp(method, "startDrag") == 0) {
    start_drag(self);
  } else if (strcmp(method, "showWindowMenu") == 0) {
    show_window_menu(self);
  } else if (strcmp(method, "minimize") == 0) {
    gtk_window_iconify(self->window);
  } else if (strcmp(method, "toggleMaximize") == 0) {
    toggle_maximize(self);
  } else if (strcmp(method, "close") == 0) {
    gtk_window_close(self->window);
  } else if (strcmp(method, "activate") == 0) {
    // A desktop notification was clicked: bring Yappa to the front.
    gtk_window_present(self->window);
  } else {
    return FALSE;
  }

  if (result == nullptr) result = fl_value_new_bool(TRUE);
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond_success(method_call, result, &error)) {
    g_warning("Failed to answer window request: %s", error->message);
  }
  return TRUE;
}
