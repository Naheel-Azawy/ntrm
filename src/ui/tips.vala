// Tooltips answer the pointer, not what happens to appear beneath it: a
// widget shows its own only after the pointer has moved since the widget (or
// what it holds) came there.

namespace Tips {
	private static uint moves = 0;
	private static double last_x = -1;
	private static double last_y = -1;
	private static bool known = false;
	private static bool moving = false;   // in the event that is handled now
	private static uint hidden_at = uint.MAX;   // `moves' when the window was left
	private static unowned Gtk.Widget? shown = null;

	// GTK reports a pointer that rests too (on entering, on a new layout):
	// only a change of place counts
	private void seen(double x, double y) {
		if (X11.is_x11()) {
			// on the screen: a window that moves under the pointer is no move
			int cx, cy;
			X11.cursor_pos(out cx, out cy);
			x = cx;
			y = cy;
		}
		moving = known && (x != last_x || y != last_y);
		if (moving) moves++;
		known = true;
		last_x = x;
		last_y = y;
	}

	public delegate void Moved();

	// when the pointer moves over a widget: not when that comes to be under it
	public void on_move(Gtk.Widget w, owned Moved f) {
		var motion = new Gtk.EventControllerMotion();
		motion.motion.connect((x, y) => { if (moving) f(); });
		w.add_controller(motion);
	}

	// (a popover has to be followed too: it keeps what it gets to itself)
	public void follow(Gtk.Widget w) {
		var motion = new Gtk.EventControllerMotion();
		motion.propagation_phase = Gtk.PropagationPhase.CAPTURE;
		motion.enter.connect((x, y) => seen(x, y));
		motion.motion.connect((x, y) => seen(x, y));
		w.add_controller(motion);
	}

	public void watch(Gtk.Window win) {
		if (X11.is_x11() && !known) seen(0, 0);
		follow(win);
		// A window manager that hides the window (another workspace) sends no
		// leave event that GTK would act on, and the tooltip is a window too
		win.notify["is-active"].connect(() => { if (!win.is_active) hide(); });
		((Gtk.Widget) win).unmap.connect(() => hide());
		// a bar is on all of them, and stays as it is
		X11.desktop_changed(hide);
	}

	// to be called when a tooltip was given its text
	public void showing(Gtk.Widget w) {
		if (shown != w) {
			forget(shown);
			shown = w;
			w.weak_ref(gone);
		}
	}

	private void gone(Object o) { shown = null; }

	private void forget(Gtk.Widget? w) {
		if (w != null) w.weak_unref(gone);
		shown = null;
	}

	private void hide() {
		hidden_at = moves;
		var w = shown;
		forget(w);
		// GTK takes a tooltip down when its widget is unmapped, and has no
		// other call for it
		if (w != null && w.get_mapped() && w.get_child_visible()) {
			w.set_child_visible(false);
			w.set_child_visible(true);
		}
	}

	// from now, the pointer has to move again
	public void fresh(Gtk.Widget w) { w.set_data<uint>("ntrm-tip-born", moves); }

	public bool ready(Gtk.Widget w) { return moves != w.get_data<uint>("ntrm-tip-born") && moves != hidden_at; }

	// in place of `tooltip_text'; may be called again with another text
	public void set(Gtk.Widget w, string text) {
		if (!w.get_data<bool>("ntrm-tip-wired")) {
			w.set_data<bool>("ntrm-tip-wired", true);
			w.map.connect((s) => fresh(s));
			fresh(w);
			w.query_tooltip.connect((s, x, y, kb, tt) => {
				unowned string? t = s.get_data<string>("ntrm-tip");
				if (t == null || t == "" || (!kb && !ready(s))) return false;
				tt.set_text(t);
				showing(s);
				return true;
			});
		}
		w.set_data<string>("ntrm-tip", text);
		w.has_tooltip = text != "";
	}
}
