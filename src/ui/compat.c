/* What differs between GTK and VTE releases, and calls that newer releases
 * mark as deprecated without offering another way. Kept in C so that the
 * version tests and the warning pragmas cover exactly these calls. */
#include <gtk/gtk.h>
#include <gdk/x11/gdkx.h>
#include <vte/vte.h>

static void on_title(VteTerminal *vte, gpointer unused, GObject *owner) {
	const char *title;
#if VTE_CHECK_VERSION(0, 78, 0)
	title = vte_terminal_get_termprop_string(vte, VTE_TERMPROP_XTERM_TITLE, NULL);
#else
	title = vte_terminal_get_window_title(vte);
#endif
	g_signal_emit_by_name(owner, "title-changed", title != NULL ? title : "");
}

#if !VTE_CHECK_VERSION(0, 78, 0)
static void on_title_old(VteTerminal *vte, GObject *owner) {
	on_title(vte, NULL, owner);
}
#endif

/* emits `title-changed' on owner when the program sets the title */
void nt_vte_forward_title(VteTerminal *vte, GObject *owner) {
#if VTE_CHECK_VERSION(0, 78, 0)
	g_signal_connect_object(vte, "termprop-changed::" VTE_TERMPROP_XTERM_TITLE,
	                        G_CALLBACK(on_title), owner, 0);
#else
	g_signal_connect_object(vte, "window-title-changed", G_CALLBACK(on_title_old), owner, 0);
#endif
}

void nt_prefer_dark(int dark) {
	GtkSettings *s = gtk_settings_get_default();
	if (s == NULL)
		return;
#if GTK_CHECK_VERSION(4, 20, 0)
	g_object_set(s, "gtk-interface-color-scheme", dark ? GTK_INTERFACE_COLOR_SCHEME_DARK : GTK_INTERFACE_COLOR_SCHEME_LIGHT, NULL);
#else
	g_object_set(s, "gtk-application-prefer-dark-theme", dark != 0, NULL);
#endif
}

/* A color by the name the theme gives it. GTK has no other way to ask than the
 * style context, which it deprecated without one. */
G_GNUC_BEGIN_IGNORE_DEPRECATIONS
gboolean nt_theme_color(const char *name, GdkRGBA *color) {
	GtkWidget *w = g_object_ref_sink(gtk_label_new(NULL));
	gboolean ok = gtk_style_context_lookup_color(gtk_widget_get_style_context(w), name, color);
	g_object_unref(w);
	return ok;
}
G_GNUC_END_IGNORE_DEPRECATIONS

/* GTK 4.18 deprecated its X11 calls as a whole; an X11 client has no other. */
G_GNUC_BEGIN_IGNORE_DEPRECATIONS

Display *nt_x_display(GdkDisplay *d) {
	return gdk_x11_display_get_xdisplay(d);
}

unsigned long nt_x_surface_id(GdkSurface *s) {
	return gdk_x11_surface_get_xid(s);
}

void nt_x_trap_push(GdkDisplay *d) {
	gdk_x11_display_error_trap_push(d);
}

void nt_x_trap_pop(GdkDisplay *d) {
	gdk_x11_display_error_trap_pop_ignored(d);
}

void nt_x_program_class(GdkDisplay *d, const char *name) {
	gdk_x11_display_set_program_class(d, name);
}

G_GNUC_END_IGNORE_DEPRECATIONS
