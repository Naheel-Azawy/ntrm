// Small helpers for the interface.

delegate bool PressFunc(double x, double y);

// a finger held still is the right button of a mouse. If `f' takes it, the
// sequence is claimed, so the release does not also activate what lies under
// it; if not, a widget further in may still take it
void add_long_press(Gtk.Widget w, owned PressFunc f) {
	var hold = new Gtk.GestureLongPress();
	hold.touch_only = true;
	hold.propagation_phase = Gtk.PropagationPhase.CAPTURE;
	hold.pressed.connect((x, y) => {
		if (f(x, y)) hold.set_state(Gtk.EventSequenceState.CLAIMED);
	});
	w.add_controller(hold);
}

bool regular_file(string path) {
	Posix.Stat st;
	return Posix.stat(path, out st) == 0 && Posix.S_ISREG(st.st_mode);
}

Gtk.Box hbox(int spacing = 0) { return new Gtk.Box(Gtk.Orientation.HORIZONTAL, spacing); }
Gtk.Box vbox(int spacing = 0) { return new Gtk.Box(Gtk.Orientation.VERTICAL, spacing); }

Gtk.Label label(string text, string? css = null) {
	var l = new Gtk.Label(text);
	l.xalign = 0;
	if (css != null) l.add_css_class(css);
	return l;
}

void remove_children(Gtk.Box b) {
	Gtk.Widget? c;
	while ((c = b.get_first_child()) != null) b.remove(c);
}

// item text for a label: control characters are made visible, SGR colors
// are kept only with `ansi'
string printable(string raw) {
	string s = raw.validate() ? raw : raw.make_valid();
	bool clean = true;
	for (int i = 0; i < s.length && clean; i++) if ((uint8) s[i] < 32 && s[i] != '\t') clean = false;
	if (clean) return s;
	var b = new StringBuilder();
	int i = 0;
	unichar c;
	while (s.get_next_char(ref i, out c)) {
		if (c < 32 && c != '\t') b.append_unichar(0x2400 + c);
		else b.append_unichar(c);
	}
	return b.str;
}

bool css_color(string s) {
	if (!s.has_prefix("#") || (s.length != 7 && s.length != 9)) return false;
	for (int i = 1; i < s.length; i++) if (!s[i].isxdigit()) return false;
	return true;
}

// an icon font's place in Unicode
private bool private_use(unichar c) {
	return (c >= 0xE000 && c <= 0xF8FF) || (c >= 0xF0000 && c <= 0x10FFFD);
}

// `symbol-font="Family:size=N"': draw runs of private use characters with it.
// The markup's own tags are ASCII and are left alone
private string symbol_spans(string markup, string font, int pad) {
	var p = font.split(":size=");
	if (p.length == 0 || p[0] == "") return markup;
	var open = new StringBuilder("<span font_family=\"");
	open.append(Markup.escape_text(p[0])).append("\"");
	double size = p.length > 1 ? double.parse(p[1]) : 0;
	if (size > 0) open.append_printf(" size=\"%d\"", (int) (size.clamp(1, 200) * Pango.SCALE));
	// `symbol-pad=N': room after each, for icons that draw wider than they advance
	if (pad > 0) open.append_printf(" letter_spacing=\"%d\"", pad.clamp(0, 64) * Pango.SCALE);
	open.append(">");
	var r = new StringBuilder();
	bool inside = false;
	unichar c;
	for (int i = 0; markup.get_next_char(ref i, out c);) {
		if (private_use(c) != inside) {
			inside = !inside;
			r.append(inside ? open.str : "</span>");
		}
		r.append_unichar(c);
	}
	if (inside) r.append("</span>");
	return r.str;
}

// markup for an item: its text, with fg/bg
// A tint behind parts of a label (Match.spans): the color of its text, faint. The
// letters stay as they are, so that nothing moves while one types. `own' is how
// the text looks without it. The label must not have markup: GTK would add what
// is set here to it for good
void tint_spans(Gtk.Label l, int[] spans, Gdk.RGBA fg, Pango.AttrList? own = null) {
	if (spans.length == 0) {
		l.attributes = own;
		return;
	}
	var list = own != null ? own.copy() : new Pango.AttrList();
	for (int i = 0; i + 1 < spans.length; i += 2) {
		if (own == null) {
			tint(list, fg, spans[i], spans[i + 1]);
			continue;
		}
		// each stretch of one look by itself
		var it = own.get_iterator();
		do {
			int a, b;
			it.range(out a, out b);
			a = int.max(a, spans[i]);
			b = int.min(b, spans[i + 1]);
			if (a >= b) continue;
			unowned Pango.Attribute? on = it.get(Pango.AttrType.BACKGROUND), ink = it.get(Pango.AttrType.FOREGROUND);
			if (on == null) {
				// a color chosen for the list may not read well on the tint
				if (ink != null) add_attr(list, Pango.attr_foreground_new(part(fg.red), part(fg.green), part(fg.blue)), a, b);
				tint(list, fg, a, b);
				continue;
			}
			unowned Pango.Color x = ((Pango.AttrColor) on).color;
			Pango.Color y = { part(fg.red), part(fg.green), part(fg.blue) };
			if (ink != null) y = ((Pango.AttrColor) ink).color;
			add_attr(list, Pango.attr_background_new(mix(x.red, y.red), mix(x.green, y.green), mix(x.blue, y.blue)), a, b);
		} while (it.next());
	}
	l.attributes = list;
}

private const double TINT = 0.27;
private uint16 part(double v) { return (uint16) (v.clamp(0, 1) * 65535); }
private uint16 mix(uint16 a, uint16 b) { return (uint16) (a * (1 - TINT) + b * TINT); }

private void tint(Pango.AttrList list, Gdk.RGBA c, int a, int b) {
	add_attr(list, Pango.attr_background_new(part(c.red), part(c.green), part(c.blue)), a, b);
	add_attr(list, Pango.attr_background_alpha_new(part(TINT)), a, b);
}

private void add_attr(Pango.AttrList list, owned Pango.Attribute x, int a, int b) {
	x.start_index = a;
	x.end_index = b;
	list.change((owned) x);
}

// `plain' leaves colors out
string item_markup(Item it, string text, bool ansi, string symbols = "", int pad = 0, bool plain = false) {
	if (plain) return Markup.escape_text(printable(ansi ? ansi_strip(text) : text));
	string body = ansi ? ansi_to_pango(text) : Markup.escape_text(printable(text));
	if (symbols != "") body = symbol_spans(body, symbols, pad);
	string fg = css_color(it.fg) ? it.fg : "";
	// on a color of its own the theme's text may not be readable
	Gdk.RGBA on = {};
	if (fg == "" && css_color(it.bg) && on.parse(it.bg)) fg = Theme.is_dark(on) ? "#ffffff" : "#000000";
	if (fg != "") body = "<span foreground=\"" + fg + "\">" + body + "</span>";
	if (css_color(it.bg)) body = "<span background=\"" + it.bg + "\">" + body + "</span>";
	return body;
}

// Two children side by side (or one above the other); the second takes a
// share of the space. Asks for nothing itself, so a window can be any size.
// A thin grip on a divider. `moved' gives the pointer in the coordinates of
// `space', which must not move while dragging.
class Grip : Gtk.Box {
	public signal void moved(double x, double y);
	public signal void done();

	public Grip(Gtk.Widget space, bool vertical) {
		this.add_css_class("grip");
		this.set_cursor_from_name(vertical ? "row-resize" : "col-resize");
		var drag = new Gtk.GestureDrag();
		drag.drag_begin.connect(() => drag.set_state(Gtk.EventSequenceState.CLAIMED));
		drag.drag_update.connect((dx, dy) => {
			double sx, sy;
			drag.get_start_point(out sx, out sy);
			Graphene.Point p = {}, q = { (float) (sx + dx), (float) (sy + dy) };
			if (this.compute_point(space, q, out p)) this.moved(p.x, p.y);
		});
		drag.drag_end.connect(() => this.done());
		this.add_controller(drag);
	}
}

class Split : Gtk.Widget {
	public Gtk.Widget first;
	public Gtk.Widget second;
	public bool vertical;
	public double share;
	public bool second_first;  // the second goes left or above
	private Grip? grip = null;
	// side by side only from this width on; below it the second goes under
	public int narrow_below = 0;
	public signal void resized();
	// `narrow=drawer': below narrow_below the second is out of sight, until
	// asked for; then it lies over the first's right side
	public bool drawer = false;
	public bool folded = false;
	public bool open = false;
	public signal void fold_changed();
	private Gtk.Box? scrim = null;

	public void make_drawer() {
		this.drawer = true;
		this.scrim = new Gtk.Box(Gtk.Orientation.VERTICAL, 0);
		this.scrim.add_css_class("scrim");
		var away = new Gtk.GestureClick();
		away.released.connect(() => this.set_open(false));
		this.scrim.add_controller(away);
		this.scrim.insert_before(this, this.second);
		this.scrim.set_child_visible(false);
	}

	public void set_open(bool on) {
		if (this.open == (on && this.folded)) return;
		this.open = on && this.folded;
		this.queue_resize();
		var w = this.open ? this.second : this.first;
		Idle.add(() => {
			if (w.get_parent() == this && w is View) ((View) w).focus_view();
			return false;
		});
	}

	private void fold(bool on) {
		if (this.folded == on) return;
		this.folded = on;
		this.open = false;
		if (on) this.second.add_css_class("folded");
		else this.second.remove_css_class("folded");
		Idle.add(() => {
			this.fold_changed();
			return false;
		});
	}

	public Split(Gtk.Widget a, Gtk.Widget b, bool vertical, double share, bool second_first = false) {
		this.first = a;
		this.second = b;
		this.vertical = vertical;
		this.share = share;
		this.second_first = second_first;
		this.hexpand = true;
		this.vexpand = true;
		a.set_parent(this);
		b.set_parent(this);
		b.add_css_class(this.border());
		this.overflow = Gtk.Overflow.HIDDEN;
	}

	// let the divider be dragged
	public void make_resizable() {
		this.grip = new Grip(this, this.vertical);
		this.grip.set_parent(this);
		this.grip.moved.connect((x, y) => {
			int total = this.vertical ? this.get_height() : this.get_width();
			if (total <= 0) return;
			double at = (this.vertical ? y : x) / total;
			this.share = (this.second_first ? at : 1 - at).clamp(0.12, 0.8);
			this.queue_allocate();
		});
		this.grip.done.connect(() => this.resized());
	}

	public override void measure(Gtk.Orientation o, int for_size, out int min, out int nat, out int mb, out int nb) {
		int m1, n1, m2, n2, x, y;
		this.first.measure(o, -1, out m1, out n1, out x, out y);
		this.second.measure(o, -1, out m2, out n2, out x, out y);
		bool along = (o == Gtk.Orientation.VERTICAL) == this.vertical;
		min = 0;
		nat = along ? n1 + n2 : int.max(n1, n2);
		mb = nb = -1;
	}

	public override void size_allocate(int w, int h, int baseline) {
		bool small = !this.vertical && this.narrow_below > 0 && w < this.narrow_below;
		if (this.drawer) {
			this.fold(small);
			this.second.set_child_visible(!small || this.open);
			this.scrim.set_child_visible(small && this.open);
			if (small) {
				fit(this.first, w, h, null);
				if (!this.open) return;
				int min, natural, x1, y1;
				this.second.measure(Gtk.Orientation.HORIZONTAL, -1, out min, out natural, out x1, out y1);
				int dw = int.max(min, int.min(int.max(natural, 220), w * 85 / 100));
				fit(this.scrim, w, h, null);
				fit(this.second, dw, h, new Gsk.Transform().translate(Graphene.Point() { x = w - dw, y = 0 }));
				return;
			}
		}
		if (small) {
			int min, natural, x1, y1;
			this.second.measure(Gtk.Orientation.VERTICAL, w, out min, out natural, out x1, out y1);
			int low = int.min(natural, h / 2);
			fit(this.first, w, h - low, null);
			fit(this.second, w, low, new Gsk.Transform().translate(Graphene.Point() { x = 0, y = h - low }));
			return;
		}
		int total = this.vertical ? h : w;
		int s = (int) (total * this.share);
		int f = total - s;
		var a = this.second_first ? this.second : this.first;
		var b = this.second_first ? this.first : this.second;
		int la = this.second_first ? s : f;
		int m, n, x, y;
		fit(a, this.vertical ? w : la, this.vertical ? la : h, null);
		var t = new Gsk.Transform().translate(Graphene.Point() {
			x = this.vertical ? 0 : la, y = this.vertical ? la : 0 });
		fit(b, this.vertical ? w : total - la, this.vertical ? total - la : h, t);
		if (this.grip == null) return;
		this.grip.measure(Gtk.Orientation.HORIZONTAL, -1, out m, out n, out x, out y);
		var g = new Gsk.Transform().translate(Graphene.Point() {
			x = this.vertical ? 0 : int.max(0, la - 3), y = this.vertical ? int.max(0, la - 3) : 0 });
		this.grip.allocate(this.vertical ? w : 7, this.vertical ? 7 : h, -1, g);
	}

	// a child is never given less than it can take (its borders alone are a
	// few pixels): the split clips what does not fit
	private static void fit(Gtk.Widget child, int w, int h, Gsk.Transform? at) {
		int min_w, min_h, n, x, y;
		child.measure(Gtk.Orientation.HORIZONTAL, -1, out min_w, out n, out x, out y);
		int width = int.max(w, min_w);
		child.measure(Gtk.Orientation.VERTICAL, width, out min_h, out n, out x, out y);
		child.allocate(width, int.max(h, min_h), -1, at);
	}

	private string border() {
		return this.second_first ? "split-before" : this.vertical ? "split-below" : "split-after";
	}

	// puts `w' where `old' is
	public void swap(Gtk.Widget old, Gtk.Widget w) {
		old.remove_css_class(this.border());
		if (this.drawer) {
			old.set_child_visible(true);
			old.remove_css_class("folded");
		}
		old.unparent();
		if (old == this.first) {
			this.first = w;
		} else {
			this.second = w;
			w.add_css_class(this.border());
		}
		// (the scrim stays between the two)
		if (this.scrim != null && w == this.first) w.insert_before(this, this.scrim);
		else w.set_parent(this);
	}

	// gives up both children and returns the one that is not `w'
	public Gtk.Widget dissolve(Gtk.Widget w) {
		var other = w == this.first ? this.second : this.first;
		this.release();
		return other;
	}

	// give the children back before this is dropped
	public void release() {
		if (this.scrim != null) this.scrim.unparent();
		this.scrim = null;
		if (this.drawer) {
			this.drawer = false;
			this.second.set_child_visible(true);
			this.second.remove_css_class("folded");
		}
		if (this.grip != null) this.grip.unparent();
		this.grip = null;
		if (this.first.get_parent() == this) this.first.unparent();
		if (this.second.get_parent() == this) this.second.unparent();
		this.first.remove_css_class("split-before");
		this.second.remove_css_class("split-before");
		this.second.remove_css_class("split-below");
		this.second.remove_css_class("split-after");
	}

	public override void dispose() {
		this.release();
		base.dispose();
	}
}
