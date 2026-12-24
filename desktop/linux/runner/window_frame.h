#ifndef RUNNER_WINDOW_FRAME_H_
#define RUNNER_WINDOW_FRAME_H_

#include <gtk/gtk.h>

// Call before realizing the window. Flutter paints the opaque content and
// antialiased outline; GTK supplies alpha and the matching native input region.
void dwo_window_frame_init(GtkWindow* window);

#endif  // RUNNER_WINDOW_FRAME_H_
