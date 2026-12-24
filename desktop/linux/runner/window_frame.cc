#include "window_frame.h"

#include <algorithm>
#include <cmath>

#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

namespace {

// Windows 11 top-level window radius, in GTK logical pixels. Keep in sync with
// DwoMetrics.linuxWindowCornerRadius; both toolkits scale this with the display.
constexpr int kCornerRadius = 8;

void on_realize(GtkWidget* widget, gpointer) {
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_widget_get_screen(widget);
  if (GDK_IS_X11_SCREEN(screen) &&
      g_strcmp0(gdk_x11_screen_get_window_manager_name(screen), "Weston WM") == 0) {
    // WSLg's Xwayland WM adds a large shadow even to undecorated windows.
    // Weston recognizes this additional type as an opt-out from that frame.
    // Keep NORMAL first so this remains an ordinary managed application window;
    // this is not the X11 override_redirect attribute. Other WMs are untouched.
    GdkAtom types[] = {
        gdk_atom_intern_static_string("_NET_WM_WINDOW_TYPE_NORMAL"),
        gdk_atom_intern_static_string("_KDE_NET_WM_WINDOW_TYPE_OVERRIDE"),
    };
    gdk_property_change(
        gtk_widget_get_window(widget),
        gdk_atom_intern_static_string("_NET_WM_WINDOW_TYPE"),
        GDK_SELECTION_TYPE_ATOM, 32, GDK_PROP_MODE_REPLACE,
        reinterpret_cast<const guchar*>(types), G_N_ELEMENTS(types));
  }
#endif
}

cairo_region_t* rounded_input_region(int width, int height, int radius) {
  cairo_region_t* region = cairo_region_create();
  const cairo_rectangle_int_t middle = {0, radius, width, height - 2 * radius};
  cairo_region_union_rectangle(region, &middle);
  for (int y = 0; y < radius; ++y) {
    const double dy = radius - y - 0.5;
    const int inset = static_cast<int>(
        std::ceil(radius - std::sqrt(radius * radius - dy * dy) - 0.5));
    const cairo_rectangle_int_t top = {inset, y, width - 2 * inset, 1};
    const cairo_rectangle_int_t bottom = {inset, height - y - 1,
                                         width - 2 * inset, 1};
    cairo_region_union_rectangle(region, &top);
    cairo_region_union_rectangle(region, &bottom);
  }
  return region;
}

void update_regions(GtkWidget* widget) {
  GdkWindow* window = gtk_widget_get_window(widget);
  if (window == nullptr) return;

  const int width = gdk_window_get_width(window);
  const int height = gdk_window_get_height(window);
  if (width <= 0 || height <= 0) return;
  const GdkWindowState state = gdk_window_get_state(window);
  const bool square = state & (GDK_WINDOW_STATE_MAXIMIZED |
                               GDK_WINDOW_STATE_FULLSCREEN);
  const int radius = square ? 0 : std::min({kCornerRadius, width / 2, height / 2});
  cairo_region_t* input = rounded_input_region(width, height, radius);
  // On both X11 and Wayland, clicks in the cut-out corners reach the window
  // underneath. A Flutter clip alone would still leave a rectangular input area.
  gtk_widget_input_shape_combine_region(widget, input);

  // Only advertise pixels known to be fully opaque. The rounded antialiasing
  // fringe must remain composited; conservative rectangles avoid a hard edge.
  const cairo_rectangle_int_t vertical = {radius, 0, width - 2 * radius, height};
  const cairo_rectangle_int_t horizontal = {0, radius, width, height - 2 * radius};
  cairo_region_t* opaque = cairo_region_create_rectangle(&vertical);
  cairo_region_union_rectangle(opaque, &horizontal);
  gdk_window_set_opaque_region(window, opaque);
  cairo_region_destroy(opaque);

  // Older X11 desktops without alpha compositing can still use a shaped window.
  // Composited desktops use the smooth Flutter alpha edge, not a binary mask.
  if (gdk_display_supports_shapes(gdk_window_get_display(window))) {
    GdkScreen* screen = gtk_widget_get_screen(widget);
    const bool alpha = gdk_screen_is_composited(screen) &&
                       gdk_visual_get_depth(gtk_widget_get_visual(widget)) == 32;
    gtk_widget_shape_combine_region(widget, alpha ? nullptr : input);
  }
  cairo_region_destroy(input);
}

void on_size_allocate(GtkWidget* widget, GtkAllocation*, gpointer) {
  update_regions(widget);
}

gboolean on_window_state(GtkWidget* widget, GdkEventWindowState*, gpointer) {
  update_regions(widget);
  return FALSE;
}

void on_scale_changed(GtkWidget* widget, GParamSpec*, gpointer) {
  update_regions(widget);
}

}  // namespace

void dwo_window_frame_init(GtkWindow* window) {
  GtkWidget* widget = GTK_WIDGET(window);
  GdkScreen* screen = gtk_widget_get_screen(widget);
  GdkVisual* visual = gdk_screen_get_rgba_visual(screen);
  if (visual != nullptr) gtk_widget_set_visual(widget, visual);
  gtk_widget_set_app_paintable(widget, TRUE);
  gtk_window_set_decorated(window, FALSE);

  GtkStyleContext* style = gtk_widget_get_style_context(widget);
  gtk_style_context_add_class(style, "dwo-window");
  GtkCssProvider* css = gtk_css_provider_new();
  gtk_css_provider_load_from_data(
      css,
      "window.dwo-window { background-color: transparent; background-image: none;"
      " border: none; border-radius: 0; box-shadow: none; }",
      -1, nullptr);
  gtk_style_context_add_provider(style, GTK_STYLE_PROVIDER(css),
                                GTK_STYLE_PROVIDER_PRIORITY_APPLICATION + 1);
  g_object_unref(css);

  g_signal_connect(widget, "realize", G_CALLBACK(on_realize), nullptr);
  g_signal_connect_swapped(widget, "realize", G_CALLBACK(update_regions), widget);
  g_signal_connect_after(widget, "size-allocate", G_CALLBACK(on_size_allocate),
                         nullptr);
  g_signal_connect_after(widget, "window-state-event", G_CALLBACK(on_window_state),
                         nullptr);
  g_signal_connect_swapped(widget, "style-updated", G_CALLBACK(update_regions),
                           widget);
  g_signal_connect(widget, "notify::scale-factor", G_CALLBACK(on_scale_changed),
                   nullptr);
  g_signal_connect_object(screen, "composited-changed", G_CALLBACK(update_regions),
                          widget, G_CONNECT_SWAPPED);
}
