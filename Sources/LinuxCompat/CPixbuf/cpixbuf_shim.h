// GdkPixbuf: PNG / JPEG / TIFF encoding for image export on Linux.
#ifndef VIBEVIEW_CPIXBUF_SHIM_H
#define VIBEVIEW_CPIXBUF_SHIM_H
#include <gdk-pixbuf/gdk-pixbuf.h>

// gdk_pixbuf_save is variadic (not callable from Swift); this wrapper passes up to two option pairs.
static inline int vibeview_pixbuf_save(GdkPixbuf *pb, const char *path, const char *type,
                                       const char *k1, const char *v1, const char *k2, const char *v2,
                                       char **error_message) {
    GError *err = NULL;
    char *keys[3] = { (char *)k1, (char *)k2, NULL };
    char *vals[3] = { (char *)v1, (char *)v2, NULL };
    if (!k1) { keys[0] = NULL; } else if (!k2) { keys[1] = NULL; }
    gboolean ok = gdk_pixbuf_savev(pb, path, type, keys, vals, &err);
    if (!ok && err) {
        if (error_message) *error_message = g_strdup(err->message);
        g_error_free(err);
    }
    return ok ? 1 : 0;
}
#endif
