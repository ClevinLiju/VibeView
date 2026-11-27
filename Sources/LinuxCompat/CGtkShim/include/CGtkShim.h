// Small C helpers for things Swift cannot call directly: GObject casts hidden behind macros, variadic APIs,
// and the bridge between GLib's main loop and Swift's main dispatch queue.
#ifndef VIBEVIEW_CGTKSHIM_H
#define VIBEVIEW_CGTKSHIM_H
#include <gtk/gtk.h>

/// Connect a signal; `handler` is any C function pointer, `data` is passed through, `destroy` frees it.
gulong vv_signal_connect(gpointer instance, const char *signal, GCallback handler, gpointer data, GClosureNotify destroy);

/// Starts servicing Swift's main dispatch queue (DispatchQueue.main, @MainActor tasks) from the GLib main loop.
void vv_install_main_queue_bridge(void);

/// Drains the main dispatch queue once (also called by the bridge).
void vv_drain_main_queue(void);

/// gtk_widget_class_set_css_name-free CSS loading for the whole display.
void vv_load_css(const char *css);

/// Wrapper for g_menu_item with a string target value (variadic in C).
GMenuItem *vv_menu_item_new(const char *label, const char *detailed_action);

/// Shortcut helper: gtk_application_set_accels_for_action with a single accelerator.
void vv_set_accel(GtkApplication *app, const char *action, const char *accel);

/// Simple alert with buttons; `response` receives the index (or -1 when dismissed).
typedef void (*vv_alert_cb)(int index, gpointer data);
void vv_alert(GtkWindow *parent, const char *message, const char *detail, const char *const *buttons, int cancel, int def,
              vv_alert_cb cb, gpointer data);

/// File dialogs (GTK 4.10 GtkFileDialog). The callback gets the chosen path (NULL when cancelled).
typedef void (*vv_file_cb)(const char *path, gpointer data);
void vv_open_file(GtkWindow *parent, const char *title, const char *initial_folder, const char *const *patterns,
                  const char *filter_name, vv_file_cb cb, gpointer data);
void vv_save_file(GtkWindow *parent, const char *title, const char *initial_folder, const char *initial_name,
                  vv_file_cb cb, gpointer data);
void vv_select_folder(GtkWindow *parent, const char *title, const char *initial_folder, vv_file_cb cb, gpointer data);

/// Clipboard helpers.
void vv_clipboard_set_text(GtkWidget *w, const char *text);
void vv_clipboard_set_png(GtkWidget *w, const char *png_path);

/// GtkStringList-backed drop-down.
GtkWidget *vv_dropdown_new(const char *const *items);

/// Show a file in the file manager (D-Bus FileManager1.ShowItems, falls back to opening its folder).
void vv_show_in_file_manager(const char *path);
/// Open a file or URI with the default application.
void vv_open_uri(GtkWindow *parent, const char *path_or_uri);

/// A GtkGLArea requesting desktop OpenGL 3.3 core.
GtkWidget *vv_gl_area_new(void);
#endif
