#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <webkit2/webkit2.h>
#include <cstring>

#include "flutter/generated_plugin_registrant.h"
#include "window_chrome.h"
#include "window_state.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // Answers Yappa's own window requests (full screen for streams, and
  // remembering how the window looked before a restart).
  FlMethodChannel* window_channel;
  // Reports web addresses dropped on the window (a picture dragged out of a
  // web browser), which the file drop plugin leaves out.
  FlMethodChannel* drop_channel;
  // Saved size, position and state of the window. Owned by the window.
  YappaWindowState* window_state;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  if (self->window_state != nullptr) {
    // Shows the window, minimized when Yappa was minimized before a restart.
    yappa_window_state_show(self->window_state);
  } else {
    gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
  }
}

// Answers "prepareRestart" once the window state has been written.
static void restart_note_written_cb(gpointer user_data) {
  g_autoptr(FlMethodCall) method_call = FL_METHOD_CALL(user_data);
  g_autoptr(FlValue) result = fl_value_new_bool(TRUE);
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond_success(method_call, result, &error)) {
    g_warning("Failed to answer window request: %s", error->message);
  }
}

// Handles the "yappa/window" channel: setFullScreen({enabled: bool}),
// prepareRestart() and the title bar requests in window_chrome.h.
static void window_method_call_cb(FlMethodChannel* channel,
                                  FlMethodCall* method_call,
                                  gpointer user_data) {
  GtkWindow* window = GTK_WINDOW(user_data);
  g_autoptr(FlMethodResponse) response = nullptr;

  YappaWindowChrome* window_chrome = static_cast<YappaWindowChrome*>(
      g_object_get_data(G_OBJECT(window), "yappa-window-chrome"));
  if (window_chrome != nullptr &&
      yappa_window_chrome_handle_call(window_chrome, method_call)) {
    return;
  }

  if (strcmp(fl_method_call_get_name(method_call), "prepareRestart") == 0) {
    YappaWindowState* window_state = static_cast<YappaWindowState*>(
        g_object_get_data(G_OBJECT(window), "yappa-window-state"));
    if (window_state != nullptr) {
      // Answered later: finding out whether the window is on screen can
      // take a moment.
      yappa_window_state_prepare_restart(window_state, restart_note_written_cb,
                                         g_object_ref(method_call));
      return;
    }
    g_autoptr(FlValue) result = fl_value_new_bool(FALSE);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(fl_method_call_get_name(method_call), "setFullScreen") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    FlValue* enabled = nullptr;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      enabled = fl_value_lookup_string(args, "enabled");
    }
    if (enabled == nullptr || fl_value_get_type(enabled) != FL_VALUE_TYPE_BOOL) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "bad-arguments", "Expected {enabled: bool}.", nullptr));
    } else {
      if (fl_value_get_bool(enabled)) {
        gtk_window_fullscreen(window);
      } else {
        gtk_window_unfullscreen(window);
      }
      g_autoptr(FlValue) result = fl_value_new_bool(TRUE);
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
    }
  } else if (strcmp(fl_method_call_get_name(method_call), "focusView") == 0) {
    // An embedded web view takes the keyboard when it is made or clicked
    // and never gives it back; Yappa asks for it again when the person
    // clicks anywhere in Yappa's own interface.
    GtkWidget* view = GTK_WIDGET(
        g_object_get_data(G_OBJECT(window), "yappa-flutter-view"));
    if (view != nullptr && !gtk_widget_has_focus(view)) {
      gtk_widget_grab_focus(view);
    }
    g_autoptr(FlValue) result = fl_value_new_bool(TRUE);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
  } else if (strcmp(fl_method_call_get_name(method_call),
                    "persistWebCookies") == 0) {
    // Embedded web views forget their cookies when Yappa closes unless
    // told where to keep them. Asked for once, before the first web view,
    // so a YouTube sign-in in the Watch tab survives a restart.
    FlValue* args = fl_method_call_get_args(method_call);
    FlValue* path = args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
                        ? fl_value_lookup_string(args, "path")
                        : nullptr;
    if (path == nullptr || fl_value_get_type(path) != FL_VALUE_TYPE_STRING) {
      response = FL_METHOD_RESPONSE(fl_method_error_response_new(
          "bad-arguments", "Expected {path: string}.", nullptr));
    } else {
      const gchar* file = fl_value_get_string(path);
      g_autofree gchar* folder = g_path_get_dirname(file);
      g_mkdir_with_parents(folder, 0700);
      webkit_cookie_manager_set_persistent_storage(
          webkit_web_context_get_cookie_manager(
              webkit_web_context_get_default()),
          file, WEBKIT_COOKIE_PERSISTENT_STORAGE_SQLITE);
      g_autoptr(FlValue) result = fl_value_new_bool(TRUE);
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(result));
    }
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }

  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(method_call, response, &error)) {
    g_warning("Failed to answer window request: %s", error->message);
  }
}

// Appends the http(s) address in `candidate`, if it is one, to `links`.
static void append_web_link(FlValue* links, const gchar* candidate) {
  if (candidate == nullptr) {
    return;
  }
  g_autofree gchar* trimmed = g_strstrip(g_strdup(candidate));
  if (g_str_has_prefix(trimmed, "http://") ||
      g_str_has_prefix(trimmed, "https://")) {
    fl_value_append_take(links, fl_value_new_string(trimmed));
  }
}

// A drop on the Flutter view. Files are handled by the drop plugin, which
// listens to the same signal; this only passes on web addresses, sent as
// "webLinks" {links: [string], x: double, y: double} on "yappa/drop".
static void drop_data_received_cb(GtkWidget* widget,
                                  GdkDragContext* drag_context,
                                  gint x,
                                  gint y,
                                  GtkSelectionData* selection_data,
                                  guint info,
                                  guint time,
                                  gpointer user_data) {
  FlMethodChannel* channel = FL_METHOD_CHANNEL(user_data);
  if (selection_data == nullptr ||
      gtk_selection_data_get_length(selection_data) <= 0) {
    return;
  }

  g_autoptr(FlValue) links = fl_value_new_list();
  g_auto(GStrv) uris = gtk_selection_data_get_uris(selection_data);
  if (uris != nullptr) {
    for (gchar** uri = uris; *uri != nullptr; uri++) {
      append_web_link(links, *uri);
    }
  } else {
    g_autofree guchar* text = gtk_selection_data_get_text(selection_data);
    if (text != nullptr) {
      g_auto(GStrv) lines =
          g_strsplit_set(reinterpret_cast<const gchar*>(text), "\r\n", -1);
      for (gchar** line = lines; *line != nullptr; line++) {
        append_web_link(links, *line);
      }
    }
  }
  if (fl_value_get_length(links) == 0) {
    return;
  }

  g_autoptr(FlValue) args = fl_value_new_map();
  fl_value_set_string(args, "links", links);
  fl_value_set_string_take(args, "x", fl_value_new_float(x));
  fl_value_set_string_take(args, "y", fl_value_new_float(y));
  fl_method_channel_invoke_method(channel, "webLinks", args, nullptr, nullptr,
                                  nullptr);
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Yappa draws its own title bar, so the system one goes away.
  YappaWindowChrome* window_chrome = yappa_window_chrome_attach(window);

  // The taskbar normally takes the icon from the launcher entry that
  // run-yappa.sh writes. This covers X11 sessions and direct launches of the
  // binary, where no launcher entry may match the window.
  g_autofree gchar* exe_path = g_file_read_link("/proc/self/exe", nullptr);
  if (exe_path != nullptr) {
    g_autofree gchar* exe_dir = g_path_get_dirname(exe_path);
    g_autofree gchar* icon_path =
        g_build_filename(exe_dir, "assets", "yappa_icon.png", nullptr);
    if (g_file_test(icon_path, G_FILE_TEST_IS_REGULAR)) {
      gtk_window_set_icon_from_file(window, icon_path, nullptr);
    }
  }

  // Default startup size.
  gtk_window_set_default_size(window, 1400, 860);

  // Real minimum size enforcement for the toplevel window.
  GdkGeometry geometry;
  geometry.min_width = 1240;
  geometry.min_height = 760;

  gtk_window_set_geometry_hints(
      window,
      GTK_WIDGET(window),
      &geometry,
      static_cast<GdkWindowHints>(GDK_HINT_MIN_SIZE));

  // Bring back the size, position and maximized state from the last run.
  self->window_state = yappa_window_state_attach(window, nullptr);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_set_hexpand(GTK_WIDGET(view), TRUE);
  gtk_widget_set_vexpand(GTK_WIDGET(view), TRUE);
  gtk_widget_show(GTK_WIDGET(view));

  // Linux WebKit views are native GTK children layered above Flutter. Keep
  // the Flutter view in a GtkOverlay so the webview plugin can attach without
  // replacing or invalidating Flutter's OpenGL rendering surface.
  GtkWidget* overlay = gtk_overlay_new();
  gtk_widget_set_hexpand(overlay, TRUE);
  gtk_widget_set_vexpand(overlay, TRUE);
  gtk_widget_show(overlay);
  gtk_container_add(GTK_CONTAINER(overlay), GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), overlay);

  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) window_codec =
      fl_standard_method_codec_new();
  g_clear_object(&self->window_channel);
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "yappa/window", FL_METHOD_CODEC(window_codec));
  g_object_set_data(G_OBJECT(window), "yappa-flutter-view", view);
  fl_method_channel_set_method_call_handler(
      self->window_channel, window_method_call_cb, window, nullptr);
  yappa_window_chrome_set_channel(window_chrome, self->window_channel);

  // Registered after the plugins, so the drop plugin has already made the
  // view a drop target for files, text and addresses.
  g_autoptr(FlStandardMethodCodec) drop_codec = fl_standard_method_codec_new();
  g_clear_object(&self->drop_channel);
  self->drop_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "yappa/drop",
      FL_METHOD_CODEC(drop_codec));
  g_signal_connect_object(view, "drag-data-received",
                          G_CALLBACK(drop_data_received_cb),
                          self->drop_channel, static_cast<GConnectFlags>(0));

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->window_channel);
  g_clear_object(&self->drop_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
