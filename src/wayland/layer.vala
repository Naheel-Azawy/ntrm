// Placing and docking on Wayland through gtk4-layer-shell. A compositor
// without the protocol (GNOME) gets ordinary windows.

namespace Layer {
	[CCode (cname = "gtk_layer_is_supported", cheader_filename = "gtk4-layer-shell.h")]
	public extern bool supported();
	[CCode (cname = "gtk_layer_init_for_window", cheader_filename = "gtk4-layer-shell.h")]
	public extern void init(Gtk.Window w);
	[CCode (cname = "gtk_layer_set_layer", cheader_filename = "gtk4-layer-shell.h")]
	private extern void set_layer(Gtk.Window w, int layer);
	[CCode (cname = "gtk_layer_set_anchor", cheader_filename = "gtk4-layer-shell.h")]
	private extern void set_anchor(Gtk.Window w, int edge, bool on);
	[CCode (cname = "gtk_layer_set_margin", cheader_filename = "gtk4-layer-shell.h")]
	private extern void set_margin(Gtk.Window w, int edge, int size);
	[CCode (cname = "gtk_layer_auto_exclusive_zone_enable", cheader_filename = "gtk4-layer-shell.h")]
	private extern void exclusive(Gtk.Window w);
	[CCode (cname = "gtk_layer_set_keyboard_mode", cheader_filename = "gtk4-layer-shell.h")]
	private extern void keyboard(Gtk.Window w, int mode);
	[CCode (cname = "gtk_layer_set_exclusive_zone", cheader_filename = "gtk4-layer-shell.h")]
	private extern void zone(Gtk.Window w, int size);
	[CCode (cname = "gtk_layer_set_monitor", cheader_filename = "gtk4-layer-shell.h")]
	public extern void monitor(Gtk.Window w, Gdk.Monitor m);

	// GtkLayerShellEdge: left, right, top, bottom; layers: background,
	// bottom, top, overlay; keyboard: none, exclusive, on demand
	public void dock(Gtk.Window w, string edge, int margin, bool full_width) {
		int e = edge == "left" ? 0 : edge == "right" ? 1 : edge == "top" ? 2 : 3;
		set_layer(w, 2);
		set_anchor(w, e, true);
		if (full_width) {
			// along the edge: anchoring both ends stretches it
			set_anchor(w, e < 2 ? 2 : 0, true);
			set_anchor(w, e < 2 ? 3 : 1, true);
		}
		for (int i = 0; i < 4; i++) set_margin(w, i, margin);
		exclusive(w);
		keyboard(w, 2);
	}

	// an edge anchored pulls the window to it; none leaves it centred
	public void place(Gtk.Window w, bool north, bool south, bool east, bool west, int margin) {
		bool[] edges = { west, east, north, south };
		for (int i = 0; i < 4; i++) {
			set_anchor(w, i, edges[i]);
			set_margin(w, i, margin);
		}
	}

	// pos=X,Y: from the top left of the monitor
	public void at(Gtk.Window w, int x, int y) {
		bool[] edges = { true, false, true, false };
		for (int i = 0; i < 4; i++) set_anchor(w, i, edges[i]);
		set_margin(w, 0, x);
		set_margin(w, 2, y);
	}

	// Above the other windows. A menu that closes when the user turns elsewhere
	// holds the keyboard; anything that stays takes it on demand.
	public void overlay(Gtk.Window w, bool hold) {
		set_layer(w, 3);
		keyboard(w, hold ? 1 : 2);
	}

	// An invisible sheet over the whole monitor, below the overlay: a menu that
	// holds the keyboard is never told of a click elsewhere, the sheet is.
	public void backdrop(Gtk.Window w) {
		init(w);
		set_layer(w, 2);
		for (int i = 0; i < 4; i++) set_anchor(w, i, true);
		zone(w, -1);
		keyboard(w, 0);
	}
}
