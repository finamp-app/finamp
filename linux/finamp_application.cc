#include "finamp_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _FinampApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(FinampApplication, finamp_application, GTK_TYPE_APPLICATION);

// Workaround for https://github.com/flutter/flutter/issues/153560
//
// Flutter exposes its semantics tree as an AtkPlug (FlViewAccessible) embedded
// in an AtkSocket, both living in this process. When the plug is embedded,
// at-spi2-atk replaces the plug's AtkComponent extents methods with blocking
// D-Bus calls to the socket's owner, which is this same process and thread, so
// they can never be answered and block the main thread for libdbus's 25 second
// timeout. This is triggered whenever an assistive technology asks for the
// extents of a semantics node, e.g. Cinnamon's on-screen keyboard (caribou)
// does so for every focused text field, freezing the app for 20+ seconds
// each time a text field is selected.
//
// We restore an in-process implementation that asks the FlView's own GTK
// accessible for its extents, same as the upstream fix in
// https://github.com/flutter/flutter/pull/196338. This can be removed once
// Finamp is built with a Flutter version that includes that fix (3.52+).
static GtkWidget* a11y_view = nullptr;
static gint (*fl_view_accessible_get_n_children_orig)(AtkObject*) = nullptr;

static AtkComponent* a11y_view_component() {
  if (a11y_view == nullptr) {
    return nullptr;
  }
  AtkObject* accessible = gtk_widget_get_accessible(a11y_view);
  return ATK_IS_COMPONENT(accessible) ? ATK_COMPONENT(accessible) : nullptr;
}

static void a11y_plug_get_extents(AtkComponent* component, gint* x, gint* y,
                                  gint* width, gint* height,
                                  AtkCoordType coord_type) {
  AtkComponent* view = a11y_view_component();
  if (view == nullptr) {
    if (x) *x = -1;
    if (y) *y = -1;
    if (width) *width = -1;
    if (height) *height = -1;
    return;
  }
  atk_component_get_extents(view, x, y, width, height, coord_type);
}

static void a11y_plug_get_position(AtkComponent* component, gint* x, gint* y,
                                   AtkCoordType coord_type) {
  a11y_plug_get_extents(component, x, y, nullptr, nullptr, coord_type);
}

static void a11y_plug_get_size(AtkComponent* component, gint* width,
                               gint* height) {
  a11y_plug_get_extents(component, nullptr, nullptr, width, height,
                        ATK_XY_WINDOW);
}

// at-spi2-atk installs its blocking methods when handling the plug's
// "Embedded" D-Bus message, then immediately calls get_n_children on the plug,
// so that's where we put ours back.
static gint a11y_plug_get_n_children(AtkObject* accessible) {
  AtkComponentIface* iface = ATK_COMPONENT_GET_IFACE(accessible);
  iface->get_extents = a11y_plug_get_extents;
  iface->get_position = a11y_plug_get_position;
  iface->get_size = a11y_plug_get_size;
  return fl_view_accessible_get_n_children_orig(accessible);
}

static void install_a11y_plug_workaround(FlView* view) {
  a11y_view = GTK_WIDGET(view);
  g_object_add_weak_pointer(G_OBJECT(view),
                            reinterpret_cast<gpointer*>(&a11y_view));

  if (fl_view_accessible_get_n_children_orig != nullptr) {
    return;
  }
  // FlViewAccessible is registered by fl_view_new().
  GType type = g_type_from_name("FlViewAccessible");
  if (type == 0 || !g_type_is_a(type, ATK_TYPE_PLUG)) {
    g_warning("FlViewAccessible not found, accessibility workaround not applied");
    return;
  }
  // Keep the class referenced forever so our patch stays in place.
  AtkObjectClass* klass = ATK_OBJECT_CLASS(g_type_class_ref(type));
  fl_view_accessible_get_n_children_orig = klass->get_n_children;
  klass->get_n_children = a11y_plug_get_n_children;
}

// Implements GApplication::activate.
static void finamp_application_activate(GApplication* application) {
  FinampApplication* self = FINAMP_APPLICATION(application);

  // handle link handling
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  if (windows) {
      // If there is already a window, we just present it and do not create a new one.
      // Also call gtk_widget_show in case the window was hidden to the system tray.
    gtk_widget_show(GTK_WIDGET(windows->data));
    gtk_window_present(GTK_WINDOW(windows->data));
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland, never show the header bar, as this should generally work.
  gboolean use_header_bar = FALSE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") == 0) {
      use_header_bar = TRUE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "Finamp");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Finamp");
  }

  gtk_window_set_default_size(window, 1280, 720);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  install_a11y_plug_workaround(view);
  // Enforce the minimum window size natively instead of through window_manager.
  // window_manager calls gdk_window_set_geometry_hints() on the GdkWindow directly,
  // which GtkWindow overwrites with its own hints whenever it recomputes them
  // (e.g. on unmap/remap when hiding to the tray, or after maximizing).
  // GtkWindow always derives its minimum size hint from its children's size request,
  // so this survives hide/show, accounts for the header bar, and on Wayland GDK also
  // clamps incoming xdg_toplevel configure sizes to it, so the Flutter view doesn't get
  // smaller than this even on compositors that ignore set_min_size.
  gtk_widget_set_size_request(GTK_WIDGET(view), 400, 250);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Realize window and view without showing or mapping them to the screen.
  // Adding view to container before realizing ensures GTK propagates the 1280x720
  // default size to the view's allocation instead of leaving it unallocated at 1x1.
  gtk_widget_realize(GTK_WIDGET(window));
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean finamp_application_local_command_line(GApplication* application, gchar*** arguments, int* exit_status) {
  FinampApplication* self = FINAMP_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
     g_warning("Failed to register: %s", error->message);
     *exit_status = 1;
     return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return FALSE; // We handled the command line arguments, so we return FALSE to indicate that we don't want the default handling.
}

// Implements GObject::dispose.
static void finamp_application_dispose(GObject* object) {
  FinampApplication* self = FINAMP_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(finamp_application_parent_class)->dispose(object);
}

static void finamp_application_class_init(FinampApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = finamp_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line = finamp_application_local_command_line;
  G_OBJECT_CLASS(klass)->dispose = finamp_application_dispose;
}

static void finamp_application_init(FinampApplication* self) {}

FinampApplication* finamp_application_new() {
  // GTK 3 uses the program name as the Wayland window's application ID.
  g_set_prgname(APPLICATION_ID);

  return FINAMP_APPLICATION(g_object_new(finamp_application_get_type(),
                                     "application-id", APPLICATION_ID,
                                     "flags", G_APPLICATION_HANDLES_COMMAND_LINE | G_APPLICATION_HANDLES_OPEN,
                                     nullptr));
}
