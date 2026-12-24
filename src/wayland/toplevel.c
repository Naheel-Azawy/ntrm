// `:: source windows' on Wayland, through wlr-foreign-toplevel-management
// (sway, Hyprland, labwc, river, niri ...). GNOME and KDE do not offer it.
// Runs on an event queue of its own, so GDK's events are left alone.
#include <string.h>
#include <gdk/wayland/gdkwayland.h>
#include "toplevel-protocol.h"

#define MOST 1024

typedef struct {
	struct zwlr_foreign_toplevel_handle_v1 *handle;
	char *title, *app_id;
} Top;

static struct wl_event_queue *queue;
static struct zwlr_foreign_toplevel_manager_v1 *manager;
static GPtrArray *tops;
static guint drain_id;

// windows keep reporting new titles: take those in, or they pile up
static gboolean drain(gpointer d) {
	wl_display_dispatch_queue_pending(d, queue);
	return G_SOURCE_CONTINUE;
}

static void top_free(gpointer p) {
	Top *t = p;
	zwlr_foreign_toplevel_handle_v1_destroy(t->handle);
	g_free(t->title);
	g_free(t->app_id);
	g_free(t);
}

static void on_title(void *d, struct zwlr_foreign_toplevel_handle_v1 *h, const char *s) {
	Top *t = d;
	g_free(t->title);
	t->title = g_utf8_make_valid(s, -1);
}
static void on_app_id(void *d, struct zwlr_foreign_toplevel_handle_v1 *h, const char *s) {
	Top *t = d;
	g_free(t->app_id);
	t->app_id = g_utf8_make_valid(s, -1);
}
static void on_output(void *d, struct zwlr_foreign_toplevel_handle_v1 *h, struct wl_output *o) {}
static void on_state(void *d, struct zwlr_foreign_toplevel_handle_v1 *h, struct wl_array *a) {}
static void on_done(void *d, struct zwlr_foreign_toplevel_handle_v1 *h) {}
static void on_closed(void *d, struct zwlr_foreign_toplevel_handle_v1 *h) {}
static void on_parent(void *d, struct zwlr_foreign_toplevel_handle_v1 *h,
                      struct zwlr_foreign_toplevel_handle_v1 *p) {}

static const struct zwlr_foreign_toplevel_handle_v1_listener top_events = {
	.title = on_title, .app_id = on_app_id, .output_enter = on_output, .output_leave = on_output,
	.state = on_state, .done = on_done, .closed = on_closed, .parent = on_parent,
};

static void on_toplevel(void *d, struct zwlr_foreign_toplevel_manager_v1 *m,
                        struct zwlr_foreign_toplevel_handle_v1 *h) {
	if (tops->len >= MOST) {
		zwlr_foreign_toplevel_handle_v1_destroy(h);
		return;
	}
	Top *t = g_new0(Top, 1);
	t->handle = h;
	g_ptr_array_add(tops, t);
	zwlr_foreign_toplevel_handle_v1_add_listener(h, &top_events, t);
}
static void on_finished(void *d, struct zwlr_foreign_toplevel_manager_v1 *m) {}

static const struct zwlr_foreign_toplevel_manager_v1_listener manager_events = {
	.toplevel = on_toplevel, .finished = on_finished,
};

static void on_global(void *d, struct wl_registry *r, uint32_t name, const char *iface, uint32_t version) {
	if (!manager && strcmp(iface, zwlr_foreign_toplevel_manager_v1_interface.name) == 0)
		manager = wl_registry_bind(r, name, &zwlr_foreign_toplevel_manager_v1_interface, version < 3 ? version : 3);
}
static void on_global_remove(void *d, struct wl_registry *r, uint32_t name) {}

static const struct wl_registry_listener registry_events = { on_global, on_global_remove };

// The open windows, counted; -1 when the compositor does not tell.
int ntrm_toplevels(void) {
	GdkDisplay *gd = gdk_display_get_default();
	if (!GDK_IS_WAYLAND_DISPLAY(gd)) return -1;
	struct wl_display *d = gdk_wayland_display_get_wl_display(gd);
	if (!queue) {
		queue = wl_display_create_queue(d);
		tops = g_ptr_array_new_with_free_func(top_free);
	}
	g_ptr_array_set_size(tops, 0);
	if (manager) {
		zwlr_foreign_toplevel_manager_v1_stop(manager);
		zwlr_foreign_toplevel_manager_v1_destroy(manager);
		manager = NULL;
	}
	struct wl_display *wrapped = wl_proxy_create_wrapper(d);
	wl_proxy_set_queue((struct wl_proxy *) wrapped, queue);
	struct wl_registry *reg = wl_display_get_registry(wrapped);
	wl_proxy_wrapper_destroy(wrapped);
	wl_registry_add_listener(reg, &registry_events, NULL);
	wl_display_roundtrip_queue(d, queue);
	wl_registry_destroy(reg);
	if (!manager) return -1;
	zwlr_foreign_toplevel_manager_v1_add_listener(manager, &manager_events, NULL);
	wl_display_roundtrip_queue(d, queue);   // the windows
	wl_display_roundtrip_queue(d, queue);   // and what they are called
	if (!drain_id) drain_id = g_timeout_add_seconds(1, drain, d);
	return (int) tops->len;
}

const char *ntrm_toplevel_title(int i) {
	Top *t = tops && i >= 0 && i < (int) tops->len ? g_ptr_array_index(tops, i) : NULL;
	return t && t->title ? t->title : "";
}

const char *ntrm_toplevel_app_id(int i) {
	Top *t = tops && i >= 0 && i < (int) tops->len ? g_ptr_array_index(tops, i) : NULL;
	return t && t->app_id ? t->app_id : "";
}

void ntrm_toplevel_activate(int i) {
	if (!tops || i < 0 || i >= (int) tops->len) return;
	GdkDisplay *gd = gdk_display_get_default();
	GdkSeat *seat = gdk_display_get_default_seat(gd);
	if (!seat) return;
	Top *t = g_ptr_array_index(tops, i);
	zwlr_foreign_toplevel_handle_v1_activate(t->handle, gdk_wayland_seat_get_wl_seat(seat));
	// we may be about to exit: see that it has arrived
	wl_display_roundtrip_queue(gdk_wayland_display_get_wl_display(gd), queue);
}
