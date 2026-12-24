// Tooltips answer the pointer, not what happens to appear beneath it: a
// widget shows its own only after the pointer has moved since the widget (or
// what it holds) came there.

namespace Tips {
	private static uint moves = 0;
	private static double last_x = -1;
	private static double last_y = -1;
	private static bool known = false;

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
		if (known && (x != last_x || y != last_y)) moves++;
		known = true;
		last_x = x;
		last_y = y;
	}

	public void watch(Gtk.Window win) {
		if (X11.is_x11() && !known) seen(0, 0);
		var motion = new Gtk.EventControllerMotion();
		motion.propagation_phase = Gtk.PropagationPhase.CAPTURE;
		motion.enter.connect((x, y) => seen(x, y));
		motion.motion.connect((x, y) => seen(x, y));
		((Gtk.Widget) win).add_controller(motion);
	}

	// from now, the pointer has to move again
	public void fresh(Gtk.Widget w) { w.set_data<uint>("ntrm-tip-born", moves); }

	public bool ready(Gtk.Widget w) { return moves != w.get_data<uint>("ntrm-tip-born"); }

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
				return true;
			});
		}
		w.set_data<string>("ntrm-tip", text);
		w.has_tooltip = text != "";
	}
}
