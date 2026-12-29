// What only X11 lets a client do: place itself, dock, list windows.

// GDK's X11 calls go through compat.c (see there)
[CCode (cname = "nt_x_surface_id")]
extern ulong x11_surface_xid(Gdk.Surface surface);
[CCode (cname = "nt_x_display")]
extern unowned X.Display x11_display(Gdk.Display d);
[CCode (cname = "nt_x_trap_push")]
extern void x11_trap_push(Gdk.Display d);
[CCode (cname = "nt_x_trap_pop")]
extern void x11_trap_pop(Gdk.Display d);

namespace X11 {

	[CCode (cname = "nt_x_hints")]
	private extern void x_hints(X.Display d, X.Window w, int x, int y, int width, int height, int place);
	[CCode (cname = "nt_x_screen")]
	private extern void x_screen(X.Display d, out int w, out int h);
	[CCode (cname = "nt_x_root_properties")]
	private extern void x_root_properties(X.Display d);
	[CCode (cname = "nt_x_add_state")]
	private extern void x_add_state(X.Display d, X.Window w, string state);

	[CCode (cname = "nt_x_activate")]
	private extern void x_activate(X.Display d, X.Window w);

	[CCode (cname = "nt_x_focus_left")]
	private extern int x_focus_left(X.Display d, X.Window w);

	[CCode (cname = "nt_x_outer")]
	private extern void x_outer(X.Display d, X.Window w, out int x, out int y, out int width, out int height);

	private unowned X.Display? display_of(Gtk.Window win) {
		var d = win.get_display() as Gdk.X11.Display;
		if (d == null) return null;
		unowned X.Display xd = x11_display(d);
		return xd;
	}

	public bool is_x11() {
		return Gdk.Display.get_default() is Gdk.X11.Display;
	}

	public delegate void Told();
	private Told? on_desktop = null;
	private X.Atom desktop_atom = 0;

	// `cb' runs when the user goes to another desktop (_NET_CURRENT_DESKTOP)
	public void desktop_changed(owned Told cb) {
		var d = Gdk.Display.get_default() as Gdk.X11.Display;
		if (d == null) return;
		bool first = on_desktop == null;
		on_desktop = (owned) cb;
		if (!first) return;
		desktop_atom = x11_display(d).intern_atom("_NET_CURRENT_DESKTOP", false);
		x_root_properties(x11_display(d));
		d.xevent.connect((ev) => {
			if (ev.type == X.EventType.PropertyNotify && ev.xproperty.atom == desktop_atom) on_desktop();
			return false;
		});
	}

	// false where it cannot be told (Wayland)
	public bool focus_left(Gtk.Window win) {
		unowned X.Display? xd = display_of(win);
		if (xd == null || win.get_surface() == null) return false;
		var d = win.get_display();
		x11_trap_push(d);
		int left = x_focus_left(xd, (X.Window) x11_surface_xid(win.get_surface()));
		x11_trap_pop(d);
		return left != 0;
	}

	public void cursor_pos(out int x, out int y) {
		x = y = -1;
		var d = Gdk.Display.get_default() as Gdk.X11.Display;
		if (d == null) return;
		unowned X.Display xd = x11_display(d);
		X.Window r, c;
		int rx, ry, wx, wy;
		uint mask;
		if (xd.query_pointer(xd.default_root_window(), out r, out c, out rx, out ry, out wx, out wy, out mask)) {
			x = rx;
			y = ry;
		}
	}

	// the named monitor, or the one with the pointer
	public Gdk.Rectangle monitor(string which) {
		Gdk.Rectangle geo = { 0, 0, 1920, 1080 };
		var mons = Gdk.Display.get_default().get_monitors();
		int x, y;
		cursor_pos(out x, out y);
		for (uint i = 0; i < mons.get_n_items(); i++) {
			var m = (Gdk.Monitor) mons.get_item(i);
			var g = m.get_geometry();
			if (i == 0) geo = g;
			if (which != "" ? (which == i.to_string() || which == m.connector)
			                : (x >= g.x && x < g.x + g.width && y >= g.y && y < g.y + g.height)) {
				geo = g;
				break;
			}
		}
		return geo;
	}

	private void set_longs(X.Display xd, X.Window w, string prop, X.Atom type, long[] v) {
		xd.change_property(w, xd.intern_atom(prop, false), type, 32, X.PropMode.Replace, (uchar[]) v, v.length);
	}

	private void set_atoms(X.Display xd, X.Window w, string prop, string[] names) {
		long[] v = {};
		foreach (var n in names) v += (long) xd.intern_atom(n, false);
		set_longs(xd, w, prop, (X.Atom) 4, v);   // XA_ATOM
	}

	// before the window is mapped
	public void prepare_float(Gtk.Window win, int w, int h, int x, int y) {
		unowned X.Display? xd = display_of(win);
		if (xd == null) return;
		var xid = (X.Window) x11_surface_xid(win.get_surface());
		set_atoms(xd, xid, "_NET_WM_WINDOW_TYPE", { "_NET_WM_WINDOW_TYPE_DIALOG", "_NET_WM_WINDOW_TYPE_NORMAL" });
		set_atoms(xd, xid, "_NET_WM_STATE", { "_NET_WM_STATE_ABOVE" });
		x_hints(xd, xid, x, y, w, h, 0);
		xd.move_window(xid, x, y);
	}

	// A window with a place of its own is there from the first frame. GTK
	// writes its own size hints while showing a window, and a window manager
	// centres a dialog: so this is said again as the window is mapped, ahead
	// of the manager's look at it
	public void place_on_map(Gtk.Window win, int w, int h, int x, int y) {
		unowned Gdk.Surface surface = win.get_surface();
		ulong handler = 0;
		handler = surface.notify["mapped"].connect(() => {
			if (!surface.mapped) return;
			surface.disconnect(handler);
			unowned X.Display? xd = display_of(win);
			if (xd == null) return;
			var xid = (X.Window) x11_surface_xid(surface);
			// Not a dialog: those are put in the middle. The fixed size in the
			// hints still has a tiling manager float it
			// The type changes only after the hints are there: until then a
			// manager that looks sees a dialog, afterwards a fixed size
			// bspwm reads the very corner as "no place asked" and centres:
			// ask for one pixel beside it, the move that follows is not seen
			int mx = x == 0 && y == 0 ? 1 : x;
			x_hints(xd, xid, mx, y, w, h, 1);
			set_atoms(xd, xid, "_NET_WM_WINDOW_TYPE", { "_NET_WM_WINDOW_TYPE_NORMAL" });
			xd.move_window(xid, mx, y);
		});
	}

	public void move(Gtk.Window win, int x, int y) {
		unowned X.Display? xd = display_of(win);
		if (xd == null) return;
		xd.move_window((X.Window) x11_surface_xid(win.get_surface()), x, y);
		xd.flush();
	}

	// A manager's border or frame is outside what we asked for: move so that
	// the sides named are on (`flush') or within their limits, border and all.
	// (x, y) is what was last asked for
	public void keep_inside(Gtk.Window win, ref int x, ref int y, int left, int top, int right, int bottom,
	                        bool west, bool north, bool east, bool south, bool flush, int scale) {
		unowned X.Display? xd = display_of(win);
		if (xd == null || win.get_surface() == null) return;
		var d = win.get_display();
		int ox, oy, ow, oh;
		// the frame around it is the manager's and may go at any moment
		x11_trap_push(d);
		x_outer(xd, (X.Window) x11_surface_xid(win.get_surface()), out ox, out oy, out ow, out oh);
		x11_trap_pop(d);
		if (ow <= 0) return;
		int dx = 0, dy = 0;
		if (east && (flush || ox + ow > right * scale)) dx = right * scale - (ox + ow);
		if (west && (flush || ox < left * scale)) dx = left * scale - ox;
		if (south && (flush || oy + oh > bottom * scale)) dy = bottom * scale - (oy + oh);
		if (north && (flush || oy < top * scale)) dy = top * scale - oy;
		if (dx == 0 && dy == 0) return;
		x += dx;
		y += dy;
		x11_trap_push(d);
		xd.move_window((X.Window) x11_surface_xid(win.get_surface()), x, y);
		xd.flush();
		x11_trap_pop(d);
	}

	private void below(Gtk.Window win) {
		unowned X.Display? d = display_of(win);
		if (d == null) return;
		var id = (X.Window) x11_surface_xid(win.get_surface());
		x_add_state(d, id, "_NET_WM_STATE_BELOW");
		x_add_state(d, id, "_NET_WM_STATE_STICKY");
		d.lower_window(id);
		d.flush();
	}

	public void dock(Gtk.Window win, string edge, Gdk.Rectangle mon, int x, int y, int w, int h, int margin, int scale) {
		unowned X.Display? xd = display_of(win);
		if (xd == null) return;
		var xid = (X.Window) x11_surface_xid(win.get_surface());
		set_atoms(xd, xid, "_NET_WM_WINDOW_TYPE", { "_NET_WM_WINDOW_TYPE_DOCK" });
		// under menus and full screen windows, not over them: the struts keep
		// other windows off its strip
		set_atoms(xd, xid, "_NET_WM_STATE", { "_NET_WM_STATE_BELOW", "_NET_WM_STATE_STICKY",
			"_NET_WM_STATE_SKIP_TASKBAR", "_NET_WM_STATE_SKIP_PAGER" });
		long[] all = { (long) 0xFFFFFFFF };
		set_longs(xd, xid, "_NET_WM_DESKTOP", (X.Atom) 6, all);   // XA_CARDINAL

		// struts are measured from the edges of the whole screen, in device pixels
		int sw, sh;
		x_screen(xd, out sw, out sh);
		long[] s = new long[12];
		if (edge == "top") {
			s[2] = (y + h) * scale; s[8] = x * scale; s[9] = (x + w) * scale - 1;
		} else if (edge == "bottom") {
			s[3] = sh - y * scale; s[10] = x * scale; s[11] = (x + w) * scale - 1;
		} else if (edge == "left") {
			s[0] = (x + w) * scale; s[4] = y * scale; s[5] = (y + h) * scale - 1;
		} else {
			s[1] = sw - x * scale; s[6] = y * scale; s[7] = (y + h) * scale - 1;
		}
		set_longs(xd, xid, "_NET_WM_STRUT_PARTIAL", (X.Atom) 6, s);
		long[] s4 = { s[0], s[1], s[2], s[3] };
		set_longs(xd, xid, "_NET_WM_STRUT", (X.Atom) 6, s4);
		x_hints(xd, xid, x * scale, y * scale, w * scale, h * scale, 1);
		xd.move_window(xid, x * scale, y * scale);
		xd.flush();
		// GTK empties the state as it shows the window: say it again to the
		// manager. One that leaves docks alone (bspwm) keeps the order windows
		// were made in: go to the bottom of that
		unowned Gdk.Surface surface = win.get_surface();
		surface.notify["mapped"].connect(() => {
			unowned X.Display? d = display_of(win);
			if (d == null || !surface.mapped) return;
			below(win);
			// again once the manager has taken the window on
			Timeout.add(200, () => {
				if (surface.mapped) below(win);
				return false;
			});
		});
	}

	private string? text_prop(X.Display xd, X.Window w, string name, out long[] longs) {
		longs = {};
		X.Atom type;
		int format;
		ulong n, after;
		void* data = null;
		if (xd.get_window_property(w, xd.intern_atom(name, false), 0, 4096, false, (X.Atom) 0,
		                           out type, out format, out n, out after, out data) != 0 || data == null)
			return null;
		string? res = null;
		if (format == 32) {
			long* p = (long*) data;
			long[] v = {};
			for (ulong i = 0; i < n; i++) v += p[i];
			longs = v;
		} else if (format == 8) {
			res = ((string) data).make_valid();
		}
		X.free(data);
		return res;
	}

	// `:: source windows'
	internal bool windows(View view) {
		var d = Gdk.Display.get_default() as Gdk.X11.Display;
		if (d == null) return false;
		unowned X.Display xd = x11_display(d);
		long[] ids, none;
		text_prop(xd, xd.default_root_window(), "_NET_CLIENT_LIST", out ids);
		x11_trap_push(d);
		foreach (var id in ids) {
			var w = (X.Window) id;
			string? title = text_prop(xd, w, "_NET_WM_NAME", out none) ?? text_prop(xd, w, "WM_NAME", out none);
			string? cls = text_prop(xd, w, "WM_CLASS", out none);
			if (title == null) continue;
			var it = new Item();
			it.text = title;
			it.value = "%lu".printf((ulong) id);
			it.sub = cls ?? "";
			it.icon = cls != null ? cls.down() + ",application-x-executable" : "application-x-executable";
			it.run = "";
			it.id = "window." + it.value;
			view.add_item(it);
		}
		x11_trap_pop(d);
		view.screen.windows_listed = true;
		return true;
	}

	public void activate(string id) {
		var d = Gdk.Display.get_default() as Gdk.X11.Display;
		if (d == null) return;
		unowned X.Display xd = x11_display(d);
		x_activate(xd, (X.Window) ulong.parse(id));
	}
}
