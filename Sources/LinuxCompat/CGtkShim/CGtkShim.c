#include "CGtkShim.h"
#include <glib-unix.h>
#include <fcntl.h>
#include <unistd.h>
#include <string.h>

gulong vv_signal_connect(gpointer instance, const char *signal, GCallback handler, gpointer data, GClosureNotify destroy) {
    return g_signal_connect_data(instance, signal, handler, data, destroy, 0);
}

// ---------------------------------------------------------------------------------------------------------------
// Main dispatch queue <-> GLib main loop.
//
// On Linux, swift-corelibs-libdispatch exposes the main queue as an eventfd plus a drain function (the same SPI
// CoreFoundation's run loop uses). Watching the fd from GLib lets DispatchQueue.main, @MainActor tasks and
// Swift concurrency continuations run while gtk's main loop owns the thread. A slow timeout is a safety net.

extern int _dispatch_get_main_queue_handle_4CF(void);
extern void _dispatch_main_queue_callback_4CF(void *msg);

void vv_drain_main_queue(void) { _dispatch_main_queue_callback_4CF(NULL); }

static gboolean vv_main_queue_fd_ready(gint fd, GIOCondition cond, gpointer data) {
    (void)cond; (void)data;
    unsigned long long v;
    while (read(fd, &v, sizeof v) == sizeof v) { }
    _dispatch_main_queue_callback_4CF(NULL);
    return G_SOURCE_CONTINUE;
}

static gboolean vv_main_queue_tick(gpointer data) {
    (void)data;
    _dispatch_main_queue_callback_4CF(NULL);
    return G_SOURCE_CONTINUE;
}

void vv_install_main_queue_bridge(void) {
    int fd = _dispatch_get_main_queue_handle_4CF();
    if (fd >= 0) {
        int fl = fcntl(fd, F_GETFL, 0);
        if (fl >= 0) fcntl(fd, F_SETFL, fl | O_NONBLOCK);
        g_unix_fd_add(fd, G_IO_IN, vv_main_queue_fd_ready, NULL);
    }
    g_timeout_add(40, vv_main_queue_tick, NULL);
    _dispatch_main_queue_callback_4CF(NULL);
}

// ---------------------------------------------------------------------------------------------------------------

void vv_load_css(const char *css) {
    GtkCssProvider *p = gtk_css_provider_new();
    gtk_css_provider_load_from_string(p, css);
    gtk_style_context_add_provider_for_display(gdk_display_get_default(), GTK_STYLE_PROVIDER(p),
                                               GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_object_unref(p);
}

GMenuItem *vv_menu_item_new(const char *label, const char *detailed_action) {
    return g_menu_item_new(label, detailed_action);
}

void vv_set_accel(GtkApplication *app, const char *action, const char *accel) {
    const char *accels[2] = { accel, NULL };
    gtk_application_set_accels_for_action(app, action, accel ? accels : (const char *[]){ NULL });
}

// ---------------------------------------------------------------------------------------------------------------
// Alerts

typedef struct { vv_alert_cb cb; gpointer data; } vv_alert_ctx;

static void vv_alert_done(GObject *src, GAsyncResult *res, gpointer user) {
    vv_alert_ctx *c = user;
    GError *err = NULL;
    int idx = gtk_alert_dialog_choose_finish(GTK_ALERT_DIALOG(src), res, &err);
    if (err) { g_error_free(err); idx = -1; }
    if (c->cb) c->cb(idx, c->data);
    g_free(c);
}

void vv_alert(GtkWindow *parent, const char *message, const char *detail, const char *const *buttons, int cancel, int def,
              vv_alert_cb cb, gpointer data) {
    GtkAlertDialog *d = gtk_alert_dialog_new("%s", message);
    if (detail) gtk_alert_dialog_set_detail(d, detail);
    if (buttons) gtk_alert_dialog_set_buttons(d, buttons);
    if (cancel >= 0) gtk_alert_dialog_set_cancel_button(d, cancel);
    if (def >= 0) gtk_alert_dialog_set_default_button(d, def);
    gtk_alert_dialog_set_modal(d, TRUE);
    vv_alert_ctx *c = g_new0(vv_alert_ctx, 1);
    c->cb = cb; c->data = data;
    gtk_alert_dialog_choose(d, parent, NULL, vv_alert_done, c);
    g_object_unref(d);
}

// ---------------------------------------------------------------------------------------------------------------
// File dialogs

typedef struct { vv_file_cb cb; gpointer data; int kind; } vv_file_ctx;

static void vv_file_done(GObject *src, GAsyncResult *res, gpointer user) {
    vv_file_ctx *c = user;
    GError *err = NULL;
    GFile *f = NULL;
    switch (c->kind) {
        case 0: f = gtk_file_dialog_open_finish(GTK_FILE_DIALOG(src), res, &err); break;
        case 1: f = gtk_file_dialog_save_finish(GTK_FILE_DIALOG(src), res, &err); break;
        default: f = gtk_file_dialog_select_folder_finish(GTK_FILE_DIALOG(src), res, &err); break;
    }
    char *path = f ? g_file_get_path(f) : NULL;
    if (c->cb) c->cb(path, c->data);
    g_free(path);
    if (f) g_object_unref(f);
    if (err) g_error_free(err);
    g_free(c);
}

static void vv_set_folder(GtkFileDialog *d, const char *folder) {
    if (!folder) return;
    GFile *f = g_file_new_for_path(folder);
    gtk_file_dialog_set_initial_folder(d, f);
    g_object_unref(f);
}

void vv_open_file(GtkWindow *parent, const char *title, const char *initial_folder, const char *const *patterns,
                  const char *filter_name, vv_file_cb cb, gpointer data) {
    GtkFileDialog *d = gtk_file_dialog_new();
    gtk_file_dialog_set_title(d, title);
    vv_set_folder(d, initial_folder);
    if (patterns && patterns[0]) {
        GListStore *filters = g_list_store_new(GTK_TYPE_FILE_FILTER);
        GtkFileFilter *ff = gtk_file_filter_new();
        gtk_file_filter_set_name(ff, filter_name ? filter_name : "Supported files");
        for (int i = 0; patterns[i]; i++) gtk_file_filter_add_pattern(ff, patterns[i]);
        g_list_store_append(filters, ff);
        GtkFileFilter *all = gtk_file_filter_new();
        gtk_file_filter_set_name(all, "All files");
        gtk_file_filter_add_pattern(all, "*");
        g_list_store_append(filters, all);
        gtk_file_dialog_set_filters(d, G_LIST_MODEL(filters));
        gtk_file_dialog_set_default_filter(d, ff);
        g_object_unref(ff); g_object_unref(all); g_object_unref(filters);
    }
    vv_file_ctx *c = g_new0(vv_file_ctx, 1);
    c->cb = cb; c->data = data; c->kind = 0;
    gtk_file_dialog_open(d, parent, NULL, vv_file_done, c);
    g_object_unref(d);
}

void vv_save_file(GtkWindow *parent, const char *title, const char *initial_folder, const char *initial_name,
                  vv_file_cb cb, gpointer data) {
    GtkFileDialog *d = gtk_file_dialog_new();
    gtk_file_dialog_set_title(d, title);
    vv_set_folder(d, initial_folder);
    if (initial_name) gtk_file_dialog_set_initial_name(d, initial_name);
    vv_file_ctx *c = g_new0(vv_file_ctx, 1);
    c->cb = cb; c->data = data; c->kind = 1;
    gtk_file_dialog_save(d, parent, NULL, vv_file_done, c);
    g_object_unref(d);
}

void vv_select_folder(GtkWindow *parent, const char *title, const char *initial_folder, vv_file_cb cb, gpointer data) {
    GtkFileDialog *d = gtk_file_dialog_new();
    gtk_file_dialog_set_title(d, title);
    vv_set_folder(d, initial_folder);
    vv_file_ctx *c = g_new0(vv_file_ctx, 1);
    c->cb = cb; c->data = data; c->kind = 2;
    gtk_file_dialog_select_folder(d, parent, NULL, vv_file_done, c);
    g_object_unref(d);
}

// ---------------------------------------------------------------------------------------------------------------

void vv_clipboard_set_text(GtkWidget *w, const char *text) {
    gdk_clipboard_set_text(gtk_widget_get_clipboard(w), text);
}

void vv_clipboard_set_png(GtkWidget *w, const char *png_path) {
    GError *err = NULL;
    GdkTexture *t = gdk_texture_new_from_filename(png_path, &err);
    if (!t) { if (err) g_error_free(err); return; }
    gdk_clipboard_set_texture(gtk_widget_get_clipboard(w), t);
    g_object_unref(t);
}

GtkWidget *vv_dropdown_new(const char *const *items) {
    return gtk_drop_down_new_from_strings(items);
}

void vv_show_in_file_manager(const char *path) {
    GError *err = NULL;
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, &err);
    gboolean ok = FALSE;
    if (bus) {
        GFile *f = g_file_new_for_path(path);
        char *uri = g_file_get_uri(f);
        GVariantBuilder b;
        g_variant_builder_init(&b, G_VARIANT_TYPE("as"));
        g_variant_builder_add(&b, "s", uri);
        GVariant *r = g_dbus_connection_call_sync(bus, "org.freedesktop.FileManager1", "/org/freedesktop/FileManager1",
                                                  "org.freedesktop.FileManager1", "ShowItems",
                                                  g_variant_new("(ass)", &b, ""), NULL, G_DBUS_CALL_FLAGS_NONE, 3000, NULL, &err);
        if (r) { ok = TRUE; g_variant_unref(r); }
        g_free(uri);
        g_object_unref(f);
        g_object_unref(bus);
    }
    if (err) { g_error_free(err); err = NULL; }
    if (!ok) {
        GFile *f = g_file_new_for_path(path);
        GFile *dir = g_file_query_file_type(f, G_FILE_QUERY_INFO_NONE, NULL) == G_FILE_TYPE_DIRECTORY ? g_object_ref(f) : g_file_get_parent(f);
        if (dir) {
            char *uri = g_file_get_uri(dir);
            g_app_info_launch_default_for_uri(uri, NULL, NULL);
            g_free(uri);
            g_object_unref(dir);
        }
        g_object_unref(f);
    }
}

void vv_open_uri(GtkWindow *parent, const char *path_or_uri) {
    GFile *f = strstr(path_or_uri, "://") ? g_file_new_for_uri(path_or_uri) : g_file_new_for_path(path_or_uri);
    GtkFileLauncher *l = gtk_file_launcher_new(f);
    gtk_file_launcher_launch(l, parent, NULL, NULL, NULL);
    g_object_unref(l);
    g_object_unref(f);
}

GtkWidget *vv_gl_area_new(void) {
    GtkWidget *a = gtk_gl_area_new();
    GtkGLArea *g = GTK_GL_AREA(a);
    gtk_gl_area_set_allowed_apis(g, GDK_GL_API_GL);
    gtk_gl_area_set_required_version(g, 3, 3);
    gtk_gl_area_set_has_depth_buffer(g, FALSE);
    gtk_gl_area_set_auto_render(g, FALSE);
    return a;
}
